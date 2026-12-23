import '../../utils/dutch_weekday.dart';
import 'package:flutter/material.dart';
import 'package:minerva_app/ui/notifications/notification_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:minerva_app/ui/app_colors.dart';
import 'package:minerva_app/ui/app_user_context.dart';
import 'package:minerva_app/ui/committees/committee_normalization.dart';
import 'package:minerva_app/ui/components/app_filter_chip.dart';
import 'package:minerva_app/ui/components/glass_card.dart';
import 'package:minerva_app/ui/components/team_code_badge.dart';
import 'package:minerva_app/ui/components/top_message.dart';
import 'package:minerva_app/ui/bestuur/committee_profile_candidates.dart';
import 'package:minerva_app/ui/display_name_overrides.dart'
    show applyDisplayNameOverrides, unknownUserName;
import 'package:minerva_app/ui/commissies/commissies_tab.dart'
    show CommitteeAgendaRsvpsView;
import 'package:minerva_app/ui/notifications/notification_service.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/match_travel.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/nevobo_api.dart';

class BestuurTab extends StatefulWidget {
  const BestuurTab({super.key});

  @override
  State<BestuurTab> createState() => _BestuurTabState();
}

class _BestuurTabState extends State<BestuurTab>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 4, vsync: this);
    _tabController.addListener(_onTabChanged);
  }

  @override
  void dispose() {
    _tabController.removeListener(_onTabChanged);
    _tabController.dispose();
    super.dispose();
  }

  void _onTabChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final ctx = AppUserContext.of(context);
    final allowed = ctx.canManageBestuur;

    if (!allowed) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(16),
          child: Text(
            'Dit tabblad is alleen zichtbaar voor het bestuur.',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.textSecondary),
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        top: false,
        bottom: false,
        child: Column(
          children: [
            Padding(
              padding: AppColors.tabContentPadding,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children:
                      const [
                        'Commissies',
                        'Trainingen',
                        'Wedstrijden',
                        'Aanmeldingen',
                      ].indexed.map((entry) {
                        final index = entry.$1;
                        return Padding(
                          padding: EdgeInsets.only(left: index == 0 ? 0 : 8),
                          child: AppFilterChip(
                            label: entry.$2,
                            selected: _tabController.index == index,
                            onSelected: (_) => _tabController.animateTo(index),
                          ),
                        );
                      }).toList(),
                ),
              ),
            ),
            Expanded(
              child: IndexedStack(
                index: _tabController.index,
                children: const [
                  _BestuurCommissiesView(),
                  _BestuurTrainingenView(),
                  _BestuurWedstrijdenView(),
                  CommitteeAgendaRsvpsView(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/* ===================== Trainingen (bestuur) ===================== */

class _BestuurTrainingenView extends StatefulWidget {
  const _BestuurTrainingenView();

  @override
  State<_BestuurTrainingenView> createState() => _BestuurTrainingenViewState();
}

class _BestuurTrainingenViewState extends State<_BestuurTrainingenView> {
  final SupabaseClient _client = Supabase.instance.client;

  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _sessions = const [];
  Map<int, String> _teamNameById = const {};
  DateTime? _fromDateLocal;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<Map<int, String>> _loadTeamNames(List<int> teamIds) async {
    if (teamIds.isEmpty) return {};

    const candidates = <String>[
      'team_name',
      'name',
      'short_name',
      'code',
      'team_code',
      'abbreviation',
    ];
    const idFields = <String>['team_id', 'id'];

    for (final idField in idFields) {
      for (final nameField in candidates) {
        try {
          final res = await _client
              .from('teams')
              .select('$idField, $nameField')
              .inFilter(idField, teamIds);
          final rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
          final map = <int, String>{};
          for (final r in rows) {
            final id = (r[idField] as num?)?.toInt();
            if (id == null) continue;
            final name = (r[nameField] ?? '').toString().trim();
            map[id] = name;
          }
          final hasAny = map.values.any((v) => v.trim().isNotEmpty);
          if (hasAny) return map;
        } catch (_) {
          // try next
        }
      }
    }
    return {};
  }

  DateTime? _parseDate(dynamic v) {
    if (v == null) return null;
    if (v is DateTime) return v;
    return DateTime.tryParse(v.toString());
  }

  String _formatRange(DateTime? start, DateTime? end) {
    if (start == null) return '-';
    final s = start.toLocal();
    final e = (end ?? start.add(const Duration(hours: 2))).toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    final date = '${dutchWeekday(s)} ${two(s.day)}-${two(s.month)}-${s.year}';
    final st = '${two(s.hour)}:${two(s.minute)}';
    final et = '${two(e.hour)}:${two(e.minute)}';
    return '$date $st – $et';
  }

  String _formatDate(DateTime dt) {
    final d = dt.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${dutchWeekday(d)} ${two(d.day)}-${two(d.month)}-${d.year}';
  }

  DateTime _startOfDayLocal(DateTime dt) {
    final d = dt.toLocal();
    return DateTime(d.year, d.month, d.day);
  }

  Future<void> _pickFromDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      locale: const Locale('nl', 'NL'),
      initialDate: _fromDateLocal ?? now,
      firstDate: DateTime(now.year - 2, 1, 1),
      lastDate: DateTime(now.year + 5, 12, 31),
      helpText: 'Filter: vanaf datum',
    );
    if (picked == null) return;
    setState(() => _fromDateLocal = picked);
    await _load(); // only now "bring trainings forward" by filtering
  }

  Future<void> _clearFromDate() async {
    setState(() => _fromDateLocal = null);
    await _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final query = _client
          .from('sessions')
          .select(
            'session_id, team_id, session_type, title, start_datetime, start_timestamp, end_timestamp, location, is_cancelled',
          )
          .eq('session_type', 'training');

      // When a date is chosen, bring trainings from that date forward (filter).
      // If not chosen, show all trainings (bounded for performance).
      final List<dynamic> res;
      if (_fromDateLocal != null) {
        final fromLocal = _startOfDayLocal(_fromDateLocal!);
        res = await query
            .gte('start_datetime', fromLocal.toUtc().toIso8601String())
            .order('start_datetime', ascending: true);
      } else {
        res = await query.order('start_datetime', ascending: true).limit(500);
      }

      final rows = res.cast<Map<String, dynamic>>();
      if (_fromDateLocal == null) {
        // Sorteer: eerst volgende datum bovenaan, verst onderaan.
        rows.sort((a, b) {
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
          final aFuture = startA.isAfter(now);
          final bFuture = startB.isAfter(now);
          if (aFuture && !bFuture) return -1;
          if (!aFuture && bFuture) return 1;
          if (aFuture && bFuture) return startA.compareTo(startB);
          return startB.compareTo(startA);
        });
      }
      final teamIds =
          rows
              .map((r) => (r['team_id'] as num?)?.toInt())
              .whereType<int>()
              .toSet()
              .toList()
            ..sort();

      final teamNames = await _loadTeamNames(teamIds);

      if (!mounted) return;
      setState(() {
        _sessions = rows;
        _teamNameById = teamNames;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _setCancelled({
    required int sessionId,
    required bool cancelled,
    required String trainingLabel,
    int? teamId,
  }) async {
    try {
      await _client
          .from('sessions')
          .update({'is_cancelled': cancelled})
          .eq('session_id', sessionId);
      if (cancelled && teamId != null) {
        await NotificationService.sendTeamUpdate(
          title: 'Training geannuleerd',
          body: 'Training geannuleerd: $trainingLabel',
          teamId: teamId,
          dedupeKey: 'training-cancelled:$sessionId',
          cooldownSeconds: 300,
        );
      }
      if (!mounted) return;
      await _load();
      if (!mounted) return;
      showTopMessage(
        context,
        cancelled ? 'Training geannuleerd.' : 'Training weer actief.',
      );
    } catch (e) {
      if (!mounted) return;
      showTopMessage(context, 'Kon training niet aanpassen: $e', isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      color: AppColors.primary,
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(12),
        children: [
          GlassCard(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Trainingen beheren',
                  style: TextStyle(
                    color: AppColors.onBackground,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Annuleer trainingen (vakantie/feestdagen) en filter op datum.',
                  style: TextStyle(color: AppColors.textSecondary),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _pickFromDate,
                        icon: const Icon(Icons.calendar_today, size: 18),
                        label: Text(
                          _fromDateLocal == null
                              ? 'Filter: kies datum'
                              : 'Vanaf ${_formatDate(_fromDateLocal!)}',
                        ),
                      ),
                    ),
                    if (_fromDateLocal != null) ...[
                      const SizedBox(width: 10),
                      IconButton(
                        tooltip: 'Filter wissen',
                        onPressed: _clearFromDate,
                        icon: const Icon(Icons.close),
                        color: AppColors.textSecondary,
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          if (_loading)
            const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: CircularProgressIndicator(color: AppColors.primary),
              ),
            )
          else if (_error != null)
            Text(_error!, style: const TextStyle(color: AppColors.error))
          else ...[
            Builder(
              builder: (context) {
                final now = DateTime.now();
                final visible = _sessions.where((s) {
                  final start = _parseDate(
                    s['start_datetime'] ?? s['start_timestamp'],
                  );
                  final end = _parseDate(s['end_timestamp']);
                  final einde = end ?? start?.add(const Duration(hours: 2));
                  return einde != null && einde.isAfter(now);
                }).toList();
                if (visible.isEmpty) {
                  return Text(
                    _fromDateLocal == null
                        ? 'Geen trainingen gevonden.'
                        : 'Geen trainingen gevonden vanaf ${_formatDate(_fromDateLocal!)}.',
                    style: const TextStyle(color: AppColors.textSecondary),
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: visible.map((s) {
                    final id = (s['session_id'] as num).toInt();
                    final teamId = (s['team_id'] as num?)?.toInt();
                    final teamLabel = teamId == null
                        ? 'Team'
                        : (_teamNameById[teamId]?.trim().isNotEmpty == true
                              ? NevoboApi.displayTeamName(
                                  _teamNameById[teamId]!.trim(),
                                )
                              : '(naam ontbreekt)');
                    final title = NevoboApi.displayTeamName(
                      (s['title'] ?? 'Training').toString().trim(),
                    );
                    final loc = (s['location'] ?? '').toString().trim();
                    final start = _parseDate(
                      s['start_datetime'] ?? s['start_timestamp'],
                    );
                    final end = _parseDate(s['end_timestamp']);
                    final cancelled = s['is_cancelled'] == true;

                    return GlassCard(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  teamLabel,
                                  style: const TextStyle(
                                    color: AppColors.onBackground,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                              ),
                              if (cancelled)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 6,
                                  ),
                                  decoration: BoxDecoration(
                                    color: AppColors.error.withValues(
                                      alpha: 0.14,
                                    ),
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
                          const SizedBox(height: 6),
                          Text(
                            title,
                            style: TextStyle(
                              color: AppColors.onBackground,
                              fontWeight: FontWeight.w800,
                              decoration: cancelled
                                  ? TextDecoration.lineThrough
                                  : TextDecoration.none,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            _formatRange(start, end),
                            style: TextStyle(
                              color: AppColors.textSecondary,
                              decoration: cancelled
                                  ? TextDecoration.lineThrough
                                  : TextDecoration.none,
                            ),
                          ),
                          if (loc.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(
                              loc,
                              style: TextStyle(
                                color: AppColors.textSecondary,
                                decoration: cancelled
                                    ? TextDecoration.lineThrough
                                    : TextDecoration.none,
                              ),
                            ),
                          ],
                          if (AppUserContext.of(context).canManageBestuur) ...[
                            const SizedBox(height: 10),
                            Wrap(
                              spacing: 10,
                              runSpacing: 10,
                              children: [
                                ElevatedButton.icon(
                                  onPressed: () => _setCancelled(
                                    sessionId: id,
                                    cancelled: !cancelled,
                                    trainingLabel: '$teamLabel - $title',
                                    teamId: teamId,
                                  ),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: cancelled
                                        ? AppColors.card
                                        : AppColors.error,
                                    foregroundColor: cancelled
                                        ? AppColors.onBackground
                                        : Colors.white,
                                    side: cancelled
                                        ? BorderSide(
                                            color: AppColors.primary.withValues(
                                              alpha: 0.35,
                                            ),
                                          )
                                        : BorderSide.none,
                                  ),
                                  icon: Icon(
                                    cancelled ? Icons.undo : Icons.event_busy,
                                  ),
                                  label: Text(
                                    cancelled ? 'Herstellen' : 'Annuleren',
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    );
                  }).toList(),
                );
              },
            ),
          ],
        ],
      ),
    );
  }
}

/* ===================== Wedstrijden (bestuur) ===================== */

class _BestuurWedstrijdenView extends StatefulWidget {
  const _BestuurWedstrijdenView();

  @override
  State<_BestuurWedstrijdenView> createState() =>
      _BestuurWedstrijdenViewState();
}

class _BestuurWedstrijdenViewState extends State<_BestuurWedstrijdenView> {
  final SupabaseClient _client = Supabase.instance.client;

  bool _loadingTeams = true;
  String? _error;
  List<NevoboTeam> _teams = const [];
  final Map<String, int> _teamIdByCode = {};

  String? _expandedTeamCode;
  final Map<String, bool> _loadingMatchesByTeam = {};
  final Map<String, String> _errorByTeam = {};
  final Map<String, List<NevoboMatch>> _matchesByTeam = {};

  // match_key -> is_cancelled
  final Map<String, bool> _cancelledByMatchKey = {};
  final Map<String, String?> _reasonByMatchKey = {};

  @override
  void initState() {
    super.initState();
    _loadTeams();
  }

  String _formatDateTime(DateTime dt) {
    final d = dt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${dutchWeekday(d)} ${two(d.day)}-${two(d.month)}-${d.year} ${two(d.hour)}:${two(d.minute)}';
  }

  String _matchKey({required String teamCode, required DateTime start}) {
    return 'nevobo_match:${teamCode.trim().toUpperCase()}:${start.toUtc().toIso8601String()}';
  }

  Future<void> _loadTeams() async {
    setState(() {
      _loadingTeams = true;
      _error = null;
    });
    try {
      // Alle teams uit de tabel (zelfde bron als TC/Standen), inclusief training-only.
      final withIds = await NevoboApi.loadTeamsFromSupabaseWithIds(
        client: _client,
        excludeTrainingOnly: false,
      );
      if (!mounted) return;
      final teamIdByCode = <String, int>{};
      for (final e in withIds) {
        final id = e.teamId;
        if (id != null) {
          teamIdByCode[e.team.code.trim().toUpperCase()] = id;
        }
      }
      setState(() {
        _teams = withIds.map((e) => e.team).toList();
        _teamIdByCode
          ..clear()
          ..addAll(teamIdByCode);
        _loadingTeams = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loadingTeams = false;
      });
    }
  }

  Future<void> _ensureMatchesLoaded(NevoboTeam team) async {
    final code = team.code;
    if (_matchesByTeam.containsKey(code)) return;
    if (_loadingMatchesByTeam[code] == true) return;
    setState(() {
      _loadingMatchesByTeam[code] = true;
      _errorByTeam.remove(code);
    });
    try {
      final matches = await NevoboApi.fetchMatchesForTeamViaCompetitionApi(
        team: team,
      );
      final upcoming = matches.where((m) {
        final start = m.start;
        if (start == null) return false;
        return start.isAfter(DateTime.now().subtract(const Duration(hours: 2)));
      }).toList();

      // Load cancellation state for these matches (best-effort).
      await _loadCancellations(upcoming, teamCode: code);

      if (!mounted) return;
      setState(() {
        _matchesByTeam[code] = upcoming;
        _loadingMatchesByTeam[code] = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorByTeam[code] = e.toString();
        _loadingMatchesByTeam[code] = false;
      });
    }
  }

  Future<void> _loadCancellations(
    List<NevoboMatch> matches, {
    required String teamCode,
  }) async {
    final keys = <String>[];
    for (final m in matches) {
      final start = m.start;
      if (start == null) continue;
      keys.add(_matchKey(teamCode: teamCode, start: start));
    }
    if (keys.isEmpty) return;

    try {
      final res = await _client
          .from('match_cancellations')
          .select('match_key, is_cancelled, reason')
          .inFilter('match_key', keys);
      final rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
      for (final r in rows) {
        final k = (r['match_key'] ?? '').toString();
        if (k.isEmpty) continue;
        _cancelledByMatchKey[k] = r['is_cancelled'] == true;
        final reason = (r['reason'] ?? '').toString().trim();
        _reasonByMatchKey[k] = reason.isEmpty ? null : reason;
      }
    } catch (_) {
      // Table missing or RLS: ignore (best-effort).
    }
  }

  Future<void> _setMatchCancelled({
    required NevoboTeam team,
    required NevoboMatch match,
    required bool cancelled,
  }) async {
    final start = match.start;
    if (start == null) return;
    final key = _matchKey(teamCode: team.code, start: start);

    String? reason = _reasonByMatchKey[key];
    if (cancelled) {
      final input = await showDialog<String>(
        context: context,
        builder: (context) {
          final c = TextEditingController(text: reason ?? '');
          return AlertDialog(
            title: const Text('Wedstrijd annuleren'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Reden (optioneel)',
                  style: TextStyle(color: AppColors.textSecondary),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: c,
                  decoration: const InputDecoration(
                    hintText: 'bijv. vakantie / onvoldoende spelers',
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(null),
                child: const Text('Annuleren'),
              ),
              ElevatedButton(
                onPressed: () => Navigator.of(context).pop(c.text.trim()),
                child: const Text('Opslaan'),
              ),
            ],
          );
        },
      );
      if (!mounted) return;
      if (input == null) return; // cancelled dialog
      reason = input.isEmpty ? null : input;
    } else {
      reason = null;
    }

    try {
      await _client.from('match_cancellations').upsert({
        'match_key': key,
        'team_code': team.code,
        'starts_at': start.toUtc().toIso8601String(),
        'summary': match.summary,
        'location': (match.location ?? '').trim(),
        'is_cancelled': cancelled,
        'reason': reason,
        'updated_by': _client.auth.currentUser?.id,
      }, onConflict: 'match_key');
      if (cancelled) {
        final matchName = NevoboApi.displayTeamName(match.summary);
        final pushBody = reason != null && reason.trim().isNotEmpty
            ? 'Wedstrijd geannuleerd: $matchName\nReden: ${reason.trim()}'
            : matchName;
        final teamId = _teamIdByCode[team.code.trim().toUpperCase()];
        if (teamId != null) {
          await NotificationService.sendTeamUpdate(
            title: 'Wedstrijd geannuleerd',
            body: pushBody,
            teamId: teamId,
            category: NotificationCategory.matchChanges,
            dedupeKey: 'match-cancelled:$key',
            cooldownSeconds: 300,
          );
        } else {
          debugPrint(
            'Bestuur: geen teamId gevonden voor wedstrijdpush teamCode=${team.code}',
          );
          await NotificationService.sendTeamUpdateByNevoboCode(
            title: 'Wedstrijd geannuleerd',
            body: pushBody,
            teamCode: team.code,
            category: NotificationCategory.matchChanges,
            dedupeKey: 'match-cancelled:$key',
            cooldownSeconds: 300,
          );
        }
      }

      if (!mounted) return;
      setState(() {
        _cancelledByMatchKey[key] = cancelled;
        _reasonByMatchKey[key] = reason;
      });
      showTopMessage(
        context,
        cancelled ? 'Wedstrijd geannuleerd.' : 'Annulering verwijderd.',
      );
    } on PostgrestException catch (e) {
      if (!mounted) return;
      // Helpful hint when the table isn't installed.
      if (e.code == '42P01' ||
          e.message.toLowerCase().contains('does not exist')) {
        showTopMessage(
          context,
          'Tabel `match_cancellations` ontbreekt in Supabase. Voeg hem toe via SQL (zie supabase/).',
          isError: true,
        );
        return;
      }
      showTopMessage(context, 'Kon niet opslaan: $e', isError: true);
    } catch (e) {
      if (!mounted) return;
      showTopMessage(context, 'Kon niet opslaan: $e', isError: true);
    }
  }

  void _toggleExpanded(String code) {
    setState(() {
      _expandedTeamCode = (_expandedTeamCode == code) ? null : code;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_loadingTeams && _teams.isEmpty) {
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

    return RefreshIndicator(
      color: AppColors.primary,
      onRefresh: _loadTeams,
      child: ListView.separated(
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 24),
        itemCount: _teams.length + 1,
        separatorBuilder: (_, _) => const SizedBox.shrink(),
        itemBuilder: (context, i) {
          if (i == 0) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Kies een team',
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                    color: AppColors.onBackground,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 12),
                Divider(
                  height: 1,
                  color: AppColors.darkBlue.withValues(alpha: 0.12),
                ),
              ],
            );
          }

          final team = _teams[i - 1];
          final expanded = _expandedTeamCode == team.code;
          final loadingMatches = _loadingMatchesByTeam[team.code] == true;
          final matches = _matchesByTeam[team.code] ?? const [];
          final err = _errorByTeam[team.code];

          final code = NevoboApi.displayTeamCode(team.code);
          return DecoratedBox(
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: AppColors.darkBlue.withValues(alpha: 0.12),
                ),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                InkWell(
                  onTap: () {
                    _toggleExpanded(team.code);
                    if (!expanded) {
                      // ignore: unawaited_futures
                      _ensureMatchesLoaded(team);
                    }
                  },
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 68),
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Row(
                      children: [
                        TeamCodeBadge(code: code),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Minerva $code',
                                style: const TextStyle(
                                  color: AppColors.onBackground,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 3),
                              const Text(
                                'Wedstrijden beheren',
                                style: TextStyle(
                                  color: AppColors.textSecondary,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (expanded && loadingMatches)
                          const SizedBox(
                            height: 16,
                            width: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: AppColors.primary,
                            ),
                          )
                        else
                          Icon(
                            expanded ? Icons.expand_less : Icons.chevron_right,
                            size: 20,
                            color: AppColors.textSecondary,
                          ),
                      ],
                    ),
                  ),
                ),
                if (!expanded)
                  const SizedBox.shrink()
                else ...[
                  const SizedBox(height: 4),
                  if (err != null)
                    Text(err, style: const TextStyle(color: AppColors.error))
                  else if (matches.isEmpty && !loadingMatches)
                    const Text(
                      'Geen aankomende wedstrijden gevonden.',
                      style: TextStyle(color: AppColors.textSecondary),
                    )
                  else
                    ...matches.take(10).map((m) {
                      final start = m.start;
                      if (start == null) return const SizedBox.shrink();
                      final key = _matchKey(teamCode: team.code, start: start);
                      final cancelled = _cancelledByMatchKey[key] == true;
                      final reason = _reasonByMatchKey[key];
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: GlassCard(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      _formatDateTime(start),
                                      style: const TextStyle(
                                        color: AppColors.textSecondary,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                  ),
                                  if (cancelled)
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 6,
                                      ),
                                      decoration: BoxDecoration(
                                        color: AppColors.error.withValues(
                                          alpha: 0.14,
                                        ),
                                        borderRadius: BorderRadius.circular(
                                          999,
                                        ),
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
                              const SizedBox(height: 2),
                              Text(
                                NevoboApi.displayTeamName(m.summary),
                                style: TextStyle(
                                  color: AppColors.onBackground,
                                  fontWeight: FontWeight.w800,
                                  decoration: cancelled
                                      ? TextDecoration.lineThrough
                                      : TextDecoration.none,
                                ),
                              ),
                              if ((m.location ?? '').trim().isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(
                                  (m.location ?? '').trim(),
                                  style: TextStyle(
                                    color: AppColors.textSecondary,
                                    decoration: cancelled
                                        ? TextDecoration.lineThrough
                                        : TextDecoration.none,
                                  ),
                                ),
                                MatchTravelRow(
                                  location: m.location,
                                  textDecoration: cancelled
                                      ? TextDecoration.lineThrough
                                      : null,
                                ),
                              ],
                              if (cancelled &&
                                  reason != null &&
                                  reason.trim().isNotEmpty) ...[
                                const SizedBox(height: 8),
                                Text(
                                  'Reden: $reason',
                                  style: const TextStyle(
                                    color: AppColors.textSecondary,
                                  ),
                                ),
                              ],
                              if (AppUserContext.of(
                                context,
                              ).canManageBestuur) ...[
                                const SizedBox(height: 10),
                                ElevatedButton.icon(
                                  onPressed: () => _setMatchCancelled(
                                    team: team,
                                    match: m,
                                    cancelled: !cancelled,
                                  ),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: cancelled
                                        ? AppColors.card
                                        : AppColors.error,
                                    foregroundColor: cancelled
                                        ? AppColors.onBackground
                                        : Colors.white,
                                    side: cancelled
                                        ? BorderSide(
                                            color: AppColors.primary.withValues(
                                              alpha: 0.35,
                                            ),
                                          )
                                        : BorderSide.none,
                                  ),
                                  icon: Icon(
                                    cancelled ? Icons.undo : Icons.event_busy,
                                  ),
                                  label: Text(
                                    cancelled ? 'Herstellen' : 'Annuleren',
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      );
                    }),
                  const SizedBox(height: 4),
                ],
              ],
            ),
          );
        },
      ),
    );
  }
}

/* ===================== Commissies (bestuur) ===================== */

class _BestuurCommissiesView extends StatefulWidget {
  const _BestuurCommissiesView();

  @override
  State<_BestuurCommissiesView> createState() => _BestuurCommissiesViewState();
}

class _BestuurCommissiesViewState extends State<_BestuurCommissiesView> {
  final SupabaseClient _client = Supabase.instance.client;

  bool _loadingCommittees = true;
  String? _committeeError;

  final List<String> _committees = [];
  final Map<String, List<_CommitteeMember>> _membersByCommittee = {};
  final Map<String, _CommitteeContactSettings> _committeeContactSettings = {};

  List<CommitteeProfileCandidate> _allProfiles = const [];
  bool _loadingProfiles = false;
  bool _savingOrder = false;

  @override
  void initState() {
    super.initState();
    _loadCommittees();
    _loadAllProfilesForManagement();
  }

  String _committeeLabel(String value) {
    switch (value) {
      case 'bestuur':
        return 'Bestuur';
      case 'technische-commissie':
        return 'Technische commissie';
      case 'communicatie':
        return 'Communicatie commissie';
      case 'wedstrijdzaken':
        return 'Wedstrijdzaken';
      case 'evenementen':
        return 'Evenementen commissie';
      case 'jeugdcommissie':
        return 'Jeugdcommissie';
      case 'scheidsrechters-tellers':
        return 'Scheidsrechters/Tellers';
      case 'vrijwilligers':
        return 'Vrijwilligers';
      default:
        return value
            .replaceAll('-', ' ')
            .split(' ')
            .where((part) => part.isNotEmpty)
            .map((part) => '${part[0].toUpperCase()}${part.substring(1)}')
            .join(' ');
    }
  }

  bool _isMissingColumnError(PostgrestException e) {
    final msg = e.message.toLowerCase();
    return e.code == 'PGRST204' ||
        (msg.contains('column') && msg.contains('could not find'));
  }

  List<String> _parseEmails(dynamic raw) {
    if (raw == null) return const [];
    final out = <String>{};
    if (raw is List) {
      for (final item in raw) {
        final value = item.toString().trim();
        if (value.contains('@')) out.add(value);
      }
      return out.toList();
    }
    final text = raw.toString();
    for (final chunk in text.split(RegExp(r'[,;\n]'))) {
      final value = chunk.trim();
      if (value.contains('@')) out.add(value);
    }
    return out.toList();
  }

  bool _parseShowInContact(dynamic raw) {
    if (raw is bool) return raw;
    if (raw == null) return true;
    final value = raw.toString().trim().toLowerCase();
    if (value.isEmpty) return true;
    return value == 'true' || value == '1' || value == 'yes' || value == 'ja';
  }

  int? _parseSortOrder(dynamic raw) {
    if (raw == null) return null;
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    return int.tryParse(raw.toString().trim());
  }

  Future<Map<String, _CommitteeContactSettings>>
  _loadCommitteeContactSettings() async {
    List<Map<String, dynamic>> rows = const [];
    for (final select in const [
      'committee_key, display_name, show_in_contact, contact_emails, sort_order',
      'committee_key, display_name, show_in_contact, sort_order',
      'committee_key, display_name, sort_order',
      'committee_key, show_in_contact, contact_emails, sort_order',
      'committee_key, show_in_contact, sort_order',
      'committee_key, sort_order',
      'committee_key',
    ]) {
      try {
        final res = await _client
            .from('committee_contact_settings')
            .select(select);
        rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
        break;
      } on PostgrestException catch (e) {
        if (_isMissingColumnError(e)) continue;
      } catch (_) {
        break;
      }
    }

    final settings = <String, _CommitteeContactSettings>{};
    for (final row in rows) {
      final rawName = (row['committee_key'] ?? row['display_name'] ?? '')
          .toString()
          .trim();
      if (rawName.isEmpty) continue;
      final key = normalizeCommitteeKey(rawName);
      if (key.isEmpty) continue;

      final emails = <String>{..._parseEmails(row['contact_emails'])}.toList()
        ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

      settings[key] = _CommitteeContactSettings(
        showInContact: _parseShowInContact(row['show_in_contact']),
        emails: emails,
        sortOrder: _parseSortOrder(row['sort_order']),
      );
    }
    return settings;
  }

  Future<String?> _persistCommitteeSettings(
    String committeeKey, {
    required bool showInContact,
    required List<String> emails,
    int? sortOrder,
  }) async {
    try {
      await _client.from('committee_contact_settings').upsert({
        'committee_key': committeeKey,
        'display_name': _committeeLabel(committeeKey),
        'show_in_contact': showInContact,
        'contact_emails': emails,
        'sort_order': ?sortOrder,
      });
      return null;
    } on PostgrestException catch (e) {
      return '${e.code ?? 'PGRST'}: ${e.message}';
    } catch (e) {
      return e.toString();
    }
  }

  Future<void> _persistCommitteeDisplayName(
    String committeeKey,
    String label,
  ) async {
    if (label.trim().isEmpty) return;
    await _client.from('committee_contact_settings').upsert({
      'committee_key': committeeKey,
      'display_name': label.trim(),
      'sort_order': _committeeContactSettings[committeeKey]?.sortOrder,
    });
  }

  Future<void> _persistCommitteeOrder(List<String> orderedKeys) async {
    for (var i = 0; i < orderedKeys.length; i++) {
      final key = orderedKeys[i];
      await _client.from('committee_contact_settings').upsert({
        'committee_key': key,
        'display_name': _committeeLabel(key),
        'show_in_contact':
            _committeeContactSettings[key]?.showInContact ?? true,
        'contact_emails':
            _committeeContactSettings[key]?.emails ?? const <String>[],
        'sort_order': i,
      });
    }
  }

  Future<void> _reorderCommittees(int oldIndex, int newIndex) async {
    if (_savingOrder) return;
    if (newIndex > oldIndex) newIndex -= 1;
    if (oldIndex == newIndex) return;

    final reordered = [..._committees];
    final item = reordered.removeAt(oldIndex);
    reordered.insert(newIndex, item);

    setState(() {
      _committees
        ..clear()
        ..addAll(reordered);
      _savingOrder = true;
    });

    try {
      await _persistCommitteeOrder(reordered);
      if (!mounted) return;
      await _loadCommittees();
      if (!mounted) return;
      showTopMessage(context, 'Volgorde bijgewerkt.');
      setState(() => _savingOrder = false);
    } catch (e) {
      if (!mounted) return;
      setState(() => _savingOrder = false);
      showTopMessage(context, 'Volgorde opslaan mislukt: $e', isError: true);
      await _loadCommittees();
    }
  }

  Future<void> _openCommitteeContactSettingsDialog(String committeeKey) async {
    final existing = _committeeContactSettings[committeeKey];
    var showInContact = existing?.showInContact ?? true;
    final controller = TextEditingController(
      text: (existing?.emails ?? const []).join('\n'),
    );
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text('Contact-instellingen: ${_committeeLabel(committeeKey)}'),
          content: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppColors.cardRadius - 6),
              border: Border.all(
                color: AppColors.primary.withValues(alpha: 0.22),
                width: 1.1,
              ),
            ),
            padding: const EdgeInsets.all(10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Tonen bij Contacten'),
                  subtitle: const Text(
                    'Zet uit om deze commissie te verbergen in het Contact-tabblad.',
                    style: TextStyle(fontSize: 12),
                  ),
                  value: showInContact,
                  onChanged: (value) =>
                      setDialogState(() => showInContact = value),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: controller,
                  maxLines: 5,
                  decoration: const InputDecoration(
                    labelText: 'Te tonen e-mailadressen',
                    hintText: 'Een e-mailadres per regel',
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Annuleren'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Opslaan'),
            ),
          ],
        ),
      ),
    );
    if (saved != true) return;

    final emails =
        controller.text
            .split(RegExp(r'[\n,;]'))
            .map((e) => e.trim())
            .where((e) => e.contains('@'))
            .toSet()
            .toList()
          ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

    try {
      final error = await _persistCommitteeSettings(
        committeeKey,
        showInContact: showInContact,
        emails: emails,
        sortOrder: existing?.sortOrder,
      );
      if (!mounted) return;
      if (error != null) {
        showTopMessage(context, 'Opslaan mislukt: $error', isError: true);
        return;
      }
      showTopMessage(context, 'Contact-instellingen opgeslagen.');
      await _loadCommittees();
    } catch (e) {
      if (!mounted) return;
      showTopMessage(context, 'Opslaan mislukt: $e', isError: true);
    }
  }

  Future<void> _addCommittee() async {
    final controller = TextEditingController();
    final labelController = TextEditingController();
    final create = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Commissie toevoegen'),
        content: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppColors.cardRadius - 6),
            border: Border.all(
              color: AppColors.primary.withValues(alpha: 0.22),
              width: 1.1,
            ),
          ),
          padding: const EdgeInsets.all(10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: controller,
                decoration: const InputDecoration(
                  labelText: 'Commissie sleutel',
                  hintText: 'bijv. sponsorcommissie',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: labelController,
                decoration: const InputDecoration(
                  labelText: 'Naam (optioneel)',
                  hintText: 'bijv. Sponsorcommissie',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Annuleren'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Toevoegen'),
          ),
        ],
      ),
    );
    if (create != true) return;
    if (!mounted) return;
    final raw = controller.text.trim();
    if (raw.isEmpty) {
      showTopMessage(context, 'Voer een commissie-naam in.', isError: true);
      return;
    }
    final key = normalizeCommitteeKey(raw);
    final label = labelController.text.trim();
    try {
      final error = await _persistCommitteeSettings(
        key,
        showInContact: true,
        emails: const [],
        sortOrder: _committees.length,
      );
      if (error != null) {
        if (!mounted) return;
        showTopMessage(context, 'Toevoegen mislukt: $error', isError: true);
        return;
      }
      if (label.isNotEmpty) {
        await _persistCommitteeDisplayName(key, label);
      }
      if (!mounted) return;
      showTopMessage(context, 'Commissie toegevoegd.');
      await _loadCommittees();
    } catch (e) {
      if (!mounted) return;
      showTopMessage(context, 'Toevoegen mislukt: $e', isError: true);
    }
  }

  List<String> _committeeAliasesForDelete(String committeeKey) {
    switch (committeeKey) {
      case 'technische-commissie':
        return const ['technische-commissie', 'tc'];
      case 'jeugdcommissie':
        return const ['jeugdcommissie', 'jeugd'];
      case 'scheidsrechters-tellers':
        return const ['scheidsrechters-tellers', 'scheidsrechters/tellers'];
      default:
        return [committeeKey];
    }
  }

  Future<void> _deleteCommittee(String committeeKey) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Commissie verwijderen: ${_committeeLabel(committeeKey)}'),
        content: const Text(
          'Deze actie verwijdert alle leden uit deze commissie en verwijdert de '
          'contact-instellingen. Dit kan niet ongedaan worden gemaakt.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Annuleren'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text(
              'Verwijderen',
              style: TextStyle(color: AppColors.error),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      final aliases = _committeeAliasesForDelete(committeeKey);
      await _client
          .from('committee_members')
          .delete()
          .inFilter('committee_name', aliases);

      for (final key in aliases) {
        await _client
            .from('committee_contact_settings')
            .delete()
            .eq('committee_key', key);
      }

      // Best effort cleanup for legacy table(s); ignore schema variations.
      for (final key in aliases) {
        for (final col in const ['committee_name', 'name', 'naam']) {
          try {
            await _client.from('committees').delete().eq(col, key);
          } catch (_) {}
        }
      }

      if (!mounted) return;
      showTopMessage(context, 'Commissie verwijderd.');
      await _loadCommittees();
    } catch (e) {
      if (!mounted) return;
      showTopMessage(context, 'Verwijderen mislukt: $e', isError: true);
    }
  }

  Future<Map<String, String>> _loadProfileNames({
    required List<String> profileIds,
  }) async {
    if (profileIds.isEmpty) return {};
    try {
      final res = await _client
          .from('profiles')
          .select('id, display_name, full_name, email')
          .inFilter('id', profileIds);
      final rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
      final map = <String, String>{};
      for (final row in rows) {
        final id = row['id']?.toString() ?? '';
        final name =
            (row['display_name'] ?? row['full_name'] ?? row['email'] ?? '')
                .toString();
        if (id.isNotEmpty) map[id] = applyDisplayNameOverrides(name);
      }
      return map;
    } catch (_) {
      return {};
    }
  }

  Future<void> _loadAllProfilesForManagement() async {
    setState(() => _loadingProfiles = true);
    final rpcResults = <List<dynamic>?>[];
    for (final rpc in kCommitteeManagementProfileRpcs) {
      try {
        final res = await _client.rpc(rpc);
        rpcResults.add(res as List<dynamic>?);
      } catch (_) {}
    }

    var list = mergeCommitteeProfileRowsFromRpcResults(rpcResults);

    // Extra fallback: direct profiles select (RLS kan beperkt zijn; wel merge toevoegen).
    List<Map<String, dynamic>> raw = const [];
    for (final select in const [
      'id, display_name, full_name, email',
      'id, display_name, email',
      'id, full_name, email',
      'id, name, email',
      'id, email',
    ]) {
      try {
        final res = await _client.from('profiles').select(select);
        raw = (res as List<dynamic>).cast<Map<String, dynamic>>();
        break;
      } catch (_) {}
    }
    if (raw.isNotEmpty) {
      list = mergeCommitteeProfileCandidates([
        list,
        parseCommitteeProfileRows(raw),
      ]);
      list = filterVisibleCommitteeCandidates(list);
    }

    if (!mounted) return;
    setState(() {
      _allProfiles = list;
      _loadingProfiles = false;
    });
  }

  Future<void> _loadCommittees() async {
    setState(() {
      _loadingCommittees = true;
      _committeeError = null;
      _committees.clear();
      _membersByCommittee.clear();
      _committeeContactSettings.clear();
    });

    try {
      List<Map<String, dynamic>> rows = [];
      try {
        final res = await _client.rpc('get_committee_members_with_names');
        rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
      } catch (_) {}

      if (rows.isEmpty) {
        for (final select in const [
          'committee_name, profile_id, function',
          'committee_name, profile_id, role',
          'committee_name, profile_id, title',
          'committee_name, profile_id',
        ]) {
          try {
            final res = await _client.from('committee_members').select(select);
            rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
            break;
          } catch (_) {}
        }
      }

      final contactSettings = await _loadCommitteeContactSettings();

      final committeeKeys = <String>{...contactSettings.keys};
      final profileIds = <String>{};
      for (final row in rows) {
        final key = normalizeCommitteeKey(
          row['committee_name']?.toString() ?? '',
        );
        if (key.isEmpty) continue;
        committeeKeys.add(key);
        final pid = row['profile_id']?.toString() ?? '';
        if (pid.isNotEmpty) profileIds.add(pid);
      }

      final nameByProfileId = await _loadProfileNames(
        profileIds: profileIds.toList(),
      );

      for (final row in rows) {
        final key = normalizeCommitteeKey(
          row['committee_name']?.toString() ?? '',
        );
        if (key.isEmpty) continue;

        final pid = row['profile_id']?.toString() ?? '';
        final displayNameFromRow = (row['display_name'] ?? row['name'])
            ?.toString()
            .trim();
        final memberName = (displayNameFromRow?.isNotEmpty == true)
            ? applyDisplayNameOverrides(displayNameFromRow!)
            : applyDisplayNameOverrides((nameByProfileId[pid] ?? '').trim());
        final displayName = memberName.isNotEmpty
            ? memberName
            : unknownUserName;

        final function = (row['function'] ?? row['role'] ?? row['title'])
            ?.toString();
        _membersByCommittee
            .putIfAbsent(key, () => [])
            .add(
              _CommitteeMember(
                profileId: pid,
                name: displayName,
                function: function?.trim().isEmpty == true
                    ? null
                    : function?.trim(),
              ),
            );
      }

      final list = committeeKeys.toList();
      list.sort((a, b) {
        final sa = contactSettings[a]?.sortOrder;
        final sb = contactSettings[b]?.sortOrder;
        if (sa != null || sb != null) {
          final va = sa ?? 999999;
          final vb = sb ?? 999999;
          if (va != vb) return va.compareTo(vb);
        }
        return _committeeLabel(
          a,
        ).toLowerCase().compareTo(_committeeLabel(b).toLowerCase());
      });
      for (final k in list) {
        final members = _membersByCommittee[k] ?? [];
        members.sort(
          (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
        );
        _membersByCommittee[k] = members;
      }

      if (!mounted) return;
      setState(() {
        _committees.addAll(list);
        _committeeContactSettings.addAll(contactSettings);
        _loadingCommittees = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _committeeError = e.toString();
        _loadingCommittees = false;
      });
    }
  }

  Future<bool> _updateCommitteeMemberFunction({
    required String committeeKey,
    required String profileId,
    required String? value,
  }) async {
    const candidates = [
      'function',
      'role',
      'title',
      'functie',
      'rol',
      'position',
      'positie',
    ];
    Object? lastError;
    for (final field in candidates) {
      try {
        final res = await _client
            .from('committee_members')
            .update({field: value})
            .eq('committee_name', committeeKey)
            .eq('profile_id', profileId)
            .select('profile_id');
        final rows =
            (res as List<dynamic>?)?.cast<Map<String, dynamic>>() ?? const [];
        if (rows.isEmpty) throw StateError('Geen rij bijgewerkt.');
        return true;
      } on PostgrestException catch (e) {
        lastError = e;
        if (e.code == 'PGRST204' ||
            (e.message.contains("Could not find the '") &&
                e.message.contains("column"))) {
          continue;
        }
        rethrow;
      } catch (e) {
        lastError = e;
        rethrow;
      }
    }
    if (lastError is PostgrestException) return false;
    return false;
  }

  Future<void> _addMemberToCommittee(String committeeKey) async {
    // Als de profielenlijst leeg is, eerst opnieuw laden (bijv. na eerdere fout).
    if (_allProfiles.isEmpty) {
      await _loadAllProfilesForManagement();
      if (!mounted) return;
    }
    final alreadyIn = (_membersByCommittee[committeeKey] ?? [])
        .map((m) => m.profileId)
        .toSet();
    final available = availableCommitteeCandidates(
      allCandidates: _allProfiles,
      existingMemberProfileIds: alreadyIn,
    );
    if (available.isEmpty) {
      if (_allProfiles.isEmpty) {
        showTopMessage(
          context,
          'Kon de ledenlijst niet laden. Trek omlaag om te vernieuwen en probeer het opnieuw.',
          isError: true,
        );
      } else {
        showTopMessage(
          context,
          'Iedereen zit al in deze commissie.',
          isError: true,
        );
      }
      return;
    }
    var search = '';
    final chosen = await showDialog<CommitteeProfileCandidate>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) {
          final list = searchCommitteeCandidates(available, search);
          return AlertDialog(
            title: Text('Lid toevoegen aan ${_committeeLabel(committeeKey)}'),
            content: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(AppColors.cardRadius - 6),
                border: Border.all(
                  color: AppColors.primary.withValues(alpha: 0.22),
                  width: 1.1,
                ),
              ),
              padding: const EdgeInsets.all(10),
              child: SizedBox(
                width: double.maxFinite,
                height: 320,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextField(
                      autofocus: true,
                      decoration: const InputDecoration(
                        prefixIcon: Icon(Icons.search),
                        labelText: 'Zoek op naam of e-mail',
                      ),
                      onChanged: (v) => setDialogState(() => search = v),
                    ),
                    const SizedBox(height: 12),
                    Expanded(
                      child: list.isEmpty
                          ? const Center(
                              child: Text(
                                'Geen leden gevonden.',
                                style: TextStyle(
                                  color: AppColors.textSecondary,
                                ),
                              ),
                            )
                          : ListView.builder(
                              itemCount: list.length,
                              itemBuilder: (context, i) {
                                final p = list[i];
                                return ListTile(
                                  dense: true,
                                  title: Text(
                                    p.name,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  subtitle: p.email != null
                                      ? Text(
                                          p.email!,
                                          style: const TextStyle(
                                            fontSize: 12,
                                            color: AppColors.textSecondary,
                                          ),
                                        )
                                      : null,
                                  onTap: () => Navigator.of(context).pop(p),
                                );
                              },
                            ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(null),
                child: const Text('Annuleren'),
              ),
            ],
          );
        },
      ),
    );
    if (chosen == null) return;
    if (!mounted) return;

    var function = '';
    final save = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Functie (optioneel)'),
          content: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppColors.cardRadius - 6),
              border: Border.all(
                color: AppColors.primary.withValues(alpha: 0.22),
                width: 1.1,
              ),
            ),
            padding: const EdgeInsets.all(10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  chosen.name,
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                if (chosen.email != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    chosen.email!,
                    style: const TextStyle(
                      color: AppColors.textSecondary,
                      fontSize: 13,
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                TextField(
                  decoration: const InputDecoration(
                    labelText: 'Functie of rol',
                    hintText: 'bijv. Voorzitter',
                  ),
                  onChanged: (v) => function = v.trim(),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Annuleren'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Toevoegen'),
            ),
          ],
        ),
      ),
    );
    if (save != true) return;

    try {
      await _client.from('committee_members').insert({
        'committee_name': committeeKey,
        'profile_id': chosen.profileId,
      });
      if (function.isNotEmpty) {
        final updated = await _updateCommitteeMemberFunction(
          committeeKey: committeeKey,
          profileId: chosen.profileId,
          value: function,
        );
        if (!updated && mounted) {
          showTopMessage(
            context,
            'Let op: je database heeft geen functie/rol-kolom; functie kon niet worden opgeslagen.',
            isError: true,
          );
        }
      }
      if (!mounted) return;
      showTopMessage(context, 'Lid toegevoegd aan commissie.');
      await _loadCommittees();
    } catch (e) {
      if (!mounted) return;
      showTopMessage(context, 'Toevoegen mislukt: $e', isError: true);
    }
  }

  Future<void> _editOrRemoveCommitteeMember(
    String committeeKey,
    _CommitteeMember member,
  ) async {
    var draftFunction = member.function ?? '';
    final result = await showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text('Lid in ${_committeeLabel(committeeKey)}'),
          content: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppColors.cardRadius - 6),
              border: Border.all(
                color: AppColors.primary.withValues(alpha: 0.22),
                width: 1.1,
              ),
            ),
            padding: const EdgeInsets.all(10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  member.name,
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 16),
                TextFormField(
                  initialValue: draftFunction,
                  decoration: const InputDecoration(
                    labelText: 'Functie of rol',
                  ),
                  onChanged: (v) => setDialogState(() => draftFunction = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop('remove'),
              child: Text(
                'Uit commissie halen',
                style: TextStyle(color: AppColors.error),
              ),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(null),
              child: const Text('Annuleren'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(context).pop('save'),
              child: const Text('Opslaan'),
            ),
          ],
        ),
      ),
    );
    final newFunction = draftFunction.trim();
    if (result == null) return;

    if (result == 'remove') {
      try {
        await _client
            .from('committee_members')
            .delete()
            .eq('committee_name', committeeKey)
            .eq('profile_id', member.profileId);
        if (!mounted) return;
        showTopMessage(context, 'Lid uit commissie gehaald.');
        await _loadCommittees();
      } catch (e) {
        if (!mounted) return;
        showTopMessage(context, 'Verwijderen mislukt: $e', isError: true);
      }
      return;
    }

    if (result == 'save') {
      try {
        final updated = await _updateCommitteeMemberFunction(
          committeeKey: committeeKey,
          profileId: member.profileId,
          value: newFunction.isEmpty ? null : newFunction,
        );
        if (!mounted) return;
        showTopMessage(
          context,
          updated
              ? 'Functie bijgewerkt.'
              : 'Je database heeft geen functie/rol-kolom; wijziging niet opgeslagen.',
          isError: !updated,
        );
        await _loadCommittees();
      } catch (e) {
        if (!mounted) return;
        showTopMessage(context, 'Bijwerken mislukt: $e', isError: true);
      }
    }
  }

  Future<void> _refreshCommitteesAndProfiles() async {
    await Future.wait([_loadCommittees(), _loadAllProfilesForManagement()]);
  }

  Widget _buildCommitteeCard(
    String c, {
    required bool canManage,
    int? dragIndex,
  }) {
    final members = _membersByCommittee[c] ?? const [];
    return Padding(
      key: ValueKey('committee-$c'),
      padding: const EdgeInsets.only(bottom: 12),
      child: GlassCard(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _committeeLabel(c),
                      style: const TextStyle(
                        color: AppColors.primary,
                        fontWeight: FontWeight.w800,
                        fontSize: 16,
                      ),
                    ),
                  ),
                  if (canManage && dragIndex != null)
                    ReorderableDragStartListener(
                      index: dragIndex,
                      child: const Icon(
                        Icons.drag_handle,
                        color: AppColors.iconMuted,
                        size: 20,
                      ),
                    ),
                ],
              ),
            ),
            if (canManage)
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 6),
                child: Text(
                  'Sleep commissies om de volgorde in Contact te bepalen.',
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 12,
                  ),
                ),
              ),
            if (members.isEmpty)
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 8, 16, 16),
                child: Text(
                  'Geen leden in deze commissie.',
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 13,
                  ),
                ),
              )
            else
              ...members.map((m) {
                final suffix = (m.function != null && m.function!.isNotEmpty)
                    ? ' · ${m.function}'
                    : '';
                return ListTile(
                  dense: true,
                  leading: const Icon(
                    Icons.person_outline,
                    color: AppColors.iconMuted,
                    size: 22,
                  ),
                  title: Text(
                    '${m.name}$suffix',
                    style: const TextStyle(
                      color: AppColors.onBackground,
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                    ),
                  ),
                  trailing: Icon(
                    Icons.edit_outlined,
                    color: canManage ? AppColors.primary : AppColors.iconMuted,
                    size: 20,
                  ),
                  onTap: canManage
                      ? () => _editOrRemoveCommitteeMember(c, m)
                      : null,
                );
              }),
            if (canManage)
              ListTile(
                dense: true,
                leading: Icon(
                  Icons.contact_mail_outlined,
                  color: (_committeeContactSettings[c]?.showInContact ?? true)
                      ? AppColors.primary
                      : AppColors.iconMuted,
                  size: 22,
                ),
                title: const Text(
                  'Contact-instellingen',
                  style: TextStyle(
                    color: AppColors.primary,
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                  ),
                ),
                subtitle: Text(
                  (_committeeContactSettings[c]?.showInContact ?? true)
                      ? 'Zichtbaar in Contact-tabblad'
                      : 'Verborgen in Contact-tabblad',
                  style: const TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 12,
                  ),
                ),
                onTap: () => _openCommitteeContactSettingsDialog(c),
              ),
            if (canManage)
              ListTile(
                dense: true,
                leading: const Icon(
                  Icons.delete_outline,
                  color: AppColors.error,
                  size: 22,
                ),
                title: const Text(
                  'Commissie verwijderen',
                  style: TextStyle(
                    color: AppColors.error,
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                  ),
                ),
                onTap: () => _deleteCommittee(c),
              ),
            if (canManage)
              ListTile(
                dense: true,
                leading: const Icon(
                  Icons.person_add_outlined,
                  color: AppColors.primary,
                  size: 22,
                ),
                title: const Text(
                  'Lid toevoegen aan deze commissie',
                  style: TextStyle(
                    color: AppColors.primary,
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                  ),
                ),
                onTap: _loadingProfiles ? null : () => _addMemberToCommittee(c),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final canManage = AppUserContext.of(context).canManageBestuur;
    return RefreshIndicator(
      color: AppColors.primary,
      onRefresh: _refreshCommitteesAndProfiles,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(12),
        children: [
          GlassCard(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Commissies beheren',
                  style: TextStyle(
                    color: AppColors.onBackground,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Voeg commissies en leden toe, beheer contact-zichtbaarheid en stel commissie-mails in.',
                  style: TextStyle(
                    color: AppColors.textSecondary.withValues(alpha: 0.9),
                  ),
                ),
                if (canManage) ...[
                  const SizedBox(height: 10),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      onPressed: _addCommittee,
                      icon: const Icon(Icons.add_circle_outline, size: 18),
                      label: const Text('Nieuwe commissie toevoegen'),
                    ),
                  ),
                ],
                if (_loadingProfiles) ...[
                  const SizedBox(height: 10),
                  const Text(
                    'Profielen laden...',
                    style: TextStyle(color: AppColors.textSecondary),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
          if (_committeeError != null)
            Text(
              _committeeError!,
              style: const TextStyle(color: AppColors.error),
            )
          else if (_loadingCommittees)
            const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: CircularProgressIndicator(color: AppColors.primary),
              ),
            )
          else if (_committees.isEmpty)
            const Text(
              'Geen commissies gevonden.',
              style: TextStyle(color: AppColors.textSecondary),
            )
          else if (canManage) ...[
            ReorderableListView.builder(
              shrinkWrap: true,
              buildDefaultDragHandles: false,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: _committees.length,
              onReorder: _reorderCommittees,
              itemBuilder: (context, index) {
                final c = _committees[index];
                return _buildCommitteeCard(
                  c,
                  canManage: canManage,
                  dragIndex: index,
                );
              },
            ),
            if (_savingOrder)
              const Padding(
                padding: EdgeInsets.only(top: 4, bottom: 8),
                child: Text(
                  'Volgorde opslaan...',
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 12,
                  ),
                ),
              ),
          ] else
            ..._committees.map(
              (c) => _buildCommitteeCard(c, canManage: canManage),
            ),
        ],
      ),
    );
  }
}

class _CommitteeMember {
  final String profileId;
  final String name;
  final String? function;

  const _CommitteeMember({
    required this.profileId,
    required this.name,
    required this.function,
  });
}

class _CommitteeContactSettings {
  final bool showInContact;
  final List<String> emails;
  final int? sortOrder;

  const _CommitteeContactSettings({
    required this.showInContact,
    required this.emails,
    this.sortOrder,
  });
}
