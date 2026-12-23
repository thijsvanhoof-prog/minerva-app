import 'dart:async';
import '../../data/local_data_cache.dart';
import '../../utils/dutch_weekday.dart';
import 'attendance_sync.dart';
import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint, listEquals;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:minerva_app/ui/components/glass_card.dart';
import 'package:minerva_app/ui/components/app_filter_chip.dart';

import 'package:minerva_app/ui/app_colors.dart';
import 'package:minerva_app/ui/app_user_context.dart';
import 'package:minerva_app/ui/components/top_message.dart';
import 'package:minerva_app/ui/display_name_overrides.dart'
    show applyDisplayNameOverrides, unknownUserName;
import 'package:minerva_app/ui/trainingen_wedstrijden/match_key.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/attendance_overview.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/match_task_roles.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/match_info_row.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/minerva_match_summary.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/match_travel.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/nevobo_api.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/team_member_tag_display.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/visible_team_members.dart';
import 'schedule_visibility.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

bool isMinervaHomeMatchSummary(String summary, String teamCode) {
  final parts = summary.split(
    RegExp(r'\s+(?:-|–|—|tegen)\s+', caseSensitive: false),
  );
  if (parts.length < 2) return false;

  final home = parts.first.trim();
  final away = parts.sublist(1).join(' - ').trim();
  final homeIsMinerva = home.toLowerCase().contains('minerva');
  final awayIsMinerva = away.toLowerCase().contains('minerva');
  if (homeIsMinerva && !awayIsMinerva) return true;
  if (!homeIsMinerva) return false;

  final extracted = NevoboApi.extractCodeFromTeamName(home);
  if (extracted == null || extracted.isEmpty) return false;
  String normalize(String value) {
    final code = value.trim().toUpperCase().replaceAll(' ', '');
    return code.startsWith('XR') ? 'MR${code.substring(2)}' : code;
  }

  return normalize(extracted) == normalize(teamCode);
}

class NevoboWedstrijdenTab extends StatefulWidget {
  final List<String> teamCodes; // e.g. ["HS1","DS1"]
  /// team_code (uppercase) -> team_id, voor "niet gereageerd" overzicht
  final Map<String, int> teamIdByCode;
  final String? focusedMatchKey;
  final bool nextOnly;

  const NevoboWedstrijdenTab({
    super.key,
    required this.teamCodes,
    this.teamIdByCode = const {},
    this.focusedMatchKey,
    this.nextOnly = false,
  });

  @override
  State<NevoboWedstrijdenTab> createState() => _NevoboWedstrijdenTabState();
}

class _NevoboWedstrijdenTabState extends State<NevoboWedstrijdenTab> {
  final SupabaseClient _client = Supabase.instance.client;

  bool _checkingFixtures = true;
  bool _loading = true;
  String? _error;
  List<NevoboTeam> _teams = const [];

  final Map<String, List<NevoboMatch>> _matchesByTeam = {};
  final Map<String, String> _matchErrorByTeam = {};

  // Availability state
  final Map<String, String> _myStatusByMatchKey =
      {}; // match_key -> playing | coach | not_playing (null = nog geen keuze)
  final Map<String, List<String>> _playingNamesByMatchKey = {};
  final Map<String, List<String>> _coachNamesByMatchKey = {};
  final Map<String, List<String>> _notPlayingNamesByMatchKey = {};
  final Map<String, List<String>> _afgemeldNamesByMatchKey = {};
  final Map<String, List<String>> _nietGereageerdByMatchKey = {};
  final Map<String, List<String>> _refereeNamesByMatchKey = {};
  final Map<String, List<String>> _tellerNamesByMatchKey = {};
  final Map<String, List<String>> _tweedeScheidsrechterNamesByMatchKey = {};
  final Map<String, bool> _cancelledByMatchKey =
      {}; // match_key -> true if cancelled
  final Map<String, String?> _cancelReasonByMatchKey = {};
  final Set<String> _expandedMatchKeys = {};
  final Set<String> _savingAvailabilityMatchKeys = {};
  final _sync = AttendanceSync();

  @override
  void dispose() {
    _sync.dispose();
    super.dispose();
  }

  Map<int, Set<String>> _trainerNamesByTeamId = const {};

  final Map<String, List<NevoboStandingEntry>> _leaderboardByTeam = {};
  final Map<String, String> _errorByTeam = {};

  /// Alle komende wedstrijden (voor "voor alle wedstrijden"-acties)
  List<_MatchRef> _upcomingMatchRefs = const [];

  /// Geselecteerde teamcodes voor weergave (opgeslagen in SharedPreferences).
  Set<String> _selectedTeamCodes = const {};
  static const _selectedTeamsKey = 'wedstrijden_selected_team_codes';
  int _loadGeneration = 0;

  bool _isCurrentLoad(int generation) {
    return mounted && generation == _loadGeneration;
  }

  @override
  void initState() {
    super.initState();
    _selectedTeamCodes = widget.teamCodes
        .map((c) => c.trim().toUpperCase())
        .where((c) => c.isNotEmpty)
        .toSet();
    _loadSelectedTeamsFromPrefs();
    if (widget.focusedMatchKey case final matchKey?) {
      _expandedMatchKeys.add(matchKey);
    }
    _loadAll();
  }

  @override
  void didUpdateWidget(covariant NevoboWedstrijdenTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!listEquals(oldWidget.teamCodes, widget.teamCodes)) {
      final current = widget.teamCodes
          .map((c) => c.trim().toUpperCase())
          .where((c) => c.isNotEmpty)
          .toSet();
      final merged = _selectedTeamCodes.intersection(current);
      setState(() {
        _selectedTeamCodes = merged.isEmpty ? current : merged;
      });
    }
  }

  Future<void> _loadSelectedTeamsFromPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final json = prefs.getString(_selectedTeamsKey);
      if (json == null) return;
      final list = jsonDecode(json) as List<dynamic>?;
      if (list == null || list.isEmpty) return;
      final saved = list
          .map((e) => e.toString().trim().toUpperCase())
          .where((c) => c.isNotEmpty)
          .toSet();
      final current = widget.teamCodes
          .map((c) => c.trim().toUpperCase())
          .where((c) => c.isNotEmpty)
          .toSet();
      final merged = saved.intersection(current);
      if (merged.isNotEmpty && mounted) {
        setState(() => _selectedTeamCodes = merged);
      }
    } catch (_) {}
  }

  Future<void> _saveSelectedTeamsToPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _selectedTeamsKey,
        jsonEncode(_selectedTeamCodes.toList()..sort()),
      );
    } catch (_) {}
  }

  void _toggleTeamSelection(String code) {
    final upper = code.trim().toUpperCase();
    setState(() {
      if (_selectedTeamCodes.contains(upper)) {
        if (_selectedTeamCodes.length > 1) {
          _selectedTeamCodes = {..._selectedTeamCodes}..remove(upper);
        }
      } else {
        _selectedTeamCodes = {..._selectedTeamCodes}..add(upper);
      }
    });
    _saveSelectedTeamsToPrefs();
  }

  /// Displaylabel voor team (inclusief "(kindnaam)" bij gekoppeld kind).
  String _teamDisplayLabelForCode(String teamCode) {
    try {
      final ctx = AppUserContext.of(context);
      final code = teamCode.trim().toUpperCase();
      for (final m in ctx.memberships) {
        final extracted = NevoboApi.extractCodeFromTeamName(m.teamName);
        final match = extracted != null && extracted.toUpperCase() == code;
        final nevoboMatch = (m.nevoboCode?.trim().toUpperCase() ?? '') == code;
        if (match || nevoboMatch) return m.displayLabel;
      }
      return NevoboApi.displayTeamCode(teamCode);
    } catch (_) {
      return NevoboApi.displayTeamCode(teamCode);
    }
  }

  /// Highlight alleen het Minerva-team dat exact bij [teamCode] hoort.
  Widget _buildMatchSummaryText(
    String summary, {
    TextStyle? style,
    String? teamCode,
  }) {
    return MinervaMatchSummary(summary, style: style);
  }

  String _matchKey({required String teamCode, required DateTime start}) {
    return nevoboMatchKey(teamCode: teamCode, start: start);
  }

  String _normalizeMatchSummaryForCompare(String value) {
    return value
        .toLowerCase()
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceAll(RegExp(r'[^a-z0-9 ]'), '')
        .trim();
  }

  (String team, DateTime start)? _parseNevoboMatchKey(String key) {
    if (!key.startsWith('nevobo_match:')) return null;
    final rest = key.substring('nevobo_match:'.length);
    final idx = rest.indexOf(':');
    if (idx <= 0 || idx + 1 >= rest.length) return null;
    final team = rest.substring(0, idx).trim().toUpperCase();
    final start = DateTime.tryParse(rest.substring(idx + 1))?.toUtc();
    if (team.isEmpty || start == null) return null;
    return (team, start);
  }

  bool _summariesMatchForCancellation(String a, String b) {
    final na = _normalizeMatchSummaryForCompare(a);
    final nb = _normalizeMatchSummaryForCompare(b);
    if (na.isEmpty || nb.isEmpty) return false;
    return na == nb || na.contains(nb) || nb.contains(na);
  }

  DateTime? _parseCancellationStartsAt(dynamic raw) {
    if (raw == null) return null;
    if (raw is DateTime) return raw.toUtc();
    final s = raw.toString().trim();
    if (s.isEmpty) return null;
    return DateTime.tryParse(s)?.toUtc();
  }

  _MatchRef? _findMatchRefByEquivalentKey({
    required List<_MatchRef> matches,
    required String rowKey,
  }) {
    final rowParts = _parseNevoboMatchKey(rowKey);
    if (rowParts == null) return null;
    const tolerance = Duration(minutes: 2);
    for (final m in matches) {
      final localParts = _parseNevoboMatchKey(m.matchKey);
      if (localParts == null) continue;
      if (localParts.$1 != rowParts.$1) continue;
      if (localParts.$2.difference(rowParts.$2).abs() <= tolerance) return m;
    }
    return null;
  }

  _MatchRef? _findMatchRefByTeamAndTime({
    required List<_MatchRef> matches,
    required String teamCode,
    required DateTime startsAt,
  }) {
    const tolerance = Duration(minutes: 2);
    _MatchRef? best;
    Duration? bestDiff;
    for (final m in matches) {
      if (m.teamCode.trim().toUpperCase() != teamCode) continue;
      final diff = m.start.toUtc().difference(startsAt).abs();
      if (diff <= tolerance && (bestDiff == null || diff < bestDiff)) {
        best = m;
        bestDiff = diff;
      }
    }
    return best;
  }

  _MatchRef? _findMatchRefByTimeAndSummary({
    required List<_MatchRef> matches,
    required DateTime startsAt,
    required String rowSummary,
  }) {
    const tolerance = Duration(minutes: 2);
    _MatchRef? best;
    Duration? bestDiff;
    for (final m in matches) {
      final diff = m.start.toUtc().difference(startsAt).abs();
      if (diff > tolerance) continue;
      if (!_summariesMatchForCancellation(m.summary, rowSummary)) continue;
      if (bestDiff == null || diff < bestDiff) {
        best = m;
        bestDiff = diff;
      }
    }
    return best;
  }

  _MatchRef? _findMatchRefByTeamAndSummary({
    required List<_MatchRef> matches,
    required String teamCode,
    required String rowSummary,
  }) {
    _MatchRef? best;
    for (final m in matches) {
      if (m.teamCode.trim().toUpperCase() != teamCode) continue;
      if (!_summariesMatchForCancellation(m.summary, rowSummary)) continue;
      best ??= m;
    }
    return best;
  }

  _MatchRef? _findMatchRefByTeamAndLocalDate({
    required List<_MatchRef> matches,
    required String teamCode,
    required DateTime startsAt,
    required String rowSummary,
  }) {
    final localRow = startsAt.toLocal();
    for (final m in matches) {
      if (m.teamCode.trim().toUpperCase() != teamCode) continue;
      final localMatch = m.start.toLocal();
      if (localMatch.year != localRow.year ||
          localMatch.month != localRow.month ||
          localMatch.day != localRow.day) {
        continue;
      }
      if (rowSummary.trim().isEmpty ||
          _summariesMatchForCancellation(m.summary, rowSummary)) {
        return m;
      }
    }
    return null;
  }

  _MatchRef? _findMatchRefForCancellationRow({
    required List<_MatchRef> matches,
    required Set<String> localKeys,
    required Map<String, dynamic> row,
  }) {
    final rowKey = (row['match_key'] ?? '').toString();
    if (rowKey.isNotEmpty) {
      if (localKeys.contains(rowKey)) {
        for (final m in matches) {
          if (m.matchKey == rowKey) return m;
        }
      }
      final byKey = _findMatchRefByEquivalentKey(
        matches: matches,
        rowKey: rowKey,
      );
      if (byKey != null) return byKey;
    }

    final teamCode = (row['team_code'] ?? '').toString().trim().toUpperCase();
    final startsAt = _parseCancellationStartsAt(row['starts_at']);
    final rowSummary = (row['summary'] ?? '').toString();

    if (teamCode.isNotEmpty && startsAt != null) {
      final byTeamTime = _findMatchRefByTeamAndTime(
        matches: matches,
        teamCode: teamCode,
        startsAt: startsAt,
      );
      if (byTeamTime != null) return byTeamTime;
    }

    if (startsAt != null && rowSummary.trim().isNotEmpty) {
      final byTimeSummary = _findMatchRefByTimeAndSummary(
        matches: matches,
        startsAt: startsAt,
        rowSummary: rowSummary,
      );
      if (byTimeSummary != null) return byTimeSummary;
    }

    if (teamCode.isNotEmpty && rowSummary.trim().isNotEmpty) {
      final byTeamSummary = _findMatchRefByTeamAndSummary(
        matches: matches,
        teamCode: teamCode,
        rowSummary: rowSummary,
      );
      if (byTeamSummary != null) return byTeamSummary;
    }

    if (teamCode.isNotEmpty && startsAt != null) {
      final byTeamDate = _findMatchRefByTeamAndLocalDate(
        matches: matches,
        teamCode: teamCode,
        startsAt: startsAt,
        rowSummary: rowSummary,
      );
      if (byTeamDate != null) return byTeamDate;
    }

    if (teamCode.isEmpty && rowKey.isNotEmpty) {
      final rowParts = _parseNevoboMatchKey(rowKey);
      if (rowParts != null) {
        return _findMatchRefByTeamAndTime(
          matches: matches,
          teamCode: rowParts.$1,
          startsAt: rowParts.$2,
        );
      }
    }

    return null;
  }

  void _applyCancellationRowToMaps({
    required Map<String, dynamic> row,
    required _MatchRef ref,
    required Map<String, bool> map,
    required Map<String, String?> reasons,
  }) {
    final localKey = ref.matchKey;
    final cancelled = row['is_cancelled'] == true;
    if (cancelled) {
      map[localKey] = true;
      final reason = (row['reason'] ?? '').toString().trim();
      if (reason.isNotEmpty) reasons[localKey] = reason;
      return;
    }
    map.putIfAbsent(localKey, () => false);
    final reason = (row['reason'] ?? '').toString().trim();
    reasons.putIfAbsent(localKey, () => reason.isEmpty ? null : reason);
  }

  /// Nevobo levert wedstrijden; lokale annuleringen uit `match_cancellations` winnen.
  void _overlayLocalCancellations({
    required List<_MatchRef> matches,
    required List<Map<String, dynamic>> rows,
    required Map<String, bool> map,
    required Map<String, String?> reasons,
  }) {
    final localKeys = matches.map((m) => m.matchKey).toSet();
    for (final ref in matches) {
      for (final r in rows) {
        if (r['is_cancelled'] != true) continue;
        final hit = _findMatchRefForCancellationRow(
          matches: [ref],
          localKeys: localKeys,
          row: r,
        );
        if (hit != null) {
          _applyCancellationRowToMaps(
            row: r,
            ref: hit,
            map: map,
            reasons: reasons,
          );
          break;
        }
      }
    }
    for (final r in rows) {
      final ref = _findMatchRefForCancellationRow(
        matches: matches,
        localKeys: localKeys,
        row: r,
      );
      if (ref == null) continue;
      _applyCancellationRowToMaps(row: r, ref: ref, map: map, reasons: reasons);
    }
  }

  void _debugLogCancellationMatching({
    required List<_MatchRef> matches,
    required List<Map<String, dynamic>> rows,
    required Map<String, bool> matched,
  }) {
    debugPrint(
      'NevoboWedstrijden: cancellations refs=${matches.length} rows=${rows.length} matched=${matched.length}',
    );
    for (final m in matches) {
      if (m.teamCode.trim().toUpperCase() != 'JC1') continue;
      debugPrint(
        'NevoboWedstrijden: local JC1 key=${m.matchKey} '
        'startUtc=${m.start.toUtc().toIso8601String()} summary=${m.summary}',
      );
    }
    for (final r in rows) {
      final key = (r['match_key'] ?? '').toString();
      final team = (r['team_code'] ?? '').toString().trim().toUpperCase();
      if (team != 'JC1' && !key.contains(':JC1:')) continue;
      debugPrint(
        'NevoboWedstrijden: cancel JC1 row key=$key team=$team '
        'start=${r['starts_at']} cancelled=${r['is_cancelled']} reason=${r['reason']}',
      );
    }
    for (final entry in matched.entries.where((e) => e.value)) {
      debugPrint('NevoboWedstrijden: matched cancelled key=${entry.key}');
    }
  }

  bool _profileIdMatches(String profileId, String targetProfileId) {
    if (profileId.trim().isEmpty || targetProfileId.trim().isEmpty) {
      return false;
    }
    return profileId.trim().toLowerCase() ==
        targetProfileId.trim().toLowerCase();
  }

  Future<Map<String, String>> _loadProfileDisplayNames(
    Set<String> profileIds,
  ) async {
    if (profileIds.isEmpty) return {};
    final ids = profileIds.toList();
    final me = _client.auth.currentUser;
    final myId = me?.id ?? '';
    final myMetaName = (me?.userMetadata?['display_name']?.toString() ?? '')
        .trim();

    // Preferred: security definer RPC so names work even with restrictive RLS on profiles.
    try {
      final res = await _client.rpc(
        'get_profile_display_names',
        params: {'profile_ids': ids},
      );
      final rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
      final map = <String, String>{};
      for (final r in rows) {
        final id = r['profile_id']?.toString() ?? r['id']?.toString() ?? '';
        if (id.isEmpty) continue;
        final raw = (r['display_name'] ?? '').toString().trim();
        final name = applyDisplayNameOverrides(raw);
        map[id] = name.isNotEmpty ? name : unknownUserName;
      }
      if (myId.isNotEmpty && myMetaName.isNotEmpty && map.containsKey(myId)) {
        map[myId] = applyDisplayNameOverrides(myMetaName);
      }
      if (map.isNotEmpty) return map;
    } catch (_) {
      // fall back to direct profiles select below
    }

    List<Map<String, dynamic>> rows = const [];
    for (final select in const [
      'id, display_name, full_name, email',
      'id, display_name, email',
      'id, full_name, email',
      'id, name, email',
      'id, email',
    ]) {
      try {
        final res = await _client
            .from('profiles')
            .select(select)
            .inFilter('id', ids);
        rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
        break;
      } catch (_) {
        // try next
      }
    }

    final map = <String, String>{};
    for (final r in rows) {
      final id = r['id']?.toString() ?? '';
      if (id.isEmpty) continue;
      final name =
          (r['display_name'] ?? r['full_name'] ?? r['name'] ?? r['email'] ?? '')
              .toString()
              .trim();
      final overridden = applyDisplayNameOverrides(name);
      map[id] = overridden.isNotEmpty ? overridden : unknownUserName;
    }
    if (myId.isNotEmpty && myMetaName.isNotEmpty && map.containsKey(myId)) {
      map[myId] = applyDisplayNameOverrides(myMetaName);
    }
    return map;
  }

  Future<void> _loadAvailabilityForMatches(
    List<_MatchRef> matches,
    int loadGeneration, {
    bool background = false,
  }) async {
    final user = _client.auth.currentUser;
    if (user == null) return;
    if (matches.isEmpty) return;

    final revision = _sync.revision;
    final ctx = AppUserContext.of(context);
    final targetProfileId = ctx.attendanceProfileId;

    final keys = matches.map((m) => m.matchKey).toSet().toList();
    final targets = [
      for (final m in matches)
        MatchKeyTarget(
          matchKey: m.matchKey,
          teamCode: m.teamCode,
          start: m.start,
        ),
    ];

    // Fetch availability; match_key strings drift between app versions, so also
    // load by team_code and key prefix, then map onto the displayed matches.
    const select = 'match_key, profile_id, status, team_code, starts_at';
    final collected = <String, Map<String, dynamic>>{};
    var primaryReadSucceeded = false;
    void addRows(dynamic res) {
      for (final r in (res as List<dynamic>).cast<Map<String, dynamic>>()) {
        final id = '${r['match_key']}|${r['profile_id']}';
        collected[id] = r;
      }
    }

    final teamIdByMatchKey = <String, int>{};
    final activeTeams = <String, int>{};
    final now = DateTime.now();
    for (final match in matches) {
      final teamId = widget.teamIdByCode[match.teamCode.trim().toUpperCase()];
      if (teamId == null) continue;
      teamIdByMatchKey[match.matchKey] = teamId;
      if (isMatchStillVisible(match.start, now: now)) {
        activeTeams[match.matchKey] = teamId;
      }
    }
    Future<void> readExact() async {
      try {
        addRows(
          await _client
              .from('match_availability')
              .select(select)
              .inFilter('match_key', keys),
        );
        primaryReadSucceeded = true;
      } catch (_) {
        // Legacy keys can still be resolved by team and start time.
      }
    }

    Future<void> readAliases() async {
      final codes = matches
          .expand((m) => nevoboTeamCodeAliases(m.teamCode))
          .where((code) => RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(code))
          .toSet();
      if (codes.isEmpty) return;
      final filter = [
        'team_code.in.(${codes.join(',')})',
        for (final code in codes) 'match_key.like.nevobo_match:$code:*',
      ].join(',');
      try {
        const size = 1000;
        for (var offset = 0; ; offset += size) {
          final page = await _client
              .from('match_availability')
              .select(select)
              .or(filter)
              .order('match_key')
              .order('profile_id')
              .range(offset, offset + size - 1);
          addRows(page);
          if (page.length < size) break;
        }
      } catch (_) {
        // Exact keys remain usable when the broader request fails.
      }
    }

    final (_, visibleMembers, memberTags) = await (
      Future.wait([readExact(), readAliases()]),
      loadVisibleTeamMembers(client: _client, teamIds: teamIdByMatchKey.values),
      loadVisibleTeamMemberTags(
        client: _client,
        teamIds: teamIdByMatchKey.values,
      ),
    ).wait;
    if (background && !primaryReadSucceeded) {
      throw StateError('Match availability unavailable');
    }
    if (!_isCurrentLoad(loadGeneration) || !_sync.accepts(revision)) return;
    final rows = <Map<String, dynamic>>[];
    for (final r in collected.values) {
      final localKey = resolveLocalMatchKey(
        matches: targets,
        rowKey: (r['match_key'] ?? '').toString(),
        teamCode: r['team_code']?.toString(),
        startsAt: r['starts_at'],
      );
      if (localKey == null ||
          !visibleMembers.includesResponse(
            activeTeams[localKey],
            r['profile_id'],
          )) {
        continue;
      }
      rows.add({...r, 'match_key': localKey});
    }

    final profileIds = <String>{};
    for (final r in rows) {
      final pid = r['profile_id']?.toString() ?? '';
      if (pid.isNotEmpty) profileIds.add(pid);
    }
    // Altijd naam van huidig profiel (zelf of kind) laden, ook als die nog nergens is aangemeld.
    if (targetProfileId.isNotEmpty) profileIds.add(targetProfileId);
    profileIds.addAll(
      visibleMembers.profileIdsByTeamId.values.expand((ids) => ids),
    );
    final namesById = await _loadProfileDisplayNames(profileIds);

    final myStatus = <String, String>{};
    final playingByKey = <String, List<String>>{};
    final coachByKey = <String, List<String>>{};
    final notPlayingByKey = <String, List<String>>{};
    final afgemeldByKey = <String, List<String>>{};

    for (final r in rows) {
      final key = (r['match_key'] ?? '').toString();
      if (key.isEmpty) continue;
      final pid = r['profile_id']?.toString() ?? '';
      final status = (r['status'] ?? '').toString().trim().toLowerCase();
      final name = pid.isEmpty
          ? ''
          : displayNameWithTeamMemberTag(
              displayName: namesById[pid] ?? unknownUserName,
              profileId: pid,
              teamId: teamIdByMatchKey[key],
              tagsByTeamAndProfile: memberTags,
            );

      if (_profileIdMatches(pid, targetProfileId) &&
          (status == 'playing' ||
              status == 'coach' ||
              status == 'not_playing' ||
              status == 'afgemeld')) {
        myStatus[key] = status;
      }
      if (name.trim().isEmpty) continue;
      if (status == 'playing') {
        playingByKey.putIfAbsent(key, () => []).add(name);
      } else if (status == 'coach') {
        coachByKey.putIfAbsent(key, () => []).add(name);
      } else if (status == 'not_playing') {
        notPlayingByKey.putIfAbsent(key, () => []).add(name);
      } else if (status == 'afgemeld') {
        afgemeldByKey.putIfAbsent(key, () => []).add(name);
      }
    }

    for (final entry in playingByKey.entries) {
      entry.value.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    }
    for (final entry in coachByKey.entries) {
      entry.value.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    }
    for (final entry in notPlayingByKey.entries) {
      entry.value.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    }
    for (final entry in afgemeldByKey.entries) {
      entry.value.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    }

    // Leden die niet hebben gereageerd: teamleden zonder match_availability-row.
    final respondedByKey = <String, Set<String>>{};
    for (final r in rows) {
      final key = (r['match_key'] ?? '').toString();
      final pid = r['profile_id']?.toString() ?? '';
      if (key.isEmpty || pid.isEmpty) continue;
      respondedByKey.putIfAbsent(key, () => {}).add(pid);
    }

    final nietGereageerdByKey = <String, List<String>>{};
    final trainerNamesByTeamId = <int, Set<String>>{};
    if (widget.teamIdByCode.isNotEmpty) {
      final teamMemberIdsByTid = visibleMembers.profileIdsByTeamId;

      final allNamesById = namesById;
      for (final entry in visibleMembers.trainerProfileIdsByTeamId.entries) {
        trainerNamesByTeamId[entry.key] = entry.value
            .map(
              (profileId) => displayNameWithTeamMemberTag(
                displayName: allNamesById[profileId] ?? unknownUserName,
                profileId: profileId,
                teamId: entry.key,
                tagsByTeamAndProfile: memberTags,
              ),
            )
            .toSet();
      }
      for (final m in matches) {
        final key = m.matchKey;
        final tid = teamIdByMatchKey[key];
        if (tid == null) continue;
        final members = teamMemberIdsByTid[tid] ?? [];
        final responded = respondedByKey[key] ?? {};
        final names = <String>[];
        for (final pid in members) {
          if (!responded.contains(pid)) {
            final n = displayNameWithTeamMemberTag(
              displayName: allNamesById[pid] ?? unknownUserName,
              profileId: pid,
              teamId: tid,
              tagsByTeamAndProfile: memberTags,
            );
            if (n.trim().isNotEmpty) names.add(n);
          }
        }
        names.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
        if (names.isNotEmpty) nietGereageerdByKey[key] = names;
      }
    }

    if (!_isCurrentLoad(loadGeneration) || !_sync.accepts(revision)) return;
    setState(() {
      _trainerNamesByTeamId = trainerNamesByTeamId;
      _myStatusByMatchKey
        ..clear()
        ..addAll(myStatus);
      _playingNamesByMatchKey
        ..clear()
        ..addAll(playingByKey);
      _coachNamesByMatchKey
        ..clear()
        ..addAll(coachByKey);
      _notPlayingNamesByMatchKey
        ..clear()
        ..addAll(notPlayingByKey);
      _afgemeldNamesByMatchKey
        ..clear()
        ..addAll(afgemeldByKey);
      _nietGereageerdByMatchKey
        ..clear()
        ..addAll(nietGereageerdByKey);
    });
  }

  Future<void> _loadRefereesForMatches(
    List<_MatchRef> matches,
    int loadGeneration,
  ) async {
    if (matches.isEmpty) return;
    final keys = matches.map((m) => m.matchKey).toSet().toList();
    if (keys.isEmpty) return;
    final targetProfileId = AppUserContext.of(context).attendanceProfileId;

    try {
      final linksRes = await _selectMatchTaskLinksForMatches(matches);
      final linkRows = (linksRes as List<dynamic>).cast<Map<String, dynamic>>();

      final refereeTaskIdByKey = <String, int>{};
      final tellerTaskIdByKey = <String, int>{};
      final tweedeScheidsrechterTaskIdByKey = <String, int>{};
      final taskIds = <int>{};
      for (final row in linkRows) {
        final key = resolveLocalMatchKey(
          matches: matches.map(
            (m) => MatchKeyTarget(
              matchKey: m.matchKey,
              teamCode: m.teamCode,
              start: m.start,
            ),
          ),
          rowKey: (row['match_key'] ?? '').toString(),
          teamCode: row['team_code']?.toString(),
          startsAt: row['starts_at'],
        );
        if (key == null) continue;
        final fluitenTaskId = taskIdFromLinkRow(row, kMatchTaskRoleFluiten);
        final tellenTaskId = taskIdFromLinkRow(row, kMatchTaskRoleTellen);
        final tweedeTaskId = taskIdFromLinkRow(
          row,
          kMatchTaskRoleTweedeScheidsrechter,
        );
        if (fluitenTaskId != null) {
          refereeTaskIdByKey[key] = fluitenTaskId;
          taskIds.add(fluitenTaskId);
        }
        if (tellenTaskId != null) {
          tellerTaskIdByKey[key] = tellenTaskId;
          taskIds.add(tellenTaskId);
        }
        if (tweedeTaskId != null) {
          tweedeScheidsrechterTaskIdByKey[key] = tweedeTaskId;
          taskIds.add(tweedeTaskId);
        }
      }

      if (taskIds.isEmpty) {
        if (!_isCurrentLoad(loadGeneration)) return;
        setState(() {
          _refereeNamesByMatchKey
            ..clear()
            ..addEntries(keys.map((k) => MapEntry(k, const <String>[])));
          _tellerNamesByMatchKey
            ..clear()
            ..addEntries(keys.map((k) => MapEntry(k, const <String>[])));
          _tweedeScheidsrechterNamesByMatchKey
            ..clear()
            ..addEntries(keys.map((k) => MapEntry(k, const <String>[])));
        });
        return;
      }

      final signupRes = await _client
          .from('club_task_signups')
          .select('task_id, profile_id')
          .inFilter('task_id', taskIds.toList());
      final signupRows = (signupRes as List<dynamic>)
          .cast<Map<String, dynamic>>();

      final profileIds = <String>{};
      for (final row in signupRows) {
        final pid = row['profile_id']?.toString() ?? '';
        if (pid.isNotEmpty) profileIds.add(pid);
      }
      // Altijd naam van huidig profiel laden (voor correcte weergave na aanmelden fluiten/tellen).
      if (targetProfileId.isNotEmpty) profileIds.add(targetProfileId);
      final namesByProfile = await _loadProfileDisplayNames(profileIds);

      final namesByTaskId = <int, List<String>>{};
      for (final row in signupRows) {
        final taskId = (row['task_id'] as num?)?.toInt();
        final pid = row['profile_id']?.toString() ?? '';
        if (taskId == null || pid.isEmpty) continue;
        final name = (namesByProfile[pid] ?? unknownUserName).trim();
        namesByTaskId.putIfAbsent(taskId, () => []).add(name);
      }
      for (final e in namesByTaskId.entries) {
        e.value.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
      }

      final byMatch = <String, List<String>>{};
      final tellerByMatch = <String, List<String>>{};
      final tweedeByMatch = <String, List<String>>{};
      for (final key in keys) {
        final refereeTaskId = refereeTaskIdByKey[key];
        final tellerTaskId = tellerTaskIdByKey[key];
        final tweedeTaskId = tweedeScheidsrechterTaskIdByKey[key];
        byMatch[key] = refereeTaskId == null
            ? const []
            : (namesByTaskId[refereeTaskId] ?? const []);
        tellerByMatch[key] = tellerTaskId == null
            ? const []
            : (namesByTaskId[tellerTaskId] ?? const []);
        tweedeByMatch[key] = tweedeTaskId == null
            ? const []
            : (namesByTaskId[tweedeTaskId] ?? const []);
      }

      if (!_isCurrentLoad(loadGeneration)) return;
      setState(() {
        _refereeNamesByMatchKey
          ..clear()
          ..addAll(byMatch);
        _tellerNamesByMatchKey
          ..clear()
          ..addAll(tellerByMatch);
        _tweedeScheidsrechterNamesByMatchKey
          ..clear()
          ..addAll(tweedeByMatch);
      });
    } catch (_) {
      // best effort: keep UI working without referee data
    }
  }

  Future<Object> _selectMatchTaskLinksForMatches(
    List<_MatchRef> matches,
  ) async {
    final starts = matches.map((m) => m.start.toUtc()).toList()..sort();
    final from = starts.first.subtract(const Duration(minutes: 5));
    final through = starts.last.add(const Duration(minutes: 5));
    try {
      return await _client
          .from('nevobo_home_matches')
          .select(kNevoboHomeMatchesTaskKeySelectColumns)
          .gte('starts_at', from.toIso8601String())
          .lte('starts_at', through.toIso8601String())
          .limit(2000);
    } catch (e) {
      if (!isMissingTweedeScheidsrechterColumn(e)) rethrow;
      return await _client
          .from('nevobo_home_matches')
          .select(kNevoboHomeMatchesTaskKeySelectColumnsLegacy)
          .gte('starts_at', from.toIso8601String())
          .lte('starts_at', through.toIso8601String())
          .limit(2000);
    }
  }

  Future<void> _loadCancellationsForMatches(
    List<_MatchRef> matches,
    int loadGeneration,
  ) async {
    if (matches.isEmpty) {
      if (!_isCurrentLoad(loadGeneration)) return;
      setState(() {
        _cancelledByMatchKey.clear();
        _cancelReasonByMatchKey.clear();
      });
      return;
    }
    final keys = matches.map((m) => m.matchKey).toSet().toList();

    final teamCodes = matches
        .map((m) => m.teamCode.trim().toUpperCase())
        .where((c) => c.isNotEmpty)
        .toSet()
        .toList();

    DateTime? minStart;
    DateTime? maxStart;
    for (final m in matches) {
      final utc = m.start.toUtc();
      if (minStart == null || utc.isBefore(minStart)) minStart = utc;
      if (maxStart == null || utc.isAfter(maxStart)) maxStart = utc;
    }

    try {
      const selectWithSummary =
          'match_key, team_code, starts_at, summary, is_cancelled, reason';
      const selectWithoutSummary =
          'match_key, team_code, starts_at, is_cancelled, reason';
      final rowsByKey = <String, Map<String, dynamic>>{};

      Future<List<Map<String, dynamic>>> readRows(
        Future<List<Map<String, dynamic>>> query,
      ) async {
        try {
          return await query;
        } catch (e) {
          debugPrint('NevoboWedstrijden: cancellations query failed: $e');
          return [];
        }
      }

      // Merge in request order, independent of which response arrives first.
      final results = [
        ...await Future.wait([
          readRows(
            _client
                .from('match_cancellations')
                .select(selectWithSummary)
                .inFilter('match_key', keys),
          ),
          if (teamCodes.isNotEmpty)
            readRows(
              _client
                  .from('match_cancellations')
                  .select(selectWithSummary)
                  .inFilter('team_code', teamCodes)
                  .eq('is_cancelled', true),
            ),
          if (minStart != null && maxStart != null)
            readRows(
              _client
                  .from('match_cancellations')
                  .select(selectWithSummary)
                  .gte(
                    'starts_at',
                    minStart
                        .subtract(const Duration(days: 1))
                        .toIso8601String(),
                  )
                  .lte(
                    'starts_at',
                    maxStart.add(const Duration(days: 1)).toIso8601String(),
                  ),
            ),
        ]),
      ];
      if (results.every((rows) => rows.isEmpty) && teamCodes.isNotEmpty) {
        results.add(
          await readRows(
            _client
                .from('match_cancellations')
                .select(selectWithoutSummary)
                .inFilter('team_code', teamCodes)
                .eq('is_cancelled', true),
          ),
        );
      }
      for (final row in results.expand((rows) => rows)) {
        final key = (row['match_key'] ?? '').toString();
        if (key.isNotEmpty) rowsByKey[key] = row;
      }

      final rows = rowsByKey.values.toList();
      final map = <String, bool>{};
      final reasons = <String, String?>{};
      _overlayLocalCancellations(
        matches: matches,
        rows: rows,
        map: map,
        reasons: reasons,
      );

      _debugLogCancellationMatching(matches: matches, rows: rows, matched: map);

      if (!_isCurrentLoad(loadGeneration)) return;
      setState(() {
        _cancelledByMatchKey
          ..clear()
          ..addAll(map);
        _cancelReasonByMatchKey
          ..clear()
          ..addAll(reasons);
      });
    } catch (e) {
      debugPrint('NevoboWedstrijden: cancellations load failed: $e');
    }
  }

  /// Bepaal of gebruiker als trainer/coach wordt aangemeld voor dit team (anders speler).
  bool _isTrainerOrCoachForTeamCode(String teamCode) {
    try {
      final ctx = AppUserContext.of(context);
      final code = teamCode.trim().toUpperCase();
      final accessTeams = matchAccessTeamMemberships(
        ctx.memberships,
        viewingAsProfileId: ctx.viewingAsProfileId,
      );
      for (final m in accessTeams) {
        final fromName = NevoboApi.extractCodeFromTeamName(m.teamName);
        final fromCode = m.nevoboCode?.trim().toUpperCase();
        if ((fromName != null && fromName.toUpperCase() == code) ||
            (fromCode != null && fromCode == code)) {
          return m.canManageTeam;
        }
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  Future<void> _setMyStatus({
    required _MatchRef match,
    required String? status, // null = clear
  }) async {
    if (_cancelledByMatchKey[match.matchKey] == true) {
      if (!mounted) return;
      showTopMessage(context, 'Deze wedstrijd is geannuleerd.', isError: true);
      return;
    }
    final user = _client.auth.currentUser;
    if (user == null) return;
    final ctx = AppUserContext.of(context);
    final targetProfileId = ctx.attendanceProfileId;
    final key = match.matchKey;

    if (_savingAvailabilityMatchKeys.contains(key)) return;
    _sync.begin();
    final previousStatus = _myStatusByMatchKey[key];
    setState(() {
      _savingAvailabilityMatchKeys.add(key);
      if (status == null) {
        _myStatusByMatchKey.remove(key);
      } else {
        _myStatusByMatchKey[key] = status;
      }
    });

    try {
      if (status != null) {
        // status = playing | coach | not_playing | afgemeld
        await _client.from('match_availability').upsert({
          'match_key': key,
          'team_code': match.teamCode,
          'starts_at': match.start.toUtc().toIso8601String(),
          'summary': match.summary,
          'location': match.location,
          'profile_id': targetProfileId,
          'status': status,
        }, onConflict: 'match_key,profile_id');
      } else {
        await _client
            .from('match_availability')
            .delete()
            .eq('match_key', key)
            .eq('profile_id', targetProfileId);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          if (previousStatus == null) {
            _myStatusByMatchKey.remove(key);
          } else {
            _myStatusByMatchKey[key] = previousStatus;
          }
        });
        showTopMessage(context, 'Kon status niet opslaan: $e', isError: true);
      }
    } finally {
      if (mounted) {
        setState(() => _savingAvailabilityMatchKeys.remove(key));
        _sync.finish(
          () => _loadAvailabilityForMatches(
            _upcomingMatchRefs,
            _loadGeneration,
            background: true,
          ),
          () {
            if (!mounted) return;
            showTopMessage(
              context,
              'Aanwezigheid controleren lukt niet. Trek omlaag om te vernieuwen.',
              isError: true,
            );
          },
        );
      }
    }
  }

  List<_MatchRef> _fixtures(List<NevoboTeam> teams, DateTime now) {
    final matchRefs = <_MatchRef>[];
    for (final team in teams) {
      final matches = _matchesByTeam[team.code] ?? const [];
      for (final m in matches) {
        final start = m.start;
        if (start == null) continue;
        if (start.isBefore(now.subtract(const Duration(hours: 2)))) continue;
        matchRefs.add(
          _MatchRef(
            matchKey: _matchKey(teamCode: team.code, start: start),
            teamCode: team.code,
            start: start,
            summary: m.summary,
            location: (m.location ?? '').trim(),
          ),
        );
      }
    }
    return matchRefs;
  }

  Future<void> _refreshStanding(NevoboTeam team, int loadGeneration) async {
    if (widget.focusedMatchKey != null || widget.nextOnly) return;
    try {
      final standings = await NevoboApi.fetchStandingsForTeam(team: team);
      if (!_isCurrentLoad(loadGeneration)) return;
      setState(() => _leaderboardByTeam[team.code] = standings);
      // Sync teamnaam uit API naar Supabase (geen team_id in deze tab).
      for (final s in standings) {
        if (s.teamName.trim().toLowerCase().contains('minerva')) {
          final extracted = NevoboApi.extractCodeFromTeamName(s.teamName);
          if (extracted != null &&
              (extracted == team.code ||
                  (extracted.startsWith('XR') &&
                      team.code.startsWith('MR') &&
                      extracted.substring(2) == team.code.substring(2)) ||
                  (extracted.startsWith('MR') &&
                      team.code.startsWith('XR') &&
                      extracted.substring(2) == team.code.substring(2)))) {
            NevoboApi.syncTeamNameFromNevobo(
              client: _client,
              teamId: null,
              nevoboCode: team.code,
              teamName: s.teamName,
            );
            break;
          }
        }
      }
    } catch (e) {
      if (!_isCurrentLoad(loadGeneration)) return;
      setState(() => _errorByTeam[team.code] = e.toString());
    }
  }

  Future<void> _loadAll() async {
    if (!mounted) return;
    final loadGeneration = ++_loadGeneration;
    setState(() {
      _loading = true;
      _checkingFixtures = true;
      _error = null;
      _leaderboardByTeam.clear();
      _errorByTeam.clear();
      _matchesByTeam.clear();
      _matchErrorByTeam.clear();
      _nietGereageerdByMatchKey.clear();
    });

    try {
      final codes =
          widget.teamCodes
              .map((c) => c.trim().toUpperCase().replaceAll(' ', ''))
              .where((c) => c.isNotEmpty)
              .toSet()
              .toList()
            ..sort(NevoboApi.compareTeamCodes);

      final teams =
          codes.map(NevoboApi.teamFromCode).whereType<NevoboTeam>().toList()
            ..sort(NevoboApi.compareTeams);

      setState(() {
        _teams = teams;
        _loading = widget.nextOnly;
      });

      final now = DateTime.now();
      if (!widget.nextOnly) {
        await Future.wait(
          teams.map((team) async {
            final saved = await NevoboApi.cachedFixtures(team);
            if (_isCurrentLoad(loadGeneration) && saved.isNotEmpty) {
              _matchesByTeam[team.code] = saved;
            }
          }),
        );
        if (!_isCurrentLoad(loadGeneration)) return;
        setState(() => _upcomingMatchRefs = _fixtures(teams, now));
      }

      await loadInBatches(teams, (team) async {
        if (!_isCurrentLoad(loadGeneration)) return;
        try {
          final matches = await NevoboApi.fetchMatchesForTeam(team: team);
          if (!_isCurrentLoad(loadGeneration)) return;
          _matchesByTeam[team.code] = matches;
          if (!widget.nextOnly) {
            setState(() => _upcomingMatchRefs = _fixtures(teams, now));
          }
        } catch (e) {
          if (!_isCurrentLoad(loadGeneration)) return;
          _matchErrorByTeam[team.code] = e.toString();
        }
      });
      if (!_isCurrentLoad(loadGeneration)) return;
      final matchRefs = _fixtures(teams, now);
      if (!widget.nextOnly) {
        setState(() => _upcomingMatchRefs = matchRefs);
      }
      // Only the next-match card must wait for cancellations before selecting a fixture.
      final cancellations = _loadCancellationsForMatches(
        matchRefs,
        loadGeneration,
      );
      if (widget.nextOnly) {
        await cancellations;
        if (!_isCurrentLoad(loadGeneration)) return;
        matchRefs.removeWhere(
          (r) =>
              _cancelledByMatchKey[r.matchKey] == true || !r.start.isAfter(now),
        );
        matchRefs.sort((a, b) => a.start.compareTo(b.start));
        if (matchRefs.length > 1) matchRefs.removeRange(1, matchRefs.length);
        _upcomingMatchRefs = matchRefs;
      }

      await Future.wait([
        cancellations,
        _loadAvailabilityForMatches(matchRefs, loadGeneration),
        _loadRefereesForMatches(matchRefs, loadGeneration),
      ]);
      if (!_isCurrentLoad(loadGeneration)) return;
      setState(() => _checkingFixtures = false);
      for (final team in teams) {
        unawaited(_refreshStanding(team, loadGeneration));
      }
      if (widget.nextOnly && _isCurrentLoad(loadGeneration)) {
        setState(() => _loading = false);
      }
    } catch (e) {
      if (!_isCurrentLoad(loadGeneration)) return;
      setState(() {
        _error = 'Kon Nevobo data niet laden.\n$e';
        _loading = false;
      });
    }
  }

  Future<void> refresh() async {
    await _loadAll();
  }

  String _formatDateTime(DateTime dt) {
    final d = dt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${dutchWeekday(d)} ${two(d.day)}-${two(d.month)}-${d.year} ${two(d.hour)}:${two(d.minute)}';
  }

  static const List<String> _weekdayNames = [
    'maandag',
    'dinsdag',
    'woensdag',
    'donderdag',
    'vrijdag',
    'zaterdag',
    'zondag',
  ];
  static const List<String> _monthNames = [
    'januari',
    'februari',
    'maart',
    'april',
    'mei',
    'juni',
    'juli',
    'augustus',
    'september',
    'oktober',
    'november',
    'december',
  ];

  String _formatDateHeader(DateTime dt) {
    final d = dt.toLocal();
    final weekday = _weekdayNames[d.weekday - 1];
    final month = _monthNames[d.month - 1];
    return '$weekday ${d.day} $month ${d.year}';
  }

  String _formatRoleNames(List<String> names) {
    if (names.isEmpty) return 'Nog niet ingedeeld';
    if (names.length <= 2) return names.join(', ');
    return '${names.take(2).join(', ')} +${names.length - 2}';
  }

  Widget _buildMatchInfoRow({
    required IconData icon,
    required String label,
    required String value,
    required Color color,
  }) {
    return MatchInfoRow(icon: icon, label: label, value: value, color: color);
  }

  bool _isHomeMatch(_MatchRef match) {
    return isMinervaHomeMatchSummary(match.summary, match.teamCode);
  }

  Widget _buildSectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 6),
      child: Text(
        title,
        style: const TextStyle(
          color: AppColors.onBackground,
          fontWeight: FontWeight.w800,
          fontSize: 18,
        ),
      ),
    );
  }

  /// Eén wedstrijdrij (tijd, teamlabel, samenvatting, locatie, aanwezigheid). Voor weergave per dag.
  Widget _buildMatchRow(_MatchRef ref, String teamDisplayLabel) {
    final key = ref.matchKey;
    final isCancelled = _cancelledByMatchKey[key] == true;
    final cancelReason = _cancelReasonByMatchKey[key];
    final myStatus = _myStatusByMatchKey[key];
    final isSavingAvailability =
        _checkingFixtures || _savingAvailabilityMatchKeys.contains(key);
    final isPresent = myStatus == 'playing' || myStatus == 'coach';
    final isNotPlaying = myStatus == 'not_playing';
    final isAfgemeld = myStatus == 'afgemeld';
    final ctx = AppUserContext.of(context);
    final canResetOwnStatus = ctx.hasFullAdminRights;
    final playing = _playingNamesByMatchKey[key] ?? const [];
    final coaches = _coachNamesByMatchKey[key] ?? const [];
    final notPlaying = _notPlayingNamesByMatchKey[key] ?? const [];
    final afgemeld = _afgemeldNamesByMatchKey[key] ?? const [];
    final nietGereageerd = _nietGereageerdByMatchKey[key] ?? const [];
    final referees = _refereeNamesByMatchKey[key] ?? const [];
    final tellers = _tellerNamesByMatchKey[key] ?? const [];
    final tweedeScheidsrechters =
        _tweedeScheidsrechterNamesByMatchKey[key] ?? const [];
    final teamId = widget.teamIdByCode[ref.teamCode.trim().toUpperCase()];
    final trainerNames = teamId == null
        ? const <String>{}
        : (_trainerNamesByTeamId[teamId] ?? const <String>{});
    final isHomeMatch = _isHomeMatch(ref);
    final expanded = _expandedMatchKeys.contains(key);
    final summaryColor = isCancelled
        ? AppColors.textSecondary
        : AppColors.onBackground;
    final teamLabelColor = isCancelled
        ? AppColors.textSecondary
        : AppColors.primary;
    return Opacity(
      opacity: isCancelled ? 0.72 : 1,
      child: InkWell(
        onTap: () => setState(() {
          if (expanded) {
            _expandedMatchKeys.remove(key);
          } else {
            _expandedMatchKeys.add(key);
          }
        }),
        borderRadius: BorderRadius.circular(AppColors.cardRadius),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _formatDateTime(ref.start),
              style: TextStyle(
                color: AppColors.textSecondary,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 2),
            if (widget.nextOnly)
              Text(
                isHomeMatch ? 'Thuis' : 'Uit',
                style: const TextStyle(
                  color: AppColors.darkBlue,
                  fontWeight: FontWeight.w700,
                ),
              )
            else
              Text(
                teamDisplayLabel,
                style: TextStyle(
                  color: teamLabelColor,
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                ),
              ),
            const SizedBox(height: 2),
            Row(
              children: [
                Expanded(
                  child: _buildMatchSummaryText(
                    NevoboApi.displayTeamName(ref.summary),
                    style: TextStyle(
                      color: summaryColor,
                      fontWeight: FontWeight.w800,
                      decoration: isCancelled
                          ? TextDecoration.lineThrough
                          : TextDecoration.none,
                    ),
                    teamCode: ref.teamCode,
                  ),
                ),
                if (isCancelled)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.error.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: AppColors.error.withValues(alpha: 0.35),
                      ),
                    ),
                    child: const Text(
                      'Geannuleerd',
                      style: TextStyle(
                        color: AppColors.error,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                const SizedBox(width: 6),
                Icon(
                  expanded ? Icons.expand_less : Icons.expand_more,
                  color: AppColors.textSecondary,
                  size: 20,
                ),
              ],
            ),
            if (ref.location.isNotEmpty) ...[
              const SizedBox(height: 8),
              _buildMatchInfoRow(
                icon: Icons.location_on_outlined,
                label: 'LOCATIE',
                value: ref.location,
                color: AppColors.darkBlue,
              ),
              MatchTravelRow(
                location: ref.location,
                textDecoration: isCancelled ? TextDecoration.lineThrough : null,
              ),
            ],
            if (isCancelled &&
                cancelReason != null &&
                cancelReason.trim().isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                'Reden: $cancelReason',
                style: const TextStyle(color: AppColors.textSecondary),
              ),
            ],
            if (!expanded) ...[
              const SizedBox(height: 6),
              Text(
                _matchAttendanceStatusLabel(myStatus),
                style: const TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
            const SizedBox(height: 8),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                isPresent
                    ? FilledButton(
                        onPressed: isCancelled || isSavingAvailability
                            ? null
                            : () => _setMyStatus(
                                match: ref,
                                status: canResetOwnStatus
                                    ? null
                                    : (_isTrainerOrCoachForTeamCode(
                                            ref.teamCode,
                                          )
                                          ? 'coach'
                                          : 'playing'),
                              ),
                        style: FilledButton.styleFrom(
                          backgroundColor: AppColors.success,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 12,
                          ),
                          minimumSize: const Size(0, 44),
                          textStyle: const TextStyle(fontSize: 14),
                        ),
                        child: const Text('Aanmelden'),
                      )
                    : OutlinedButton(
                        onPressed: isCancelled || isSavingAvailability
                            ? null
                            : () => _setMyStatus(
                                match: ref,
                                status:
                                    _isTrainerOrCoachForTeamCode(ref.teamCode)
                                    ? 'coach'
                                    : 'playing',
                              ),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 12,
                          ),
                          minimumSize: const Size(0, 44),
                          textStyle: const TextStyle(fontSize: 14),
                        ),
                        child: const Text('Aanmelden'),
                      ),
                const SizedBox(width: 6),
                isNotPlaying
                    ? FilledButton(
                        onPressed: isCancelled || isSavingAvailability
                            ? null
                            : () => _setMyStatus(
                                match: ref,
                                status: canResetOwnStatus
                                    ? null
                                    : 'not_playing',
                              ),
                        style: FilledButton.styleFrom(
                          backgroundColor: Colors.amber.shade600,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 12,
                          ),
                          minimumSize: const Size(0, 44),
                          textStyle: const TextStyle(fontSize: 14),
                        ),
                        child: const Text('Niet spelend'),
                      )
                    : OutlinedButton(
                        onPressed: isCancelled || isSavingAvailability
                            ? null
                            : () => _setMyStatus(
                                match: ref,
                                status: 'not_playing',
                              ),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 12,
                          ),
                          minimumSize: const Size(0, 44),
                          textStyle: const TextStyle(fontSize: 14),
                        ),
                        child: const Text('Niet spelend'),
                      ),
                const SizedBox(width: 6),
                isAfgemeld
                    ? FilledButton(
                        onPressed: isCancelled || isSavingAvailability
                            ? null
                            : () {
                                if (canResetOwnStatus) {
                                  _setMyStatus(match: ref, status: null);
                                } else {
                                  _confirmAndSetAfwezig(match: ref);
                                }
                              },
                        style: FilledButton.styleFrom(
                          backgroundColor: AppColors.error,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 12,
                          ),
                          minimumSize: const Size(0, 44),
                          textStyle: const TextStyle(fontSize: 14),
                        ),
                        child: const Text('Afmelden'),
                      )
                    : OutlinedButton(
                        onPressed: isCancelled || isSavingAvailability
                            ? null
                            : () => _confirmAndSetAfwezig(match: ref),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 12,
                          ),
                          minimumSize: const Size(0, 44),
                          textStyle: const TextStyle(fontSize: 14),
                        ),
                        child: const Text('Afmelden'),
                      ),
              ],
            ),
            if (expanded) ...[
              const SizedBox(height: 6),
              AttendanceOverview(
                expanded: expanded,
                onToggle: () {
                  setState(() {
                    if (expanded) {
                      _expandedMatchKeys.remove(key);
                    } else {
                      _expandedMatchKeys.add(key);
                    }
                  });
                },
                categories: [
                  AttendanceOverviewCategory(
                    label: 'Aangemeld',
                    names: [...playing, ...coaches],
                    trainerNames: {...trainerNames, ...coaches},
                    tone: AttendanceOverviewTone.present,
                  ),
                  AttendanceOverviewCategory(
                    label: 'Afgemeld',
                    names: afgemeld,
                    trainerNames: trainerNames,
                    tone: AttendanceOverviewTone.declined,
                  ),
                  AttendanceOverviewCategory(
                    label: 'Niet gereageerd',
                    names: nietGereageerd,
                    trainerNames: trainerNames,
                    tone: AttendanceOverviewTone.pending,
                  ),
                  AttendanceOverviewCategory(
                    label: 'Niet spelend',
                    names: notPlaying,
                    trainerNames: trainerNames,
                    tone: AttendanceOverviewTone.notPlaying,
                  ),
                ],
              ),
              if (isHomeMatch) ...[
                const SizedBox(height: 10),
                Divider(
                  height: 1,
                  color: AppColors.darkBlue.withValues(alpha: 0.1),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Wedstrijdofficials',
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                _buildMatchInfoRow(
                  icon: Icons.sports_outlined,
                  label: 'Scheidsrechter',
                  value: _formatRoleNames(referees),
                  color: referees.isEmpty
                      ? AppColors.warning
                      : AppColors.success,
                ),
                _buildMatchInfoRow(
                  icon: Icons.supervisor_account_outlined,
                  label: '2de scheids / begeleider',
                  value: _formatRoleNames(tweedeScheidsrechters),
                  color: tweedeScheidsrechters.isEmpty
                      ? AppColors.warning
                      : AppColors.success,
                ),
                _buildMatchInfoRow(
                  icon: Icons.scoreboard_outlined,
                  label: 'Teller',
                  value: _formatRoleNames(tellers),
                  color: tellers.isEmpty
                      ? AppColors.warning
                      : AppColors.success,
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  String _matchAttendanceStatusLabel(String? status) => switch (status) {
    'playing' => 'Jouw status: aangemeld',
    'coach' => 'Jouw status: trainer/coach',
    'not_playing' => 'Jouw status: niet spelend',
    'afgemeld' => 'Jouw status: afgemeld',
    _ => 'Jouw status: nog niet gereageerd',
  };

  Future<void> _confirmAndSetAfwezig({required _MatchRef match}) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Afmelden bevestigen'),
        content: const Text(
          'Weet je zeker dat je je wilt afmelden voor deze wedstrijd?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Annuleren'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primary,
              foregroundColor: AppColors.background,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Afmelden'),
          ),
        ],
      ),
    );
    if (confirm == true && mounted) {
      _setMyStatus(match: match, status: 'afgemeld');
    }
  }

  @override
  Widget build(BuildContext context) {
    final ctx = AppUserContext.of(context);
    if (widget.teamCodes.isEmpty) {
      final hasTeams = ctx.memberships.isNotEmpty;
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                hasTeams
                    ? 'Je bent wel gekoppeld aan een team, maar ik kan geen Nevobo-teamcode afleiden uit je teamnaam.\n'
                          'Laat TC je teamnaam controleren (bijv. “Heren 1” of “HS1”).'
                    : 'Je bent nog niet gekoppeld aan een team.\n'
                          'Koppel eerst je account aan een team om wedstrijden te zien.',
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppColors.textSecondary),
              ),
              if (hasTeams) ...[
                const SizedBox(height: 10),
                GlassCard(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text(
                        'Gekoppelde teams',
                        style: TextStyle(
                          color: AppColors.onBackground,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 6),
                      ...ctx.memberships.map((m) {
                        final naam = m.displayLabel.trim().isNotEmpty
                            ? m.displayLabel
                            : '(naam ontbreekt)';
                        return Text(
                          '- $naam',
                          style: const TextStyle(
                            color: AppColors.textSecondary,
                          ),
                        );
                      }),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 12),
              ElevatedButton.icon(
                onPressed: ctx.reloadUserContext == null
                    ? null
                    : () async => ctx.reloadUserContext!.call(),
                icon: const Icon(Icons.refresh),
                label: const Text('Opnieuw laden'),
              ),
            ],
          ),
        ),
      );
    }

    if (_loading && _teams.isEmpty) {
      return const Center(
        child: CircularProgressIndicator(color: AppColors.primary),
      );
    }

    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            _error!,
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppColors.error),
          ),
        ),
      );
    }

    if (_teams.isEmpty) {
      return const Center(
        child: Text(
          'Geen teams gekoppeld voor leaderboards.',
          style: TextStyle(color: AppColors.textSecondary),
        ),
      );
    }

    if (widget.nextOnly) {
      if (_loading) return const LinearProgressIndicator();
      final upcoming = _upcomingMatchRefs;
      if (upcoming.isEmpty) return const Text('Geen aankomende wedstrijden.');
      final next = upcoming.first;
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(8),
          border: const Border(
            left: BorderSide(color: AppColors.primary, width: 4),
          ),
        ),
        child: _buildMatchRow(next, _teamDisplayLabelForCode(next.teamCode)),
      );
    }

    // Filter op geselecteerde teams
    final displayedMatchRefs = _upcomingMatchRefs
        .where(
          (r) => widget.focusedMatchKey != null
              ? r.matchKey == widget.focusedMatchKey
              : _selectedTeamCodes.contains(r.teamCode),
        )
        .toList();

    // Wedstrijden gegroepeerd per dag (lokale datum) voor "Wedstrijden per dag".
    final matchesByDate = <DateTime, List<_MatchRef>>{};
    for (final ref in displayedMatchRefs) {
      final local = ref.start.toLocal();
      final dateKey = DateTime(local.year, local.month, local.day);
      matchesByDate.putIfAbsent(dateKey, () => []).add(ref);
    }
    for (final list in matchesByDate.values) {
      list.sort((a, b) => a.start.compareTo(b.start));
    }
    final sortedDates = matchesByDate.keys.toList()..sort();

    // Teamfilter: aanvinken welke teams te tonen (alleen bij 2+ teams)
    final showTeamFilter = widget.focusedMatchKey == null && _teams.length >= 2;

    final listChildren = <Widget>[
      if (showTeamFilter) ...[
        _buildSectionHeader('Toon wedstrijden van'),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: _teams.map((team) {
            final selected = _selectedTeamCodes.contains(team.code);
            return AppFilterChip(
              label: NevoboApi.displayTeamCode(team.code),
              selected: selected,
              onSelected: (_) => _toggleTeamSelection(team.code),
            );
          }).toList(),
        ),
        const SizedBox(height: 16),
      ],
      _buildSectionHeader('Wedstrijden per dag'),
      if (_checkingFixtures && sortedDates.isEmpty)
        const Text(
          'Wedstrijden ophalen...',
          style: TextStyle(color: AppColors.textSecondary),
        ),
      if (sortedDates.isEmpty && !_checkingFixtures)
        const Padding(
          padding: EdgeInsets.only(top: 8, bottom: 16),
          child: Text(
            'Geen komende wedstrijden.',
            style: TextStyle(color: AppColors.textSecondary),
          ),
        )
      else
        ...sortedDates.expand(
          (date) => [
            Padding(
              padding: const EdgeInsets.only(top: 12, bottom: 6),
              child: Text(
                _formatDateHeader(date),
                style: const TextStyle(
                  color: AppColors.darkBlue,
                  fontWeight: FontWeight.w800,
                  fontSize: 16,
                ),
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final ref in matchesByDate[date]!)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: GlassCard(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      child: _buildMatchRow(
                        ref,
                        _teamDisplayLabelForCode(ref.teamCode),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
          ],
        ),
    ];

    return RefreshIndicator(
      color: AppColors.primary,
      onRefresh: () async {
        await ctx.reloadUserContext?.call();
        await _loadAll();
      },
      child: ListView(
        padding: const EdgeInsets.all(12),
        children: listChildren,
      ),
    );
  }
}

class _MatchRef {
  final String matchKey;
  final String teamCode;
  final DateTime start;
  final String summary;
  final String location;

  const _MatchRef({
    required this.matchKey,
    required this.teamCode,
    required this.start,
    required this.summary,
    required this.location,
  });
}
