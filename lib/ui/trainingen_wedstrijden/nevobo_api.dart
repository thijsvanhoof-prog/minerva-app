import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:minerva_app/data/local_data_cache.dart';

class _TimedFuture<T> {
  final DateTime startedAt;
  final Future<T> future;

  const _TimedFuture({required this.startedAt, required this.future});
}

class NevoboTeam {
  final String code; // e.g. HS1, DS1, JB1, MB1
  final String category; // e.g. heren, dames, jongens-b, meiden-b
  final int number;

  const NevoboTeam({
    required this.code,
    required this.category,
    required this.number,
  });

  String get clubIdUpper => 'CKM0V2O';
  String get clubIdLower => 'ckm0v2o';

  String get teamPath => '/competitie/teams/$clubIdLower/$category/$number';

  String get icsUrl =>
      'https://api.nevobo.nl/export/team/$clubIdUpper/$category/$number/wedstrijden.ics';
}

class NevoboMatch {
  final String summary;
  final DateTime? start;
  final DateTime? end;
  final String? location;
  final String? description;
  final List<int>? eindstand; // e.g. [3,1] home-away
  final String? volledigeUitslag; // e.g. "1-3  (21-25, 13-25, ...)"
  final String? status; // e.g. "gespeeld"
  final String? urlDwf;

  const NevoboMatch({
    required this.summary,
    this.start,
    this.end,
    this.location,
    this.description,
    this.eindstand,
    this.volledigeUitslag,
    this.status,
    this.urlDwf,
  });
}

class NevoboStandingEntry {
  final int position;
  final String teamName;
  final String? teamPath; // /competitie/teams/...
  final int played;
  final int points;

  const NevoboStandingEntry({
    required this.position,
    required this.teamName,
    required this.teamPath,
    required this.played,
    required this.points,
  });
}

class NevoboApi {
  NevoboApi._();

  static const Duration _scheduleCacheTtl = Duration(minutes: 5);
  static final Map<String, _TimedFuture<List<NevoboMatch>>> _matchesCache = {};
  static final Map<String, _TimedFuture<List<NevoboStandingEntry>>>
  _standingsCache = {};

  static final Map<String, String> _teamNameCacheByPath = {};
  static final Map<String, NevoboTeam> _resolvedTeamByCode = {};
  // Reuse connections and share simultaneous lookups between teams.
  static final _client = http.Client();
  static final _namesInFlight = <String, Future<String>>{};
  static final _venuesInFlight = <String, Future<String?>>{};
  static final _teamsInFlight = <String, Future<NevoboTeam>>{};
  static final Map<String, String> _iriNameCache = {};
  static final Map<String, String> _sporthalCache = {};

  static NevoboTeam? teamFromCode(String code) => _fromCode(code);

  /// Path of the resolved team after a successful standings fetch (e.g. /competitie/teams/ckm0v2o/dames/1).
  static String? resolvedTeamPath(String code) =>
      _resolvedTeamByCode[code]?.teamPath;

  /// Weergavenaam: MR → XR (recreanten/mix). Gebruik overal waar teamcodes/namen aan de gebruiker getoond worden.
  static String displayTeamCode(String code) {
    final normalized = code.trim().toUpperCase();
    if (normalized.startsWith('MR')) return 'XR${normalized.substring(2)}';
    return normalized;
  }

  /// Consistente weergavenaam voor Minerva-teams. Losse codes en lokale
  /// beschrijvende namen krijgen het clubvoorvoegsel; Volley Stars behouden
  /// hun eigen naam en namen van tegenstanders worden niet aangepast.
  static String displayTeamName(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return name;
    if (RegExp(
      r'^volley\s*stars(?:\s+.*)?$',
      caseSensitive: false,
    ).hasMatch(trimmed)) {
      return trimmed;
    }

    final codeMatch = RegExp(
      r'^(?:minerva\s+)?(HS|DS|JA|JB|JC|JD|MA|MB|MC|MD|MR|XR)\s*(\d+)$',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (codeMatch != null) {
      final code = '${codeMatch.group(1)}${codeMatch.group(2)}';
      return 'Minerva ${displayTeamCode(code)}';
    }

    final isLocalDescriptiveName = RegExp(
      r'^(?:minerva\s+)?(?:dames|heren|jongens|meiden|meisjes|mix|recreanten?)\b',
      caseSensitive: false,
    ).hasMatch(trimmed);
    if (isLocalDescriptiveName) {
      final code = _deriveCodeFromDisplayName(trimmed);
      if (code != null) return 'Minerva ${displayTeamCode(code)}';
    }

    return trimmed.replaceAllMapped(
      RegExp(r'\bMR(\d+)\b', caseSensitive: false),
      (m) => 'XR${m.group(1)}',
    );
  }

  static String? extractCodeFromTeamName(String raw) {
    final normalized = raw.trim().toUpperCase().replaceAll(' ', '');

    // Already a compact team code?
    if (RegExp(
      r'^(HS|DS|JA|JB|JC|JD|MA|MB|MC|MD|MR|XR)\d+$',
    ).hasMatch(normalized)) {
      // App uses XR as display alias for MR (recreanten/mix). Canonicalize to MR.
      if (normalized.startsWith('XR')) return 'MR${normalized.substring(2)}';
      return normalized;
    }

    // Try to derive from a descriptive name (e.g. "Heren 2", "Jongens C 1").
    return _deriveCodeFromDisplayName(raw);
  }

  /// Velden voor Supabase `teams` insert wanneer [teamName] een Nevobo-code oplevert.
  static Map<String, String> nevoboCodeFieldsForTeamName(String teamName) {
    final code = extractCodeFromTeamName(teamName);
    if (code == null || code.isEmpty) return const {};
    return {'nevobo_code': code};
  }

  /// Best-effort: werk `nevobo_code` bij na hernoemen (alleen als code afleidbaar is).
  /// Laat bestaande `nevobo_code` ongemoeid wanneer uit de naam geen code komt.
  static Future<void> updateNevoboCodeFromTeamNameIfDerivable({
    required SupabaseClient client,
    required int teamId,
    required String teamName,
  }) async {
    final fields = nevoboCodeFieldsForTeamName(teamName);
    if (fields.isEmpty) return;
    try {
      for (final idField in const ['team_id', 'id']) {
        try {
          await client.from('teams').update(fields).eq(idField, teamId);
          return;
        } on PostgrestException catch (_) {
          continue;
        }
      }
    } catch (_) {}
  }

  /// Custom team ordering for the app:
  /// dames -> heren -> recreanten -> A-jeugd -> B-jeugd -> C-jeugd -> volleystars.
  ///
  /// Sorts within each group by team number (ascending).
  static int compareTeamCodes(String a, String b) {
    final ka = _teamSortKeyFromCode(a);
    final kb = _teamSortKeyFromCode(b);
    if (ka.$1 != kb.$1) return ka.$1.compareTo(kb.$1);
    if (ka.$2 != kb.$2) return ka.$2.compareTo(kb.$2);
    return a.compareTo(b);
  }

  static int compareTeams(NevoboTeam a, NevoboTeam b) =>
      compareTeamCodes(a.code, b.code);

  /// Compare user-facing team names using derived codes when possible.
  ///
  /// Use [volleystarsLast] for training UIs, where "Volleystars" should appear last.
  static int compareTeamNames(
    String a,
    String b, {
    bool volleystarsLast = false,
  }) {
    final an = a.trim();
    final bn = b.trim();

    if (volleystarsLast) {
      final av = an.toLowerCase().contains('volleystars');
      final bv = bn.toLowerCase().contains('volleystars');
      if (av != bv) return av ? 1 : -1;
    }

    final ac = extractCodeFromTeamName(an);
    final bc = extractCodeFromTeamName(bn);
    if (ac != null && bc != null) return compareTeamCodes(ac, bc);
    if (ac != null && bc == null) return -1;
    if (ac == null && bc != null) return 1;
    return an.toLowerCase().compareTo(bn.toLowerCase());
  }

  static (int, int) _teamSortKeyFromCode(String raw) {
    final normalized = raw.trim().toUpperCase().replaceAll(' ', '');
    final m = RegExp(r'^([A-Z]{2})(\d+)$').firstMatch(normalized);
    final prefix = m?.group(1) ?? normalized;
    final number = int.tryParse(m?.group(2) ?? '') ?? 999;

    // Order groups according to requested app ordering.
    final group = switch (prefix) {
      'DS' => 0, // dames
      'HS' => 1, // heren
      'MR' => 2, // recreanten/mix
      'XR' => 2, // display alias for recreanten/mix
      'MA' || 'JA' => 3, // A-jeugd
      'MB' || 'JB' => 4, // B-jeugd
      'MC' || 'JC' => 5, // C-jeugd
      'VS' || 'CM' || 'CMV' => 6, // Volleystars / CMV
      _ => 99,
    };
    return (group, number);
  }

  static String? _deriveCodeFromDisplayName(String raw) {
    final s = raw.trim().toLowerCase();
    if (s.isEmpty) return null;

    final number = RegExp(r'(\d+)').firstMatch(s)?.group(1);
    if (number == null) return null;

    // Seniors
    if (s.contains('heren')) return 'HS$number';
    if (s.contains('dames')) return 'DS$number';

    // Youth A/B/C/D
    final letter = RegExp(r'\b([a-d])\b').firstMatch(s)?.group(1);
    final isBoys = s.contains('jongens');
    final isGirls = s.contains('meiden') || s.contains('meis');
    if (isBoys && letter != null) return 'J${letter.toUpperCase()}$number';
    if (isGirls && letter != null) return 'M${letter.toUpperCase()}$number';

    // Mixed / recreanten
    if (s.contains('mix') || s.contains('recre')) return 'MR$number';

    return null;
  }

  /// Team codes die alleen meedoen met trainingen (niet standen/wedstrijden).
  static Future<Set<String>> loadTrainingOnlyTeamCodes({
    required SupabaseClient client,
  }) async {
    final candidates = <String>[
      'team_name',
      'name',
      'short_name',
      'code',
      'team_code',
      'abbreviation',
    ];
    final season = currentSeason();
    for (final nameField in candidates) {
      try {
        List<Map<String, dynamic>> rows;
        try {
          final res = await client
              .from('teams')
              .select('$nameField, training_only, season')
              .eq('season', season);
          rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
          if (rows.isEmpty) {
            final fallback = await client
                .from('teams')
                .select('$nameField, training_only');
            rows = (fallback as List<dynamic>).cast<Map<String, dynamic>>();
          }
        } catch (_) {
          final res = await client
              .from('teams')
              .select('$nameField, training_only');
          rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
        }
        final codes = <String>{};
        for (final row in rows) {
          if (row['training_only'] == true) {
            final v = row[nameField]?.toString() ?? '';
            final code = extractCodeFromTeamName(v);
            if (code != null && code.isNotEmpty) {
              codes.add(code.trim().toUpperCase());
            }
          }
        }
        return codes;
      } catch (_) {
        // Kolom training_only bestaat mogelijk niet (oude schema).
        return {};
      }
    }
    return {};
  }

  /// Huidig volleybalseizoen (sept–mei). Bijv. in feb 2026 → "2025-2026", in okt 2026 → "2026-2027".
  static String currentSeason() {
    final now = DateTime.now();
    final year = now.year;
    return now.month >= 9 ? '$year-${year + 1}' : '${year - 1}-$year';
  }

  static Future<List<NevoboTeam>> loadTeamsFromSupabase({
    required SupabaseClient client,
    bool excludeTrainingOnly = false,
  }) async {
    final season = currentSeason();

    // We don't know the exact column name in the teams table, so we try common candidates.
    final candidates = <String>[
      'team_name',
      'name',
      'short_name',
      'code',
      'team_code',
      'abbreviation',
    ];

    for (final nameField in candidates) {
      try {
        final baseCols = excludeTrainingOnly
            ? '$nameField, training_only'
            : nameField;
        final selectCols = '$baseCols, nevobo_code';
        List<Map<String, dynamic>> rows;
        try {
          final res = await client
              .from('teams')
              .select('$selectCols, season')
              .eq('season', season);
          rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
          if (rows.isEmpty) {
            final fallback = await client.from('teams').select(baseCols);
            rows = (fallback as List<dynamic>).cast<Map<String, dynamic>>();
          }
        } catch (_) {
          try {
            final res = await client.from('teams').select(baseCols);
            rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
          } catch (_) {
            rethrow;
          }
        }
        final set = <String>{};
        for (final row in rows) {
          if (excludeTrainingOnly && row['training_only'] == true) continue;
          final v = row[nameField]?.toString() ?? '';
          final code =
              extractCodeFromTeamName(v) ??
              (row['nevobo_code'] as String?)?.trim().toUpperCase();
          if (code == null || code.isEmpty) continue;
          set.add(code);
        }
        if (set.isNotEmpty) {
          final teams = set.map(_fromCode).whereType<NevoboTeam>().toList()
            ..sort(compareTeams);
          return teams;
        }
      } catch (_) {
        // Try next candidate column, or training_only/nevobo_code may not exist.
      }
    }

    // Fallback: the minimal default set.
    return const [
      NevoboTeam(code: 'HS1', category: 'heren', number: 1),
      NevoboTeam(code: 'DS1', category: 'dames', number: 1),
      NevoboTeam(code: 'JB1', category: 'jongens-b', number: 1),
      NevoboTeam(code: 'MB1', category: 'meiden-b', number: 1),
    ];
  }

  /// Zoals [loadTeamsFromSupabase] maar met team_id per team, voor sync van namen uit de API.
  /// Gebruikt eerst [loadAllTeamsFromSupabase] zodat we alle teams uit de tabel krijgen.
  static Future<List<({NevoboTeam team, int? teamId})>>
  loadTeamsFromSupabaseWithIds({
    required SupabaseClient client,
    bool excludeTrainingOnly = false,
  }) async {
    try {
      final all = await loadAllTeamsFromSupabase(
        client: client,
        excludeTrainingOnly: excludeTrainingOnly,
      );
      final result = <({NevoboTeam team, int? teamId})>[];
      for (final row in all) {
        final code = extractCodeFromTeamName(row.name);
        if (code == null || code.isEmpty) continue;
        final team = _fromCode(code);
        if (team == null) continue;
        result.add((team: team, teamId: row.teamId));
      }
      if (result.isNotEmpty) {
        result.sort((a, b) => compareTeams(a.team, b.team));
        return result;
      }
    } catch (_) {}

    return [
      (
        team: const NevoboTeam(code: 'HS1', category: 'heren', number: 1),
        teamId: null,
      ),
      (
        team: const NevoboTeam(code: 'DS1', category: 'dames', number: 1),
        teamId: null,
      ),
      (
        team: const NevoboTeam(code: 'JB1', category: 'jongens-b', number: 1),
        teamId: null,
      ),
      (
        team: const NevoboTeam(code: 'MB1', category: 'meiden-b', number: 1),
        teamId: null,
      ),
    ];
  }

  /// Laadt alle teams uit de tabel (team_id + naam), voor Standen en TC.
  /// Eerst RPC get_all_teams_for_app (SECURITY DEFINER), anders directe SELECT (kan door RLS 0 rijen geven).
  /// excludeTrainingOnly: skip rijen met training_only = true (alleen bij directe SELECT).
  static Future<List<({int teamId, String name})>> loadAllTeamsFromSupabase({
    required SupabaseClient client,
    bool excludeTrainingOnly = false,
  }) async {
    try {
      final res = await client.rpc(
        'get_all_teams_for_app',
        params: {'p_include_training_only': !excludeTrainingOnly},
      );
      final rows = (res as List<dynamic>?)?.cast<Map<String, dynamic>>() ?? [];
      if (rows.isNotEmpty) {
        final result = <({int teamId, String name})>[];
        for (final row in rows) {
          final id = (row['team_id'] as num?)?.toInt();
          if (id == null) continue;
          final name = (row['team_name'] as String?)?.toString().trim() ?? '';
          result.add((
            teamId: id,
            name: name.isEmpty ? '(naam ontbreekt)' : name,
          ));
        }
        if (result.isNotEmpty) return result;
      }
    } catch (_) {}

    const idFields = ['team_id', 'id'];
    const nameFields = [
      'team_name',
      'name',
      'short_name',
      'code',
      'team_code',
      'abbreviation',
    ];

    for (final idField in idFields) {
      for (final nameField in nameFields) {
        try {
          final cols = excludeTrainingOnly
              ? '$idField, $nameField, training_only'
              : '$idField, $nameField';
          List<Map<String, dynamic>> rows;
          try {
            final res = await client.from('teams').select(cols);
            rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
          } catch (_) {
            continue;
          }
          final result = <({int teamId, String name})>[];
          for (final row in rows) {
            if (excludeTrainingOnly && row['training_only'] == true) continue;
            final id = (row[idField] as num?)?.toInt();
            if (id == null) continue;
            final name = (row[nameField] as String?)?.toString().trim() ?? '';
            result.add((
              teamId: id,
              name: name.isEmpty ? '(naam ontbreekt)' : name,
            ));
          }
          if (result.isNotEmpty) return result;
        } catch (_) {}
      }
    }
    return const [];
  }

  /// Werkt teamnaam en nevobo_code in Supabase bij vanuit de API (standen/programma's/uitslagen).
  static Future<void> syncTeamNameFromNevobo({
    required SupabaseClient client,
    required int? teamId,
    required String nevoboCode,
    required String teamName,
  }) async {
    if (teamName.trim().isEmpty || nevoboCode.trim().isEmpty) return;
    try {
      await client.rpc(
        'sync_team_name_from_nevobo',
        params: {
          'p_team_id': teamId,
          'p_nevobo_code': nevoboCode.trim(),
          'p_team_name': teamName.trim(),
        },
      );
    } catch (_) {
      // RPC of kolom nevobo_code kan ontbreken; negeren.
    }
  }

  static NevoboTeam? _fromCode(String code) {
    final normalized = code.trim().toUpperCase().replaceAll(' ', '');
    final m = RegExp(
      r'^(HS|DS|JA|JB|JC|JD|MA|MB|MC|MD|MR|XR)(\d+)$',
    ).firstMatch(normalized);
    if (m == null) return null;
    var prefix = m.group(1)!;
    final number = int.tryParse(m.group(2)!) ?? 1;
    // XR is an alias used in the app; treat it as MR for API purposes.
    if (prefix == 'XR') prefix = 'MR';

    switch (prefix) {
      case 'HS':
        return NevoboTeam(code: normalized, category: 'heren', number: number);
      case 'DS':
        return NevoboTeam(code: normalized, category: 'dames', number: number);
      case 'JA':
        return NevoboTeam(
          code: normalized,
          category: 'jongens-a',
          number: number,
        );
      case 'JB':
        return NevoboTeam(
          code: normalized,
          category: 'jongens-b',
          number: number,
        );
      case 'MB':
        // In the previous working implementation, MB mapped to "meiden-b".
        return NevoboTeam(
          code: normalized,
          category: 'meiden-b',
          number: number,
        );
      case 'JC':
        // Likely "jongens-c" – if Nevobo uses another value, we'll resolve dynamically.
        return NevoboTeam(
          code: normalized,
          category: 'jongens-c',
          number: number,
        );
      case 'JD':
        return NevoboTeam(
          code: normalized,
          category: 'jongens-d',
          number: number,
        );
      case 'MA':
        return NevoboTeam(
          code: normalized,
          category: 'meiden-a',
          number: number,
        );
      case 'MC':
        return NevoboTeam(
          code: normalized,
          category: 'meiden-c',
          number: number,
        );
      case 'MD':
        return NevoboTeam(
          code: normalized,
          category: 'meiden-d',
          number: number,
        );
      case 'MR':
        // Mixed/recreanten naming differs; we'll resolve dynamically.
        return NevoboTeam(code: normalized, category: 'mix', number: number);
      default:
        return null;
    }
  }

  static Future<List<NevoboMatch>> fetchMatchesIcs({
    required String icsUrl,
  }) async {
    final response = await http.get(Uri.parse(icsUrl));
    if (response.statusCode != 200) {
      throw Exception('HTTP ${response.statusCode}');
    }

    final body = utf8.decode(response.bodyBytes);
    final parsed = _parseIcs(body);
    parsed.sort((a, b) {
      final sa = a.start ?? DateTime(2100);
      final sb = b.start ?? DateTime(2100);
      return sa.compareTo(sb);
    });
    return parsed;
  }

  /// Fetch matches for a team, but robust against wrong/changed categories.
  ///
  /// The Nevobo ICS export endpoint can return 404 when the category part
  /// of the URL doesn't match what Nevobo expects for that team.
  /// We therefore probe candidate categories (using the same resolver logic
  /// we use for standings) and cache the first working one.
  static Future<List<NevoboMatch>> fetchMatchesForTeam({
    required NevoboTeam team,
  }) {
    final key = team.code.trim().toUpperCase();
    return _cached(
      cache: _matchesCache,
      key: key,
      loader: () => _fetchMatchesWithOfflineFallback(team),
    );
  }

  static Future<List<NevoboMatch>> cachedFixtures(
    NevoboTeam team, {
    bool competition = false,
    Duration maxAge = const Duration(hours: 12),
    void Function(Duration)? onAge,
  }) async {
    final prefix = competition ? 'competition_v1' : 'nevobo_matches';
    final rows = await LocalDataCache.read(
      '${prefix}_${team.code.toUpperCase()}',
      maxAge: maxAge,
      onAge: onAge,
    );
    if (rows is! List) return [];
    try {
      return rows
          .map((row) => _matchFromJson(Map<String, dynamic>.from(row as Map)))
          .where((m) => m.start != null)
          .toList();
    } catch (_) {
      return [];
    }
  }

  static Future<List<NevoboMatch>> _fetchMatchesWithOfflineFallback(
    NevoboTeam team,
  ) async {
    final cacheKey = 'nevobo_matches_${team.code.toUpperCase()}';
    final recent = await cachedFixtures(team, maxAge: _scheduleCacheTtl);
    if (recent.isNotEmpty) return recent;
    try {
      final matches = await _fetchMatchesForTeam(team: team);
      await LocalDataCache.saveSnapshot(
        cacheKey,
        matches.map(_matchToJson).toList(),
      );
      return matches;
    } catch (error) {
      final cached = await LocalDataCache.read(cacheKey);
      if (cached is List) {
        final matches = cached
            .whereType<Map>()
            .map((row) => _matchFromJson(Map<String, dynamic>.from(row)))
            .toList();
        if (matches.isNotEmpty) return matches;
      }
      rethrow;
    }
  }

  static Future<List<NevoboMatch>> _fetchMatchesForTeam({
    required NevoboTeam team,
  }) async {
    final resolved = await _resolveTeam(team);
    final candidates = _categoryCandidates(team.code, resolved.category);

    Exception? lastError;
    for (final category in candidates) {
      final probeTeam = NevoboTeam(
        code: team.code,
        category: category,
        number: team.number,
      );
      final uri = Uri.parse(probeTeam.icsUrl);
      try {
        final res = await http.get(uri);
        if (res.statusCode == 200) {
          final body = utf8.decode(res.bodyBytes);
          final parsed = _parseIcs(body);
          parsed.sort((a, b) {
            final sa = a.start ?? DateTime(2100);
            final sb = b.start ?? DateTime(2100);
            return sa.compareTo(sb);
          });
          _resolvedTeamByCode[team.code] = probeTeam;
          return parsed;
        }
        lastError = Exception(
          'ICS HTTP ${res.statusCode} (${probeTeam.icsUrl})',
        );
        // For 404 we definitely want to try other candidates.
        // For other statuses, we still try next candidates (best effort).
      } catch (e) {
        lastError = Exception('ICS error ($e) (${probeTeam.icsUrl})');
      }
    }

    throw lastError ??
        Exception('ICS error (geen categorie gevonden) voor ${team.code}');
  }

  /// Fetch wedstrijden (incl. uitslagen) via de officiële competitie API.
  ///
  /// Dit endpoint bevat o.a. `eindstand` en `volledigeUitslag`, en is betrouwbaarder
  /// dan proberen te parsen uit de ICS export.
  static Future<List<NevoboMatch>> fetchMatchesForTeamViaCompetitionApi({
    required NevoboTeam team,
  }) async {
    return _cached(
      cache: _matchesCache,
      key: 'competition:${team.code.toUpperCase()}',
      loader: () async {
        final matches = await _competitionMatches(team);
        await LocalDataCache.saveSnapshot(
          'competition_v1_${team.code.toUpperCase()}',
          matches.map(matchSnapshot).toList(),
        );
        return matches;
      },
    );
  }

  static Future<List<NevoboMatch>> _competitionMatches(NevoboTeam team) async {
    final resolved = await _resolveTeam(team);
    final candidates = _categoryCandidates(team.code, resolved.category);

    Exception? lastError;
    for (final category in candidates) {
      final teamPath =
          '/competitie/teams/${team.clubIdLower}/${category.toLowerCase()}/${team.number}';
      final uri = Uri.parse(
        'https://api.nevobo.nl/competitie/wedstrijden?team=${Uri.encodeComponent(teamPath)}',
      );

      try {
        final res = await _client
            .get(uri, headers: const {'Accept': 'application/json'})
            .timeout(const Duration(seconds: 12));
        if (res.statusCode != 200) {
          lastError = Exception(
            'Wedstrijden HTTP ${res.statusCode} ($teamPath)',
          );
          continue;
        }

        final decoded = jsonDecode(utf8.decode(res.bodyBytes));
        final list = _asList(decoded);
        if (list == null) {
          lastError = Exception(
            'Onverwachte response voor wedstrijden ($teamPath)',
          );
          continue;
        }

        final out = <NevoboMatch>[];
        for (final item in list) {
          if (item is! Map) continue;
          final m = item.cast<String, dynamic>();

          final tijdstip = m['tijdstip']?.toString();
          final start = _parseDateTime(tijdstip);
          final lengteMin = (m['lengte'] is num)
              ? (m['lengte'] as num).toInt()
              : int.tryParse('${m['lengte'] ?? ''}');
          final end = (start != null && (lengteMin ?? 0) > 0)
              ? start.add(Duration(minutes: lengteMin!))
              : null;

          final statusObj = m['status'];
          final status = statusObj is Map
              ? (statusObj['waarde']?.toString())
              : statusObj?.toString();

          final eindstand = _asIntList(m['eindstand']);
          final volledigeUitslag = m['volledigeUitslag']?.toString();
          final urlDwf = m['urlDwf']?.toString();

          final teams = _asStringList(m['teams']);
          final sporthalIri = m['sporthal']?.toString();
          final (teamNames, sporthal) = await (
            Future.wait(teams.map(_resolveIriName)),
            sporthalIri == null || sporthalIri.isEmpty
                ? Future<String?>.value()
                : _resolveSporthal(sporthalIri),
          ).wait;
          final summary = teamNames.length >= 2
              ? '${teamNames[0]} - ${teamNames[1]}'
              : (teamNames.isNotEmpty ? teamNames.join(' - ') : 'Wedstrijd');

          out.add(
            NevoboMatch(
              summary: summary,
              start: start,
              end: end,
              location: sporthal,
              // Keep description for any legacy parsing fallback.
              description: volledigeUitslag,
              eindstand: eindstand,
              volledigeUitslag: volledigeUitslag,
              status: status,
              urlDwf: urlDwf,
            ),
          );
        }

        out.sort((a, b) {
          final sa = a.start ?? DateTime(2100);
          final sb = b.start ?? DateTime(2100);
          return sa.compareTo(sb);
        });

        _resolvedTeamByCode[team.code] = NevoboTeam(
          code: team.code,
          category: category,
          number: team.number,
        );
        return out;
      } catch (e) {
        lastError = Exception('Wedstrijden error ($e) ($teamPath)');
      }
    }

    throw lastError ??
        Exception(
          'Wedstrijden error (geen categorie gevonden) voor ${team.code}',
        );
  }

  static List<NevoboMatch> _parseIcs(String ics) {
    final result = <NevoboMatch>[];
    final normalized = ics.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final events = normalized.split('BEGIN:VEVENT');

    for (var i = 1; i < events.length; i++) {
      final block = events[i].split('END:VEVENT').first;
      final lines = block
          .split('\n')
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty)
          .toList();

      final map = <String, String>{};
      for (final line in lines) {
        final idx = line.indexOf(':');
        if (idx <= 0) continue;

        var key = line.substring(0, idx);
        final value = _icsUnescape(line.substring(idx + 1));

        final semi = key.indexOf(';');
        if (semi > 0) key = key.substring(0, semi);

        map[key.toUpperCase()] = value;
      }

      result.add(
        NevoboMatch(
          summary: map['SUMMARY'] ?? 'Wedstrijd',
          start: _parseDate(map['DTSTART']),
          end: _parseDate(map['DTEND']),
          location: map['LOCATION'],
          description: map['DESCRIPTION'],
        ),
      );
    }

    return result;
  }

  static String _icsUnescape(String value) {
    // Common ICS escapes: \n, \\, \, \; \:
    // Order matters: translate newlines first, then unescape other sequences.
    var v = value;
    v = v.replaceAll(r'\n', '\n');
    v = v.replaceAll(r'\,', ',');
    v = v.replaceAll(r'\;', ';');
    v = v.replaceAll(r'\:', ':');
    v = v.replaceAll(r'\\', r'\');
    return v;
  }

  static DateTime? _parseDate(String? raw) {
    if (raw == null) return null;
    try {
      if (raw.length == 8) {
        return DateTime.parse(
          '${raw.substring(0, 4)}-${raw.substring(4, 6)}-${raw.substring(6, 8)}',
        );
      }
      if (raw.contains('T')) {
        final d = raw.substring(0, 8);
        final rest = raw.substring(9);
        final t = rest.length >= 6
            ? rest.substring(0, 6)
            : rest.padRight(6, '0');
        final suffix = rest.length > 6 ? rest.substring(6) : '';
        final iso =
            '${d.substring(0, 4)}-${d.substring(4, 6)}-${d.substring(6, 8)}T'
            '${t.substring(0, 2)}:${t.substring(2, 4)}:${t.substring(4, 6)}$suffix';
        return _parseNevoboDateTime(iso);
      }
    } catch (_) {}
    return null;
  }

  /// Parse Nevobo wedstrijdtijd (`tijdstip` uit JSON of ICS `DTSTART`).
  ///
  /// - Met `Z` of offset: absolute tijd (UTC/offset).
  /// - Zonder timezone: bedoeld als Nederlandse lokale wedstrijdtijd (CET/CEST).
  static DateTime? parseMatchDateTime(String? raw) => _parseNevoboDateTime(raw);

  static DateTime? _parseDateTime(String? raw) => _parseNevoboDateTime(raw);

  static DateTime? _parseNevoboDateTime(String? raw) {
    if (raw == null) return null;
    final s = raw.trim();
    if (s.isEmpty) return null;
    try {
      if (RegExp(r'([Zz]|[+-]\d{2}:?\d{2})$').hasMatch(s)) {
        return DateTime.parse(s);
      }

      final naive = RegExp(
        r'^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2}))?$',
      ).firstMatch(s);
      if (naive != null) {
        return _dateTimeInNetherlandsLocal(
          year: int.parse(naive.group(1)!),
          month: int.parse(naive.group(2)!),
          day: int.parse(naive.group(3)!),
          hour: int.parse(naive.group(4)!),
          minute: int.parse(naive.group(5)!),
          second: int.parse(naive.group(6) ?? '0'),
        );
      }

      return DateTime.parse(s);
    } catch (_) {
      return null;
    }
  }

  static DateTime _dateTimeInNetherlandsLocal({
    required int year,
    required int month,
    required int day,
    required int hour,
    required int minute,
    required int second,
  }) {
    final offsetHours = _netherlandsUtcOffsetHours(year, month, day, hour);
    return DateTime.utc(
      year,
      month,
      day,
      hour - offsetHours,
      minute,
      second,
    ).toLocal();
  }

  /// EU DST-regels voor Nederland (CET +1, CEST +2).
  static int _netherlandsUtcOffsetHours(
    int year,
    int month,
    int day,
    int hour,
  ) {
    final instant = DateTime.utc(year, month, day, hour);
    final dstStart = _euDstTransitionUtc(year, 3);
    final dstEnd = _euDstTransitionUtc(year, 10);
    if (!instant.isBefore(dstStart) && instant.isBefore(dstEnd)) return 2;
    return 1;
  }

  static DateTime _euDstTransitionUtc(int year, int month) {
    var day = DateTime.utc(year, month + 1, 0).day;
    while (DateTime.utc(year, month, day).weekday != DateTime.sunday) {
      day--;
    }
    return DateTime.utc(year, month, day, 1);
  }

  static Future<NevoboTeam> _resolveTeam(NevoboTeam team) =>
      _teamsInFlight.putIfAbsent(
        team.code,
        () => _resolveTeamOnce(team).whenComplete(() {
          _teamsInFlight.remove(team.code);
        }),
      );

  static Future<NevoboTeam> _resolveTeamOnce(NevoboTeam team) async {
    final cached = _resolvedTeamByCode[team.code];
    if (cached != null) return cached;

    final candidates = _categoryCandidates(team.code, team.category);
    for (final category in candidates) {
      final teamPath =
          '/competitie/teams/${team.clubIdLower}/${category.toLowerCase()}/${team.number}';
      final probe = Uri.parse(
        'https://api.nevobo.nl/competitie/pouleindelingen?team=${Uri.encodeComponent(teamPath)}',
      );
      try {
        final res = await _client
            .get(probe)
            .timeout(const Duration(seconds: 8));
        if (res.statusCode == 200) {
          final resolved = NevoboTeam(
            code: team.code,
            category: category,
            number: team.number,
          );
          _resolvedTeamByCode[team.code] = resolved;
          return resolved;
        }
      } catch (_) {
        // keep trying
      }
    }

    _resolvedTeamByCode[team.code] = team;
    return team;
  }

  static List<String> _categoryCandidates(String code, String preferred) {
    final prefix = RegExp(r'^([A-Z]{2})').firstMatch(code)?.group(1) ?? '';

    final list = <String>[];
    switch (prefix) {
      case 'MR':
        // Recreanten/mix: probeer eerst specifieke recreanten-categorieën (Minerva XR1),
        // anders kan generiek 'mix' dames-mix/DM1 opleveren.
        list.addAll(const [
          'recreanten-mix',
          'recreanten',
          'mix-recreanten',
          'mix-recreatie',
          'mix-recreatief',
          'mix-senioren',
          'mix',
        ]);
        if (!list.contains(preferred)) list.add(preferred);
        break;
      default:
        list.add(preferred);
        break;
    }
    if (list.isEmpty) list.add(preferred);
    switch (prefix) {
      case 'JA':
        list.addAll(const [
          'jongens-a',
          'jongens-a-jeugd',
          'jongens-a-competitie',
        ]);
        break;
      case 'JC':
        list.addAll(const [
          'jongens-c',
          'jongens-c-jeugd',
          'jongens-c-1',
          'jongens-c-competitie',
        ]);
        break;
      case 'JD':
        list.addAll(const [
          'jongens-d',
          'jongens-d-jeugd',
          'jongens-d-competitie',
        ]);
        break;
      case 'MA':
        list.addAll(const [
          'meiden-a',
          'meiden-a-jeugd',
          'meiden-a-competitie',
        ]);
        break;
      case 'MC':
        list.addAll(const [
          'meiden-c',
          'meiden-c-jeugd',
          'meiden-c-competitie',
        ]);
        break;
      case 'MD':
        list.addAll(const [
          'meiden-d',
          'meiden-d-jeugd',
          'meiden-d-competitie',
        ]);
        break;
      default:
        break;
    }

    final seen = <String>{};
    final out = <String>[];
    for (final c in list) {
      final v = c.trim().toLowerCase();
      if (v.isEmpty) continue;
      if (seen.add(v)) out.add(v);
    }
    return out;
  }

  static List<dynamic>? _asList(dynamic decoded) {
    if (decoded is List) return decoded;
    if (decoded is Map && decoded['hydra:member'] is List) {
      return (decoded['hydra:member'] as List);
    }
    return null;
  }

  static List<String> _asStringList(dynamic value) {
    if (value is List) {
      return value
          .map((e) => e?.toString() ?? '')
          .where((s) => s.isNotEmpty)
          .toList();
    }
    return const [];
  }

  static List<int>? _asIntList(dynamic value) {
    if (value is List) {
      final out = <int>[];
      for (final v in value) {
        if (v is num) out.add(v.toInt());
        if (v is String) {
          final p = int.tryParse(v.trim());
          if (p != null) out.add(p);
        }
      }
      return out.isEmpty ? null : out;
    }
    return null;
  }

  static Future<String> _resolveIriName(String iri) =>
      _namesInFlight.putIfAbsent(
        iri,
        () => _resolveIriNameOnce(iri).whenComplete(() {
          _namesInFlight.remove(iri);
        }),
      );

  static Future<String> _resolveIriNameOnce(String iri) async {
    final cached = _iriNameCache[iri];
    if (cached != null) return cached;
    try {
      final url = iri.startsWith('http') ? iri : 'https://api.nevobo.nl$iri';
      final res = await _client
          .get(Uri.parse(url), headers: const {'Accept': 'application/json'})
          .timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) {
        _iriNameCache[iri] = iri;
        return iri;
      }
      final decoded = jsonDecode(utf8.decode(res.bodyBytes));
      String? name;
      if (decoded is Map) {
        final m = decoded.cast<String, dynamic>();
        name = _readString(m, const [
          'naam',
          'name',
          'teamNaam',
          'teamnaam',
          'omschrijving',
          'displayName',
        ]);
      } else if (decoded is List &&
          decoded.isNotEmpty &&
          decoded.first is Map) {
        final m = (decoded.first as Map).cast<String, dynamic>();
        name = _readString(m, const [
          'naam',
          'name',
          'teamNaam',
          'teamnaam',
          'omschrijving',
          'displayName',
        ]);
      }
      final v = (name == null || name.trim().isEmpty) ? iri : name.trim();
      _iriNameCache[iri] = v;
      return v;
    } catch (_) {
      _iriNameCache[iri] = iri;
      return iri;
    }
  }

  static Future<String?> _resolveSporthal(String iri) =>
      _venuesInFlight.putIfAbsent(
        iri,
        () => _resolveSporthalOnce(iri).whenComplete(() {
          _venuesInFlight.remove(iri);
        }),
      );

  static Future<String?> _resolveSporthalOnce(String iri) async {
    final cached = _sporthalCache[iri];
    if (cached != null) return cached.isEmpty ? null : cached;
    try {
      final url = iri.startsWith('http') ? iri : 'https://api.nevobo.nl$iri';
      final res = await _client
          .get(Uri.parse(url), headers: const {'Accept': 'application/json'})
          .timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) {
        _sporthalCache[iri] = '';
        return null;
      }
      final decoded = jsonDecode(utf8.decode(res.bodyBytes));

      Map<String, dynamic>? m;
      if (decoded is Map) m = decoded.cast<String, dynamic>();
      if (decoded is List && decoded.isNotEmpty && decoded.first is Map) {
        m = (decoded.first as Map).cast<String, dynamic>();
      }
      if (m == null) {
        _sporthalCache[iri] = '';
        return null;
      }

      final name = _readString(m, const ['naam', 'name', 'omschrijving']) ?? '';
      final plaats = _readString(m, const ['plaats', 'city']) ?? '';

      String? addr;
      final adres = m['adres'];
      if (adres is Map) {
        final a = adres.cast<String, dynamic>();
        final straat = _readString(a, const ['straat', 'street']) ?? '';
        final huisnr =
            _readString(a, const ['huisnummer', 'number', 'huisnr']) ?? '';
        final postcode = _readString(a, const ['postcode', 'zip']) ?? '';
        final p = _readString(a, const ['plaats', 'city']) ?? plaats;
        final parts = <String>[
          [straat, huisnr].where((x) => x.trim().isNotEmpty).join(' ').trim(),
          [postcode, p].where((x) => x.trim().isNotEmpty).join(' ').trim(),
        ].where((x) => x.trim().isNotEmpty).toList();
        addr = parts.isEmpty ? null : parts.join(', ');
      }

      final labelParts = <String>[
        name.trim(),
        (addr ?? '').trim(),
        (addr == null ? plaats.trim() : '').trim(),
      ].where((x) => x.isNotEmpty).toList();

      final label = labelParts.isEmpty ? '' : labelParts.join(', ');
      _sporthalCache[iri] = label;
      return label.isEmpty ? null : label;
    } catch (_) {
      _sporthalCache[iri] = '';
      return null;
    }
  }

  /// True if [standings] contain a row for this team.
  /// Match by team path (e.g. /competitie/teams/ckm0v2o/dames/1) or by name (Minerva + code).
  static bool _standingsContainTeam(
    List<NevoboStandingEntry> standings,
    String teamCode,
    String teamPath,
  ) {
    final normPath = teamPath.trim().toLowerCase().replaceAll(r'\', '/');
    final a = teamCode.trim().toUpperCase();

    for (final s in standings) {
      if (s.teamPath != null &&
          s.teamPath!.trim().toLowerCase().replaceAll(r'\', '/') == normPath) {
        return true;
      }
      final name = s.teamName.trim().toLowerCase();
      if (!name.contains('minerva')) continue;
      final extracted = extractCodeFromTeamName(s.teamName);
      if (extracted == null || extracted.isEmpty) continue;
      final b = extracted.trim().toUpperCase();
      if (a.startsWith('XR') &&
          b.startsWith('MR') &&
          a.substring(2) == b.substring(2)) {
        return true;
      }
      if (b.startsWith('XR') &&
          a.startsWith('MR') &&
          b.substring(2) == a.substring(2)) {
        return true;
      }
      if (a == b) return true;
    }
    return false;
  }

  static Future<List<NevoboStandingEntry>> fetchStandingsForTeam({
    required NevoboTeam team,
  }) {
    final key = team.code.trim().toUpperCase();
    return _cached(
      cache: _standingsCache,
      key: key,
      loader: () => _fetchStandingsWithOfflineFallback(team),
    );
  }

  static Future<List<NevoboStandingEntry>> _fetchStandingsWithOfflineFallback(
    NevoboTeam team,
  ) async {
    final cacheKey = 'nevobo_standings_${team.code.toUpperCase()}';
    try {
      final standings = await _fetchStandingsForTeam(team: team);
      await LocalDataCache.write(
        cacheKey,
        standings.map(_standingToJson).toList(),
      );
      return standings;
    } catch (error) {
      final cached = await LocalDataCache.read(cacheKey);
      if (cached is List) {
        final standings = cached
            .whereType<Map>()
            .map((row) => _standingFromJson(Map<String, dynamic>.from(row)))
            .toList();
        if (standings.isNotEmpty) return standings;
      }
      rethrow;
    }
  }

  static Future<List<NevoboStandingEntry>> _fetchStandingsForTeam({
    required NevoboTeam team,
  }) async {
    final candidates = _categoryCandidates(team.code, team.category);
    Exception? lastError;

    for (final category in candidates) {
      final probeTeam = NevoboTeam(
        code: team.code,
        category: category,
        number: team.number,
      );
      final teamPath = probeTeam.teamPath;

      try {
        final teamUri = Uri.parse(
          'https://api.nevobo.nl/competitie/pouleindelingen?team=${Uri.encodeComponent(teamPath)}',
        );
        final teamRes = await http.get(teamUri);
        if (teamRes.statusCode != 200) {
          lastError = Exception(
            'Team poule HTTP ${teamRes.statusCode} ($teamPath)',
          );
          continue;
        }

        final decodedTeam = jsonDecode(utf8.decode(teamRes.bodyBytes));
        final poulePath = _extractPoulePath(decodedTeam);
        if (poulePath == null || poulePath.isEmpty) {
          lastError = Exception(
            'Kon poule niet bepalen voor ${team.code} ($teamPath)',
          );
          continue;
        }

        final pouleUri = Uri.parse(
          'https://api.nevobo.nl/competitie/pouleindelingen?poule=${Uri.encodeComponent(poulePath)}',
        );
        final pouleRes = await http.get(pouleUri);
        if (pouleRes.statusCode != 200) {
          lastError = Exception('Poule HTTP ${pouleRes.statusCode}');
          continue;
        }

        final decodedPoule = jsonDecode(utf8.decode(pouleRes.bodyBytes));
        final rawStandings = _parseStandings(decodedPoule);
        final standings = await _resolveStandingNames(rawStandings);

        if (!_standingsContainTeam(standings, team.code, teamPath)) {
          lastError = Exception(
            'Poule bevat niet Minerva ${team.code} ($teamPath)',
          );
          continue;
        }

        _resolvedTeamByCode[team.code] = probeTeam;
        if (kDebugMode) {
          debugPrint(
            'Nevobo standings: ${team.code} -> ${standings.length} entries (category: $category)',
          );
        }
        return standings;
      } catch (e) {
        lastError = e is Exception ? e : Exception('$e');
      }
    }

    throw lastError ?? Exception('Kon standen niet laden voor ${team.code}');
  }

  /// Starts the network work needed by the Teams and Overview tabs early.
  /// Calls for the same team share one future, so preloading never duplicates a
  /// request that a widget has already started.
  static Future<void> preloadTeamData(Iterable<String> teamCodes) async {
    final teams = teamCodes
        .map((code) => teamFromCode(code))
        .whereType<NevoboTeam>()
        .toList();

    // Keep room for the club calendar. Standings load on demand.
    for (final team in teams) {
      try {
        await fetchMatchesForTeam(team: team);
      } catch (_) {
        // The selected team can retry when opened.
      }
    }
  }

  static Future<T> _cached<T>({
    required Map<String, _TimedFuture<T>> cache,
    required String key,
    required Future<T> Function() loader,
  }) {
    final now = DateTime.now();
    final existing = cache[key];
    if (existing != null &&
        now.difference(existing.startedAt) < _scheduleCacheTtl) {
      return existing.future;
    }

    late final Future<T> future;
    future = loader().catchError((Object error, StackTrace stackTrace) {
      if (identical(cache[key]?.future, future)) cache.remove(key);
      Error.throwWithStackTrace(error, stackTrace);
    });
    cache[key] = _TimedFuture(startedAt: now, future: future);
    return future;
  }

  // Calendar snapshots contain public fixture details only.
  static Map<String, dynamic> matchSnapshot(NevoboMatch match) => {
    'summary': match.summary,
    'start': match.start?.toIso8601String(),
    'location': match.location,
    'eindstand': match.eindstand,
    'volledige_uitslag': match.volledigeUitslag,
  };

  static NevoboMatch matchFromSnapshot(Map<String, dynamic> row) =>
      _matchFromJson(row);

  static Map<String, dynamic> _matchToJson(NevoboMatch match) => {
    'summary': match.summary,
    'start': match.start?.toIso8601String(),
    'end': match.end?.toIso8601String(),
    'location': match.location,
    'description': match.description,
    'eindstand': match.eindstand,
    'volledige_uitslag': match.volledigeUitslag,
    'status': match.status,
    'url_dwf': match.urlDwf,
  };

  static NevoboMatch _matchFromJson(Map<String, dynamic> row) => NevoboMatch(
    summary: (row['summary'] ?? 'Wedstrijd').toString(),
    start: DateTime.tryParse((row['start'] ?? '').toString()),
    end: DateTime.tryParse((row['end'] ?? '').toString()),
    location: row['location']?.toString(),
    description: row['description']?.toString(),
    eindstand: _asIntList(row['eindstand']),
    volledigeUitslag: row['volledige_uitslag']?.toString(),
    status: row['status']?.toString(),
    urlDwf: row['url_dwf']?.toString(),
  );

  static Map<String, dynamic> _standingToJson(NevoboStandingEntry standing) => {
    'position': standing.position,
    'team_name': standing.teamName,
    'team_path': standing.teamPath,
    'played': standing.played,
    'points': standing.points,
  };

  static NevoboStandingEntry _standingFromJson(Map<String, dynamic> row) =>
      NevoboStandingEntry(
        position: (row['position'] as num?)?.toInt() ?? 0,
        teamName: (row['team_name'] ?? '').toString(),
        teamPath: row['team_path']?.toString(),
        played: (row['played'] as num?)?.toInt() ?? 0,
        points: (row['points'] as num?)?.toInt() ?? 0,
      );

  static String? _extractPoulePath(dynamic decoded) {
    // The endpoint may return multiple entries (e.g. first half / second half).
    // We try to pick the most relevant one for "now" (or otherwise the latest).

    String? extractFromMap(Map<String, dynamic> m) {
      // Direct keys
      for (final k in const [
        'poule',
        'pouleUrl',
        'poule_path',
        'poulePath',
        'href',
      ]) {
        final v = m[k];
        if (v is String && v.startsWith('/competitie/poules/')) return v;
        if (v is String && v.contains('/competitie/poules/')) {
          final idx = v.indexOf('/competitie/poules/');
          return v.substring(idx);
        }
        if (v is Map) {
          final inner = v.cast<String, dynamic>();
          final url = inner['url'] ?? inner['href'] ?? inner['poule'];
          if (url is String && url.startsWith('/competitie/poules/')) {
            return url;
          }
        }
      }

      // Search any string value that looks like a poule path
      for (final entry in m.entries) {
        final v = entry.value;
        if (v is String && v.startsWith('/competitie/poules/')) return v;
      }

      return null;
    }

    DateTime? tryParseDate(dynamic v) {
      if (v == null) return null;
      if (v is DateTime) return v;
      final s = v.toString().trim();
      if (s.isEmpty) return null;
      return DateTime.tryParse(s);
    }

    int scoreCandidate(Map<String, dynamic> m, String poulePath) {
      final now = DateTime.now();
      final lowerText = m.values
          .whereType<Object?>()
          .map((e) => e?.toString().toLowerCase() ?? '')
          .join(' ');
      final lowerPoulePath = poulePath.toLowerCase();

      DateTime? start = tryParseDate(
        m['startDatum'] ??
            m['startdatum'] ??
            m['starts_at'] ??
            m['start'] ??
            m['beginDatum'] ??
            m['begin'] ??
            m['van'],
      );
      DateTime? end = tryParseDate(
        m['eindDatum'] ??
            m['einddatum'] ??
            m['ends_at'] ??
            m['end'] ??
            m['tot'] ??
            m['einde'] ??
            m['datumTot'],
      );

      // Prefer entries active "now"
      final startOk = start == null || !now.isBefore(start.toLocal());
      final endOk = end == null || !now.isAfter(end.toLocal());
      int score = 0;
      if (startOk && endOk) score += 1_000_000;

      // Prefer second half / later phases if the API includes such text (common in poule path).
      final looksSecondHalf =
          lowerPoulePath.contains('tweede-helft') ||
          lowerPoulePath.contains('2e-helft') ||
          lowerPoulePath.contains('voorjaar') ||
          lowerPoulePath.contains('fase-2') ||
          lowerText.contains('tweede-helft') ||
          lowerText.contains('2e-helft') ||
          lowerText.contains('voorjaar') ||
          lowerText.contains('fase 2');
      final looksFirstHalf =
          lowerPoulePath.contains('eerste-helft') ||
          lowerPoulePath.contains('najaars') ||
          lowerText.contains('eerste-helft') ||
          lowerText.contains('najaars');
      if (looksSecondHalf) score += 50_000;
      if (looksFirstHalf) score -= 10_000;

      // Prefer the most recent start date if multiple remain.
      final startEpoch = start?.toUtc().millisecondsSinceEpoch ?? 0;
      score += startEpoch ~/ 10_000; // keep it bounded-ish

      // Minor tie-breaker: longer/unique poule path tends to be newer in practice.
      score += poulePath.length;
      return score;
    }

    if (decoded is List) {
      final candidates = <Map<String, dynamic>>[];
      for (final item in decoded) {
        if (item is Map) candidates.add(item.cast<String, dynamic>());
      }
      if (candidates.isEmpty) return null;

      String? bestPath;
      int bestScore = -1;
      for (final m in candidates) {
        final path = extractFromMap(m);
        if (path == null || path.isEmpty) continue;
        final score = scoreCandidate(m, path);
        if (score > bestScore) {
          bestScore = score;
          bestPath = path;
        }
      }
      if (kDebugMode && candidates.length > 1) {
        final allPaths = candidates
            .map((m) => extractFromMap(m))
            .whereType<String>()
            .where((p) => p.isNotEmpty)
            .toList();
        if (allPaths.isNotEmpty) {
          debugPrint(
            'Nevobo poule candidates: ${allPaths.join(' | ')} -> selected: $bestPath',
          );
        }
      }
      if (bestPath != null) return bestPath;

      // Fallback: try first map if nothing scored.
      return extractFromMap(candidates.first);
    }

    if (decoded is Map) {
      return extractFromMap(decoded.cast<String, dynamic>());
    }

    return null;
  }

  static List<NevoboStandingEntry> _parseStandings(dynamic decoded) {
    if (decoded is! List) return const [];
    final list = decoded.cast<dynamic>();
    final result = <NevoboStandingEntry>[];
    for (final item in list) {
      if (item is! Map) continue;
      final m = item.cast<String, dynamic>();

      final pos =
          _readInt(m, const ['positie', 'plaats', 'rank', 'position']) ?? 0;
      final played =
          _readInt(m, const ['gespeeld', 'wedstrijden', 'played']) ?? 0;
      final points = _readInt(m, const ['punten', 'point', 'points']) ?? 0;

      final teamPath = _extractTeamPath(m);
      String teamName =
          _readString(m, const ['teamNaam', 'teamnaam', 'naam', 'name']) ?? '';
      // Some APIs store the team as a nested object with a name.
      if (teamName.isEmpty && m['team'] is Map) {
        final t = (m['team'] as Map).cast<String, dynamic>();
        teamName =
            _readString(t, const ['naam', 'name', 'teamNaam', 'teamnaam']) ??
            '';
      }
      // Or as a URL/path string.
      if (teamName.isEmpty && m['team'] is String) {
        teamName = (m['team'] as String);
      }

      result.add(
        NevoboStandingEntry(
          position: pos,
          teamName: teamName.isEmpty ? '-' : teamName,
          teamPath: teamPath,
          played: played,
          points: points,
        ),
      );
    }

    // Keep a stable ordering
    result.sort((a, b) {
      if (a.position == 0 && b.position == 0) return 0;
      if (a.position == 0) return 1;
      if (b.position == 0) return -1;
      return a.position.compareTo(b.position);
    });
    return result;
  }

  static String? _extractTeamPath(Map<String, dynamic> m) {
    // Direct string
    for (final k in const ['team', 'teamUrl', 'team_url', 'href', 'url']) {
      final v = m[k];
      if (v is String && v.startsWith('/competitie/teams/')) return v;
      if (v is Map) {
        final inner = v.cast<String, dynamic>();
        final url = inner['url'] ?? inner['href'] ?? inner['team'];
        if (url is String && url.startsWith('/competitie/teams/')) return url;
      }
    }
    // Search any value that looks like a team path
    for (final entry in m.entries) {
      final v = entry.value;
      if (v is String && v.startsWith('/competitie/teams/')) return v;
    }
    return null;
  }

  static Future<List<NevoboStandingEntry>> _resolveStandingNames(
    List<NevoboStandingEntry> entries,
  ) async {
    final paths = <String>{};
    for (final e in entries) {
      final p = e.teamPath;
      if (p == null || p.isEmpty) continue;
      // If the visible "name" is still a path, we must resolve it.
      if (e.teamName.startsWith('/competitie/teams/')) {
        paths.add(p);
      }
    }
    if (paths.isEmpty) return entries;

    for (final p in paths) {
      await _resolveTeamName(p);
    }

    return entries.map((e) {
      final p = e.teamPath;
      if (p == null) return e;
      final resolved = _teamNameCacheByPath[p];
      if (resolved == null || resolved.trim().isEmpty) return e;
      if (!e.teamName.startsWith('/competitie/teams/')) return e;
      return NevoboStandingEntry(
        position: e.position,
        teamName: resolved,
        teamPath: e.teamPath,
        played: e.played,
        points: e.points,
      );
    }).toList();
  }

  static Future<void> _resolveTeamName(String teamPath) async {
    if (_teamNameCacheByPath.containsKey(teamPath)) return;
    try {
      final uri = Uri.parse('https://api.nevobo.nl$teamPath');
      final res = await http.get(uri);
      if (res.statusCode != 200) {
        _teamNameCacheByPath[teamPath] = teamPath;
        return;
      }
      final decoded = jsonDecode(utf8.decode(res.bodyBytes));
      String? name;

      if (decoded is Map) {
        final m = decoded.cast<String, dynamic>();
        name = _readString(m, const [
          'naam',
          'name',
          'teamNaam',
          'teamnaam',
          'omschrijving',
        ]);
      } else if (decoded is List &&
          decoded.isNotEmpty &&
          decoded.first is Map) {
        final m = (decoded.first as Map).cast<String, dynamic>();
        name = _readString(m, const [
          'naam',
          'name',
          'teamNaam',
          'teamnaam',
          'omschrijving',
        ]);
      }

      _teamNameCacheByPath[teamPath] = (name == null || name.trim().isEmpty)
          ? teamPath
          : name;
    } catch (_) {
      _teamNameCacheByPath[teamPath] = teamPath;
    }
  }

  static int? _readInt(Map<String, dynamic> m, List<String> keys) {
    for (final k in keys) {
      final v = m[k];
      if (v is int) return v;
      if (v is num) return v.toInt();
      if (v is String) {
        final p = int.tryParse(v.trim());
        if (p != null) return p;
      }
    }
    return null;
  }

  static String? _readString(Map<String, dynamic> m, List<String> keys) {
    for (final k in keys) {
      final v = m[k];
      if (v is String) return v;
    }
    return null;
  }
}
