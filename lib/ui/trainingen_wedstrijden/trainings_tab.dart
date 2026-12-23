import '../../utils/dutch_weekday.dart';
import 'attendance_sync.dart';
import 'training_attendance_reader.dart';
import 'package:flutter/material.dart';
import 'package:minerva_app/ui/notifications/notification_service.dart';
import 'package:minerva_app/ui/notifications/notification_preferences.dart';
import 'package:minerva_app/ui/components/glass_card.dart';
import 'package:minerva_app/ui/components/top_message.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:minerva_app/data/local_data_cache.dart';

import 'package:minerva_app/ui/app_colors.dart';
import 'package:minerva_app/ui/app_user_context.dart'; // TeamMembership
import 'package:minerva_app/ui/display_name_overrides.dart'
    show applyDisplayNameOverrides, unknownUserName;
import 'package:minerva_app/ui/trainingen_wedstrijden/add_training_page.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/attendance_overview.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/nevobo_api.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/team_member_tag_display.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/training_attendance_status.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/schedule_visibility.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/visible_team_members.dart';

/// playing = speler, coach = trainer/coach, nietSpelend = aanwezig maar niet spelend, afgemeld = afgemeld.
enum AttendanceStatus { playing, coach, nietSpelend, afgemeld }

class TrainingsTab extends StatefulWidget {
  final List<TeamMembership> manageableTeams;
  final TrainingTabViewRole viewRole;

  /// Global admin: geen rolgerichte lege melding.
  final bool suppressRoleEmptyState;
  final String? contextTitle;
  final String? contextSubtitle;
  final int? focusedSessionId;

  const TrainingsTab({
    super.key,
    required this.manageableTeams,
    required this.viewRole,
    this.suppressRoleEmptyState = false,
    this.contextTitle,
    this.contextSubtitle,
    this.focusedSessionId,
  });

  @override
  State<TrainingsTab> createState() => _TrainingsTabState();
}

class _TrainingsTabState extends State<TrainingsTab> {
  final SupabaseClient _client = Supabase.instance.client;

  late Future<void> _loadFuture;
  List<int> _allowedTeamIds = const [];

  List<Map<String, dynamic>> _trainings = [];
  final Map<int, AttendanceStatus?> _statusBySessionId = {};
  final _details = <int, Future<List<AttendanceOverviewCategory>>>{};
  final Set<int> _expandedSessionIds = {};
  final Set<int> _savingAttendanceSessionIds = {};
  final Set<int> _savingAttendanceTeamIds = {};
  final _sync = AttendanceSync();

  @override
  void dispose() {
    _sync.dispose();
    super.dispose();
  }

  void _finishSave() {
    _sync.finish(
      () async {
        if (!mounted || _trainings.isEmpty) return;
        final profile = AppUserContext.of(context).attendanceProfileId;
        final ids = [..._allowedTeamIds]..sort();
        await _loadAttendance(
          ids,
          profile,
          '${profile}_${ids.join('_')}',
          _loadGeneration,
          background: true,
        );
      },
      () {
        if (mounted) {
          showTopMessage(
            context,
            'Aanwezigheid controleren lukt niet. Trek omlaag om te vernieuwen.',
            isError: true,
          );
        }
      },
    );
  }

  /// Welke team-accordions open staan (teamId); bij één team altijd uitgeklapt.
  final Set<int> _expandedTrainingTeamIds = {};
  bool _didInitExpandedTraining = false;

  bool _selectionMode = false;
  bool _editMode = false;
  final Set<int> _selectedSessionIds = {};
  int _loadGeneration = 0;
  String? _loadedAttendanceProfileId;
  bool _showPastTrainings = false;

  @override
  void initState() {
    super.initState();
    // Don't read inherited widgets in initState. We'll load once dependencies are available.
    _loadFuture = Future.value();
    if (widget.focusedSessionId case final sessionId?) {
      _expandedSessionIds.add(sessionId);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final attendanceProfileId = AppUserContext.of(context).attendanceProfileId;
    // Gebruik de doorgegeven teams (Spelers- of Trainers-tab), samengevoegd per teamId.
    final mergedTeams = mergeTeamMembershipsByTeamId(widget.manageableTeams);
    final byTeamId = <int, TeamMembership>{
      for (final m in mergedTeams) m.teamId: m,
    };
    final ordered = byTeamId.entries.toList()
      ..sort(
        (a, b) => NevoboApi.compareTeamNames(
          a.value.teamName,
          b.value.teamName,
          volleystarsLast: true,
        ),
      );
    final next = ordered.map((e) => e.key).toList();
    final profileChanged = _loadedAttendanceProfileId != attendanceProfileId;
    if (_sameIntList(_allowedTeamIds, next) && !profileChanged) return;
    _loadedAttendanceProfileId = attendanceProfileId;
    _allowedTeamIds = next;
    _trainings = [];
    setState(() {
      _loadFuture = _loadData(teamIds: _allowedTeamIds);
    });
  }

  Future<void> _refresh() async {
    if (!mounted) return;
    setState(() {
      _loadFuture = _loadData(teamIds: _allowedTeamIds);
    });
    await _loadFuture;
    if (!mounted) return;
  }

  Future<void> refresh() async {
    await _refresh();
  }

  bool _sameIntList(List<int> a, List<int> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  bool _personIdMatches(String personId, String targetProfileId) {
    final person = normalizeProfileId(personId);
    final target = normalizeProfileId(targetProfileId);
    return person.isNotEmpty && target.isNotEmpty && person == target;
  }

  Future<void> _loadData({required List<int> teamIds}) async {
    final loadGeneration = ++_loadGeneration;
    _details.clear();
    final user = _client.auth.currentUser;
    if (user == null) {
      _trainings = [];
      _statusBySessionId.clear();
      return;
    }

    // Capture before awaits (avoids use_build_context_synchronously lint).
    final targetProfileId = AppUserContext.of(context).attendanceProfileId;

    if (teamIds.isEmpty) {
      _trainings = [];
      _statusBySessionId.clear();

      return;
    }

    final sortedTeamIds = [...teamIds]..sort();
    final cacheScope = '${targetProfileId}_${sortedTeamIds.join('_')}';
    if (_trainings.isEmpty && targetProfileId.isNotEmpty) {
      final saved = await LocalDataCache.read(
        'training_sessions_$cacheScope',
        maxAge: const Duration(hours: 12),
      );
      if (!mounted || loadGeneration != _loadGeneration) return;
      if (saved is List && saved.isNotEmpty) {
        setState(() {
          _trainings = saved
              .whereType<Map<String, dynamic>>()
              .where(
                (row) =>
                    teamIds.contains(row['team_id']) &&
                    row['session_id'] is num,
              )
              .toList();
        });
      }
    }
    List<Map<String, dynamic>> sessions;
    try {
      sessions = await readTrainingPages((from, to) async {
        var query = _client
            .from('sessions')
            .select(
              'session_id, team_id, session_type, title, start_datetime, location, created_by, is_cancelled, start_timestamp, end_timestamp',
            )
            .eq('session_type', 'training')
            .inFilter('team_id', teamIds);
        if (widget.focusedSessionId case final sessionId?) {
          query = query.eq('session_id', sessionId);
        }
        return await query
            .order('start_datetime')
            .order('session_id')
            .range(from, to);
      });
      if (widget.focusedSessionId == null) {
        await LocalDataCache.write('training_sessions_$cacheScope', sessions);
      }
    } catch (_) {
      final cached = await LocalDataCache.read('training_sessions_$cacheScope');
      if (cached is! List) rethrow;
      sessions = cached
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList();
    }

    if (loadGeneration != _loadGeneration) return;

    // Sorteer: eerst volgende datum bovenaan, verst onderaan.
    sessions.sort((a, b) {
      final rawA = a['start_datetime'] ?? a['start_timestamp'];
      final rawB = b['start_datetime'] ?? b['start_timestamp'];
      final startA = rawA is DateTime
          ? rawA
          : DateTime.tryParse(rawA?.toString() ?? '');
      final startB = rawB is DateTime
          ? rawB
          : DateTime.tryParse(rawB?.toString() ?? '');
      if (startA == null && startB == null) return 0;
      if (startA == null) return 1;
      if (startB == null) return -1;
      final now = DateTime.now();
      final endA = DateTime.tryParse(a['end_timestamp']?.toString() ?? '');
      final endB = DateTime.tryParse(b['end_timestamp']?.toString() ?? '');
      final aVisible = isTrainingStillVisible(
        startsAt: startA,
        endsAt: endA,
        now: now,
      );
      final bVisible = isTrainingStillVisible(
        startsAt: startB,
        endsAt: endB,
        now: now,
      );
      if (aVisible && !bVisible) return -1;
      if (!aVisible && bVisible) return 1;
      if (aVisible && bVisible) return startA.compareTo(startB);
      return startB.compareTo(startA);
    });
    if (!mounted) return;
    setState(() => _trainings = sessions);

    if (_trainings.isEmpty) return;
    await _loadAttendance(teamIds, targetProfileId, cacheScope, loadGeneration);
  }

  Future<void> _loadAttendance(
    List<int> teamIds,
    String targetProfileId,
    String cacheScope,
    int loadGeneration, {
    bool background = false,
  }) async {
    final revision = _sync.revision;
    final sessionIds = _trainings
        .map((s) => (s['session_id'] as num).toInt())
        .toList();
    final cacheKey = 'training_own_v2_$cacheScope';
    List<AttendanceRow> rows;
    try {
      rows = await readTrainingAttendance(
        _client,
        sessionIds,
        profileId: targetProfileId,
      );
      if (!_sync.accepts(revision) || loadGeneration != _loadGeneration) return;
      if (widget.focusedSessionId == null) {
        await LocalDataCache.saveSnapshot(cacheKey, rows);
      }
    } catch (_) {
      if (background) rethrow;
      final cached = await LocalDataCache.read(cacheKey);
      if (cached is! List) rethrow;
      rows = cached.whereType<AttendanceRow>().toList();
    }
    if (!mounted ||
        !_sync.accepts(revision) ||
        loadGeneration != _loadGeneration) {
      return;
    }
    final statuses = <int, AttendanceStatus>{};
    for (final row in rows) {
      final id = row['session_id'];
      if (id is! int ||
          !_personIdMatches(
            normalizeProfileId(row['person_id']),
            targetProfileId,
          )) {
        continue;
      }
      final status = _attendanceStatusFromKind(
        parseTrainingAttendanceKind(row['status']),
      );
      if (status != null) statuses[id] = status;
    }
    setState(() {
      _statusBySessionId
        ..clear()
        ..addAll(statuses);
      _details.clear();
    });
  }

  Future<List<AttendanceOverviewCategory>> _loadDetails(
    AttendanceRow session,
  ) async {
    final sessionId = session['session_id'] as int;
    final teamId = session['team_id'] as int;
    final (rows, members, tags) = await (
      readTrainingAttendance(_client, [sessionId]),
      loadVisibleTeamMembers(client: _client, teamIds: [teamId]),
      loadVisibleTeamMemberTags(client: _client, teamIds: [teamId]),
    ).wait;
    final start = DateTime.parse(
      '${session['start_datetime'] ?? session['start_timestamp']}',
    );
    final active = isTrainingStillVisible(
      startsAt: start,
      endsAt: DateTime.tryParse('${session['end_timestamp']}'),
      now: DateTime.now(),
    );
    final responses = <String, TrainingAttendanceKind?>{};
    for (final row in rows) {
      final id = normalizeProfileId(row['person_id']);
      if (row['session_id'] == sessionId &&
          id.isNotEmpty &&
          members.includesResponse(active ? teamId : null, id)) {
        responses[id] = parseTrainingAttendanceKind(row['status']);
      }
    }
    final roster = members.profileIdsByTeamId[teamId] ?? const <String>[];
    final trainers =
        members.trainerProfileIdsByTeamId[teamId] ?? const <String>{};
    final names = await _loadProfileDisplayNames({
      ...roster,
      ...responses.keys,
      ...trainers,
    });
    String label(String id) => displayNameWithTeamMemberTag(
      displayName: names[id] ?? unknownUserName,
      profileId: id,
      teamId: teamId,
      tagsByTeamAndProfile: tags,
    );
    List<String> sorted(Iterable<String> ids) =>
        ids.map(label).toList()
          ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    List<String> group(TrainingAttendanceKind kind) =>
        sorted(responses.keys.where((id) => responses[id] == kind));
    final trainerNames = trainers.map(label).toSet();
    final playing = group(TrainingAttendanceKind.playing);
    final coaches = group(TrainingAttendanceKind.coach);
    final afgemeld = group(TrainingAttendanceKind.declined);
    final nietGereageerd = sorted(
      roster.where((id) => !responses.containsKey(id)),
    );
    final nietSpelend = group(TrainingAttendanceKind.notPlaying);
    return [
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
        names: nietSpelend,
        trainerNames: trainerNames,
        tone: AttendanceOverviewTone.notPlaying,
      ),
    ];
  }

  Future<Map<String, String>> _loadProfileDisplayNames(Set<String> ids) async {
    if (ids.isEmpty) return {};
    final list = ids.toList();
    final me = _client.auth.currentUser;
    final myId = me?.id ?? '';
    final myMetaName = (me?.userMetadata?['display_name']?.toString() ?? '')
        .trim();

    // Preferred: security definer RPC so names work even with restrictive RLS on profiles.
    try {
      final res = await _client.rpc(
        'get_profile_display_names',
        params: {'profile_ids': list},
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
            .inFilter('id', list);
        rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
        break;
      } catch (_) {}
    }
    final map = <String, String>{};
    for (final r in rows) {
      final id = r['id']?.toString() ?? '';
      if (id.isEmpty) continue;
      final n =
          (r['display_name'] ?? r['full_name'] ?? r['name'] ?? r['email'] ?? '')
              .toString()
              .trim();
      final name = applyDisplayNameOverrides(n);
      map[id] = name.isNotEmpty ? name : unknownUserName;
    }
    if (myId.isNotEmpty && myMetaName.isNotEmpty && map.containsKey(myId)) {
      map[myId] = applyDisplayNameOverrides(myMetaName);
    }
    return map;
  }

  AttendanceStatus? _attendanceStatusFromKind(TrainingAttendanceKind? value) {
    switch (value) {
      case TrainingAttendanceKind.playing:
        return AttendanceStatus.playing;
      case TrainingAttendanceKind.coach:
        return AttendanceStatus.coach;
      case TrainingAttendanceKind.notPlaying:
        return AttendanceStatus.nietSpelend;
      case TrainingAttendanceKind.declined:
        return AttendanceStatus.afgemeld;
      case null:
        return null;
    }
  }

  String _formatRange(dynamic startValue, dynamic endValue) {
    if (startValue == null) return '-';
    final start = startValue is DateTime
        ? startValue
        : DateTime.tryParse(startValue.toString());
    if (start == null) return startValue.toString();

    DateTime? end = endValue is DateTime
        ? endValue
        : DateTime.tryParse(endValue?.toString() ?? '');
    end ??= start.add(const Duration(hours: 2));

    final s = start.toLocal();
    final e = end.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    final date = '${dutchWeekday(s)} ${two(s.day)}-${two(s.month)}-${s.year}';
    final st = '${two(s.hour)}:${two(s.minute)}';
    final et = '${two(e.hour)}:${two(e.minute)}';
    return '$date $st – $et';
  }

  /// Mag trainingen aanmaken: minstens één team in deze tab met beheerrecht.
  bool get _canCreateTrainings =>
      widget.manageableTeams.any((m) => m.canManageTeam);

  /// Team-ids waar deze gebruiker trainingen mag beheren (alleen trainer/coach/admin).
  Set<int> get _manageableTeamIds => widget.manageableTeams
      .where((m) => m.canManageTeam)
      .map((m) => m.teamId)
      .toSet();

  bool _canManageTrainingsForTeam(int teamId) =>
      _manageableTeamIds.contains(teamId);

  bool _canDeleteTrainingForTeam(int teamId) =>
      _canManageTrainingsForTeam(teamId);

  /// Trainingen die nog niet afgelopen zijn (niet geannuleerd, eindtijd in de toekomst).
  /// Een gericht geopende agendatraining blijft ook na afloop zichtbaar.
  List<Map<String, dynamic>> get _visibleTrainings {
    final now = DateTime.now();
    return _trainings.where((t) {
      if (widget.focusedSessionId != null &&
          (t['session_id'] as num?)?.toInt() != widget.focusedSessionId) {
        return false;
      }
      if (t['is_cancelled'] == true) return false;
      final start = t['start_datetime'] ?? t['start_timestamp'];
      if (start == null) return false;
      final dt = start is DateTime
          ? start
          : DateTime.tryParse(start.toString());
      if (dt == null) return false;
      if (widget.focusedSessionId != null) return true;
      final rawEnd = t['end_timestamp'];
      final end = rawEnd is DateTime
          ? rawEnd
          : DateTime.tryParse(rawEnd?.toString() ?? '');
      final ongoingOrUpcoming = isTrainingStillVisible(
        startsAt: dt.toLocal(),
        endsAt: end?.toLocal(),
        now: now,
      );
      return _showPastTrainings ? !ongoingOrUpcoming : ongoingOrUpcoming;
    }).toList();
  }

  /// Trainingen gegroepeerd per team_id; teamIds in vaste volgorde (gesorteerd).
  Map<int, List<Map<String, dynamic>>> _groupVisibleTrainingsByTeam() {
    final visible = _visibleTrainings;
    if (_showPastTrainings) {
      visible.sort((a, b) {
        final aStart = DateTime.parse(
          '${a['start_datetime'] ?? a['start_timestamp']}',
        );
        final bStart = DateTime.parse(
          '${b['start_datetime'] ?? b['start_timestamp']}',
        );
        return bStart.compareTo(aStart);
      });
    }
    final byTeam = <int, List<Map<String, dynamic>>>{};
    for (final t in visible) {
      final teamId = (t['team_id'] as num?)?.toInt() ?? 0;
      byTeam.putIfAbsent(teamId, () => []).add(t);
    }
    return byTeam;
  }

  /// Displaylabel voor team (inclusief "(kindnaam)" bij gekoppeld kind).
  String _teamDisplayLabel(int teamId) => _membershipDisplayLabel(teamId);

  /// Eén team-accordionkaart in dezelfde stijl als de wedstrijden-tab (GlassCard, donkerblauwe header, uitklapicoon).
  Widget _buildTeamTrainingAccordion({
    required bool preview,
    required int teamId,
    required int teamIndex,
    required List<int> teamIds,
    required Map<int, List<Map<String, dynamic>>> byTeam,
  }) {
    final useAccordion = teamIds.length > 1;
    final expanded = !useAccordion || _expandedTrainingTeamIds.contains(teamId);

    final sessions = byTeam[teamId];
    final hasSessions = sessions != null && sessions.isNotEmpty;

    return GlassCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: useAccordion
                ? () {
                    setState(() {
                      if (_expandedTrainingTeamIds.contains(teamId)) {
                        _expandedTrainingTeamIds.remove(teamId);
                      } else {
                        _expandedTrainingTeamIds.add(teamId);
                      }
                    });
                  }
                : null,
            borderRadius: BorderRadius.circular(AppColors.cardRadius),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                children: [
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.darkBlue,
                        borderRadius: BorderRadius.circular(
                          AppColors.cardRadius,
                        ),
                      ),
                      child: Text(
                        _teamDisplayLabel(teamId),
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          color: AppColors.primary,
                          fontWeight: FontWeight.w900,
                        ),
                        overflow: TextOverflow.ellipsis,
                        maxLines: 2,
                      ),
                    ),
                  ),
                  if (useAccordion) ...[
                    const SizedBox(width: 8),
                    Icon(
                      expanded ? Icons.expand_less : Icons.expand_more,
                      color: AppColors.textSecondary,
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (expanded) ...[
            const SizedBox(height: 12),
            if (hasSessions && !_showPastTrainings && !preview)
              _buildTeamTrainingsAanwezigRow(teamId, sessions),
            if (!hasSessions)
              Padding(
                padding: const EdgeInsets.fromLTRB(0, 4, 0, 8),
                child: Text(
                  _showPastTrainings
                      ? 'Geen afgelopen trainingen voor dit team.'
                      : 'Er zijn voor dit team nog geen trainingen.',
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 14,
                  ),
                ),
              )
            else
              ...sessions.map(
                (session) => Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: preview
                      ? GlassCard(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _formatRange(
                                  session['start_datetime'] ??
                                      session['start_timestamp'],
                                  session['end_timestamp'],
                                ),
                              ),
                              if (session['location'] != null)
                                Text(session['location'].toString()),
                            ],
                          ),
                        )
                      : _buildTrainingCard(session),
                ),
              ),
          ],
        ],
      ),
    );
  }

  /// Bepaal of gebruiker als trainer/coach wordt aangemeld voor dit team (anders speler).
  bool _isTrainerOrCoachForTeam(int teamId) {
    for (final m in widget.manageableTeams) {
      if (m.teamId == teamId) return m.canManageTeam;
    }
    return false;
  }

  /// Displaylabel uit de teams van deze subtab (niet globale memberships).
  String _membershipDisplayLabel(int teamId) {
    for (final m in widget.manageableTeams) {
      if (m.teamId == teamId) return m.displayLabel;
    }
    return 'Team $teamId';
  }

  Widget _buildTrainingCard(Map<String, dynamic> session) {
    final sessionId = (session['session_id'] as num).toInt();
    final teamId = (session['team_id'] as num?)?.toInt() ?? 0;
    final isCancelled = (session['is_cancelled'] == true);
    final title = NevoboApi.displayTeamName(
      (session['title'] ?? 'Training').toString(),
    );
    final location = (session['location'] ?? '').toString();
    final start = session['start_datetime'] ?? session['start_timestamp'];
    final end = session['end_timestamp'];
    final currentStatus = _statusBySessionId[sessionId];
    final isSavingAttendance =
        _savingAttendanceSessionIds.contains(sessionId) ||
        _savingAttendanceTeamIds.contains(teamId);
    final isPresent =
        currentStatus == AttendanceStatus.playing ||
        currentStatus == AttendanceStatus.coach;
    final isNotPlaying = currentStatus == AttendanceStatus.nietSpelend;
    final isAfgemeld = currentStatus == AttendanceStatus.afgemeld;
    final ctx = AppUserContext.of(context);
    final canResetOwnStatus = ctx.hasFullAdminRights;

    final expanded = _expandedSessionIds.contains(sessionId);

    return GlassCard(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: () => setState(() {
              if (expanded) {
                _expandedSessionIds.remove(sessionId);
                _details.remove(sessionId);
              } else {
                _expandedSessionIds.add(sessionId);
              }
            }),
            borderRadius: BorderRadius.circular(AppColors.cardRadius),
            child: Row(
              children: [
                if (_selectionMode && _canDeleteTrainingForTeam(teamId))
                  Checkbox(
                    value: _selectedSessionIds.contains(sessionId),
                    activeColor: AppColors.primary,
                    onChanged: (v) => _toggleSelected(sessionId, v ?? false),
                  ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              title,
                              style: TextStyle(
                                color: AppColors.onBackground,
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                decoration: isCancelled
                                    ? TextDecoration.lineThrough
                                    : TextDecoration.none,
                              ),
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
                                  color: AppColors.error.withValues(
                                    alpha: 0.35,
                                  ),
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
                        ],
                      ),
                      const SizedBox(height: 4),
                      if (location.isNotEmpty)
                        Text(
                          location,
                          style: TextStyle(
                            color: AppColors.textSecondary,
                            decoration: isCancelled
                                ? TextDecoration.lineThrough
                                : TextDecoration.none,
                          ),
                        ),
                      const SizedBox(height: 4),
                      Text(
                        _formatRange(start, end),
                        style: TextStyle(
                          color: AppColors.textSecondary,
                          decoration: isCancelled
                              ? TextDecoration.lineThrough
                              : TextDecoration.none,
                        ),
                      ),
                    ],
                  ),
                ),
                if (_editMode && _canManageTrainingsForTeam(teamId))
                  IconButton(
                    tooltip: 'Training wijzigen',
                    onPressed: () => _openEditTraining(session),
                    icon: const Icon(Icons.edit_outlined),
                  ),
                Icon(
                  expanded ? Icons.expand_less : Icons.expand_more,
                  color: AppColors.textSecondary,
                  size: 20,
                ),
              ],
            ),
          ),
          if (!expanded) ...[
            const SizedBox(height: 6),
            Text(
              _attendanceStatusLabel(currentStatus),
              style: const TextStyle(
                color: AppColors.textSecondary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          const SizedBox(height: 8),
          if (expanded && isCancelled) ...[
            const Text(
              'Deze training is geannuleerd (bijv. vakantie/feestdag).',
              style: TextStyle(color: AppColors.textSecondary),
            ),
            const SizedBox(height: 8),
          ],
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(width: 4),
              isPresent
                  ? FilledButton(
                      onPressed: isCancelled || isSavingAttendance
                          ? null
                          : () => _updateAttendance(
                              sessionId,
                              canResetOwnStatus
                                  ? null
                                  : (_isTrainerOrCoachForTeam(teamId)
                                        ? AttendanceStatus.coach
                                        : AttendanceStatus.playing),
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
                      onPressed: isCancelled || isSavingAttendance
                          ? null
                          : () => _updateAttendance(
                              sessionId,
                              _isTrainerOrCoachForTeam(teamId)
                                  ? AttendanceStatus.coach
                                  : AttendanceStatus.playing,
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
                      onPressed: isCancelled || isSavingAttendance
                          ? null
                          : () => _updateAttendance(
                              sessionId,
                              canResetOwnStatus
                                  ? null
                                  : AttendanceStatus.nietSpelend,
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
                      onPressed: isCancelled || isSavingAttendance
                          ? null
                          : () => _updateAttendance(
                              sessionId,
                              AttendanceStatus.nietSpelend,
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
                      onPressed: isCancelled || isSavingAttendance
                          ? null
                          : () async {
                              if (canResetOwnStatus) {
                                await _updateAttendance(sessionId, null);
                                return;
                              }
                              final confirm = await showDialog<bool>(
                                context: context,
                                builder: (ctx) => AlertDialog(
                                  title: const Text('Afmelden bevestigen'),
                                  content: const Text(
                                    'Weet je zeker dat je je wilt afmelden voor deze training?',
                                  ),
                                  actions: [
                                    TextButton(
                                      onPressed: () =>
                                          Navigator.of(ctx).pop(false),
                                      child: const Text('Annuleren'),
                                    ),
                                    ElevatedButton(
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: AppColors.primary,
                                        foregroundColor: AppColors.background,
                                      ),
                                      onPressed: () =>
                                          Navigator.of(ctx).pop(true),
                                      child: const Text('Afmelden'),
                                    ),
                                  ],
                                ),
                              );
                              if (confirm == true && mounted) {
                                _updateAttendance(
                                  sessionId,
                                  AttendanceStatus.afgemeld,
                                );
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
                      onPressed: isCancelled || isSavingAttendance
                          ? null
                          : () async {
                              final confirm = await showDialog<bool>(
                                context: context,
                                builder: (ctx) => AlertDialog(
                                  title: const Text('Afmelden bevestigen'),
                                  content: const Text(
                                    'Weet je zeker dat je je wilt afmelden voor deze training?',
                                  ),
                                  actions: [
                                    TextButton(
                                      onPressed: () =>
                                          Navigator.of(ctx).pop(false),
                                      child: const Text('Annuleren'),
                                    ),
                                    ElevatedButton(
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: AppColors.primary,
                                        foregroundColor: AppColors.background,
                                      ),
                                      onPressed: () =>
                                          Navigator.of(ctx).pop(true),
                                      child: const Text('Afmelden'),
                                    ),
                                  ],
                                ),
                              );
                              if (confirm == true && mounted) {
                                _updateAttendance(
                                  sessionId,
                                  AttendanceStatus.afgemeld,
                                );
                              }
                            },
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
              const SizedBox(width: 6),
            ],
          ),
          if (expanded) ...[
            const SizedBox(height: 8),
            FutureBuilder<List<AttendanceOverviewCategory>>(
              future: _details.putIfAbsent(
                sessionId,
                () => _loadDetails(session),
              ),
              builder: (context, result) {
                if (result.connectionState != ConnectionState.done) {
                  return const Text('Aanwezigheid ophalen...');
                }
                if (result.hasError) {
                  return TextButton(
                    onPressed: () => setState(() => _details.remove(sessionId)),
                    child: const Text('Aanwezigheid opnieuw laden'),
                  );
                }
                return AttendanceOverview(
                  expanded: true,
                  onToggle: () => setState(() {
                    _expandedSessionIds.remove(sessionId);
                    _details.remove(sessionId);
                  }),
                  categories: result.requireData,
                );
              },
            ),
          ],
        ],
      ),
    );
  }

  String _attendanceStatusLabel(AttendanceStatus? status) => switch (status) {
    AttendanceStatus.playing => 'Jouw status: aangemeld',
    AttendanceStatus.coach => 'Jouw status: trainer/coach',
    AttendanceStatus.nietSpelend => 'Jouw status: niet spelend',
    AttendanceStatus.afgemeld => 'Jouw status: afgemeld',
    null => 'Jouw status: nog niet gereageerd',
  };

  void _toggleSelectionMode() {
    setState(() {
      _selectionMode = !_selectionMode;
      _editMode = false;
      if (!_selectionMode) _selectedSessionIds.clear();
    });
  }

  void _toggleEditMode() {
    setState(() {
      _editMode = !_editMode;
      _selectionMode = false;
      _selectedSessionIds.clear();
    });
  }

  void _toggleSelected(int sessionId, bool selected) {
    setState(() {
      if (selected) {
        _selectedSessionIds.add(sessionId);
      } else {
        _selectedSessionIds.remove(sessionId);
      }
    });
  }

  Future<void> _bulkDeleteSelected() async {
    if (_selectedSessionIds.isEmpty) return;

    // Alleen trainingen van teams waar deze gebruiker trainer/coach is mogen worden verwijderd.
    final toDelete = _selectedSessionIds.where((sessionId) {
      final t = _trainings
          .cast<Map<String, dynamic>>()
          .where((t) => (t['session_id'] as num?)?.toInt() == sessionId)
          .firstOrNull;
      if (t == null) return false;
      final teamId = (t['team_id'] as num?)?.toInt() ?? 0;
      return _manageableTeamIds.contains(teamId);
    }).toList();

    if (toDelete.isEmpty) return;

    final count = toDelete.length;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Trainingen verwijderen'),
        content: Text(
          'Weet je zeker dat je $count training(en) wilt verwijderen?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Annuleren'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Verwijderen'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    await _client.from('sessions').delete().inFilter('session_id', toDelete);
    final affectedTeamIds = _trainings
        .where(
          (training) =>
              toDelete.contains((training['session_id'] as num?)?.toInt()),
        )
        .map((training) => (training['team_id'] as num?)?.toInt())
        .whereType<int>()
        .toSet()
        .toList();
    await NotificationService.sendTeamUpdatesForTeams(
      title: 'Trainingen verwijderd',
      body: '$count training(en) zijn uit het programma verwijderd.',
      teamIds: affectedTeamIds,
      category: NotificationCategory.trainingChanges,
    );

    if (!mounted) return;
    setState(() {
      _selectionMode = false;
      _selectedSessionIds.clear();
    });
    await _refresh();
  }

  Future<void> _openAddTraining() async {
    final manageable = widget.manageableTeams
        .where((m) => m.canManageTeam)
        .toList();
    if (manageable.isEmpty) return;
    final created = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => AddTrainingPage(manageableTeams: manageable),
      ),
    );

    if (created == true && mounted) {
      await _refresh();
    }
  }

  Future<void> _openEditTraining(Map<String, dynamic> training) async {
    final teamId = (training['team_id'] as num?)?.toInt();
    final manageable = widget.manageableTeams
        .where((m) => m.canManageTeam && m.teamId == teamId)
        .toList();
    if (manageable.isEmpty) return;
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) =>
            AddTrainingPage(manageableTeams: manageable, training: training),
      ),
    );
    if (changed == true && mounted) {
      setState(() => _editMode = false);
      await _refresh();
    }
  }

  Future<void> _updateAttendance(
    int sessionId,
    AttendanceStatus? status,
  ) async {
    final user = _client.auth.currentUser;
    if (user == null) return;
    if (!mounted) return;

    final ctx = AppUserContext.of(context);
    final targetProfileId = ctx.attendanceProfileId;

    if (_savingAttendanceSessionIds.contains(sessionId)) return;
    _sync.begin();
    final previousStatus = _statusBySessionId[sessionId];
    setState(() {
      _savingAttendanceSessionIds.add(sessionId);
      if (status == null) {
        _statusBySessionId.remove(sessionId);
      } else {
        _statusBySessionId[sessionId] = status;
      }
    });

    try {
      if (status == null) {
        await _client
            .from('attendance')
            .delete()
            .eq('session_id', sessionId)
            .eq('person_id', targetProfileId);
      } else {
        final apiStatus = switch (status) {
          AttendanceStatus.playing => 'playing',
          AttendanceStatus.coach => 'coach',
          AttendanceStatus.nietSpelend => 'niet_spelend',
          AttendanceStatus.afgemeld => 'afgemeld',
        };
        await _client.from('attendance').upsert({
          'session_id': sessionId,
          'person_id': targetProfileId,
          'status': apiStatus,
        }, onConflict: 'session_id,person_id');
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          if (previousStatus == null) {
            _statusBySessionId.remove(sessionId);
          } else {
            _statusBySessionId[sessionId] = previousStatus;
          }
        });
        showTopMessage(context, 'Kon status niet opslaan: $e', isError: true);
      }
    } finally {
      if (mounted) {
        setState(() => _savingAttendanceSessionIds.remove(sessionId));
        _finishSave();
      }
    }
  }

  /// Aanmelden voor alle binnenkomende trainingen van één team; per training coach of playing op basis van team.
  Future<void> _setMyStatusForAllTrainingsAanwezigForTeam(int teamId) async {
    if (_showPastTrainings) return;
    final user = _client.auth.currentUser;
    if (user == null) return;
    final upcoming = _visibleTrainings
        .where((t) => (t['team_id'] as num?)?.toInt() == teamId)
        .toList();
    if (upcoming.isEmpty) return;

    final ctx = AppUserContext.of(context);
    final targetProfileId = ctx.attendanceProfileId;

    if (_savingAttendanceTeamIds.contains(teamId)) return;
    _sync.begin();
    final previousStatuses = <int, AttendanceStatus?>{};
    setState(() {
      _savingAttendanceTeamIds.add(teamId);
      for (final training in upcoming) {
        final sessionId = (training['session_id'] as num?)?.toInt();
        if (sessionId == null) continue;
        previousStatuses[sessionId] = _statusBySessionId[sessionId];
        _statusBySessionId[sessionId] = _isTrainerOrCoachForTeam(teamId)
            ? AttendanceStatus.coach
            : AttendanceStatus.playing;
      }
    });

    try {
      for (final t in upcoming) {
        final sid = (t['session_id'] as num?)?.toInt();
        if (sid == null) continue;
        final status = _isTrainerOrCoachForTeam(teamId)
            ? AttendanceStatus.coach
            : AttendanceStatus.playing;
        await _client.from('attendance').upsert({
          'session_id': sid,
          'person_id': targetProfileId,
          'status': status.name,
        }, onConflict: 'session_id,person_id');
      }
      if (!mounted) return;
      showTopMessage(
        context,
        'Aanwezig voor ${upcoming.length} training(en) opgeslagen.',
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        for (final entry in previousStatuses.entries) {
          if (entry.value == null) {
            _statusBySessionId.remove(entry.key);
          } else {
            _statusBySessionId[entry.key] = entry.value;
          }
        }
      });
      showTopMessage(
        context,
        'Kon aanwezigheid niet opslaan: $e',
        isError: true,
      );
    } finally {
      if (mounted) {
        setState(() => _savingAttendanceTeamIds.remove(teamId));
        _finishSave();
      }
    }
  }

  /// Rij "Aanmelden voor alle trainingen van dit team" (staat in de team-accordion).
  Widget _buildTeamTrainingsAanwezigRow(
    int teamId,
    List<Map<String, dynamic>> upcoming,
  ) {
    final allPresent = upcoming.every((t) {
      final sid = (t['session_id'] as num?)?.toInt();
      return sid != null && _statusBySessionId[sid] != null;
    });
    final isSaving =
        _savingAttendanceTeamIds.contains(teamId) ||
        upcoming.any(
          (t) => _savingAttendanceSessionIds.contains(t['session_id']),
        );
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          Text(
            '${upcoming.length} training(en)',
            style: const TextStyle(color: AppColors.textSecondary),
          ),
          const SizedBox(width: 12),
          allPresent
              ? FilledButton.icon(
                  onPressed: isSaving
                      ? null
                      : () =>
                            _setMyStatusForAllTrainingsAanwezigForTeam(teamId),
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.success,
                    foregroundColor: Colors.white,
                  ),
                  icon: const Icon(Icons.check_circle, size: 18),
                  label: const Text('Aanwezig'),
                )
              : OutlinedButton(
                  onPressed: isSaving
                      ? null
                      : () =>
                            _setMyStatusForAllTrainingsAanwezigForTeam(teamId),
                  child: const Text('Aanwezig'),
                ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (shouldShowTrainingRoleEmptyState(
      teamsForTab: widget.manageableTeams,
      isGlobalAdmin: widget.suppressRoleEmptyState,
    )) {
      return TrainingRoleEmptyState(viewRole: widget.viewRole);
    }

    if (widget.manageableTeams.isEmpty) {
      return const _TrainingAdminEmptyState();
    }

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        children: [
          if ((widget.contextTitle ?? '').trim().isNotEmpty ||
              _canCreateTrainings)
            _buildCompactToolbar(),
          if (widget.focusedSessionId == null)
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 6,
                ),
                child: OutlinedButton.icon(
                  icon: Icon(
                    _showPastTrainings ? Icons.event_outlined : Icons.history,
                  ),
                  label: Text(
                    _showPastTrainings
                        ? 'Aankomende trainingen'
                        : 'Afgelopen trainingen',
                  ),
                  onPressed: () => setState(() {
                    _showPastTrainings = !_showPastTrainings;
                    _expandedSessionIds.clear();
                    _details.clear();
                    _editMode = false;
                  }),
                ),
              ),
            ),
          Expanded(
            child: RefreshIndicator(
              color: AppColors.primary,
              onRefresh: _refresh,
              child: FutureBuilder<void>(
                future: _loadFuture,
                builder: (context, snapshot) {
                  final preview =
                      snapshot.connectionState == ConnectionState.waiting;
                  if (preview && _visibleTrainings.isEmpty) {
                    return ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.all(16),
                      children: const [
                        SizedBox(
                          height: 280,
                          child: Center(
                            child: CircularProgressIndicator(
                              color: AppColors.primary,
                            ),
                          ),
                        ),
                      ],
                    );
                  }

                  if (snapshot.hasError) {
                    return ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.all(16),
                      children: [
                        Text(
                          'Fout bij laden van trainingen: ${snapshot.error}',
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: AppColors.error),
                        ),
                        const SizedBox(height: 12),
                        ElevatedButton(
                          onPressed: _refresh,
                          child: const Text('Opnieuw laden'),
                        ),
                      ],
                    );
                  }

                  final byTeam = _groupVisibleTrainingsByTeam();
                  // Alle teams waaraan je gekoppeld bent (eigen + kinderen), niet alleen teams met trainingen.
                  final teamIds = _allowedTeamIds;

                  if (teamIds.length > 1 && !_didInitExpandedTraining) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted &&
                          !_didInitExpandedTraining &&
                          _allowedTeamIds.isNotEmpty) {
                        setState(() {
                          _expandedTrainingTeamIds.add(_allowedTeamIds.first);
                          _didInitExpandedTraining = true;
                        });
                      }
                    });
                  }

                  return ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.all(12),
                    children: [
                      for (var i = 0; i < teamIds.length; i++) ...[
                        _buildTeamTrainingAccordion(
                          preview: preview,
                          teamId: teamIds[i],
                          teamIndex: i,
                          teamIds: teamIds,
                          byTeam: byTeam,
                        ),
                        const SizedBox(height: 10),
                      ],
                    ],
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCompactToolbar() {
    final title = (widget.contextTitle ?? '').trim();
    final subtitle = (widget.contextSubtitle ?? '').trim();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 12, 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (title.isNotEmpty)
                  Text(
                    title,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      color: AppColors.onBackground,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                if (subtitle.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: const TextStyle(color: AppColors.textSecondary),
                  ),
                ],
              ],
            ),
          ),
          if (_canCreateTrainings) ...[
            IconButton(
              tooltip: 'Training toevoegen',
              onPressed: _openAddTraining,
              icon: const Icon(Icons.add),
            ),
            IconButton(
              tooltip: _editMode ? 'Wijzigen afsluiten' : 'Training wijzigen',
              onPressed: _toggleEditMode,
              icon: Icon(_editMode ? Icons.close : Icons.edit_outlined),
            ),
            IconButton(
              tooltip: _selectionMode
                  ? 'Selecteren afsluiten'
                  : 'Trainingen selecteren',
              onPressed: _toggleSelectionMode,
              icon: Icon(_selectionMode ? Icons.close : Icons.checklist),
            ),
            if (_selectionMode)
              TextButton.icon(
                onPressed: _selectedSessionIds.isEmpty
                    ? null
                    : _bulkDeleteSelected,
                icon: const Icon(Icons.delete_outline, size: 18),
                label: Text('${_selectedSessionIds.length}'),
              ),
          ],
        ],
      ),
    );
  }
}

/// Herbruikbare lege toestand per rol (Spelers- of Trainers-subtab).
class TrainingRoleEmptyState extends StatelessWidget {
  final TrainingTabViewRole viewRole;

  const TrainingRoleEmptyState({super.key, required this.viewRole});

  IconData get _icon {
    switch (viewRole) {
      case TrainingTabViewRole.player:
        return Icons.groups_outlined;
      case TrainingTabViewRole.trainer:
        return Icons.sports;
    }
  }

  Future<void> _refresh(BuildContext context) async {
    final ctx = AppUserContext.of(context);
    await ctx.reloadUserContext?.call();
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      color: AppColors.primary,
      onRefresh: () => _refresh(context),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(20),
        children: [
          const SizedBox(height: 80),
          Icon(
            _icon,
            size: 48,
            color: AppColors.textSecondary.withValues(alpha: 0.7),
          ),
          const SizedBox(height: 16),
          Text(
            trainingTabEmptyMessage(viewRole),
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
              color: AppColors.onBackground,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 12),
          Center(
            child: ElevatedButton.icon(
              onPressed: AppUserContext.of(context).reloadUserContext == null
                  ? null
                  : () => _refresh(context),
              icon: const Icon(Icons.refresh),
              label: const Text('Opnieuw laden'),
            ),
          ),
          const SizedBox(height: 80),
        ],
      ),
    );
  }
}

/// Global admin zonder teams in de database (geen rolgerichte melding).
class _TrainingAdminEmptyState extends StatelessWidget {
  const _TrainingAdminEmptyState();

  Future<void> _refresh(BuildContext context) async {
    final ctx = AppUserContext.of(context);
    await ctx.reloadUserContext?.call();
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      color: AppColors.primary,
      onRefresh: () => _refresh(context),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(20),
        children: [
          const SizedBox(height: 80),
          const Text(
            'Geen teams beschikbaar.',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.textSecondary),
          ),
          const SizedBox(height: 12),
          Center(
            child: ElevatedButton.icon(
              onPressed: AppUserContext.of(context).reloadUserContext == null
                  ? null
                  : () => _refresh(context),
              icon: const Icon(Icons.refresh),
              label: const Text('Opnieuw laden'),
            ),
          ),
        ],
      ),
    );
  }
}
