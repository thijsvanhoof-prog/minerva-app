import '../../utils/dutch_weekday.dart';
import 'package:flutter/material.dart';
import 'package:minerva_app/ui/components/app_filter_chip.dart';
import 'package:minerva_app/ui/components/app_back_button.dart';
import 'package:minerva_app/ui/components/club_section_banner.dart';
import 'package:minerva_app/ui/app_colors.dart';
import 'package:minerva_app/ui/app_user_context.dart';
import 'package:minerva_app/data/local_data_cache.dart';
import 'package:minerva_app/ui/components/glass_card.dart';
import 'package:minerva_app/ui/components/tab_page_header.dart';
import 'package:minerva_app/ui/components/team_code_badge.dart';
import 'package:minerva_app/ui/components/top_message.dart';
import 'package:minerva_app/ui/display_name_overrides.dart'
    show applyDisplayNameOverrides, unknownUserName;
import 'package:minerva_app/ui/notifications/notification_service.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/match_info_row.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/match_key.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/match_task_roles.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/schedule_visibility.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/match_travel.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/nevobo_api.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _matchTaskPushTitle = 'Nieuwe wedstrijdtaak';

/// Best-effort team-push na koppelen van wedstrijdtaken aan een team.
Future<void> _notifyTeamMatchTasksLinked({
  required int teamId,
  required String matchKey,
  required Set<String> linkedRoles,
}) async {
  if (linkedRoles.isEmpty) return;
  await NotificationService.sendTeamUpdate(
    title: _matchTaskPushTitle,
    body: matchTaskPushBody(linkedRoles: linkedRoles),
    teamId: teamId,
    dedupeKey: matchTaskPushDedupeKey(
      matchKey: matchKey,
      teamId: teamId,
      linkedRoles: linkedRoles,
    ),
  );
}

class MyTasksTab extends StatelessWidget {
  const MyTasksTab({
    super.key,
    this.forceFullView = false,
    this.compactView = false,
    this.stOverviewMode = false,
    this.requestedTaskId,
    this.requestedTeamId,
    this.navigationRequest = 0,
  });

  /// Als true (bijv. vanuit Commissies > WZ): altijd Teamtaken + Overzicht tonen.
  final bool forceFullView;

  /// Als true: toon alleen het wedstrijd-aanmeldoverzicht zonder "Taken" header/tabbalk.
  final bool compactView;

  /// Als true: toon Taken -> Overzicht direct, met S/T signup op alle wedstrijden.
  final bool stOverviewMode;
  final int? requestedTaskId;
  final int? requestedTeamId;
  final int navigationRequest;

  Future<void> _refreshTasks(BuildContext context) async {
    final ctx = AppUserContext.of(context);
    await ctx.reloadUserContext?.call();
  }

  @override
  Widget build(BuildContext context) {
    final ctx = AppUserContext.of(context);
    final taskTeams = taskAccessTeamMemberships(
      ctx.memberships,
      viewingAsProfileId: ctx.viewingAsProfileId,
    );
    final canSeeOverview =
        forceFullView || ctx.canViewAllTasks || taskTeams.isNotEmpty;

    if (!canSeeOverview &&
        shouldShowTaskAccessEmptyState(
          taskTeams: taskTeams,
          isGlobalAdmin: ctx.isGlobalAdmin,
          canViewAllTasks: ctx.canViewAllTasks,
          isInScheidsrechtersTellers: ctx.isInScheidsrechtersTellers,
        )) {
      return Scaffold(
        backgroundColor: Colors.transparent,
        body: SafeArea(
          top: false,
          bottom: false,
          child: Column(
            children: [
              TabPageHeader(child: _TasksHeader(theme: Theme.of(context))),
              Expanded(
                child: _TaskAccessEmptyState(
                  onRefresh: () => _refreshTasks(context),
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (stOverviewMode) {
      return _OverviewHomeMatchesView(
        allowManage: false,
        allowSignupForAll: allowOpenSignupInStOverview(
          stOverviewMode: true,
          isInScheidsrechtersTellers: ctx.isInScheidsrechtersTellers,
        ),
        showTechnicalErrors: false,
      );
    }

    if (!canSeeOverview) {
      if (compactView) {
        return const _TeamTasksView(showTechnicalErrors: false);
      }
      return _TeamTaskPicker(teams: taskTeams, showOverview: false);
    }

    if (compactView) {
      return const _TeamTasksView(showTechnicalErrors: false);
    }

    // Bij forceFullView (Commissies > WZ): alleen inhoud, geen extra "Taken"-banner (staat al onder Commissie).
    if (forceFullView) {
      return const _OverviewHomeMatchesView(
        allowManage: true,
        showTechnicalErrors: true,
      );
    }

    return _TeamTaskPicker(
      teams: taskTeams,
      showOverview: true,
      requestedTaskId: requestedTaskId,
      requestedTeamId: requestedTeamId,
      navigationRequest: navigationRequest,
    );
  }
}

class _TeamTaskPicker extends StatefulWidget {
  final List<TeamMembership> teams;
  final bool showOverview;
  final int? requestedTaskId;
  final int? requestedTeamId;
  final int navigationRequest;

  const _TeamTaskPicker({
    required this.teams,
    required this.showOverview,
    this.requestedTaskId,
    this.requestedTeamId,
    this.navigationRequest = 0,
  });

  @override
  State<_TeamTaskPicker> createState() => _TeamTaskPickerState();
}

class _TeamTaskPickerState extends State<_TeamTaskPicker> {
  int? _selectedTeamId;
  int? _focusedTaskId;
  bool _showOverview = false;

  @override
  void initState() {
    super.initState();
    _applyNavigationRequest();
  }

  @override
  void didUpdateWidget(covariant _TeamTaskPicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.navigationRequest != widget.navigationRequest) {
      _applyNavigationRequest();
    }
  }

  void _applyNavigationRequest() {
    _focusedTaskId = widget.requestedTaskId;
    _showOverview = false;
    _selectedTeamId = widget.requestedTeamId;
  }

  List<TeamMembership> get _teams {
    final teams = mergeTeamMembershipsByTeamId(widget.teams);
    teams.sort(
      (a, b) => NevoboApi.compareTeamNames(
        a.teamName,
        b.teamName,
        volleystarsLast: true,
      ),
    );
    return teams;
  }

  @override
  Widget build(BuildContext context) {
    final teams = _teams;

    if (_showOverview) {
      return Scaffold(
        backgroundColor: Colors.transparent,
        body: SafeArea(
          top: false,
          bottom: false,
          child: Column(
            children: [
              TabPageHeader(child: _TasksHeader(theme: Theme.of(context))),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 6, 16, 0),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: AppBackButton(
                    onPressed: () => setState(() => _showOverview = false),
                    label: 'Mijn teams',
                  ),
                ),
              ),
              const Expanded(
                child: _OverviewHomeMatchesView(
                  allowManage: false,
                  showTechnicalErrors: false,
                ),
              ),
            ],
          ),
        ),
      );
    }

    TeamMembership? selected = teams.length == 1 ? teams.first : null;
    for (final team in teams) {
      if (team.teamId == _selectedTeamId) selected = team;
    }

    if (_focusedTaskId == null &&
        teams.isNotEmpty &&
        Supabase.instance.client.auth.currentUser != null) {
      final ctx = AppUserContext.of(context);
      final filter = selected?.teamId;
      return Scaffold(
        backgroundColor: AppColors.background,
        body: SafeArea(
          top: false,
          bottom: false,
          child: Column(
            children: [
              TabPageHeader(child: _TasksHeader(theme: Theme.of(context))),
              Expanded(
                child: _TeamTasksView(
                  key: ValueKey('dashboard:${ctx.attendanceProfileId}:$filter'),
                  teamId: filter,
                  dashboardTeams: teams,
                  onOverview: widget.showOverview
                      ? () => setState(() => _showOverview = true)
                      : null,
                  onFilter: (id) => setState(() => _selectedTeamId = id),
                  onFocus: (id) => setState(() {
                    _focusedTaskId = id;
                  }),
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (selected == null && _focusedTaskId == null) {
      return Scaffold(
        backgroundColor: Colors.transparent,
        body: SafeArea(
          top: false,
          bottom: false,
          child: Column(
            children: [
              TabPageHeader(child: _TasksHeader(theme: Theme.of(context))),
              Expanded(child: _buildTeamList(context, teams)),
            ],
          ),
        ),
      );
    }

    final content = _TeamTasksView(
      key: ValueKey('${selected?.teamId}:$_focusedTaskId'),
      showTechnicalErrors: false,
      teamId: selected?.teamId,
      focusedTaskId: _focusedTaskId,
      navigationRequest: widget.navigationRequest,
    );

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        top: false,
        bottom: false,
        child: Column(
          children: [
            TabPageHeader(child: _TasksHeader(theme: Theme.of(context))),
            if (teams.length > 1)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 6, 16, 0),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: AppBackButton(
                    onPressed: () => setState(() {
                      _selectedTeamId = null;
                      _focusedTaskId = null;
                    }),
                    label: 'Mijn teams',
                  ),
                ),
              ),
            if (selected != null)
              _TaskTeamHeading(
                team: selected,
                onOverview: widget.showOverview
                    ? () => setState(() {
                        _focusedTaskId = null;
                        _showOverview = true;
                      })
                    : null,
              ),
            if (_focusedTaskId != null)
              Align(
                alignment: Alignment.centerLeft,
                child: AppBackButton(
                  label: 'Alle teamtaken',
                  onPressed: () => setState(() => _focusedTaskId = null),
                ),
              ),
            Expanded(child: content),
          ],
        ),
      ),
    );
  }

  Widget _buildTeamList(BuildContext context, List<TeamMembership> teams) {
    if (teams.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'Er zijn geen teams aan dit account gekoppeld.',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.textSecondary),
          ),
        ),
      );
    }

    return ListView(
      padding: EdgeInsets.fromLTRB(
        16,
        22,
        16,
        24 + MediaQuery.paddingOf(context).bottom,
      ),
      children: [
        ClubSectionBanner.tasks(
          title: 'Kies een team',
          onPressed: widget.showOverview
              ? () => setState(() => _showOverview = true)
              : null,
        ),
        const SizedBox(height: 12),
        DecoratedBox(
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(
                color: AppColors.darkBlue.withValues(alpha: 0.12),
              ),
            ),
          ),
          child: Column(
            children: teams
                .map(
                  (team) => _TaskTeamRow(
                    team: team,
                    onTap: () => setState(() {
                      _selectedTeamId = team.teamId;
                      _focusedTaskId = null;
                    }),
                  ),
                )
                .toList(),
          ),
        ),
      ],
    );
  }
}

class _TasksHeader extends StatelessWidget {
  const _TasksHeader({required this.theme});

  final ThemeData theme;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Taken',
          style: theme.textTheme.titleLarge?.copyWith(
            color: Colors.white,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 3),
        const Text(
          'Jouw taken en teamtaken',
          style: TextStyle(color: Colors.white70),
        ),
      ],
    );
  }
}

class _TaskTeamHeading extends StatelessWidget {
  final TeamMembership team;
  final VoidCallback? onOverview;

  const _TaskTeamHeading({required this.team, this.onOverview});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Row(
        children: [
          _TaskTeamMark(code: _taskTeamCode(team)),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  team.displayLabel,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    color: AppColors.onBackground,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _taskRoleLabel(team.role),
                  style: const TextStyle(color: AppColors.textSecondary),
                ),
              ],
            ),
          ),
          if (onOverview != null)
            TextButton(
              onPressed: onOverview,
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('Overzicht'),
                  SizedBox(width: 2),
                  Icon(Icons.chevron_right, size: 17),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _TaskTeamRow extends StatelessWidget {
  final TeamMembership team;
  final VoidCallback onTap;

  const _TaskTeamRow({required this.team, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 68),
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: AppColors.darkBlue.withValues(alpha: 0.12),
              ),
            ),
          ),
          child: Row(
            children: [
              _TaskTeamMark(code: _taskTeamCode(team)),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      team.displayLabel,
                      style: const TextStyle(
                        color: AppColors.onBackground,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      _taskRoleLabel(team.role),
                      style: const TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(
                Icons.chevron_right,
                size: 20,
                color: AppColors.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TaskTeamMark extends StatelessWidget {
  final String code;

  const _TaskTeamMark({required this.code});

  @override
  Widget build(BuildContext context) {
    return TeamCodeBadge(code: code);
  }
}

String _taskTeamCode(TeamMembership team) {
  final code = (team.nevoboCode ?? '').trim();
  if (code.isNotEmpty) return NevoboApi.displayTeamCode(code);
  final cleaned = team.teamName
      .replaceFirst(RegExp(r'^Minerva\s+', caseSensitive: false), '')
      .trim();
  if (cleaned.isEmpty) return 'TEAM';
  return cleaned.length <= 4 ? cleaned : cleaned.substring(0, 4);
}

String _taskRoleLabel(String role) {
  return switch (role.trim().toLowerCase()) {
    'player' || 'speler' || 'lid' => 'Speler',
    'trainer' => 'Trainer',
    'coach' => 'Coach',
    'guardian' => 'Ouder/verzorger',
    'trainingslid' => 'Trainingslid',
    'admin' => 'Beheerder',
    _ => role,
  };
}

class _TaskAccessEmptyState extends StatelessWidget {
  const _TaskAccessEmptyState({required this.onRefresh});

  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      color: AppColors.primary,
      onRefresh: onRefresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(20),
        children: [
          const SizedBox(height: 80),
          Icon(
            Icons.assignment_outlined,
            size: 48,
            color: AppColors.textSecondary.withValues(alpha: 0.7),
          ),
          const SizedBox(height: 16),
          Text(
            tasksEmptyMessage,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
              color: AppColors.onBackground,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 12),
          Center(
            child: ElevatedButton.icon(
              onPressed: () => onRefresh(),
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

class _TeamTasksView extends StatefulWidget {
  const _TeamTasksView({
    super.key,
    this.dashboardTeams = const [],
    this.onOverview,
    this.onFocus,
    this.onFilter,
    this.showTechnicalErrors = false,
    this.teamId,
    this.focusedTaskId,
    this.navigationRequest = 0,
  });

  final List<TeamMembership> dashboardTeams;
  final VoidCallback? onOverview;
  final ValueChanged<int>? onFocus;
  final ValueChanged<int?>? onFilter;
  final bool showTechnicalErrors;
  final int? teamId;
  final int? focusedTaskId;
  final int navigationRequest;

  @override
  State<_TeamTasksView> createState() => _TeamTasksViewState();
}

class _TeamTasksViewState extends State<_TeamTasksView> {
  final SupabaseClient _client = Supabase.instance.client;

  Future<List<int>> _loadMyTeamIdsFromRpc() async {
    try {
      final res = await _client.rpc('get_my_team_ids');
      final rows = (res as List<dynamic>?)?.cast<Map<String, dynamic>>() ?? [];
      return rows
          .map((r) => (r['team_id'] as num?)?.toInt())
          .whereType<int>()
          .toSet()
          .toList()
        ..sort();
    } catch (_) {
      return [];
    }
  }

  bool _loading = true;
  String? _error;
  bool _schemaMissing = false;
  bool _noTeamMembership = false;

  String? _lastSubjectProfileId;

  List<_LinkedMatchTasks> _matches = const [];
  Set<int> _signedUpTaskIds = const {}; // task_ids I am signed up for
  Set<int> _assignableTaskIds = const {}; // task_ids assigned to my team(s)
  Map<int, String> _teamNameById = const {};
  Map<int, List<String>> _signupNamesByTaskId = const {}; // task_id -> names
  String? _myDisplayName; // cached for optimistic updates
  _FocusedTeamTask? _focusedStandaloneTask;

  String _cacheKey(String profileId) =>
      'match_tasks_v2_${profileId}_${widget.teamId ?? 'all'}_${widget.focusedTaskId ?? 'all'}';

  @override
  void didUpdateWidget(covariant _TeamTasksView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.navigationRequest != widget.navigationRequest) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _load();
      });
    }
  }

  Future<void> _refresh({AppUserContext? ctx}) async {
    final userContext = ctx ?? AppUserContext.of(context);
    await userContext.reloadUserContext?.call();
    await _load(ctx: userContext);
  }

  Future<List<Map<String, dynamic>>> _queryHomeMatchRows({
    required DateTime now,
  }) async {
    final cutoff = homeMatchActiveCutoffUtc(now: now).toIso8601String();

    Future<Object> runQuery(String select) {
      return _client
          .from('nevobo_home_matches')
          .select(select)
          .gte('starts_at', cutoff)
          .order('starts_at', ascending: true)
          .timeout(const Duration(seconds: 20));
    }

    try {
      final res = await runQuery(kNevoboHomeMatchesTaskSelectColumns);
      return (res as List<dynamic>).cast<Map<String, dynamic>>();
    } catch (e) {
      if (!isMissingTweedeScheidsrechterColumn(e)) rethrow;
      final res = await runQuery(kNevoboHomeMatchesTaskSelectColumnsLegacy);
      return (res as List<dynamic>).cast<Map<String, dynamic>>();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ctx = AppUserContext.of(context);
    // Reload when the "active subject" changes (own vs linked profile).
    if (_lastSubjectProfileId != ctx.attendanceProfileId) {
      _lastSubjectProfileId = ctx.attendanceProfileId;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _load(ctx: ctx);
      });
    }
  }

  Future<void> _load({AppUserContext? ctx}) async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
      _schemaMissing = false;
    });

    try {
      final user = _client.auth.currentUser;
      if (user == null) {
        if (!mounted) return;
        setState(() {
          _matches = const [];
          _signedUpTaskIds = const {};
          _assignableTaskIds = const {};
          _teamNameById = const {};
          _loading = false;
        });
        return;
      }

      final userContext = ctx ?? AppUserContext.of(context);
      final openStSignup =
          userContext.isInScheidsrechtersTellers &&
          widget.teamId == null &&
          widget.dashboardTeams.isEmpty &&
          widget.focusedTaskId == null;
      final signupProfileId = matchTaskSignupProfileId(
        openScheidsrechtersTellersSignup: openStSignup,
        loggedInProfileId: userContext.loggedInProfileId,
        attendanceProfileId: userContext.attendanceProfileId,
      );
      final taskTeamIds =
          taskAccessTeamMemberships(
            userContext.memberships,
            viewingAsProfileId: userContext.viewingAsProfileId,
          ).map((m) => m.teamId).where((teamId) {
            return widget.teamId == null || teamId == widget.teamId;
          }).toSet();
      List<int> myTeamIds = [];
      if (!openStSignup) {
        if (taskTeamIds.isEmpty) {
          if (!mounted) return;
          setState(() {
            _matches = const [];
            _signedUpTaskIds = const {};
            _assignableTaskIds = const {};
            _teamNameById = const {};
            _noTeamMembership = true;
            _loading = false;
          });
          return;
        }
        myTeamIds = taskTeamIds.toList()..sort();
        final rpcTeamIds = await _loadMyTeamIdsFromRpc();
        final allowedRpc = rpcTeamIds.where(taskTeamIds.contains).toList()
          ..sort();
        if (allowedRpc.isNotEmpty) {
          myTeamIds = {...myTeamIds, ...allowedRpc}.toList()..sort();
        }
      }

      _noTeamMembership = false;

      // Voor Teamtaken bepalen we eerst welke fluit/tel taken aan mijn teams zijn gekoppeld.
      final assignedTeamIdsByTaskId = <int, Set<int>>{};
      if (!openStSignup && myTeamIds.isNotEmpty) {
        final aRes = await _client
            .from('club_task_team_assignments')
            .select('task_id, team_id')
            .inFilter('team_id', myTeamIds)
            .timeout(const Duration(seconds: 20));
        final aRows = (aRes as List<dynamic>).cast<Map<String, dynamic>>();
        for (final row in aRows) {
          final tid = (row['task_id'] as num?)?.toInt();
          final teamId = (row['team_id'] as num?)?.toInt();
          if (tid == null || teamId == null) continue;
          assignedTeamIdsByTaskId.putIfAbsent(tid, () => <int>{}).add(teamId);
        }
      }

      final now = DateTime.now().toUtc();
      final mRows = await _queryHomeMatchRows(now: now);

      final matches = <_LinkedMatchTasks>[];
      final taskIds = <int>{};
      final linkedTeamIds = <int>{};
      final matchKeys = <String>[];
      for (final row in mRows) {
        final matchKey = (row['match_key'] ?? '').toString();
        if (matchKey.isEmpty) continue;
        final startsAt = DateTime.tryParse((row['starts_at'] ?? '').toString());
        if (startsAt == null || !isHomeMatchStillActive(startsAt, now: now)) {
          continue;
        }
        final rawLinkedTeamId = (row['linked_team_id'] as num?)?.toInt();

        final fluitenId = taskIdFromLinkRow(row, kMatchTaskRoleFluiten);
        final tellenId = taskIdFromLinkRow(row, kMatchTaskRoleTellen);
        final tweedeScheidsrechterId = taskIdFromLinkRow(
          row,
          kMatchTaskRoleTweedeScheidsrechter,
        );
        if (fluitenId != null) taskIds.add(fluitenId);
        if (tellenId != null) taskIds.add(tellenId);
        if (tweedeScheidsrechterId != null) taskIds.add(tweedeScheidsrechterId);
        matchKeys.add(matchKey);

        int? linkedTeamId = rawLinkedTeamId;
        if (!openStSignup) {
          // Koppel de wedstrijd aan het team waarvoor deze taak echt is toegewezen.
          final teamFromFluiten = fluitenId == null
              ? null
              : (assignedTeamIdsByTaskId[fluitenId]?.toList() ?? <int>[]);
          teamFromFluiten?.sort();
          final teamFromTellen = tellenId == null
              ? null
              : (assignedTeamIdsByTaskId[tellenId]?.toList() ?? <int>[]);
          teamFromTellen?.sort();
          final teamFromTweedeScheidsrechter = tweedeScheidsrechterId == null
              ? null
              : (assignedTeamIdsByTaskId[tweedeScheidsrechterId]?.toList() ??
                    <int>[]);
          teamFromTweedeScheidsrechter?.sort();
          if (teamFromFluiten != null && teamFromFluiten.isNotEmpty) {
            linkedTeamId = teamFromFluiten.first;
          } else if (teamFromTellen != null && teamFromTellen.isNotEmpty) {
            linkedTeamId = teamFromTellen.first;
          } else if (teamFromTweedeScheidsrechter != null &&
              teamFromTweedeScheidsrechter.isNotEmpty) {
            linkedTeamId = teamFromTweedeScheidsrechter.first;
          }
        }
        if (shouldSkipMatchWithoutTeamLink(
          openScheidsrechtersTellersSignup: openStSignup,
          linkedTeamId: linkedTeamId,
        )) {
          continue;
        }
        if (linkedTeamId != null) linkedTeamIds.add(linkedTeamId);

        matches.add(
          _LinkedMatchTasks(
            matchKey: matchKey,
            teamCode: (row['team_code'] ?? '').toString(),
            startsAt: startsAt,
            summary: (row['summary'] ?? '').toString(),
            location: (row['location'] ?? '').toString(),
            linkedTeamId: linkedTeamId,
            fluitenTaskId: fluitenId,
            tellenTaskId: tellenId,
            tweedeScheidsrechterTaskId: tweedeScheidsrechterId,
          ),
        );
      }

      final assignableTaskIds = assignableTaskIdsForUser(
        openScheidsrechtersTellersSignup: openStSignup,
        allTaskIdsInMatches: taskIds,
        teamAssignedTaskIds: assignedTeamIdsByTaskId.keys.toSet(),
      ).toSet();

      var visibleMatches = matches.where((m) {
        return isMatchVisibleForUser(
          openScheidsrechtersTellersSignup: openStSignup,
          fluitenTaskId: m.fluitenTaskId,
          tellenTaskId: m.tellenTaskId,
          tweedeScheidsrechterTaskId: m.tweedeScheidsrechterTaskId,
          assignableTaskIds: assignableTaskIds,
        );
      }).toList();

      _FocusedTeamTask? focusedStandaloneTask;
      final focusedTaskId = widget.focusedTaskId;
      if (focusedTaskId != null) {
        final focusedMatches = visibleMatches
            .where((match) => match.containsTask(focusedTaskId))
            .toList();
        if (focusedMatches.isNotEmpty) {
          visibleMatches = focusedMatches;
        } else {
          final result = await _client
              .from('club_tasks')
              .select('task_id, title, type, starts_at, ends_at, location')
              .eq('task_id', focusedTaskId)
              .maybeSingle();
          if (result != null) {
            focusedStandaloneTask = _FocusedTeamTask.fromRow(result);
            taskIds.add(focusedTaskId);
            assignableTaskIds.add(focusedTaskId);
            visibleMatches = const [];
          }
        }
      }

      // My signups (only need signed/unsigned state)
      final signedUp = <int>{};
      if (taskIds.isNotEmpty) {
        final sRes = await _client
            .from('club_task_signups')
            .select('task_id')
            .eq('profile_id', signupProfileId)
            .inFilter('task_id', taskIds.toList())
            .timeout(const Duration(seconds: 20));
        final sRows = (sRes as List<dynamic>).cast<Map<String, dynamic>>();
        for (final row in sRows) {
          final tid = (row['task_id'] as num?)?.toInt();
          if (tid != null) signedUp.add(tid);
        }
      }

      final allTeamIds = linkedTeamIds.toList()..sort();
      final teamNameById = await _loadTeamNames(
        teamIds: allTeamIds,
      ).timeout(const Duration(seconds: 20), onTimeout: () => <int, String>{});

      final signupNamesByTaskId =
          await _loadSignupNamesByTaskId(matchKeys: matchKeys).timeout(
            const Duration(seconds: 20),
            onTimeout: () => <int, List<String>>{},
          );
      if (focusedStandaloneTask != null) {
        final signupResult = await _client
            .from('club_task_signups')
            .select('profile_id')
            .eq('task_id', focusedStandaloneTask.taskId);
        final profileIds = (signupResult as List<dynamic>)
            .map((row) => row['profile_id']?.toString() ?? '')
            .where((id) => id.isNotEmpty)
            .toSet();
        final names = await _loadProfileDisplayNames(profileIds);
        signupNamesByTaskId[focusedStandaloneTask.taskId] =
            profileIds.map((id) => names[id] ?? unknownUserName).toList()
              ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
      }
      final myNames = await _loadProfileDisplayNames({signupProfileId}).timeout(
        const Duration(seconds: 20),
        onTimeout: () => <String, String>{},
      );
      final myDisplayName = myNames[signupProfileId] ?? unknownUserName;

      if (!mounted) return;
      setState(() {
        _matches = visibleMatches;
        _signedUpTaskIds = signedUp;
        _assignableTaskIds = assignableTaskIds;
        _teamNameById = teamNameById;
        _signupNamesByTaskId = signupNamesByTaskId;
        _myDisplayName = myDisplayName;
        _focusedStandaloneTask = focusedStandaloneTask;
        _loading = false;
      });
      await LocalDataCache.write(_cacheKey(signupProfileId), {
        'matches': visibleMatches.map((match) => match.toJson()).toList(),
        'signed_up': signedUp.toList(),
        'assignable': assignableTaskIds.toList(),
        'team_names': teamNameById.map(
          (teamId, name) => MapEntry(teamId.toString(), name),
        ),
        'signup_names': signupNamesByTaskId.map(
          (taskId, names) => MapEntry(taskId.toString(), names),
        ),
        'my_name': myDisplayName,
      });
    } catch (e) {
      final msg = e.toString().contains('TimeoutException')
          ? 'Laden duurde te lang. Trek omlaag om opnieuw te proberen.'
          : e.toString();
      final profileId = _lastSubjectProfileId ?? '';
      if (await _restoreTasksCache(profileId) || !mounted) return;
      setState(() {
        _error = msg;
        _schemaMissing =
            msg.contains('PGRST205') ||
            msg.contains('schema cache') ||
            msg.contains("Could not find the table 'public.club_tasks'") ||
            msg.contains(
              "Could not find the table 'public.club_task_signups'",
            ) ||
            msg.contains(
              "Could not find the table 'public.nevobo_home_matches'",
            );
        _loading = false;
      });
    }
  }

  Future<bool> _restoreTasksCache(String profileId) async {
    if (profileId.isEmpty) return false;
    final cached = await LocalDataCache.read(_cacheKey(profileId));
    if (cached is! Map) return false;
    try {
      final data = Map<String, dynamic>.from(cached);
      final matches = (data['matches'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map(
            (row) => _LinkedMatchTasks.fromJson(Map<String, dynamic>.from(row)),
          )
          .toList();
      Map<int, String> stringMap(dynamic raw) {
        final result = <int, String>{};
        for (final entry in (raw as Map? ?? const {}).entries) {
          final id = int.tryParse(entry.key.toString());
          if (id != null) result[id] = entry.value.toString();
        }
        return result;
      }

      final signupNames = <int, List<String>>{};
      for (final entry in (data['signup_names'] as Map? ?? const {}).entries) {
        final id = int.tryParse(entry.key.toString());
        if (id == null || entry.value is! List) continue;
        signupNames[id] = (entry.value as List)
            .map((value) => value.toString())
            .toList();
      }
      Set<int> intSet(dynamic raw) => (raw as List<dynamic>? ?? const [])
          .whereType<num>()
          .map((value) => value.toInt())
          .toSet();
      if (!mounted) return false;
      setState(() {
        _matches = matches;
        _signedUpTaskIds = intSet(data['signed_up']);
        _assignableTaskIds = intSet(data['assignable']);
        _teamNameById = stringMap(data['team_names']);
        _signupNamesByTaskId = signupNames;
        _myDisplayName = data['my_name']?.toString();
        _error = null;
        _loading = false;
      });
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> refresh() async {
    final ctx = AppUserContext.of(context);
    await _load(ctx: ctx);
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

  String _formatNames(List<String> names) {
    if (names.isEmpty) return '—';
    if (names.length <= 2) return names.join(', ');
    return '${names.take(2).join(', ')} +${names.length - 2}';
  }

  Future<Map<int, List<String>>> _loadSignupNamesByTaskId({
    required List<String> matchKeys,
  }) async {
    if (matchKeys.isEmpty) return {};

    // Preferred: use RPC (security definer) so we can show display names.
    try {
      final res = await _client.rpc('get_sheet_home_matches');
      final rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
      final wanted = matchKeys.toSet();
      final out = <int, List<String>>{};

      for (final r in rows) {
        final key = (r['match_key'] ?? '').toString();
        if (key.isEmpty || !wanted.contains(key)) continue;

        final flTaskId = taskIdFromLinkRow(r, kMatchTaskRoleFluiten);
        final teTaskId = taskIdFromLinkRow(r, kMatchTaskRoleTellen);
        final tsTaskId = taskIdFromLinkRow(
          r,
          kMatchTaskRoleTweedeScheidsrechter,
        );

        final fl =
            (r['fluiten_names'] as List<dynamic>?)
                ?.map((e) => e.toString().trim())
                .where((s) => s.isNotEmpty)
                .toList() ??
            const [];
        final te =
            (r['tellen_names'] as List<dynamic>?)
                ?.map((e) => e.toString().trim())
                .where((s) => s.isNotEmpty)
                .toList() ??
            const [];
        final ts =
            (r['tweede_scheidsrechter_names'] as List<dynamic>?)
                ?.map((e) => e.toString().trim())
                .where((s) => s.isNotEmpty)
                .toList() ??
            const [];

        if (flTaskId != null) out[flTaskId] = fl;
        if (teTaskId != null) out[teTaskId] = te;
        if (tsTaskId != null) out[tsTaskId] = ts;
      }
      return out;
    } catch (_) {
      // fallback below
    }

    // Fallback: load signups for all relevant task ids and resolve names best-effort.
    final taskIds = <int>{
      for (final m in _matches) ...[
        if (m.fluitenTaskId != null) m.fluitenTaskId!,
        if (m.tellenTaskId != null) m.tellenTaskId!,
        if (m.tweedeScheidsrechterTaskId != null) m.tweedeScheidsrechterTaskId!,
      ],
    }.toList();
    if (taskIds.isEmpty) return {};

    final sRes = await _client
        .from('club_task_signups')
        .select('task_id, profile_id')
        .inFilter('task_id', taskIds);
    final rows = (sRes as List<dynamic>).cast<Map<String, dynamic>>();

    final profileIds = <String>{};
    for (final r in rows) {
      final pid = r['profile_id']?.toString() ?? '';
      if (pid.isNotEmpty) profileIds.add(pid);
    }
    final namesById = await _loadProfileDisplayNames(profileIds);

    final out = <int, List<String>>{};
    for (final r in rows) {
      final tid = (r['task_id'] as num?)?.toInt();
      final pid = r['profile_id']?.toString() ?? '';
      if (tid == null || pid.isEmpty) continue;
      final name = (namesById[pid] ?? unknownUserName).trim();
      out.putIfAbsent(tid, () => []).add(name);
    }
    for (final entry in out.entries) {
      entry.value.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    }
    return out;
  }

  Future<Map<int, String>> _loadTeamNames({required List<int> teamIds}) async {
    if (teamIds.isEmpty) return {};

    final candidates = <String>[
      'team_name',
      'name',
      'short_name',
      'code',
      'team_code',
      'abbreviation',
    ];
    final idFields = <String>['team_id', 'id'];

    for (final idField in idFields) {
      for (final nameField in candidates) {
        try {
          final res = await _client
              .from('teams')
              .select('$idField, $nameField')
              .inFilter(idField, teamIds);
          final rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
          final map = <int, String>{};
          for (final row in rows) {
            final tid = (row[idField] as num?)?.toInt();
            if (tid == null) continue;
            final name = (row[nameField] ?? '').toString().trim();
            if (name.isNotEmpty) map[tid] = name;
          }
          if (map.isNotEmpty) return map;
        } catch (_) {
          // try next
        }
      }
    }
    return {};
  }

  Future<void> _toggleSignup(int taskId) async {
    final user = _client.auth.currentUser;
    if (user == null) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    final ctx = AppUserContext.of(context);
    final targetProfileId = matchTaskSignupProfileId(
      openScheidsrechtersTellersSignup:
          ctx.isInScheidsrechtersTellers &&
          widget.teamId == null &&
          widget.dashboardTeams.isEmpty &&
          widget.focusedTaskId == null,
      loggedInProfileId: ctx.loggedInProfileId,
      attendanceProfileId: ctx.attendanceProfileId,
    );

    final signedUp = _signedUpTaskIds.contains(taskId);
    String myName = _myDisplayName ?? '';
    if (myName.isEmpty) {
      final map = await _loadProfileDisplayNames({targetProfileId});
      myName = map[targetProfileId] ?? unknownUserName;
      if (mounted) _myDisplayName = myName;
    }

    // Optimistic update: update UI immediately
    final prevSignedUp = Set<int>.from(_signedUpTaskIds);
    final prevNames = Map<int, List<String>>.from(
      _signupNamesByTaskId.map((k, v) => MapEntry(k, List<String>.from(v))),
    );
    setState(() {
      if (signedUp) {
        _signedUpTaskIds = Set<int>.from(_signedUpTaskIds)..remove(taskId);
        final names = List<String>.from(_signupNamesByTaskId[taskId] ?? []);
        names.remove(myName);
        _signupNamesByTaskId = Map<int, List<String>>.from(_signupNamesByTaskId)
          ..[taskId] = names;
      } else {
        _signedUpTaskIds = Set<int>.from(_signedUpTaskIds)..add(taskId);
        final names = List<String>.from(_signupNamesByTaskId[taskId] ?? [])
          ..add(myName);
        names.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
        _signupNamesByTaskId = Map<int, List<String>>.from(_signupNamesByTaskId)
          ..[taskId] = names;
      }
    });

    try {
      if (signedUp) {
        await _client
            .from('club_task_signups')
            .delete()
            .eq('task_id', taskId)
            .eq('profile_id', targetProfileId);
      } else {
        await _client.from('club_task_signups').insert({
          'task_id': taskId,
          'profile_id': targetProfileId,
        });
      }
      await _load(ctx: ctx);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _signedUpTaskIds = prevSignedUp;
        _signupNamesByTaskId = prevNames;
      });
      showTopMessageWithMessenger(
        messenger,
        'Kan aanmelding niet wijzigen: $e',
        isError: true,
      );
    }
  }

  String _formatDateTime(DateTime dt) {
    final d = dt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${dutchWeekday(d)} ${two(d.day)}-${two(d.month)}-${d.year} ${two(d.hour)}:${two(d.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final ctx = AppUserContext.of(context);
    final user = _client.auth.currentUser;

    if (user == null) {
      return const Center(
        child: Text(
          'Log in om taken te bekijken.',
          style: TextStyle(color: AppColors.textSecondary),
        ),
      );
    }

    // Keep filters accessible even when a team has no matches or fails to load.
    final dashboard = widget.dashboardTeams.isNotEmpty;
    if (dashboard &&
        (_loading || _error != null || _schemaMissing || _matches.isEmpty)) {
      return RefreshIndicator(
        onRefresh: () => _refresh(ctx: ctx),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(16),
          children: [
            _dashboardHeader(),
            if (_loading)
              const LinearProgressIndicator()
            else if (_error != null || _schemaMissing)
              TextButton.icon(
                onPressed: () => _refresh(ctx: ctx),
                icon: const Icon(Icons.refresh),
                label: const Text('Taken opnieuw laden'),
              )
            else
              const Text('Geen aankomende teamtaken.'),
          ],
        ),
      );
    }
    // Always allow pull-to-refresh on this tab, even on empty/error states.
    if (_loading) {
      return RefreshIndicator(
        color: AppColors.primary,
        onRefresh: () => _refresh(ctx: ctx),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          children: const [
            SizedBox(height: 140),
            Center(child: CircularProgressIndicator(color: AppColors.primary)),
          ],
        ),
      );
    }

    if (_error != null) {
      if (!widget.showTechnicalErrors) {
        return RefreshIndicator(
          color: AppColors.primary,
          onRefresh: () => _refresh(ctx: ctx),
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            children: const [
              GlassCard(
                child: Padding(
                  padding: EdgeInsets.all(14),
                  child: Text(
                    'Geen teamtaken beschikbaar.\n\nSwipe omlaag om te verversen.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: AppColors.textSecondary),
                  ),
                ),
              ),
            ],
          ),
        );
      }
      return RefreshIndicator(
        color: AppColors.primary,
        onRefresh: () => _refresh(ctx: ctx),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          children: [
            GlassCard(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'Teamtaken konden niet laden',
                      style: TextStyle(
                        color: AppColors.onBackground,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      _error!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: AppColors.error),
                    ),
                    const SizedBox(height: 12),
                    if (_schemaMissing) ...[
                      const Text(
                        'Je Supabase tabellen voor taken zijn nog niet aangemaakt (of schema-cache is nog niet ververst).',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: AppColors.textSecondary),
                      ),
                      const SizedBox(height: 10),
                      const Text(
                        'Run `supabase/club_tasks_schema.sql` in Supabase.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: AppColors.textSecondary),
                      ),
                    ],
                    const SizedBox(height: 8),
                    const Text(
                      'Swipe omlaag om opnieuw te laden.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: AppColors.textSecondary),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    }

    if (_matches.isEmpty && _focusedStandaloneTask == null) {
      final emptyMessage = _noTeamMembership
          ? tasksEmptyMessage
          : ctx.isInScheidsrechtersTellers
          ? 'Geen actuele wedstrijden met open taken.\n\nSwipe omlaag om te verversen.'
          : 'Wedstrijdzaken heeft nog geen wedstrijden aan jouw team(s) gekoppeld.\n\nSwipe omlaag om te verversen.';
      return RefreshIndicator(
        color: AppColors.primary,
        onRefresh: () => _refresh(ctx: ctx),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          children: [
            GlassCard(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Text(
                  emptyMessage,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: AppColors.textSecondary),
                ),
              ),
            ),
          ],
        ),
      );
    }

    final focusedStandaloneTask = _focusedStandaloneTask;
    if (focusedStandaloneTask != null) {
      final taskId = focusedStandaloneTask.taskId;
      final names = _signupNamesByTaskId[taskId] ?? const <String>[];
      return RefreshIndicator(
        color: AppColors.primary,
        onRefresh: () => _refresh(ctx: ctx),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          children: [
            GlassCard(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      focusedStandaloneTask.title,
                      style: const TextStyle(
                        color: AppColors.onBackground,
                        fontSize: 17,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    if (focusedStandaloneTask.startsAt != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        _formatDateTime(focusedStandaloneTask.startsAt!),
                        style: const TextStyle(
                          color: AppColors.textSecondary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                    if (focusedStandaloneTask.location.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        focusedStandaloneTask.location,
                        style: const TextStyle(color: AppColors.textSecondary),
                      ),
                    ],
                    const SizedBox(height: 14),
                    SizedBox(
                      width: 190,
                      child: _TaskSignupButton(
                        role: focusedStandaloneTask.type,
                        taskId: taskId,
                        signedUp: _signedUpTaskIds.contains(taskId),
                        hasSignup: names.isNotEmpty,
                        onToggle: () => _toggleSignup(taskId),
                        subtitle: 'Aangemeld: ${_formatNames(names)}',
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      color: AppColors.primary,
      onRefresh: () => _refresh(ctx: ctx),
      child: ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        itemCount: _matches.length + (dashboard ? 1 : 0),
        separatorBuilder: (_, _) => const SizedBox(height: 12),
        itemBuilder: (context, index) {
          if (dashboard && index == 0) return _dashboardHeader();
          final m = _matches[dashboard ? index - 1 : index];
          final openStSignup = ctx.isInScheidsrechtersTellers;
          final teamLabel = m.linkedTeamId == null
              ? null
              : () {
                  final raw = (_teamNameById[m.linkedTeamId] ?? '').trim();
                  if (raw.isEmpty) return '(naam ontbreekt)';
                  return raw.startsWith('Team ')
                      ? raw
                      : NevoboApi.displayTeamName(raw);
                }();

          return GlassCard(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    children: [
                      Text(
                        NevoboApi.displayTeamCode(m.teamCode),
                        style: const TextStyle(
                          color: AppColors.onBackground,
                          fontWeight: FontWeight.w900,
                          fontSize: 16,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        _formatDateTime(m.startsAt),
                        style: const TextStyle(
                          color: AppColors.textSecondary,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    NevoboApi.displayTeamName(m.summary),
                    style: const TextStyle(
                      color: AppColors.onBackground,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  if (m.location.trim().isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      m.location.trim(),
                      style: const TextStyle(color: AppColors.textSecondary),
                    ),
                    MatchTravelRow(location: m.location),
                  ],
                  const SizedBox(height: 8),
                  if (teamLabel != null)
                    Text(
                      'Toegewezen aan: $teamLabel',
                      style: const TextStyle(color: AppColors.textSecondary),
                    )
                  else if (openStSignup)
                    const Text(
                      'Nog niet aan een team gekoppeld',
                      style: TextStyle(color: AppColors.textSecondary),
                    ),
                  const SizedBox(height: 12),
                  (() {
                    final canFluiten =
                        m.fluitenTaskId != null &&
                        _assignableTaskIds.contains(m.fluitenTaskId);
                    final canTellen =
                        m.tellenTaskId != null &&
                        _assignableTaskIds.contains(m.tellenTaskId);

                    final canTweedeScheidsrechter =
                        m.tweedeScheidsrechterTaskId != null &&
                        _assignableTaskIds.contains(
                          m.tweedeScheidsrechterTaskId,
                        );

                    final buttons = <Widget>[
                      if (canFluiten)
                        _TaskSignupButton(
                          role: kMatchTaskRoleFluiten,
                          taskId: m.fluitenTaskId,
                          hasSignup:
                              (_signupNamesByTaskId[m.fluitenTaskId!] ??
                                      const [])
                                  .isNotEmpty,
                          signedUp:
                              m.fluitenTaskId != null &&
                              _signedUpTaskIds.contains(m.fluitenTaskId),
                          onToggle: () => _toggleSignup(m.fluitenTaskId!),
                          subtitle:
                              'Aangemeld: ${_formatNames(_signupNamesByTaskId[m.fluitenTaskId!] ?? const [])}',
                        ),
                      if (canTellen)
                        _TaskSignupButton(
                          role: kMatchTaskRoleTellen,
                          taskId: m.tellenTaskId,
                          hasSignup:
                              (_signupNamesByTaskId[m.tellenTaskId!] ??
                                      const [])
                                  .isNotEmpty,
                          signedUp:
                              m.tellenTaskId != null &&
                              _signedUpTaskIds.contains(m.tellenTaskId),
                          onToggle: () => _toggleSignup(m.tellenTaskId!),
                          subtitle:
                              'Aangemeld: ${_formatNames(_signupNamesByTaskId[m.tellenTaskId!] ?? const [])}',
                        ),
                      if (canTweedeScheidsrechter)
                        _TaskSignupButton(
                          role: kMatchTaskRoleTweedeScheidsrechter,
                          taskId: m.tweedeScheidsrechterTaskId,
                          hasSignup:
                              (_signupNamesByTaskId[m
                                          .tweedeScheidsrechterTaskId!] ??
                                      const [])
                                  .isNotEmpty,
                          signedUp:
                              m.tweedeScheidsrechterTaskId != null &&
                              _signedUpTaskIds.contains(
                                m.tweedeScheidsrechterTaskId,
                              ),
                          onToggle: () =>
                              _toggleSignup(m.tweedeScheidsrechterTaskId!),
                          subtitle:
                              'Aangemeld: ${_formatNames(_signupNamesByTaskId[m.tweedeScheidsrechterTaskId!] ?? const [])}',
                        ),
                    ];

                    if (buttons.isEmpty) return const SizedBox.shrink();
                    return Column(children: buttons);
                  })(),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  bool _showMore = false;
  Widget _dashboardHeader() {
    const heading = TextStyle(
      color: AppColors.darkBlue,
      fontSize: 21,
      fontWeight: FontWeight.w800,
    );
    final mine = <({int id, String role, _LinkedMatchTasks match})>[];
    for (final m in _matches) {
      for (final entry in {
        'Fluiten': m.fluitenTaskId,
        'Tellen': m.tellenTaskId,
        '2de scheids': m.tweedeScheidsrechterTaskId,
      }.entries) {
        final id = entry.value;
        if (id != null &&
            _signedUpTaskIds.contains(id) &&
            _assignableTaskIds.contains(id)) {
          mine.add((id: id, role: entry.key, match: m));
        }
      }
    }
    mine.sort((a, b) => a.match.startsAt.compareTo(b.match.startsAt));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ClubSectionBanner.tasks(onPressed: widget.onOverview),
        const SizedBox(height: 12),
        if (!_loading && _error == null && mine.isEmpty)
          const Text(
            'Geen aanmeldingen voor deze selectie.',
            style: TextStyle(color: AppColors.textSecondary),
          ),
        for (final task in mine.take(_showMore ? mine.length : 2)) ...[
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Container(
              width: 44,
              height: 46,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: AppColors.darkBlue,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '${dutchWeekday(task.match.startsAt.toLocal()).substring(0, 2).toUpperCase()}\n${task.match.startsAt.toLocal().day}',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                  fontSize: 13,
                ),
              ),
            ),
            title: Text(
              '${task.role} bij Minerva ${NevoboApi.displayTeamCode(task.match.teamCode)}',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            subtitle: Text(
              '${_formatDateTime(task.match.startsAt)} · ${task.match.location}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => widget.onFocus!(task.id),
          ),
          const Divider(height: 1),
        ],
        if (mine.length > 2)
          TextButton(
            onPressed: () => setState(() => _showMore = !_showMore),
            child: Text(
              _showMore ? 'Minder tonen' : 'Alle ${mine.length} taken',
            ),
          ),
        const SizedBox(height: 20),
        const Text('Teamtaken', style: heading),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (widget.dashboardTeams.length > 1)
              AppFilterChip(
                label: 'Alle',
                selected: widget.teamId == null,
                onSelected: (_) => widget.onFilter!(null),
              ),
            for (final t in widget.dashboardTeams)
              Tooltip(
                message: '${t.displayLabel} · ${_taskRoleLabel(t.role)}',
                child: AppFilterChip(
                  label: _taskTeamCode(t),
                  selected: t.teamId == widget.teamId,
                  onSelected: (_) => widget.onFilter!(t.teamId),
                ),
              ),
          ],
        ),
        const SizedBox(height: 10),
      ],
    );
  }
}

class _LinkedMatchTasks {
  final String matchKey;
  final String teamCode;
  final DateTime startsAt;
  final String summary;
  final String location;
  final int? linkedTeamId;
  final int? fluitenTaskId;
  final int? tellenTaskId;
  final int? tweedeScheidsrechterTaskId;

  const _LinkedMatchTasks({
    required this.matchKey,
    required this.teamCode,
    required this.startsAt,
    required this.summary,
    required this.location,
    required this.linkedTeamId,
    required this.fluitenTaskId,
    required this.tellenTaskId,
    required this.tweedeScheidsrechterTaskId,
  });

  bool containsTask(int taskId) =>
      fluitenTaskId == taskId ||
      tellenTaskId == taskId ||
      tweedeScheidsrechterTaskId == taskId;

  Map<String, dynamic> toJson() => {
    'match_key': matchKey,
    'team_code': teamCode,
    'starts_at': startsAt.toIso8601String(),
    'summary': summary,
    'location': location,
    'linked_team_id': linkedTeamId,
    'fluiten_task_id': fluitenTaskId,
    'tellen_task_id': tellenTaskId,
    'tweede_scheidsrechter_task_id': tweedeScheidsrechterTaskId,
  };

  factory _LinkedMatchTasks.fromJson(Map<String, dynamic> row) {
    return _LinkedMatchTasks(
      matchKey: (row['match_key'] ?? '').toString(),
      teamCode: (row['team_code'] ?? '').toString(),
      startsAt: DateTime.parse(row['starts_at'].toString()),
      summary: (row['summary'] ?? '').toString(),
      location: (row['location'] ?? '').toString(),
      linkedTeamId: (row['linked_team_id'] as num?)?.toInt(),
      fluitenTaskId: (row['fluiten_task_id'] as num?)?.toInt(),
      tellenTaskId: (row['tellen_task_id'] as num?)?.toInt(),
      tweedeScheidsrechterTaskId: (row['tweede_scheidsrechter_task_id'] as num?)
          ?.toInt(),
    );
  }
}

class _FocusedTeamTask {
  final int taskId;
  final String title;
  final String type;
  final DateTime? startsAt;
  final String location;

  const _FocusedTeamTask({
    required this.taskId,
    required this.title,
    required this.type,
    required this.startsAt,
    required this.location,
  });

  factory _FocusedTeamTask.fromRow(Map<String, dynamic> row) {
    return _FocusedTeamTask(
      taskId: (row['task_id'] as num).toInt(),
      title: (row['title'] ?? 'Teamtaak').toString(),
      type: (row['type'] ?? 'taak').toString(),
      startsAt: DateTime.tryParse((row['starts_at'] ?? '').toString()),
      location: (row['location'] ?? '').toString().trim(),
    );
  }
}

String _officialLabel(String role) => switch (role) {
  kMatchTaskRoleFluiten => 'Scheidsrechter',
  kMatchTaskRoleTweedeScheidsrechter => '2de scheids / begeleider',
  kMatchTaskRoleTellen => 'Teller',
  _ => matchTaskDisplayLabel(role),
};

IconData _officialIcon(String role) => switch (role) {
  kMatchTaskRoleFluiten => Icons.sports_outlined,
  kMatchTaskRoleTweedeScheidsrechter => Icons.supervisor_account_outlined,
  kMatchTaskRoleTellen => Icons.scoreboard_outlined,
  _ => Icons.assignment_outlined,
};

Widget _officialInfoRow({required String role, required List<String> names}) {
  final isAssigned = names.isNotEmpty;
  return MatchInfoRow(
    icon: _officialIcon(role),
    label: _officialLabel(role),
    value: isAssigned ? _formatOfficialNames(names) : 'Nog niet ingedeeld',
    color: isAssigned ? AppColors.success : AppColors.warning,
  );
}

String _formatOfficialNames(List<String> names) {
  if (names.length <= 3) return names.join(', ');
  return '${names.take(3).join(', ')} +${names.length - 3}';
}

class _TaskSignupButton extends StatelessWidget {
  final String role;
  final int? taskId;
  final bool signedUp;
  final bool hasSignup;
  final VoidCallback? onToggle;
  final String? subtitle;

  const _TaskSignupButton({
    required this.role,
    required this.taskId,
    required this.signedUp,
    required this.hasSignup,
    required this.onToggle,
    required this.subtitle,
  });

  @override
  Widget build(BuildContext context) {
    final label = _officialLabel(role);
    final icon = _officialIcon(role);
    final disabled = taskId == null || onToggle == null;
    final effectiveSignedUp = !disabled && signedUp;
    final occupied = !disabled && (hasSignup || signedUp);
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 19, color: AppColors.darkBlue),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                label,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
        if (subtitle != null)
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Text(
              !occupied && !disabled ? 'Nog open' : subtitle!,
              style: TextStyle(
                color: occupied ? AppColors.textSecondary : AppColors.warning,
                fontWeight: FontWeight.w600,
                fontSize: 13,
              ),
            ),
          ),
      ],
    );
    final button = occupied
        ? FilledButton(
            onPressed: onToggle,
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.error,
              foregroundColor: Colors.white,
            ),
            child: Text(effectiveSignedUp ? 'Afmelden' : 'Ook aanmelden'),
          )
        : OutlinedButton(
            onPressed: disabled ? null : onToggle,
            style: OutlinedButton.styleFrom(
              backgroundColor: Colors.white,
              foregroundColor: AppColors.darkBlue,
              side: const BorderSide(color: AppColors.darkBlue),
            ),
            child: Text(disabled ? 'Niet beschikbaar' : 'Aanmelden'),
          );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: LayoutBuilder(
        builder: (context, box) {
          if (box.maxWidth < 320 ||
              MediaQuery.textScalerOf(context).scale(14) > 16) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [details, const SizedBox(height: 6), button],
            );
          }
          return Row(
            children: [
              Expanded(child: details),
              const SizedBox(width: 8),
              button,
            ],
          );
        },
      ),
    );
  }
}

class _OverviewHomeMatchesView extends StatefulWidget {
  const _OverviewHomeMatchesView({
    this.allowManage = false,
    this.allowSignupForAll = false,
    this.showTechnicalErrors = false,
  });

  /// Bij commissies: true (koppelen/verdelen). Bij Taken-overzicht: false (alleen weergave).
  final bool allowManage;

  /// S/T-modus: echte S/T-leden mogen zich voor alle drie de functies aanmelden.
  final bool allowSignupForAll;

  /// Alleen true voor Commissies > Wedstrijdzaken (technische foutdetails tonen).
  final bool showTechnicalErrors;

  @override
  State<_OverviewHomeMatchesView> createState() =>
      _OverviewHomeMatchesViewState();
}

class _OverviewHomeMatchesViewState extends State<_OverviewHomeMatchesView> {
  final SupabaseClient _client = Supabase.instance.client;

  bool _loading = true;
  String? _error;
  List<_HomeMatch> _matches = const [];
  List<String> _warnings = const [];
  Map<String, _MatchLinkStatus> _statusByKey = const {};
  bool _supabaseLinkTableMissing = false;
  Map<String, Map<String, dynamic>> _linkRowsByKey = const {};
  Map<String, _MatchSignupSummary> _signupsByKey = const {};
  Map<int, int> _teamIdByTaskId =
      const {}; // task_id -> team_id (from club_task_team_assignments)
  Set<int> _mySignedUpTaskIds = const {};

  bool _teamsLoading = false;
  List<_TeamOption> _teams = const [];
  Map<int, String> _teamLabelById = const {};
  Map<String, int> _teamIdByCode = const {};

  @override
  void initState() {
    super.initState();
    _ensureTeamsLoaded();
    _load();
  }

  bool _isHomeMatch(String summary) {
    final s = summary.trim().toLowerCase();
    if (s.isEmpty) return false;
    final parts = s.split(' - ');
    if (parts.isNotEmpty) return parts.first.trim().contains('minerva');
    return s.startsWith('minerva');
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      _warnings = const [];
      _statusByKey = const {};
      _supabaseLinkTableMissing = false;
      _linkRowsByKey = const {};
      _signupsByKey = const {};
      _teamIdByTaskId = const {};
      _mySignedUpTaskIds = const {};
    });

    try {
      if (widget.allowSignupForAll) {
        final now = DateTime.now();
        final cutoff = homeMatchActiveCutoffUtc(now: now).toIso8601String();
        List<Map<String, dynamic>> rows;
        try {
          final res = await _client
              .from('nevobo_home_matches')
              .select(kNevoboHomeMatchesTaskSelectColumns)
              .gte('starts_at', cutoff)
              .order('starts_at', ascending: true)
              .limit(2000);
          rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
        } catch (e) {
          if (!isMissingTweedeScheidsrechterColumn(e)) rethrow;
          final res = await _client
              .from('nevobo_home_matches')
              .select(kNevoboHomeMatchesTaskSelectColumnsLegacy)
              .gte('starts_at', cutoff)
              .order('starts_at', ascending: true)
              .limit(2000);
          rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
        }
        final matchesByKey = <String, _HomeMatch>{};
        final linkRows = <String, Map<String, dynamic>>{};
        for (final row in rows) {
          final teamCode = (row['team_code'] ?? '').toString().trim();
          final startsAt = DateTime.tryParse(
            (row['starts_at'] ?? '').toString(),
          );
          if (teamCode.isEmpty || startsAt == null) continue;
          if (!isHomeMatchStillActive(startsAt, now: now)) continue;
          if (!hasAnyMatchTaskId(
            fluitenTaskId: taskIdFromLinkRow(row, kMatchTaskRoleFluiten),
            tellenTaskId: taskIdFromLinkRow(row, kMatchTaskRoleTellen),
            tweedeScheidsrechterTaskId: taskIdFromLinkRow(
              row,
              kMatchTaskRoleTweedeScheidsrechter,
            ),
          )) {
            continue;
          }
          final match = _HomeMatch(
            teamCode: teamCode,
            start: startsAt.toLocal(),
            summary: (row['summary'] ?? '').toString().trim(),
            location: (row['location'] ?? '').toString().trim(),
          );
          final localKey = _matchKey(match);
          final existing = linkRows[localKey];
          matchesByKey.putIfAbsent(localKey, () => match);
          linkRows[localKey] = _mergeMatchLinkRows(existing, row);
        }
        final out = matchesByKey.values.toList();
        out.sort((a, b) => a.start.compareTo(b.start));
        final keys = out.map(_matchKey).toList();
        final teamIdByTaskId = await _loadTeamAssignmentsForLinkRows(linkRows);
        final signups = await _loadSignupsByMatchKey(
          keys: keys,
          linkRows: linkRows,
        );
        final mySignedUpTaskIds = await _loadMySignedUpTaskIds(
          linkRows: linkRows,
        );
        if (!mounted) return;
        setState(() {
          _matches = out;
          _warnings = const [];
          _statusByKey = const {};
          _supabaseLinkTableMissing = false;
          _linkRowsByKey = linkRows;
          _signupsByKey = signups;
          _teamIdByTaskId = teamIdByTaskId;
          _mySignedUpTaskIds = mySignedUpTaskIds;
          _loading = false;
        });
        return;
      }

      // Alle teams uit Supabase (zelfde bron als Standen/Teams-tab), niet alleen de 4 fallback-teams.
      final withIds = await NevoboApi.loadTeamsFromSupabaseWithIds(
        client: _client,
        excludeTrainingOnly: false,
      );
      final teams = withIds.map((e) => e.team).toList();

      final now = DateTime.now();
      final to = now.add(const Duration(days: 365));

      final out = <_HomeMatch>[];
      final seen = <String>{};
      final warnings = <String>[];

      for (final team in teams) {
        List<NevoboMatch> matches = const [];
        try {
          matches = await NevoboApi.fetchMatchesForTeam(team: team);
        } catch (e) {
          warnings.add('${team.code}: $e');
          continue;
        }
        for (final m in matches) {
          final start = m.start;
          if (start == null) continue;
          // Toekomstige en lopende wedstrijden, tot twee uur na de start.
          if (!isMatchStillVisible(start, now: now) || start.isAfter(to)) {
            continue;
          }
          if (!_isHomeMatch(m.summary)) continue;

          final key =
              '${team.code}|${start.toUtc().toIso8601String()}|${m.summary.trim()}';
          if (!seen.add(key)) continue;

          out.add(
            _HomeMatch(
              teamCode: team.code,
              start: start,
              summary: m.summary.trim(),
              location: (m.location ?? '').trim(),
            ),
          );
        }
      }

      out.sort((a, b) => a.start.compareTo(b.start));

      // Persist to Supabase (for Google Sheet sync + linking state).
      final keys = out.map(_matchKey).toSet().toList();
      final linkRows = await _upsertAndLoadLinkRows(matches: out);
      if (linkRows == null) {
        // Table missing or not accessible; we keep going without Supabase status.
        _supabaseLinkTableMissing = true;
      }

      final teamIdByTaskId = linkRows != null
          ? await _loadTeamAssignmentsForLinkRows(linkRows)
          : <int, int>{};

      final statuses = linkRows == null
          ? <String, _MatchLinkStatus>{}
          : _statusesFromLinkRows(
              keys: keys,
              rows: linkRows,
              teamIdByTaskId: teamIdByTaskId,
            );

      final signups = linkRows == null
          ? <String, _MatchSignupSummary>{}
          : await _loadSignupsByMatchKey(keys: keys, linkRows: linkRows);
      final mySignedUpTaskIds = widget.allowSignupForAll && linkRows != null
          ? await _loadMySignedUpTaskIds(linkRows: linkRows)
          : <int>{};

      if (!mounted) return;
      setState(() {
        _matches = out;
        _warnings = warnings;
        _statusByKey = statuses;
        _linkRowsByKey = linkRows ?? const {};
        _signupsByKey = signups;
        _teamIdByTaskId = teamIdByTaskId;
        _mySignedUpTaskIds = mySignedUpTaskIds;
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

  Future<void> refresh() async {
    await _load();
  }

  Future<Set<int>> _loadMySignedUpTaskIds({
    required Map<String, Map<String, dynamic>> linkRows,
  }) async {
    final ctx = AppUserContext.of(context);
    final targetProfileId = matchTaskSignupProfileId(
      openScheidsrechtersTellersSignup: widget.allowSignupForAll,
      loggedInProfileId: ctx.loggedInProfileId,
      attendanceProfileId: ctx.attendanceProfileId,
    );
    final taskIds = <int>{};
    for (final row in linkRows.values) {
      for (final role in kMatchTaskRoles) {
        final id = taskIdFromLinkRow(row, role);
        if (id != null) taskIds.add(id);
      }
    }
    if (taskIds.isEmpty) return {};
    try {
      final res = await _client
          .from('club_task_signups')
          .select('task_id')
          .eq('profile_id', targetProfileId)
          .inFilter('task_id', taskIds.toList());
      final rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
      final out = <int>{};
      for (final r in rows) {
        final id = (r['task_id'] as num?)?.toInt();
        if (id != null) out.add(id);
      }
      return out;
    } catch (_) {
      return {};
    }
  }

  Future<void> _toggleSignupForTask(int taskId) async {
    final ctx = AppUserContext.of(context);
    final profileId = matchTaskSignupProfileId(
      openScheidsrechtersTellersSignup: widget.allowSignupForAll,
      loggedInProfileId: ctx.loggedInProfileId,
      attendanceProfileId: ctx.attendanceProfileId,
    );
    final signed = _mySignedUpTaskIds.contains(taskId);
    final previous = Set<int>.from(_mySignedUpTaskIds);
    setState(() {
      _mySignedUpTaskIds = Set<int>.from(_mySignedUpTaskIds);
      if (signed) {
        _mySignedUpTaskIds.remove(taskId);
      } else {
        _mySignedUpTaskIds.add(taskId);
      }
    });
    try {
      if (signed) {
        await _client
            .from('club_task_signups')
            .delete()
            .eq('task_id', taskId)
            .eq('profile_id', profileId);
      } else {
        await _client.from('club_task_signups').insert({
          'task_id': taskId,
          'profile_id': profileId,
        });
      }
      await _load();
    } catch (e) {
      if (!mounted) return;
      setState(() => _mySignedUpTaskIds = previous);
      showTopMessage(context, _signupErrorMessage(e), isError: true);
    }
  }

  /// Gebruiksvriendelijke melding bij RLS/permission-fout (42501, Forbidden).
  static String _signupErrorMessage(Object e) {
    if (e is PostgrestException) {
      final code = e.code;
      final msg = e.message.toLowerCase();
      if (code == '42501' ||
          msg.contains('row-level security') ||
          msg.contains('forbidden')) {
        return 'Je bent niet bevoegd om jezelf hier aan te melden.';
      }
    }
    return 'Aanmelden mislukt: $e';
  }

  Future<void> _signupForMatchRole(_HomeMatch match, String role) async {
    final link = _linkRowsByKey[_matchKey(match)];
    final taskId = taskIdFromLinkRow(link, role);
    if (taskId == null) {
      if (!mounted) return;
      showTopMessage(
        context,
        'Deze taak is nog niet beschikbaar. Wedstrijdzaken moet deze eerst koppelen.',
        isError: true,
      );
      return;
    }
    try {
      await _toggleSignupForTask(taskId);
    } catch (e) {
      if (!mounted) return;
      showTopMessage(context, _signupErrorMessage(e), isError: true);
    }
  }

  String _formatDate(DateTime dt) {
    final d = dt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${dutchWeekday(d)} ${two(d.day)}-${two(d.month)}-${d.year}';
  }

  String _formatTime(DateTime dt) {
    final d = dt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(d.hour)}:${two(d.minute)}';
  }

  String _matchKey(_HomeMatch m) {
    return nevoboMatchKey(teamCode: m.teamCode, start: m.start);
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

  Future<Map<String, _MatchSignupSummary>> _loadSignupsByMatchKey({
    required List<String> keys,
    required Map<String, Map<String, dynamic>> linkRows,
  }) async {
    // Preferred: use RPC that already resolves names (security definer)
    try {
      final res = await _client.rpc('get_sheet_home_matches');
      final rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
      final out = <String, _MatchSignupSummary>{};
      final wanted = keys.toSet();
      final localKeyByStoredKey = <String, String>{};
      for (final entry in linkRows.entries) {
        final sourceKeys = entry.value['_source_match_keys'];
        if (sourceKeys is Iterable) {
          for (final sourceKey in sourceKeys) {
            final storedKey = sourceKey.toString().trim();
            if (storedKey.isNotEmpty) {
              localKeyByStoredKey[storedKey] = entry.key;
            }
          }
        }
        final primaryKey = (entry.value['match_key'] ?? '').toString().trim();
        if (primaryKey.isNotEmpty) localKeyByStoredKey[primaryKey] = entry.key;
      }

      for (final r in rows) {
        final storedKey = (r['match_key'] ?? '').toString().trim();
        final key = wanted.contains(storedKey)
            ? storedKey
            : localKeyByStoredKey[storedKey];
        if (key == null || !wanted.contains(key)) continue;

        final fl =
            (r['fluiten_names'] as List<dynamic>?)
                ?.map((e) => e.toString().trim())
                .where((s) => s.isNotEmpty)
                .toList() ??
            const [];
        final te =
            (r['tellen_names'] as List<dynamic>?)
                ?.map((e) => e.toString().trim())
                .where((s) => s.isNotEmpty)
                .toList() ??
            const [];
        final ts =
            (r['tweede_scheidsrechter_names'] as List<dynamic>?)
                ?.map((e) => e.toString().trim())
                .where((s) => s.isNotEmpty)
                .toList() ??
            const [];
        out[key] = _MatchSignupSummary(
          fluitenNames: fl,
          tellenNames: te,
          tweedeScheidsrechterNames: ts,
        );
      }
      return out;
    } catch (_) {
      // fallback below
    }

    final taskIds = <int>{};
    final taskIdToKeyAndType = <int, (String, String)>{};
    for (final entry in linkRows.entries) {
      final key = entry.key;
      final row = entry.value;
      for (final role in kMatchTaskRoles) {
        final id = taskIdFromLinkRow(row, role);
        if (id != null) {
          taskIds.add(id);
          taskIdToKeyAndType[id] = (key, role);
        }
      }
    }

    if (taskIds.isEmpty) return {};

    final signupRows = await _client
        .from('club_task_signups')
        .select('task_id, profile_id')
        .inFilter('task_id', taskIds.toList());
    final rows = (signupRows as List<dynamic>).cast<Map<String, dynamic>>();

    final profileIds = <String>{};
    for (final r in rows) {
      final pid = r['profile_id']?.toString() ?? '';
      if (pid.isNotEmpty) profileIds.add(pid);
    }

    final namesById = await _loadProfileDisplayNames(profileIds);

    final namesByKeyAndRole = <String, Map<String, List<String>>>{};
    for (final r in rows) {
      final taskId = (r['task_id'] as num?)?.toInt();
      final profileId = r['profile_id']?.toString() ?? '';
      if (taskId == null || profileId.isEmpty) continue;
      final mapping = taskIdToKeyAndType[taskId];
      if (mapping == null) continue;
      final key = mapping.$1;
      final type = mapping.$2;
      final name = (namesById[profileId] ?? unknownUserName).trim();
      namesByKeyAndRole
          .putIfAbsent(key, () => {})
          .putIfAbsent(type, () => [])
          .add(name);
    }

    final out = <String, _MatchSignupSummary>{};
    for (final key in keys) {
      final byRole = namesByKeyAndRole[key] ?? const {};
      final fl = List<String>.from(byRole[kMatchTaskRoleFluiten] ?? const []);
      final te = List<String>.from(byRole[kMatchTaskRoleTellen] ?? const []);
      final ts = List<String>.from(
        byRole[kMatchTaskRoleTweedeScheidsrechter] ?? const [],
      );
      if (fl.isEmpty && te.isEmpty && ts.isEmpty) continue;
      fl.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
      te.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
      ts.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
      out[key] = _MatchSignupSummary(
        fluitenNames: fl,
        tellenNames: te,
        tweedeScheidsrechterNames: ts,
      );
    }
    return out;
  }

  /// Laadt team_id per task_id uit club_task_team_assignments.
  Future<Map<int, int>> _loadTeamAssignmentsForLinkRows(
    Map<String, Map<String, dynamic>> linkRows,
  ) async {
    final taskIds = <int>{};
    for (final row in linkRows.values) {
      for (final role in kMatchTaskRoles) {
        final id = taskIdFromLinkRow(row, role);
        if (id != null) taskIds.add(id);
      }
    }
    return _loadTeamAssignmentsForTaskIds(taskIds.toList());
  }

  int? _linkedTeamIdForRole(_HomeMatch m, String role) {
    final row = _linkRowsByKey[_matchKey(m)];
    final taskId = taskIdFromLinkRow(row, role);
    return taskId != null ? _teamIdByTaskId[taskId] : null;
  }

  Map<String, dynamic> _mergeMatchLinkRows(
    Map<String, dynamic>? current,
    Map<String, dynamic> candidate,
  ) {
    final merged = <String, dynamic>{...?current, ...candidate};
    for (final role in kMatchTaskRoles) {
      final column = matchTaskIdColumnForRole(role);
      merged[column] = candidate[column] ?? current?[column];
    }
    merged['linked_team_id'] =
        candidate['linked_team_id'] ?? current?['linked_team_id'];

    final sourceKeys = <String>{};
    void addSourceKeys(Map<String, dynamic>? row) {
      if (row == null) return;
      final stored = (row['match_key'] ?? '').toString().trim();
      if (stored.isNotEmpty) sourceKeys.add(stored);
      final existingSources = row['_source_match_keys'];
      if (existingSources is Iterable) {
        sourceKeys.addAll(
          existingSources
              .map((key) => key.toString().trim())
              .where((key) => key.isNotEmpty),
        );
      }
    }

    addSourceKeys(current);
    addSourceKeys(candidate);
    merged['_source_match_keys'] = sourceKeys.toList(growable: false);
    return merged;
  }

  Future<Map<String, Map<String, dynamic>>?> _selectLinkRowsForMatches(
    List<_HomeMatch> matches,
  ) async {
    if (matches.isEmpty) return <String, Map<String, dynamic>>{};
    final starts = matches.map((match) => match.start.toUtc()).toList()..sort();
    final from = starts.first.subtract(const Duration(minutes: 5));
    final through = starts.last.add(const Duration(minutes: 5));

    Object res;
    try {
      res = await _client
          .from('nevobo_home_matches')
          .select(kNevoboHomeMatchesTaskSelectColumns)
          .gte('starts_at', from.toIso8601String())
          .lte('starts_at', through.toIso8601String())
          .limit(2000);
    } catch (e) {
      if (!isMissingTweedeScheidsrechterColumn(e)) rethrow;
      res = await _client
          .from('nevobo_home_matches')
          .select(kNevoboHomeMatchesTaskSelectColumnsLegacy)
          .gte('starts_at', from.toIso8601String())
          .lte('starts_at', through.toIso8601String())
          .limit(2000);
    }

    final targets = matches
        .map(
          (match) => MatchKeyTarget(
            matchKey: _matchKey(match),
            teamCode: match.teamCode,
            start: match.start,
          ),
        )
        .toList();
    final out = <String, Map<String, dynamic>>{};
    for (final row in (res as List<dynamic>).cast<Map<String, dynamic>>()) {
      final localKey = resolveLocalMatchKey(
        matches: targets,
        rowKey: (row['match_key'] ?? '').toString(),
        teamCode: row['team_code']?.toString(),
        startsAt: row['starts_at'],
      );
      if (localKey == null) continue;
      out[localKey] = _mergeMatchLinkRows(out[localKey], row);
    }
    return out;
  }

  Future<Map<String, dynamic>?> _selectLinkRowForKey(String key) async {
    try {
      return await _client
          .from('nevobo_home_matches')
          .select(kNevoboHomeMatchesLinkSelectColumns)
          .eq('match_key', key)
          .maybeSingle();
    } catch (e) {
      if (!isMissingTweedeScheidsrechterColumn(e)) rethrow;
      return await _client
          .from('nevobo_home_matches')
          .select(kNevoboHomeMatchesLinkSelectColumnsLegacy)
          .eq('match_key', key)
          .maybeSingle();
    }
  }

  Future<void> _ensureTeamsLoaded() async {
    if (_teamsLoading) return;
    if (_teams.isNotEmpty) return;
    _teamsLoading = true;
    try {
      final list = await _fetchTeams();
      final labelById = <int, String>{};
      final idByCode = <String, int>{};
      for (final t in list) {
        labelById[t.teamId] = t.label;
        final c = (t.code ?? '').trim().toUpperCase();
        if (c.isNotEmpty) idByCode[c] = t.teamId;
      }
      if (!mounted) return;
      setState(() {
        _teams = list;
        _teamLabelById = labelById;
        _teamIdByCode = idByCode;
      });
    } finally {
      _teamsLoading = false;
    }
  }

  String _teamLabel(int teamId) =>
      (_teamLabelById[teamId] ?? '(naam ontbreekt)').trim();

  Future<Map<String, Map<String, dynamic>>?> _upsertAndLoadLinkRows({
    required List<_HomeMatch> matches,
  }) async {
    if (matches.isEmpty) return <String, Map<String, dynamic>>{};

    Map<String, Map<String, dynamic>> existing;
    try {
      existing = await _selectLinkRowsForMatches(matches) ?? {};
    } catch (_) {
      existing = {};
    }

    final missingMatches = matches
        .where((match) => !existing.containsKey(_matchKey(match)))
        .toList();
    if (missingMatches.isEmpty) return existing;

    // Sla alleen nog onbekende wedstrijden op. Zo overschrijft een nieuw
    // sleutelformaat nooit een oudere rij waaraan al officials zijn gekoppeld.
    final rows = missingMatches
        .map(
          (m) => {
            'match_key': _matchKey(m),
            'team_code': m.teamCode,
            'starts_at': m.start.toUtc().toIso8601String(),
            'summary': m.summary,
            'location': m.location,
            'updated_by': _client.auth.currentUser?.id,
          },
        )
        .toList();

    try {
      await _client.from('nevobo_home_matches').upsert(rows);
    } catch (e) {
      final msg = e.toString();
      // Table missing / schema cache
      if (msg.contains('PGRST205') ||
          msg.contains('schema cache') ||
          msg.contains(
            "Could not find the table 'public.nevobo_home_matches'",
          )) {
        return existing.isEmpty ? null : existing;
      }
      // RLS/other errors -> still return null and show warning
      return existing.isEmpty ? null : existing;
    }

    try {
      return await _selectLinkRowsForMatches(matches);
    } catch (_) {
      return existing.isEmpty ? null : existing;
    }
  }

  Map<String, _MatchLinkStatus> _statusesFromLinkRows({
    required List<String> keys,
    required Map<String, Map<String, dynamic>> rows,
    required Map<int, int> teamIdByTaskId,
  }) {
    final out = <String, _MatchLinkStatus>{};
    for (final key in keys) {
      final r = rows[key];
      final fluitenId = taskIdFromLinkRow(r, kMatchTaskRoleFluiten);
      final tellenId = taskIdFromLinkRow(r, kMatchTaskRoleTellen);
      final tweedeId = taskIdFromLinkRow(r, kMatchTaskRoleTweedeScheidsrechter);

      out[key] = _MatchLinkStatus(
        hasFluiten: fluitenId != null,
        hasTellen: tellenId != null,
        hasTweedeScheidsrechter: tweedeId != null,
        fluitenAssigned: fluitenId != null && teamIdByTaskId[fluitenId] != null,
        tellenAssigned: tellenId != null && teamIdByTaskId[tellenId] != null,
        tweedeScheidsrechterAssigned:
            tweedeId != null && teamIdByTaskId[tweedeId] != null,
      );
    }
    return out;
  }

  Future<void> _refreshStatusForKey(String key) async {
    final byKind = await _taskIdByKindForMatchKey(key);
    final ids = byKind.values.toList();

    final assigned = <int>{};
    if (ids.isNotEmpty) {
      try {
        final res = await _client
            .from('club_task_team_assignments')
            .select('task_id')
            .inFilter('task_id', ids);
        final rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
        for (final r in rows) {
          final tid = (r['task_id'] as num?)?.toInt();
          if (tid != null) assigned.add(tid);
        }
      } catch (_) {
        // ignore
      }
    }

    final fluitenId = byKind[kMatchTaskRoleFluiten];
    final tellenId = byKind[kMatchTaskRoleTellen];
    final tweedeId = byKind[kMatchTaskRoleTweedeScheidsrechter];
    final status = _MatchLinkStatus(
      hasFluiten: fluitenId != null,
      hasTellen: tellenId != null,
      hasTweedeScheidsrechter: tweedeId != null,
      fluitenAssigned: fluitenId != null && assigned.contains(fluitenId),
      tellenAssigned: tellenId != null && assigned.contains(tellenId),
      tweedeScheidsrechterAssigned:
          tweedeId != null && assigned.contains(tweedeId),
    );

    if (!mounted) return;
    setState(() {
      _statusByKey = {..._statusByKey, key: status};
    });
  }

  Future<void> _refreshLinkRowForKey(String key) async {
    try {
      final Map<String, dynamic>? row = await _selectLinkRowForKey(key);
      if (!mounted) return;
      if (row == null) return;

      final taskIds = <int>[...taskIdsByRoleFromLinkRow(row).values];
      final teamIdByTaskId = taskIds.isNotEmpty
          ? await _loadTeamAssignmentsForTaskIds(taskIds)
          : <int, int>{};

      if (!mounted) return;
      setState(() {
        _linkRowsByKey = {..._linkRowsByKey, key: row};
        final updatedTeamIds = Map<int, int>.from(_teamIdByTaskId);
        for (final tid in taskIds) {
          updatedTeamIds.remove(tid);
        }
        updatedTeamIds.addAll(teamIdByTaskId);
        _teamIdByTaskId = updatedTeamIds;
      });
    } catch (_) {
      // ignore
    }
  }

  Future<Map<int, int>> _loadTeamAssignmentsForTaskIds(
    List<int> taskIds,
  ) async {
    if (taskIds.isEmpty) return {};
    try {
      final res = await _client
          .from('club_task_team_assignments')
          .select('task_id, team_id')
          .inFilter('task_id', taskIds);
      final rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
      final out = <int, int>{};
      for (final r in rows) {
        final tid = (r['task_id'] as num?)?.toInt();
        final teamId = (r['team_id'] as num?)?.toInt();
        if (tid != null && teamId != null && !out.containsKey(tid)) {
          out[tid] = teamId;
        }
      }
      return out;
    } catch (_) {
      return {};
    }
  }

  Widget _statusButtonsForMatch(_HomeMatch match, AppUserContext ctx) {
    final key = _matchKey(match);
    final s = _statusByKey[key] ?? const _MatchLinkStatus.empty();

    final canTap = widget.allowManage && ctx.canManageTasks;

    Widget linkButton(String role, bool assigned, int? linkedTeamId) {
      final label = matchTaskDisplayLabel(role);
      final teamTextUnder = linkedTeamId != null
          ? _teamLabel(linkedTeamId)
          : 'Niet gekoppeld';
      final border = assigned ? AppColors.primary : AppColors.textSecondary;
      final text = assigned ? AppColors.primary : AppColors.textSecondary;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: canTap
                  ? () => _openLinkSheet(ctx: ctx, match: match, role: role)
                  : null,
              borderRadius: BorderRadius.circular(999),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: border.withValues(alpha: 0.6)),
                  color: Colors.transparent,
                ),
                child: Text(
                  label,
                  style: TextStyle(
                    color: text,
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 4),
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 70, maxWidth: 90),
            child: Text(
              teamTextUnder,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              maxLines: 2,
              style: TextStyle(
                color: teamTextUnder == 'Niet gekoppeld'
                    ? AppColors.textSecondary.withValues(alpha: 0.8)
                    : AppColors.textSecondary,
                fontWeight: FontWeight.w700,
                fontSize: 11,
              ),
            ),
          ),
        ],
      );
    }

    return Wrap(
      spacing: 12,
      runSpacing: 8,
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.start,
      children: [
        for (final role in kMatchTaskRoles)
          linkButton(
            role,
            s.isAssigned(role),
            _linkedTeamIdForRole(match, role),
          ),
      ],
    );
  }

  Future<void> _openLinkSheet({
    required AppUserContext ctx,
    required _HomeMatch match,
    required String role,
  }) async {
    if (!ctx.canManageTasks) return;
    await _ensureTeamsLoaded();
    if (!mounted) return;

    final currentLinked = _linkedTeamIdForRole(match, role);
    final suggested = _teamIdByCode[match.teamCode.trim().toUpperCase()];
    final taskLabel = matchTaskDisplayLabel(role);
    if (!mounted) return;

    final result = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        var selectedTeamId =
            currentLinked ??
            suggested ??
            (_teams.isNotEmpty ? _teams.first.teamId : 0);

        return SafeArea(
          child: Padding(
            padding: EdgeInsets.only(
              left: 12,
              right: 12,
              bottom: MediaQuery.of(sheetContext).viewInsets.bottom + 12,
            ),
            child: GlassCard(
              child: StatefulBuilder(
                builder: (context, setState) {
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            '$taskLabel koppelen',
                            style: const TextStyle(
                              color: AppColors.onBackground,
                              fontWeight: FontWeight.w900,
                              fontSize: 18,
                            ),
                          ),
                          const Spacer(),
                          IconButton(
                            onPressed: () =>
                                Navigator.of(sheetContext).pop(false),
                            icon: const Icon(Icons.close),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${NevoboApi.displayTeamCode(match.teamCode)} • ${_formatDate(match.start)} ${_formatTime(match.start)}',
                        style: const TextStyle(
                          color: AppColors.textSecondary,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        NevoboApi.displayTeamName(match.summary),
                        style: const TextStyle(
                          color: AppColors.onBackground,
                          fontWeight: FontWeight.w800,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (match.location.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          match.location,
                          style: const TextStyle(
                            color: AppColors.textSecondary,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        MatchTravelRow(location: match.location),
                      ],
                      const SizedBox(height: 14),

                      // Team selector row
                      GlassCard(
                        child: ListTile(
                          dense: true,
                          title: const Text(
                            'Team',
                            style: TextStyle(
                              color: AppColors.textSecondary,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          subtitle: Text(
                            _teamLabel(selectedTeamId),
                            style: const TextStyle(
                              color: AppColors.onBackground,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          trailing: const Icon(
                            Icons.search,
                            color: AppColors.primary,
                          ),
                          onTap: () async {
                            final picked = await _pickTeamId(
                              context: sheetContext,
                              initialTeamId: selectedTeamId,
                              suggestedTeamId: suggested,
                            );
                            if (picked != null) {
                              setState(() => selectedTeamId = picked);
                            }
                          },
                        ),
                      ),

                      const SizedBox(height: 14),
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton.icon(
                          onPressed: _teams.isEmpty
                              ? null
                              : () async {
                                  Navigator.of(sheetContext).pop(true);
                                  await _applyLinkForMatch(
                                    ctx: ctx,
                                    match: match,
                                    teamId: selectedTeamId,
                                    role: role,
                                  );
                                },
                          icon: const Icon(Icons.link),
                          label: Text(
                            'Koppel $taskLabel aan ${_teamLabel(selectedTeamId)}',
                          ),
                        ),
                      ),
                      if (currentLinked != null) ...[
                        const SizedBox(height: 10),
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            onPressed: () async {
                              Navigator.of(sheetContext).pop(false);
                              await _unlinkMatchTask(
                                ctx: ctx,
                                match: match,
                                role: role,
                              );
                            },
                            icon: const Icon(Icons.link_off),
                            label: Text('Ontkoppel $taskLabel'),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: AppColors.error,
                              side: const BorderSide(color: AppColors.error),
                            ),
                          ),
                        ),
                      ],
                    ],
                  );
                },
              ),
            ),
          ),
        );
      },
    );

    // handled inside sheet
    if (result != true) return;
  }

  Future<void> _unlinkMatchTask({
    required AppUserContext ctx,
    required _HomeMatch match,
    required String role,
  }) async {
    if (!ctx.canManageTasks) return;
    if (_client.auth.currentUser == null) return;
    if (!kMatchTaskRoles.contains(role)) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;

    final key = _matchKey(match);

    try {
      final byKind = await _taskIdByKindForMatchKey(key);
      final taskId = byKind[role];
      if (taskId == null) {
        if (!mounted) return;
        showTopMessageWithMessenger(
          messenger,
          'Geen taak gevonden om te ontkoppelen.',
          isError: true,
        );
        return;
      }

      try {
        await _client.from('club_task_signups').delete().eq('task_id', taskId);
      } catch (_) {}
      await _client
          .from('club_task_team_assignments')
          .delete()
          .eq('task_id', taskId);

      await _maybeClearLinkedTeamIdForMatch(key);

      if (!mounted) return;
      await _refreshLinkRowForKey(key);
      if (!mounted) return;
      await _refreshStatusForKey(key);
      if (!mounted) return;
      showTopMessageWithMessenger(messenger, 'Ontkoppeld.');
    } catch (e) {
      if (!mounted) return;
      showTopMessageWithMessenger(
        messenger,
        'Ontkoppelen mislukt: $e',
        isError: true,
      );
    }
  }

  Future<void> _maybeClearLinkedTeamIdForMatch(String key) async {
    try {
      final byKind = await _taskIdByKindForMatchKey(key);
      final taskIds = byKind.values.toList();
      if (taskIds.isEmpty) return;

      final assignments = await _loadTeamAssignmentsForTaskIds(taskIds);
      if (assignments.isNotEmpty) return;

      await _client
          .from('nevobo_home_matches')
          .update({
            'linked_team_id': null,
            'linked_by': null,
            'linked_at': null,
            'updated_by': _client.auth.currentUser?.id,
          })
          .eq('match_key', key);
    } catch (_) {}
  }

  Future<int?> _pickTeamId({
    required BuildContext context,
    required int initialTeamId,
    required int? suggestedTeamId,
  }) async {
    if (_teams.isEmpty) return null;

    return await showModalBottomSheet<int?>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        var query = '';
        var selected = initialTeamId;
        return SafeArea(
          child: Padding(
            padding: EdgeInsets.only(
              left: 12,
              right: 12,
              bottom: MediaQuery.of(sheetContext).viewInsets.bottom + 12,
            ),
            child: GlassCard(
              child: StatefulBuilder(
                builder: (context, setState) {
                  final filtered = _teams.where((t) {
                    final q = query.trim().toLowerCase();
                    if (q.isEmpty) return true;
                    return t.label.toLowerCase().contains(q) ||
                        (t.code ?? '').toLowerCase().contains(q);
                  }).toList();

                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          const Text(
                            'Kies team',
                            style: TextStyle(
                              color: AppColors.onBackground,
                              fontWeight: FontWeight.w900,
                              fontSize: 18,
                            ),
                          ),
                          const Spacer(),
                          IconButton(
                            onPressed: () =>
                                Navigator.of(sheetContext).pop(null),
                            icon: const Icon(Icons.close),
                          ),
                        ],
                      ),
                      TextField(
                        decoration: const InputDecoration(
                          prefixIcon: Icon(Icons.search),
                          labelText: 'Zoek team',
                        ),
                        onChanged: (v) => setState(() => query = v),
                      ),
                      const SizedBox(height: 10),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 420),
                        child: ListView.builder(
                          shrinkWrap: true,
                          itemCount: filtered.length,
                          itemBuilder: (context, index) {
                            final t = filtered[index];
                            final isSelected = t.teamId == selected;
                            final code = (t.code ?? '').trim();
                            final showSubtitle =
                                code.isNotEmpty &&
                                code.toLowerCase() !=
                                    t.label.trim().toLowerCase();

                            return ListTile(
                              dense: true,
                              title: Text(
                                t.label,
                                style: const TextStyle(
                                  color: AppColors.onBackground,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              subtitle: showSubtitle
                                  ? Text(
                                      code,
                                      style: const TextStyle(
                                        color: AppColors.textSecondary,
                                      ),
                                    )
                                  : null,
                              trailing: isSelected
                                  ? const Icon(
                                      Icons.check,
                                      color: AppColors.primary,
                                    )
                                  : null,
                              onTap: () =>
                                  Navigator.of(sheetContext).pop(t.teamId),
                            );
                          },
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _applyLinkForMatch({
    required AppUserContext ctx,
    required _HomeMatch match,
    required int teamId,
    required String role,
  }) async {
    if (!ctx.canManageTasks) return;
    if (!kMatchTaskRoles.contains(role)) return;
    final user = _client.auth.currentUser;
    if (user == null) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;

    final key = _matchKey(match);
    var created = 0;
    final linkedRoles = <String>{};

    Future<int> createTask(String type, String title) async {
      final inserted = await _client
          .from('club_tasks')
          .insert({
            'title': title,
            'type': type,
            'required': true,
            'starts_at': match.start.toUtc().toIso8601String(),
            'location': match.location,
            'notes': [
              key,
              'kind:$type',
              NevoboApi.displayTeamName(match.summary),
              if (match.location.isNotEmpty) 'Locatie: ${match.location}',
            ].join('\n'),
            'created_by': user.id,
          })
          .select()
          .single();
      final taskId = (inserted['task_id'] as num).toInt();
      await _client.from('club_task_team_assignments').insert({
        'task_id': taskId,
        'team_id': teamId,
        'assigned_by': user.id,
      });
      created++;
      try {
        await _client.from('nevobo_home_matches').upsert({
          'match_key': key,
          'team_code': match.teamCode,
          'starts_at': match.start.toUtc().toIso8601String(),
          'summary': match.summary,
          'location': match.location,
          'linked_team_id': teamId,
          'linked_by': user.id,
          'linked_at': DateTime.now().toUtc().toIso8601String(),
          matchTaskIdColumnForRole(type): taskId,
          'updated_by': user.id,
          'created_by': user.id,
        });
      } catch (_) {}
      return taskId;
    }

    try {
      final existingTaskIds = await _taskIdByKindForMatchKey(key);
      final toAssign = <int>[];

      final existing = existingTaskIds[role];
      if (existing != null) {
        toAssign.add(existing);
        linkedRoles.add(role);
      } else {
        await createTask(
          role,
          '${matchTaskTitlePrefix(role)} (${NevoboApi.displayTeamCode(match.teamCode)})',
        );
        linkedRoles.add(role);
      }

      if (toAssign.isNotEmpty) {
        await _setAssignmentForTaskIds(
          taskIds: toAssign,
          teamId: teamId,
          assignedBy: user.id,
        );
        try {
          await _client
              .from('nevobo_home_matches')
              .update({
                'linked_team_id': teamId,
                'linked_by': user.id,
                'linked_at': DateTime.now().toUtc().toIso8601String(),
                'updated_by': user.id,
              })
              .eq('match_key', key);
        } catch (_) {}
      }

      if (!mounted) return;
      await _refreshLinkRowForKey(key);
      if (!mounted) return;
      await _refreshStatusForKey(key);
      if (!mounted) return;
      if (linkedRoles.isNotEmpty) {
        await _notifyTeamMatchTasksLinked(
          teamId: teamId,
          matchKey: key,
          linkedRoles: linkedRoles,
        );
      }
      showTopMessageWithMessenger(
        messenger,
        'Gekoppeld. ($created aangemaakt)',
      );
    } catch (e) {
      if (!mounted) return;
      showTopMessageWithMessenger(
        messenger,
        'Koppelen mislukt: $e',
        isError: true,
      );
    }
  }

  Future<List<_TeamOption>> _fetchTeams() async {
    // Zelfde bron als Standen/TC, zodat teamnamen (HS1, DS1, …) kloppen i.p.v. "Team 1".
    try {
      final all = await NevoboApi.loadAllTeamsFromSupabase(
        client: _client,
        excludeTrainingOnly: false,
      );
      if (all.isNotEmpty) {
        final list =
            all
                .map(
                  (t) => _TeamOption(
                    teamId: t.teamId,
                    label: t.name,
                    code: NevoboApi.extractCodeFromTeamName(t.name),
                  ),
                )
                .toList()
              ..sort((a, b) {
                final ac = a.code;
                final bc = b.code;
                if (ac != null && bc != null) {
                  return NevoboApi.compareTeamCodes(ac, bc);
                }
                return NevoboApi.compareTeamNames(
                  a.label,
                  b.label,
                  volleystarsLast: true,
                );
              });
        return list;
      }
    } catch (_) {}

    final candidates = <String>[
      'team_name',
      'name',
      'short_name',
      'code',
      'team_code',
      'abbreviation',
    ];
    final idFields = <String>['team_id', 'id'];

    for (final idField in idFields) {
      for (final nameField in candidates) {
        try {
          final res = await _client
              .from('teams')
              .select('$idField, $nameField');
          final rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
          final list = <_TeamOption>[];
          for (final row in rows) {
            final id = (row[idField] as num?)?.toInt();
            if (id == null) continue;
            final label = (row[nameField] ?? '').toString().trim();
            final code = NevoboApi.extractCodeFromTeamName(label);
            list.add(
              _TeamOption(
                teamId: id,
                label: label.isNotEmpty ? label : '(naam ontbreekt)',
                code: code,
              ),
            );
          }
          if (list.isNotEmpty) {
            list.sort((a, b) {
              final ac = a.code;
              final bc = b.code;
              if (ac != null && bc != null) {
                return NevoboApi.compareTeamCodes(ac, bc);
              }
              return NevoboApi.compareTeamNames(
                a.label,
                b.label,
                volleystarsLast: true,
              );
            });
            return list;
          }
        } catch (_) {
          // try next
        }
      }
    }
    return const [];
  }

  Future<Map<String, int>> _taskIdByKindForMatchKey(String key) async {
    // Prefer the dedicated Supabase table (for spreadsheet syncing).
    try {
      final row = await _client
          .from('nevobo_home_matches')
          .select(kNevoboHomeMatchesTaskIdSelectColumns)
          .eq('match_key', key)
          .maybeSingle();
      if (row != null) {
        return taskIdsByRoleFromLinkRow(row);
      }
    } catch (e) {
      if (!isMissingTweedeScheidsrechterColumn(e)) {
        // ignore and try legacy/fallback below
      } else {
        try {
          final row = await _client
              .from('nevobo_home_matches')
              .select(kNevoboHomeMatchesTaskIdSelectColumnsLegacy)
              .eq('match_key', key)
              .maybeSingle();
          if (row != null) return taskIdsByRoleFromLinkRow(row);
        } catch (_) {}
      }
    }

    // Fallback: legacy method via notes on club_tasks.
    try {
      final res = await _client
          .from('club_tasks')
          .select('task_id, type, notes')
          .ilike('notes', '$key%');
      final rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
      return taskIdsByRoleFromRows(rows);
    } catch (_) {
      return {};
    }
  }

  Future<void> _setAssignmentForTaskIds({
    required List<int> taskIds,
    required int teamId,
    required String assignedBy,
  }) async {
    if (taskIds.isEmpty) return;
    // Bij koppelen aan ander team: reset fluiter/teller-aanmeldingen, zodat opnieuw ingedeeld moet worden.
    try {
      await _client
          .from('club_task_signups')
          .delete()
          .inFilter('task_id', taskIds);
    } catch (_) {}
    await _client
        .from('club_task_team_assignments')
        .delete()
        .inFilter('task_id', taskIds);
    final rows = taskIds
        .map(
          (tid) => {
            'task_id': tid,
            'team_id': teamId,
            'assigned_by': assignedBy,
          },
        )
        .toList();
    await _client.from('club_task_team_assignments').insert(rows);
  }
  // NOTE: Old dialog-based linking removed in favor of the bottom-sheet UX.

  @override
  Widget build(BuildContext context) {
    final ctx = AppUserContext.of(context);
    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(color: AppColors.primary),
      );
    }

    if (_error != null) {
      if (!widget.showTechnicalErrors) {
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: GlassCard(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Geen thuiswedstrijden gevonden',
                    style: TextStyle(
                      color: AppColors.onBackground,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    'Swipe omlaag om te verversen.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: AppColors.textSecondary),
                  ),
                  const SizedBox(height: 14),
                  ElevatedButton.icon(
                    onPressed: _load,
                    icon: const Icon(Icons.refresh),
                    label: const Text('Verversen'),
                  ),
                ],
              ),
            ),
          ),
        );
      }
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: GlassCard(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Kon thuiswedstrijden niet laden',
                  style: TextStyle(
                    color: AppColors.onBackground,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: AppColors.error),
                ),
                const SizedBox(height: 14),
                ElevatedButton.icon(
                  onPressed: _load,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Opnieuw'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (_matches.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: GlassCard(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Geen thuiswedstrijden gevonden',
                  style: TextStyle(
                    color: AppColors.onBackground,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  widget.showTechnicalErrors && _warnings.isNotEmpty
                      ? 'Sommige teams konden we niet laden (bijv. verkeerde Nevobo-categorie / 404).'
                      : 'Controleer of je teams in Supabase staan (tabel `teams`) en of de Nevobo API bereikbaar is.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppColors.textSecondary),
                ),
                if (widget.showTechnicalErrors && _warnings.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    _warnings.take(5).join('\n'),
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: AppColors.error),
                  ),
                ],
                const SizedBox(height: 14),
                ElevatedButton.icon(
                  onPressed: _load,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Verversen'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    // Groepeer per datum
    final byDate = <DateTime, List<_HomeMatch>>{};
    for (final m in _matches) {
      final d = m.start.toLocal();
      final key = DateTime(d.year, d.month, d.day);
      byDate.putIfAbsent(key, () => []).add(m);
    }
    final dates = byDate.keys.toList()..sort();
    for (final d in dates) {
      byDate[d]!.sort((a, b) => a.start.compareTo(b.start));
    }

    final children = <Widget>[];
    if (widget.showTechnicalErrors && _supabaseLinkTableMissing) {
      children.add(
        GlassCard(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: const [
                Text(
                  'Supabase tabel ontbreekt',
                  style: TextStyle(
                    color: AppColors.onBackground,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                SizedBox(height: 8),
                Text(
                  'Run `supabase/nevobo_home_matches_schema.sql` in Supabase om koppelingen op te slaan (nodig voor Google Sheet sync).',
                  style: TextStyle(color: AppColors.textSecondary),
                ),
              ],
            ),
          ),
        ),
      );
      children.add(const SizedBox(height: 12));
    }
    if (widget.showTechnicalErrors && _warnings.isNotEmpty) {
      children.add(
        GlassCard(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Let op: niet alle teams konden geladen worden',
                  style: TextStyle(
                    color: AppColors.onBackground,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _warnings.take(5).join('\n'),
                  style: const TextStyle(color: AppColors.error),
                ),
                if (_warnings.length > 5) ...[
                  const SizedBox(height: 6),
                  Text(
                    '+ ${_warnings.length - 5} meer…',
                    style: const TextStyle(color: AppColors.textSecondary),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
      children.add(const SizedBox(height: 12));
    }
    for (final d in dates) {
      children.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
          child: Text(
            _formatDate(d),
            style: const TextStyle(
              color: AppColors.onBackground,
              fontWeight: FontWeight.w900,
            ),
          ),
        ),
      );
      for (final m in byDate[d]!) {
        final signup = _signupsByKey[_matchKey(m)];
        children.add(
          GlassCard(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Text(
                                  NevoboApi.displayTeamCode(m.teamCode),
                                  style: const TextStyle(
                                    color: AppColors.onBackground,
                                    fontWeight: FontWeight.w900,
                                    fontSize: 16,
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Text(
                                  _formatTime(m.start),
                                  style: const TextStyle(
                                    color: AppColors.textSecondary,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Text(
                              NevoboApi.displayTeamName(m.summary),
                              style: const TextStyle(
                                color: AppColors.onBackground,
                                fontWeight: FontWeight.w700,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            if (m.location.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(
                                m.location,
                                style: const TextStyle(
                                  color: AppColors.textSecondary,
                                  fontSize: 13,
                                ),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              MatchTravelRow(location: m.location),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      if (!widget.allowSignupForAll)
                        Flexible(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerRight,
                            child: _statusButtonsForMatch(m, ctx),
                          ),
                        ),
                    ],
                  ),
                  if (widget.allowSignupForAll) ...[
                    const SizedBox(height: 10),
                    Builder(
                      builder: (_) {
                        final link = _linkRowsByKey[_matchKey(m)];
                        final buttons = <Widget>[
                          for (final role in kMatchTaskRoles)
                            _TaskSignupButton(
                              role: role,
                              taskId: taskIdFromLinkRow(link, role),
                              hasSignup:
                                  signup?.namesForRole(role).isNotEmpty ??
                                  false,
                              signedUp: () {
                                final taskId = taskIdFromLinkRow(link, role);
                                return taskId != null &&
                                    _mySignedUpTaskIds.contains(taskId);
                              }(),
                              onToggle: () => _signupForMatchRole(m, role),
                              subtitle: null,
                            ),
                        ];
                        return Wrap(
                          spacing: 10,
                          runSpacing: 10,
                          children: buttons
                              .map(
                                (button) => SizedBox(width: 170, child: button),
                              )
                              .toList(),
                        );
                      },
                    ),
                  ],
                  const SizedBox(height: 10),
                  const Divider(height: 16),
                  const Text(
                    'Wedstrijdofficials',
                    style: TextStyle(
                      color: AppColors.textSecondary,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  _officialInfoRow(
                    role: kMatchTaskRoleFluiten,
                    names: signup?.fluitenNames ?? const [],
                  ),
                  _officialInfoRow(
                    role: kMatchTaskRoleTweedeScheidsrechter,
                    names: signup?.tweedeScheidsrechterNames ?? const [],
                  ),
                  _officialInfoRow(
                    role: kMatchTaskRoleTellen,
                    names: signup?.tellenNames ?? const [],
                  ),
                ],
              ),
            ),
          ),
        );
        children.add(const SizedBox(height: 12));
      }
    }
    if (children.isNotEmpty && children.last is SizedBox) {
      children.removeLast();
    }

    return RefreshIndicator(
      color: AppColors.primary,
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: children,
      ),
    );
  }
}

class _HomeMatch {
  final String teamCode;
  final DateTime start;
  final String summary;
  final String location;

  const _HomeMatch({
    required this.teamCode,
    required this.start,
    required this.summary,
    required this.location,
  });
}

class _TeamOption {
  final int teamId;
  final String label;
  final String? code;

  const _TeamOption({
    required this.teamId,
    required this.label,
    required this.code,
  });
}

class _MatchLinkStatus {
  final bool hasFluiten;
  final bool hasTellen;
  final bool hasTweedeScheidsrechter;
  final bool fluitenAssigned;
  final bool tellenAssigned;
  final bool tweedeScheidsrechterAssigned;

  const _MatchLinkStatus({
    required this.hasFluiten,
    required this.hasTellen,
    required this.hasTweedeScheidsrechter,
    required this.fluitenAssigned,
    required this.tellenAssigned,
    required this.tweedeScheidsrechterAssigned,
  });

  const _MatchLinkStatus.empty()
    : hasFluiten = false,
      hasTellen = false,
      hasTweedeScheidsrechter = false,
      fluitenAssigned = false,
      tellenAssigned = false,
      tweedeScheidsrechterAssigned = false;

  bool isAssigned(String role) {
    switch (role) {
      case kMatchTaskRoleFluiten:
        return fluitenAssigned;
      case kMatchTaskRoleTellen:
        return tellenAssigned;
      case kMatchTaskRoleTweedeScheidsrechter:
        return tweedeScheidsrechterAssigned;
      default:
        return false;
    }
  }
}

class _MatchSignupSummary {
  final List<String> fluitenNames;
  final List<String> tellenNames;
  final List<String> tweedeScheidsrechterNames;

  const _MatchSignupSummary({
    required this.fluitenNames,
    required this.tellenNames,
    required this.tweedeScheidsrechterNames,
  });

  List<String> namesForRole(String role) {
    return switch (role) {
      kMatchTaskRoleFluiten => fluitenNames,
      kMatchTaskRoleTellen => tellenNames,
      kMatchTaskRoleTweedeScheidsrechter => tweedeScheidsrechterNames,
      _ => const [],
    };
  }
}

/* (oude Taken-implementatie staat hieronder; tijdelijk uitgecommentarieerd
   zodat we stap-voor-stap opnieuw kunnen ontwerpen)

class MyTasksTab extends StatelessWidget {
  const MyTasksTab({super.key});

  @override
  Widget build(BuildContext context) {
    final ctx = AppUserContext.of(context);

    return DefaultTabController(
      length: 2,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          title: const AppLogoTitle(),
          backgroundColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          bottom: TabBar(
            dividerColor: Colors.transparent,
            indicator: BoxDecoration(
              color: AppColors.darkBlue,
              borderRadius: BorderRadius.circular(AppColors.cardRadius),
            ),
            indicatorSize: TabBarIndicatorSize.tab,
            labelColor: AppColors.primary,
            unselectedLabelColor: AppColors.textSecondary,
            labelStyle: const TextStyle(
              fontWeight: FontWeight.w800,
            ),
            tabs: const [
              Tab(text: 'Teamtaken'),
              Tab(text: 'Overzicht'),
            ],
          ),
        ),
        body: TabBarView(
          children: [
            const _EmptyTasksView(
              title: 'Teamtaken',
              subtitle: 'Leeg — dit bouwen we stap voor stap opnieuw.',
            ),
            ctx.canViewAllTasks
                ? const _EmptyTasksView(
                    title: 'Overzicht',
                    subtitle: 'Leeg — dit bouwen we stap voor stap opnieuw.',
                  )
                : const _LockedView(),
          ],
        ),
      ),
    );
  }
}

class _EmptyTasksView extends StatelessWidget {
  final String title;
  final String subtitle;

  const _EmptyTasksView({
    required this.title,
    required this.subtitle,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: GlassCard(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      color: AppColors.onBackground,
                      fontWeight: FontWeight.w900,
                    ),
              ),
              const SizedBox(height: 10),
              Text(
                subtitle,
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppColors.textSecondary),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LockedView extends StatelessWidget {
  const _LockedView();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Padding(
        padding: EdgeInsets.all(16),
        child: GlassCard(
          child: Padding(
            padding: EdgeInsets.all(14),
            child: Text(
              'Alleen Bestuur & Wedstrijdzaken.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.textSecondary),
            ),
          ),
        ),
      ),
    );
  }
}

import 'package:flutter/material.dart';
import 'package:minerva_app/ui/components/app_logo_title.dart';
import 'package:minerva_app/ui/components/glass_card.dart';
import 'package:minerva_app/ui/app_colors.dart';
import 'package:minerva_app/ui/app_user_context.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/nevobo_api.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class MyTasksTab extends StatefulWidget {
  const MyTasksTab({super.key});

  @override
  State<MyTasksTab> createState() => _MyTasksTabState();
}

class _MyTasksTabState extends State<MyTasksTab> {
  final SupabaseClient _client = Supabase.instance.client;

  bool _loading = true;
  String? _error;
  bool _schemaMissing = false;
  String? _lastProfileId;

  List<_ClubTask> _tasks = const [];
  Map<int, List<int>> _assignedTeamIdsByTaskId = const {};
  Set<int> _signedUpTaskIds = const {};
  Map<int, String> _teamNameById = const {};

  // Admin/Bestuur/Wedstrijdzaken overview (all tasks + who signed up)
  bool _adminLoading = false;
  String? _adminError;
  List<_ClubTask> _adminTasks = const [];
  Map<int, List<int>> _adminAssignedTeamIdsByTaskId = const {};
  Map<int, String> _adminTeamNameById = const {};
  Map<int, List<_TaskSignup>> _adminSignupsByTaskId = const {};

  @override
  void initState() {
    super.initState();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Safe place to depend on inherited widgets (AppUserContext).
    final ctx = AppUserContext.of(context);
    if (_lastProfileId != ctx.profileId) {
      _lastProfileId = ctx.profileId;
      // Avoid setState during build.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _load(ctx: ctx);
          if (ctx.canViewAllTasks) {
            _loadAdminOverview();
          } else {
            // Clear admin view state when user loses permissions / logs out.
            setState(() {
              _adminLoading = false;
              _adminError = null;
              _adminTasks = const [];
              _adminAssignedTeamIdsByTaskId = const {};
              _adminTeamNameById = const {};
              _adminSignupsByTaskId = const {};
            });
          }
        }
      });
    }
  }

  /// Haalt alle team_ids op waar de gebruiker bij hoort (SECURITY DEFINER RPC).
  Future<List<int>> _loadMyTeamIds() async {
    try {
      final res = await _client.rpc('get_my_team_ids');
      final rows = (res as List<dynamic>?)?.cast<Map<String, dynamic>>() ?? [];
      final ids = rows
          .map((r) => (r['team_id'] as num?)?.toInt())
          .whereType<int>()
          .toSet()
          .toList()
        ..sort();
      return ids;
    } catch (_) {
      return [];
    }
  }

  Future<void> _load({AppUserContext? ctx}) async {
    setState(() {
      _loading = true;
      _error = null;
      _schemaMissing = false;
    });

    try {
      final user = _client.auth.currentUser;
      if (user == null) {
        setState(() {
          _tasks = const [];
          _assignedTeamIdsByTaskId = const {};
          _signedUpTaskIds = const {};
          _teamNameById = const {};
          _loading = false;
        });
        return;
      }

      final userContext = ctx ?? AppUserContext.of(context);
      // Alle teams waar ik bij hoor (RPC voorkomt RLS-blokkade), plus guardian-teams uit context.
      List<int> myTeamIds = await _loadMyTeamIds();
      if (myTeamIds.isEmpty) {
        myTeamIds = userContext.memberships.map((m) => m.teamId).toSet().toList();
      } else {
        final fromContext = userContext.memberships.map((m) => m.teamId).toSet();
        myTeamIds = {...myTeamIds, ...fromContext}.toList()..sort();
      }

      // Teamtaken: alle taken die aan één van mijn teams zijn gekoppeld.
      List<int> taskIds = const [];
      List<_ClubTask> tasks = const [];
      if (myTeamIds.isNotEmpty) {
        final aRes = await _client
            .from('club_task_team_assignments')
            .select('task_id')
            .inFilter('team_id', myTeamIds);
        final assignedIds = (aRes as List<dynamic>)
            .cast<Map<String, dynamic>>()
            .map((r) => (r['task_id'] as num).toInt())
            .toSet()
            .toList()
          ..sort();

        taskIds = assignedIds;
        if (taskIds.isNotEmpty) {
          final tRes = await _client
              .from('club_tasks')
              .select()
              .inFilter('task_id', taskIds)
              .order('starts_at', ascending: true);
          tasks = (tRes as List<dynamic>)
              .cast<Map<String, dynamic>>()
              .map(_ClubTask.fromRow)
              .toList();
        }
      }

      // Assignments for displayed tasks
      Map<int, List<int>> assignedTeamIdsByTaskId = {};
      if (taskIds.isNotEmpty) {
        final aRes = await _client
            .from('club_task_team_assignments')
            .select('task_id, team_id')
            .inFilter('task_id', taskIds);
        final rows = (aRes as List<dynamic>).cast<Map<String, dynamic>>();
        for (final row in rows) {
          final tid = (row['task_id'] as num).toInt();
          final teamId = (row['team_id'] as num).toInt();
          assignedTeamIdsByTaskId.putIfAbsent(tid, () => []).add(teamId);
        }
      }

      // Team names for assigned team IDs
      final allTeamIds = assignedTeamIdsByTaskId.values.expand((v) => v).toSet().toList()
        ..sort();
      final teamNameById = await _loadTeamNames(teamIds: allTeamIds);

      // Signups for displayed tasks (only need my signups for the toggle UI)
      final signedUpTaskIds = <int>{};
      if (taskIds.isNotEmpty) {
        final sRes = await _client
            .from('club_task_signups')
            .select('task_id, profile_id')
            .inFilter('task_id', taskIds);
        final rows = (sRes as List<dynamic>).cast<Map<String, dynamic>>();
        for (final row in rows) {
          final tid = (row['task_id'] as num).toInt();
          final pid = row['profile_id']?.toString() ?? '';
          if (pid == user.id) signedUpTaskIds.add(tid);
        }
      }

      setState(() {
        _tasks = tasks;
        _assignedTeamIdsByTaskId = assignedTeamIdsByTaskId;
        _teamNameById = teamNameById;
        _signedUpTaskIds = signedUpTaskIds;
        _loading = false;
      });
      await LocalDataCache.write('tasks_${userContext.profileId}', {
        'tasks': tasks.map((task) => task.toRow()).toList(),
        'assignments': assignedTeamIdsByTaskId.map(
          (taskId, teamIds) => MapEntry(taskId.toString(), teamIds),
        ),
        'team_names': teamNameById.map(
          (teamId, name) => MapEntry(teamId.toString(), name),
        ),
        'signed_up': signedUpTaskIds.toList(),
      });
    } catch (e) {
      final msg = e.toString();
      final restored = await _restoreTasksCache(_lastProfileId ?? '');
      if (restored || !mounted) return;
      setState(() {
        _error = msg;
        _schemaMissing = msg.contains('PGRST205') ||
            msg.contains('schema cache') ||
            msg.contains("Could not find the table 'public.club_tasks'");
        _loading = false;
      });
    }
  }

  Future<bool> _restoreTasksCache(String profileId) async {
    if (profileId.isEmpty) return false;
    final cached = await LocalDataCache.read('tasks_$profileId');
    if (cached is! Map) return false;
    try {
      final data = Map<String, dynamic>.from(cached);
      final tasks = (data['tasks'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((row) => _ClubTask.fromRow(Map<String, dynamic>.from(row)))
          .toList();
      final assignments = <int, List<int>>{};
      for (final entry in (data['assignments'] as Map? ?? const {}).entries) {
        final taskId = int.tryParse(entry.key.toString());
        if (taskId == null || entry.value is! List) continue;
        assignments[taskId] = (entry.value as List)
            .whereType<num>()
            .map((value) => value.toInt())
            .toList();
      }
      final teamNames = <int, String>{};
      for (final entry in (data['team_names'] as Map? ?? const {}).entries) {
        final teamId = int.tryParse(entry.key.toString());
        if (teamId != null) teamNames[teamId] = entry.value.toString();
      }
      final signedUp = (data['signed_up'] as List<dynamic>? ?? const [])
          .whereType<num>()
          .map((value) => value.toInt())
          .toSet();
      if (!mounted) return false;
      setState(() {
        _tasks = tasks;
        _assignedTeamIdsByTaskId = assignments;
        _teamNameById = teamNames;
        _signedUpTaskIds = signedUp;
        _error = null;
        _loading = false;
      });
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, String>> _loadProfileDisplayNames(Set<String> profileIds) async {
    if (profileIds.isEmpty) return {};
    final ids = profileIds.toList();
    final me = _client.auth.currentUser;
    final myId = me?.id ?? '';
    final myMetaName = (me?.userMetadata?['display_name']?.toString() ?? '').trim();

    // Preferred: security definer RPC so names work even with restrictive RLS on profiles.
    try {
      final res = await _client.rpc('get_profile_display_names', params: {'profile_ids': ids});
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
        final res = await _client.from('profiles').select(select).inFilter('id', ids);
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

  Future<void> _loadAdminOverview() async {
    final ctx = AppUserContext.of(context);
    if (!ctx.canViewAllTasks) return;

    if (mounted) {
      setState(() {
        _adminLoading = true;
        _adminError = null;
      });
    }

    try {
      final res = await _client
          .from('club_tasks')
          .select()
          .order('starts_at', ascending: true);
      final tasks = (res as List<dynamic>)
          .cast<Map<String, dynamic>>()
          .map(_ClubTask.fromRow)
          .toList();
      final taskIds = tasks.map((t) => t.taskId).toList();

      // Assignments for admin tasks
      final assignedTeamIdsByTaskId = <int, List<int>>{};
      if (taskIds.isNotEmpty) {
        final aRes = await _client
            .from('club_task_team_assignments')
            .select('task_id, team_id')
            .inFilter('task_id', taskIds);
        final rows = (aRes as List<dynamic>).cast<Map<String, dynamic>>();
        for (final row in rows) {
          final tid = (row['task_id'] as num).toInt();
          final teamId = (row['team_id'] as num).toInt();
          assignedTeamIdsByTaskId.putIfAbsent(tid, () => []).add(teamId);
        }
      }

      final allTeamIds = assignedTeamIdsByTaskId.values.expand((v) => v).toSet().toList()
        ..sort();
      final teamNameById = await _loadTeamNames(teamIds: allTeamIds);

      // Signups with best-effort display names
      final signupsByTaskId = <int, List<_TaskSignup>>{};
      if (taskIds.isNotEmpty) {
        final sRes = await _client
            .from('club_task_signups')
            .select('task_id, profile_id')
            .inFilter('task_id', taskIds);
        final rows = (sRes as List<dynamic>).cast<Map<String, dynamic>>();

        final profileIds = <String>{};
        for (final row in rows) {
          final pid = row['profile_id']?.toString() ?? '';
          if (pid.isNotEmpty) profileIds.add(pid);
        }

        final namesById = await _loadProfileDisplayNames(profileIds);

        for (final row in rows) {
          final tid = (row['task_id'] as num).toInt();
          final pid = row['profile_id']?.toString() ?? '';
          if (pid.isEmpty) continue;
          final name = (namesById[pid] ?? '').trim();
          signupsByTaskId
              .putIfAbsent(tid, () => [])
              .add(_TaskSignup(profileId: pid, displayName: name.isNotEmpty ? name : unknownUserName));
        }

        // Sort signups for stable UI
        for (final entry in signupsByTaskId.entries) {
          entry.value.sort((a, b) => a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()));
        }
      }

      if (!mounted) return;
      setState(() {
        _adminTasks = tasks;
        _adminAssignedTeamIdsByTaskId = assignedTeamIdsByTaskId;
        _adminTeamNameById = teamNameById;
        _adminSignupsByTaskId = signupsByTaskId;
        _adminLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _adminError = e.toString();
        _adminLoading = false;
      });
    }
  }

  Future<void> _refreshAll() async {
    final ctx = AppUserContext.of(context);
    await _load(ctx: ctx);
    if (ctx.canViewAllTasks) {
      await _loadAdminOverview();
    }
  }

  Widget _buildAssignedTasksView(BuildContext context, AppUserContext ctx) {
    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(color: AppColors.primary),
      );
    }

    if (_error != null) {
      return _TasksErrorView(
        error: _error!,
        schemaMissing: _schemaMissing,
        onRetry: _refreshAll,
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppColors.background,
            borderRadius: BorderRadius.circular(AppColors.cardRadius),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Teamtaken',
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      color: AppColors.onBackground,
                      fontWeight: FontWeight.w800,
                    ),
              ),
              const SizedBox(height: 6),
              Text(
                ctx.canViewAllTasks
                    ? 'Taken voor jouw teams waarin je speelt. Schrijf je in voor fluiten of tellen.'
                    : 'Taken die aan jouw teams zijn toegewezen.',
                style: const TextStyle(
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        if (_tasks.isEmpty)
          const GlassCard(
            child: Padding(
              padding: EdgeInsets.all(14),
              child: Text(
                'Geen taken voor jouw teams gevonden.',
                style: TextStyle(color: AppColors.textSecondary),
              ),
            ),
          )
        else
          ..._tasks.map((t) {
            final assignedTeamIds = _assignedTeamIdsByTaskId[t.taskId] ?? const [];
            final assignedLabels = assignedTeamIds
                .map((id) {
                  final raw = (_teamNameById[id] ?? '').trim();
                  return raw.isEmpty
                      ? '(naam ontbreekt)'
                      : (raw.startsWith('Team ') ? raw : NevoboApi.displayTeamName(raw));
                })
                .where((s) => s.isNotEmpty)
                .toList()
              ..sort();

            final canSignUp = _canSignUpForTask(ctx, t.taskId);
            final signedUp = _signedUpTaskIds.contains(t.taskId);

            return Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: _TaskCard(
                task: t,
                assignedTeamsLabel:
                    assignedLabels.isEmpty ? null : assignedLabels.join(', '),
                signupCount: null,
                showSignupAction: canSignUp,
                signedUp: signedUp,
                onToggleSignup: () => _toggleSignup(t.taskId),
              ),
            );
          }),
      ],
    );
  }

  Widget _buildAdminOverviewView(BuildContext context) {
    if (_adminLoading) {
      return const Center(
        child: CircularProgressIndicator(color: AppColors.primary),
      );
    }

    if (_adminError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: GlassCard(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: AppColors.darkBlue,
                    borderRadius: BorderRadius.circular(AppColors.cardRadius),
                  ),
                  child: const Text(
                    'Overzicht kon niet laden',
                    style: TextStyle(
                      color: AppColors.primary,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  _adminError!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: AppColors.error),
                ),
                const SizedBox(height: 14),
                ElevatedButton.icon(
                  onPressed: _loadAdminOverview,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Opnieuw proberen'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (_adminTasks.isEmpty) {
      return const Center(
        child: Text(
          'Geen taken gevonden.',
          style: TextStyle(color: AppColors.textSecondary),
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppColors.background,
            borderRadius: BorderRadius.circular(AppColors.cardRadius),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Overzicht',
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      color: AppColors.onBackground,
                      fontWeight: FontWeight.w900,
                    ),
              ),
              const SizedBox(height: 4),
              Text(
                'Alle taken voor alle teams.',
                style: TextStyle(
                  color: AppColors.textSecondary.withValues(alpha: 0.9),
                  fontSize: 13,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        ...List.generate(
          _adminTasks.length,
          (index) {
            final t = _adminTasks[index];
            final assignedTeamIds = _adminAssignedTeamIdsByTaskId[t.taskId] ?? const [];
            final assignedLabels = assignedTeamIds.map((id) {
              final raw = (_adminTeamNameById[id] ?? '').trim();
              return raw.isEmpty
                  ? '(naam ontbreekt)'
                  : (raw.startsWith('Team ') ? raw : NevoboApi.displayTeamName(raw));
            })
                .toList()
              ..sort();

            final signups = _adminSignupsByTaskId[t.taskId] ?? const [];
            final subtitleParts = <String>[];
            if (assignedLabels.isNotEmpty) subtitleParts.add(assignedLabels.join(', '));
            if (t.startsAt != null) subtitleParts.add(_formatDateTime(t.startsAt!));
            if (t.location != null && t.location!.trim().isNotEmpty) {
              subtitleParts.add(t.location!.trim());
            }

            return Padding(
              padding: EdgeInsets.only(bottom: index < _adminTasks.length - 1 ? 12 : 0),
              child: GlassCard(
                child: ExpansionTile(
                  collapsedIconColor: AppColors.textSecondary,
                  iconColor: AppColors.primary,
                  title: Text(
                    t.title,
                    style: const TextStyle(
                      color: AppColors.onBackground,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  subtitle: Text(
                    subtitleParts.join(' • '),
                    style: const TextStyle(color: AppColors.textSecondary),
                  ),
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${signups.length} aangemeld',
                            style: const TextStyle(color: AppColors.textSecondary),
                          ),
                          const SizedBox(height: 8),
                          if (signups.isEmpty)
                            const Text(
                              'Nog niemand aangemeld.',
                              style: TextStyle(color: AppColors.textSecondary),
                            )
                          else
                            ...signups.map((s) {
                              return Padding(
                                padding: const EdgeInsets.symmetric(vertical: 3),
                                child: Text(
                                  s.displayName,
                                  style: const TextStyle(
                                    color: AppColors.onBackground,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              );
                            }),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ],
    );
  }

  String _formatDateTime(DateTime dt) {
    final d = dt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${dutchWeekday(d)} ${two(d.day)}-${two(d.month)}-${d.year} ${two(d.hour)}:${two(d.minute)}';
  }

  Future<Map<int, String>> _loadTeamNames({required List<int> teamIds}) async {
    if (teamIds.isEmpty) return {};

    final candidates = <String>[
      'team_name',
      'name',
      'short_name',
      'code',
      'team_code',
      'abbreviation',
    ];
    final idFields = <String>['team_id', 'id'];

    for (final idField in idFields) {
      for (final nameField in candidates) {
        try {
          final res = await _client
              .from('teams')
              .select('$idField, $nameField')
              .inFilter(idField, teamIds);
          final rows = (res as List<dynamic>).cast<Map<String, dynamic>>();

          final map = <int, String>{};
          for (final row in rows) {
            final tid = (row[idField] as num?)?.toInt();
            if (tid == null) continue;
            final name = (row[nameField] as String?) ?? '';
            map[tid] = name;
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

  bool _canSignUpForTask(AppUserContext ctx, int taskId) {
    if (ctx.isInScheidsrechtersTellers) return true;
    final assigned = _assignedTeamIdsByTaskId[taskId] ?? const [];
    if (assigned.isEmpty) return false;
    final myTeamIds = ctx.memberships.map((m) => m.teamId).toSet();
    return assigned.any(myTeamIds.contains);
  }

  Future<void> _toggleSignup(int taskId) async {
    final user = _client.auth.currentUser;
    if (user == null) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    final targetProfileId = AppUserContext.of(context).attendanceProfileId;

    final signedUp = _signedUpTaskIds.contains(taskId);
    final previous = Set<int>.from(_signedUpTaskIds);
    setState(() {
      _signedUpTaskIds = Set<int>.from(_signedUpTaskIds);
      if (signedUp) {
        _signedUpTaskIds.remove(taskId);
      } else {
        _signedUpTaskIds.add(taskId);
      }
    });
    try {
      if (signedUp) {
        await _client
            .from('club_task_signups')
            .delete()
            .eq('task_id', taskId)
            .eq('profile_id', targetProfileId);
      } else {
        await _client.from('club_task_signups').insert({
          'task_id': taskId,
          'profile_id': targetProfileId,
        });
      }
      await _load();
    } catch (e) {
      if (!mounted) return;
      setState(() => _signedUpTaskIds = previous);
      showTopMessageWithMessenger(messenger, 'Kan aanmelding niet wijzigen: $e', isError: true);
    }
  }

  Future<void> _openCreateTask() async {
    final created = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => const _CreateTaskPage()),
    );
    if (created == true && mounted) {
      await _load();
    }
  }

  bool _isHomeMatch(String summary) {
    final s = summary.trim().toLowerCase();
    if (s.isEmpty) return false;
    final parts = s.split(' - ');
    if (parts.isNotEmpty) {
      return parts.first.trim().contains('minerva');
    }
    return s.startsWith('minerva');
  }

  Future<Map<String, int>> _loadTeamIdByCode() async {
    final candidates = <String>[
      'team_name',
      'name',
      'short_name',
      'code',
      'team_code',
      'abbreviation',
    ];
    final idFields = <String>['team_id', 'id'];

    for (final idField in idFields) {
      for (final nameField in candidates) {
        try {
          final res = await _client.from('teams').select('$idField, $nameField');
          final rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
          final map = <String, int>{};
          for (final row in rows) {
            final id = (row[idField] as num?)?.toInt();
            if (id == null) continue;
            final raw = (row[nameField] ?? '').toString();
            final code = NevoboApi.extractCodeFromTeamName(raw);
            if (code == null || code.isEmpty) continue;
            map[code] = id;
          }
          if (map.isNotEmpty) return map;
        } catch (_) {
          // try next
        }
      }
    }
    return {};
  }

  Future<void> _importHomeMatchesAsTasks() async {
    final ctx = AppUserContext.of(context);
    if (!ctx.canManageTasks) return;

    final user = _client.auth.currentUser;
    if (user == null) return;

    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;

    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Thuiswedstrijden importeren'),
        content: const Text(
          'We importeren alle komende thuiswedstrijden uit Nevobo en maken daar taken van.\n\n'
          'De taken worden automatisch toegewezen aan het team dat thuis speelt.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Annuleren'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Importeren'),
          ),
        ],
      ),
    );
    if (ok != true) return;

    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
        _schemaMissing = false;
      });
    }

    try {
      final teams = await NevoboApi.loadTeamsFromSupabase(client: _client);
      final teamIdByCode = await _loadTeamIdByCode();

      final now = DateTime.now();
      final from = now.subtract(const Duration(days: 7));
      final to = now.add(const Duration(days: 365));

      // Best-effort de-dupe on our own "nevobo:" key stored in notes.
      final existingKeys = <String>{};
      try {
        final res = await _client
            .from('club_tasks')
            .select('notes')
            .eq('type', 'wedstrijd')
            .gte('starts_at', from.toUtc().toIso8601String())
            .lte('starts_at', to.toUtc().toIso8601String());
        final rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
        for (final row in rows) {
          final notes = (row['notes'] ?? '').toString();
          final firstLine = notes.split('\n').first.trim();
          if (firstLine.startsWith('nevobo:')) existingKeys.add(firstLine);
        }
      } catch (_) {
        // ignore
      }

      int created = 0;
      int skipped = 0;
      int missingTeamId = 0;
      final createdKeysByTeamId = <int, List<String>>{};

      for (final team in teams) {
        final teamId = teamIdByCode[team.code];
        if (teamId == null) {
          missingTeamId++;
          continue;
        }

        final matches = await NevoboApi.fetchMatchesIcs(icsUrl: team.icsUrl);
        for (final m in matches) {
          final start = m.start;
          if (start == null) continue;
          if (start.isBefore(from) || start.isAfter(to)) continue;
          if (!_isHomeMatch(m.summary)) continue;

          final key = 'nevobo:${team.code}:${start.toUtc().toIso8601String()}';
          if (existingKeys.contains(key)) {
            skipped++;
            continue;
          }

          final title = 'Thuiswedstrijd ${NevoboApi.displayTeamCode(team.code)}';
          final location = (m.location ?? '').trim();
          final notes = [
            key,
            m.summary.trim(),
            if (location.isNotEmpty) 'Locatie: $location',
          ].join('\n');

          final inserted = await _client
              .from('club_tasks')
              .insert({
                'title': title,
                'type': 'wedstrijd',
                'required': true,
                'starts_at': start.toUtc().toIso8601String(),
                'location': location,
                'notes': notes,
                'created_by': user.id,
              })
              .select()
              .single();

          final taskId = (inserted['task_id'] as num).toInt();
          await _client.from('club_task_team_assignments').insert({
            'task_id': taskId,
            'team_id': teamId,
            'assigned_by': user.id,
          });

          existingKeys.add(key);
          created++;
          createdKeysByTeamId.putIfAbsent(teamId, () => []).add(key);
        }
      }

      if (!mounted) return;
      for (final entry in createdKeysByTeamId.entries) {
        final keys = entry.value..sort();
        final count = keys.length;
        await NotificationService.sendTeamUpdate(
          title: _matchTaskPushTitle,
          body: count > 1
              ? 'Er zijn wedstrijdtaken gekoppeld aan jouw team.'
              : 'Er is een wedstrijdtaak gekoppeld aan jouw team.',
          teamId: entry.key,
          dedupeKey: 'import-wedstrijd:${entry.key}:${keys.join('|')}',
        );
      }
      showTopMessageWithMessenger(
        messenger,
        'Import klaar: $created taken toegevoegd, $skipped overgeslagen.'
        '${missingTeamId > 0 ? ' ($missingTeamId teams konden we niet mappen)' : ''}',
      );

      await _load();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Importeren mislukt: $e';
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final ctx = AppUserContext.of(context);
    final showOverview = ctx.canViewAllTasks;

    final fab = ctx.canManageTasks && !_schemaMissing
        ? FloatingActionButton(
            backgroundColor: AppColors.primary,
            foregroundColor: AppColors.background,
            onPressed: _openCreateTask,
            child: const Icon(Icons.add),
          )
        : null;

    if (!showOverview) {
      return Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          title: const AppLogoTitle(),
          backgroundColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          actions: [
            if (ctx.canManageTasks && !_schemaMissing)
              IconButton(
                tooltip: 'Importeer thuiswedstrijden',
                icon: const Icon(Icons.download),
                onPressed: _importHomeMatchesAsTasks,
              ),
          ],
        ),
        floatingActionButton: fab,
        body: _buildAssignedTasksView(context, ctx),
      );
    }

    return DefaultTabController(
      length: 2,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          title: const AppLogoTitle(),
          backgroundColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          bottom: TabBar(
            dividerColor: Colors.transparent,
            indicator: BoxDecoration(
              color: AppColors.darkBlue,
              borderRadius: BorderRadius.circular(AppColors.cardRadius),
            ),
            indicatorSize: TabBarIndicatorSize.tab,
            labelColor: AppColors.primary,
            unselectedLabelColor: AppColors.textSecondary,
            labelStyle: const TextStyle(
              fontWeight: FontWeight.w800,
            ),
            tabs: const [
              Tab(text: 'Teamtaken'),
              Tab(text: 'Overzicht'),
            ],
          ),
          actions: [
            if (ctx.canManageTasks && !_schemaMissing)
              IconButton(
                tooltip: 'Importeer thuiswedstrijden',
                icon: const Icon(Icons.download),
                onPressed: _importHomeMatchesAsTasks,
              ),
          ],
        ),
        floatingActionButton: fab,
        body: TabBarView(
          children: [
            _buildAssignedTasksView(context, ctx),
            _buildAdminOverviewView(context),
          ],
        ),
      ),
    );
  }
}

/* ===================== UI ===================== */

class _TaskCard extends StatelessWidget {
  final _ClubTask task;
  final String? assignedTeamsLabel;
  final int? signupCount;
  final bool showSignupAction;
  final bool signedUp;
  final VoidCallback onToggleSignup;

  const _TaskCard({
    required this.task,
    required this.assignedTeamsLabel,
    required this.signupCount,
    required this.showSignupAction,
    required this.signedUp,
    required this.onToggleSignup,
  });

  @override
  Widget build(BuildContext context) {
    final subtitleParts = <String>[];
    if (assignedTeamsLabel != null && assignedTeamsLabel!.trim().isNotEmpty) {
      subtitleParts.add(assignedTeamsLabel!);
    }
    if (task.startsAt != null) {
      subtitleParts.add(_formatDateTime(task.startsAt!));
    }
    if (task.location != null && task.location!.trim().isNotEmpty) {
      subtitleParts.add(task.location!.trim());
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: GlassCard(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              task.required ? Icons.priority_high : Icons.assignment_outlined,
              color: task.required ? AppColors.primary : AppColors.textSecondary,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    task.title,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          color: AppColors.onBackground,
                          fontWeight: FontWeight.w800,
                        ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    subtitleParts.join(' • '),
                    style: const TextStyle(color: AppColors.textSecondary),
                  ),
                  if (signupCount != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      '$signupCount aangemeld',
                      style: const TextStyle(color: AppColors.textSecondary),
                    ),
                  ],
                  if (showSignupAction) ...[
                    const SizedBox(height: 10),
                    Align(
                      alignment: Alignment.centerRight,
                      child: signedUp
                          ? Tooltip(
                              message: 'Tik om af te melden',
                              child: FilledButton.icon(
                                onPressed: onToggleSignup,
                                style: FilledButton.styleFrom(
                                  backgroundColor: AppColors.success,
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 8,
                                  ),
                                ),
                                icon: const Icon(Icons.check_circle, size: 18),
                                label: const Text('Aangemeld'),
                              ),
                            )
                          : OutlinedButton(
                              onPressed: onToggleSignup,
                              child: const Text('Aanmelden'),
                            ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _formatDateTime(DateTime dt) {
    final d = dt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${dutchWeekday(d)} ${two(d.day)}-${two(d.month)}-${d.year} ${two(d.hour)}:${two(d.minute)}';
  }
}

class _TasksErrorView extends StatelessWidget {
  final String error;
  final bool schemaMissing;
  final VoidCallback onRetry;
  const _TasksErrorView({
    required this.error,
    required this.schemaMissing,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: GlassCard(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Taken konden niet laden',
                style: TextStyle(
                  color: AppColors.onBackground,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                error,
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppColors.error),
              ),
              const SizedBox(height: 12),
              if (schemaMissing) ...[
                const Text(
                  'Je Supabase tabellen voor taken bestaan nog niet (of de API schema-cache is nog niet ververst).',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppColors.textSecondary),
                ),
                const SizedBox(height: 10),
                const Text(
                  'Oplossing:\n'
                  '1) Run `supabase/club_tasks_schema.sql` in Supabase (SQL editor)\n'
                  '2) Ga in Supabase naar Settings → API → “Reload schema” (of wacht ±1 minuut)\n'
                  '3) Open de app opnieuw / druk op verversen',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppColors.textSecondary),
                ),
              ] else ...[
                const Text(
                  'Tip: controleer je internetverbinding en permissies in Supabase (RLS).',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppColors.textSecondary),
                ),
              ],
              const SizedBox(height: 14),
              ElevatedButton.icon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh),
                label: const Text('Opnieuw proberen'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/* ===================== DATA ===================== */

class _ClubTask {
  final int taskId;
  final String title;
  final String type;
  final bool required;
  final DateTime? startsAt;
  final DateTime? endsAt;
  final String? location;
  final String? notes;

  const _ClubTask({
    required this.taskId,
    required this.title,
    required this.type,
    required this.required,
    required this.startsAt,
    required this.endsAt,
    required this.location,
    required this.notes,
  });

  static _ClubTask fromRow(Map<String, dynamic> row) {
    DateTime? parseDt(dynamic v) {
      if (v == null) return null;
      if (v is DateTime) return v;
      return DateTime.tryParse(v.toString());
    }

    return _ClubTask(
      taskId: (row['task_id'] as num).toInt(),
      title: (row['title'] as String?) ?? 'Taak',
      type: (row['type'] as String?) ?? 'taak',
      required: (row['required'] as bool?) ?? false,
      startsAt: parseDt(row['starts_at']),
      endsAt: parseDt(row['ends_at']),
      location: row['location'] as String?,
      notes: row['notes'] as String?,
    );
  }

  Map<String, dynamic> toRow() => {
    'task_id': taskId,
    'title': title,
    'type': type,
    'required': required,
    'starts_at': startsAt?.toIso8601String(),
    'ends_at': endsAt?.toIso8601String(),
    'location': location,
    'notes': notes,
  };
}

class _TeamOption {
  final int teamId;
  final String label;
  const _TeamOption(this.teamId, this.label);
}

class _TaskSignup {
  final String profileId;
  final String displayName;
  const _TaskSignup({
    required this.profileId,
    required this.displayName,
  });
}

class _CreateTaskPage extends StatefulWidget {
  const _CreateTaskPage();

  @override
  State<_CreateTaskPage> createState() => _CreateTaskPageState();
}

class _CreateTaskPageState extends State<_CreateTaskPage> {
  final SupabaseClient _client = Supabase.instance.client;

  bool _loading = true;
  bool _saving = false;
  String? _error;

  List<_TeamOption> _teams = const [];
  final Set<int> _selectedTeamIds = {};

  String _type = 'wedstrijd';
  bool _required = true;
  DateTime _date = DateTime.now();
  TimeOfDay? _time;
  String _location = '';
  final _notesController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadTeams();
  }

  @override
  void dispose() {
    _notesController.dispose();
    super.dispose();
  }

  Future<void> _loadTeams() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final teams = await _fetchTeams();
      setState(() {
        _teams = teams;
        _loading = false;
      });
    } catch (e) {
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<List<_TeamOption>> _fetchTeams() async {
    try {
      final all = await NevoboApi.loadAllTeamsFromSupabase(
        client: _client,
        excludeTrainingOnly: false,
      );
      if (all.isNotEmpty) {
        final list = all
            .map((t) => _TeamOption(t.teamId, t.name.trim().isEmpty ? '(naam ontbreekt)' : t.name))
            .toList()
          ..sort((a, b) => NevoboApi.compareTeamNames(a.label, b.label, volleystarsLast: true));
        return list;
      }
    } catch (_) {}

    final candidates = <String>[
      'team_name',
      'name',
      'short_name',
      'code',
      'team_code',
      'abbreviation',
    ];
    final idFields = <String>['team_id', 'id'];

    for (final idField in idFields) {
      for (final nameField in candidates) {
        try {
          final res = await _client.from('teams').select('$idField, $nameField');
          final rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
          final list = <_TeamOption>[];
          for (final row in rows) {
            final id = (row[idField] as num?)?.toInt();
            if (id == null) continue;
            final name = (row[nameField] as String?) ?? '';
            final label = name.trim().isEmpty ? '(naam ontbreekt)' : name.trim();
            list.add(_TeamOption(id, label));
          }
          if (list.isNotEmpty) {
            list.sort((a, b) => NevoboApi.compareTeamNames(a.label, b.label, volleystarsLast: true));
            return list;
          }
        } catch (_) {
          // try next
        }
      }
    }

    return const [];
  }

  Future<TimeOfDay?> _pickTimeTyped() async {
    var hourText = '';
    var minuteText = '';
    String? errorText;

    final result = await showDialog<TimeOfDay?>(
      context: context,
      barrierDismissible: true,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setState) {
            return AlertDialog(
              title: const Text('Tijd'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Typ een tijd',
                    style: TextStyle(color: AppColors.textSecondary),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      SizedBox(
                        width: 70,
                        child: TextFormField(
                          autofocus: true,
                          keyboardType: TextInputType.number,
                          textAlign: TextAlign.center,
                          maxLength: 2,
                          onChanged: (v) => setState(() => hourText = v),
                          decoration: const InputDecoration(
                            counterText: '',
                            hintText: 'uu',
                          ),
                        ),
                      ),
                      const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 8),
                        child: Text(
                          ':',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 70,
                        child: TextFormField(
                          keyboardType: TextInputType.number,
                          textAlign: TextAlign.center,
                          maxLength: 2,
                          onChanged: (v) => setState(() => minuteText = v),
                          decoration: const InputDecoration(
                            counterText: '',
                            hintText: 'mm',
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (errorText != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      errorText!,
                      style: const TextStyle(color: AppColors.error),
                    ),
                  ],
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(null),
                  child: const Text('Annuleren'),
                ),
                ElevatedButton(
                  onPressed: () {
                    final h = int.tryParse(hourText.trim());
                    final m = int.tryParse(minuteText.trim());
                    if (h == null || m == null) {
                      setState(() => errorText = 'Vul uur en minuten in.');
                      return;
                    }
                    if (h < 0 || h > 23) {
                      setState(() => errorText = 'Uur moet tussen 0 en 23 zijn.');
                      return;
                    }
                    if (m < 0 || m > 59) {
                      setState(
                        () => errorText = 'Minuten moeten tussen 0 en 59 zijn.',
                      );
                      return;
                    }
                    Navigator.of(context).pop(TimeOfDay(hour: h, minute: m));
                  },
                  child: const Text('OK'),
                ),
              ],
            );
          },
        );
      },
    );
    return result;
  }

  Future<void> _save() async {
    if (_saving) return;
    final ctx = AppUserContext.of(context);
    if (!ctx.canManageTasks) return;

    setState(() => _saving = true);
    try {
      final user = _client.auth.currentUser;
      if (user == null) return;

      final title = _typeLabel(_type);
      DateTime? startsAt;
      if (_time != null) {
        startsAt = DateTime(_date.year, _date.month, _date.day, _time!.hour, _time!.minute);
      }

      final inserted = await _client
          .from('club_tasks')
          .insert({
            'title': title,
            'type': _type,
            'required': _required,
            'starts_at': startsAt?.toUtc().toIso8601String(),
            'location': _location.trim(),
            'notes': _notesController.text.trim(),
            'created_by': user.id,
          })
          .select()
          .single();

      final taskId = (inserted['task_id'] as num).toInt();

      if (_selectedTeamIds.isNotEmpty) {
        final assignments = _selectedTeamIds
            .map((teamId) => {
                  'task_id': taskId,
                  'team_id': teamId,
                  'assigned_by': user.id,
                })
            .toList();
        await _client.from('club_task_team_assignments').insert(assignments);
      }
      if (_selectedTeamIds.isNotEmpty) {
        await NotificationService.sendTeamUpdatesForTeams(
          title: 'Nieuwe taak toegevoegd',
          body: title,
          teamIds: _selectedTeamIds,
        );
      }

      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _typeLabel(String value) {
    switch (value) {
      case 'wedstrijd':
        return 'Thuiswedstrijd';
      case 'fluiten':
        return 'Fluiten';
      case 'tellen':
        return 'Tellen';
      case 'kantine':
        return 'Kantinedienst';
      default:
        return 'Taak';
    }
  }

  @override
  Widget build(BuildContext context) {
    final ctx = AppUserContext.of(context);

    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        title: const Text(
          'Taak aanmaken',
          style: TextStyle(color: AppColors.onBackground, fontWeight: FontWeight.w800),
        ),
        foregroundColor: AppColors.onBackground,
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        actions: [
          IconButton(
            onPressed: _saving ? null : _save,
            icon: const Icon(Icons.check),
          ),
        ],
      ),
      body: !ctx.canManageTasks
          ? const Center(
              child: Text(
                'Geen rechten om taken aan te maken.',
                style: TextStyle(color: AppColors.textSecondary),
              ),
            )
          : _loading
              ? const Center(
                  child: CircularProgressIndicator(color: AppColors.primary),
                )
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    if (_error != null) ...[
                      Text(
                        _error!,
                        style: const TextStyle(color: AppColors.error),
                      ),
                      const SizedBox(height: 12),
                    ],
                    const Text(
                      'Type',
                      style: TextStyle(color: AppColors.textSecondary),
                    ),
                    const SizedBox(height: 8),
                    GlassCard(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      child: DropdownButton<String>(
                        value: _type,
                        isExpanded: true,
                        dropdownColor: AppColors.card,
                        underline: const SizedBox.shrink(),
                        items: const [
                          DropdownMenuItem(
                            value: 'wedstrijd',
                            child: Text('Thuiswedstrijd'),
                          ),
                          DropdownMenuItem(value: 'fluiten', child: Text('Fluiten')),
                          DropdownMenuItem(value: 'tellen', child: Text('Tellen')),
                          DropdownMenuItem(value: 'kantine', child: Text('Kantinedienst')),
                        ],
                        onChanged: (v) => setState(() => _type = v ?? 'wedstrijd'),
                      ),
                    ),
                    const SizedBox(height: 12),
                    SwitchListTile.adaptive(
                      value: _required,
                      onChanged: (v) => setState(() => _required = v),
                      title: const Text(
                        'Verplicht',
                        style: TextStyle(
                          color: AppColors.onBackground,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      subtitle: const Text(
                        'Toon als belangrijke taak',
                        style: TextStyle(color: AppColors.textSecondary),
                      ),
                    ),
                    const SizedBox(height: 12),
                    GlassCard(
                      child: ListTile(
                        title: const Text('Datum'),
                        subtitle: Text(
                          '${dutchWeekday(_date)} ${_date.day}-${_date.month}-${_date.year}',
                          style: const TextStyle(color: AppColors.onBackground),
                        ),
                        trailing: const Icon(Icons.edit_calendar, color: AppColors.primary),
                        onTap: () async {
                          final picked = await showDatePicker(
                            context: context,
                            locale: const Locale('nl', 'NL'),
                            initialDate: _date,
                            firstDate: DateTime(2020),
                            lastDate: DateTime(2100),
                          );
                          if (picked != null) setState(() => _date = picked);
                        },
                      ),
                    ),
                    const SizedBox(height: 12),
                    GlassCard(
                      child: ListTile(
                        title: const Text('Tijd'),
                        subtitle: Text(
                          _time == null ? 'Optioneel' : '${_time!.hour.toString().padLeft(2, '0')}:${_time!.minute.toString().padLeft(2, '0')}',
                          style: const TextStyle(color: AppColors.onBackground),
                        ),
                        trailing: const Icon(Icons.schedule, color: AppColors.primary),
                        onTap: () async {
                          final picked = await _pickTimeTyped();
                          if (picked != null) setState(() => _time = picked);
                        },
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      style: const TextStyle(color: AppColors.onBackground),
                      decoration: const InputDecoration(
                        labelText: 'Locatie (optioneel)',
                      ),
                      onChanged: (v) => _location = v,
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _notesController,
                      maxLines: 3,
                      style: const TextStyle(color: AppColors.onBackground),
                      decoration: const InputDecoration(
                        labelText: 'Notitie (optioneel)',
                      ),
                    ),
                    const SizedBox(height: 18),
                    const Text(
                      'Toewijzen aan teams',
                      style: TextStyle(color: AppColors.textSecondary),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Tip: je mag dit leeg laten en later alsnog verdelen.',
                      style: TextStyle(color: AppColors.textSecondary),
                    ),
                    const SizedBox(height: 8),
                    GlassCard(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Column(
                        children: _teams.map((t) {
                          final selected = _selectedTeamIds.contains(t.teamId);
                          return CheckboxListTile(
                            dense: true,
                            value: selected,
                            activeColor: AppColors.primary,
                            checkColor: AppColors.background,
                            onChanged: (v) {
                              setState(() {
                                if (v == true) {
                                  _selectedTeamIds.add(t.teamId);
                                } else {
                                  _selectedTeamIds.remove(t.teamId);
                                }
                              });
                            },
                            title: Text(
                              t.label,
                              style: const TextStyle(color: AppColors.onBackground),
                            ),
                            controlAffinity: ListTileControlAffinity.leading,
                          );
                        }).toList(),
                      ),
                    ),
                    const SizedBox(height: 24),
                    if (_saving)
                      const Center(
                        child: CircularProgressIndicator(color: AppColors.primary),
                      ),
                  ],
                ),
    );
  }
}
*/
