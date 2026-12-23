import 'package:flutter/material.dart';
import 'nevobo_standen_tab.dart';
import 'package:minerva_app/ui/components/app_back_button.dart';
import 'package:minerva_app/ui/components/club_section_banner.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:minerva_app/ui/components/glass_card.dart';
import 'package:minerva_app/ui/components/tab_page_header.dart';
import 'package:minerva_app/ui/components/team_code_badge.dart';

import 'package:minerva_app/ui/app_colors.dart';
import 'package:minerva_app/ui/app_user_context.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/trainings_tab.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/match_team_code_resolution.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/nevobo_wedstrijden_tab.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/nevobo_api.dart';

class TrainingenWedstrijdenTab extends StatefulWidget {
  final List<TeamMembership> manageableTeams;
  final int initialTabIndex;
  final int? requestedTeamId;
  final int? requestedSessionId;
  final String? requestedMatchKey;
  final int navigationRequest;

  const TrainingenWedstrijdenTab({
    super.key,
    required this.manageableTeams,
    this.initialTabIndex = 0,
    this.requestedTeamId,
    this.requestedSessionId,
    this.requestedMatchKey,
    this.navigationRequest = 0,
  });

  @override
  State<TrainingenWedstrijdenTab> createState() =>
      _TrainingenWedstrijdenTabState();
}

class _TrainingenWedstrijdenTabState extends State<TrainingenWedstrijdenTab>
    with TickerProviderStateMixin {
  late TabController _mainTabController;
  int? _selectedTeamId;
  bool _showAllTeams = false;
  bool _standings = false;
  int? _focusedSessionId;
  String? _focusedMatchKey;

  void _clearFocus() {
    _focusedSessionId = null;
    _focusedMatchKey = null;
  }

  /// Alle teams met team_id (om wedstrijden te filteren op “mijn” teams).
  late final Future<List<({NevoboTeam team, int? teamId})>> _teamsWithIdsFuture;

  @override
  void initState() {
    super.initState();
    _mainTabController = TabController(
      length: 2,
      vsync: this,
      initialIndex: widget.initialTabIndex.clamp(0, 1),
    );
    _selectedTeamId = widget.requestedTeamId;
    _focusedSessionId = widget.requestedSessionId;
    _focusedMatchKey = widget.requestedMatchKey;
    _mainTabController.addListener(() {
      if (mounted) {
        setState(() {
          if (_mainTabController.index == 0) _focusedSessionId = null;
          if (_mainTabController.index == 1) _focusedMatchKey = null;
        });
      }
    });
    _teamsWithIdsFuture = NevoboApi.loadTeamsFromSupabaseWithIds(
      client: Supabase.instance.client,
      excludeTrainingOnly: false,
    );
  }

  @override
  void didUpdateWidget(covariant TrainingenWedstrijdenTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.navigationRequest == widget.navigationRequest) return;
    _standings = false;
    _selectedTeamId = widget.requestedTeamId;
    _focusedSessionId = widget.requestedSessionId;
    _focusedMatchKey = widget.requestedMatchKey;
    _showAllTeams = widget.requestedTeamId == null;
    _mainTabController.animateTo(widget.initialTabIndex.clamp(0, 1));
  }

  @override
  void dispose() {
    _mainTabController.dispose();
    super.dispose();
  }

  Map<int, String> _codeByTeamIdFromWithIds(
    List<({NevoboTeam team, int? teamId})> withIds,
  ) {
    final codeByTeamId = <int, String>{};
    for (final e in withIds) {
      if (e.teamId != null) {
        codeByTeamId[e.teamId!] = e.team.code;
      }
    }
    return codeByTeamId;
  }

  @override
  Widget build(BuildContext context) {
    final userContext = AppUserContext.of(context);
    final isAdmin = userContext.hasFullAdminRights;
    final allMemberships = widget.manageableTeams;
    final scopedMemberships = _selectedTeamId == null
        ? allMemberships
        : allMemberships
              .where((membership) => membership.teamId == _selectedTeamId)
              .toList();
    return FutureBuilder<List<({NevoboTeam team, int? teamId})>>(
      future: _teamsWithIdsFuture,
      builder: (context, snapshot) {
        final withIds = snapshot.data ?? const [];
        final adminAllTeams =
            withIds
                .where((e) => e.teamId != null)
                .map(
                  (e) => TeamMembership(
                    teamId: e.teamId!,
                    role: 'admin',
                    teamName:
                        'Minerva ${NevoboApi.displayTeamCode(e.team.code)}',
                    nevoboCode: e.team.code,
                  ),
                )
                .toList()
              ..sort(
                (a, b) => NevoboApi.compareTeamCodes(
                  a.nevoboCode ??
                      NevoboApi.extractCodeFromTeamName(a.teamName) ??
                      '',
                  b.nevoboCode ??
                      NevoboApi.extractCodeFromTeamName(b.teamName) ??
                      '',
                ),
              );
        final directoryTeams = isAdmin
            ? adminAllTeams
            : (mergeTeamMembershipsByTeamId(allMemberships)..sort(
                (a, b) => NevoboApi.compareTeamNames(
                  a.teamName,
                  b.teamName,
                  volleystarsLast: true,
                ),
              ));
        final roleSourceMemberships = isAdmin ? adminAllTeams : allMemberships;
        final selectedTeam = _showAllTeams
            ? null
            : _teamById(directoryTeams, _selectedTeamId) ??
                  (directoryTeams.length == 1 ? directoryTeams.first : null);
        final scopedWithIds = _selectedTeamId == null
            ? withIds
            : withIds
                  .where((entry) => entry.teamId == _selectedTeamId)
                  .toList();
        final scopedAdminTeams = _selectedTeamId == null
            ? adminAllTeams
            : adminAllTeams
                  .where((team) => team.teamId == _selectedTeamId)
                  .toList();

        final trainingTeams = isAdmin
            ? scopedAdminTeams
            : mergeTeamMembershipsByTeamId(scopedMemberships);
        final contextTitle = _showAllTeams
            ? 'Al jouw teams'
            : selectedTeam?.displayLabel ?? 'Team';
        final contextSubtitle = _showAllTeams
            ? '${directoryTeams.length} teams · jouw rollen per team'
            : selectedTeam == null
            ? ''
            : _teamRoleLabel(
                selectedTeam,
                sourceMemberships: roleSourceMemberships,
              );

        return Scaffold(
          backgroundColor: Colors.transparent,
          body: SafeArea(
            top: false,
            bottom: false,
            child: Column(
              children: [
                TabPageHeader(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Teams',
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        MaterialLocalizations.of(
                          context,
                        ).formatFullDate(DateTime.now()),
                        style: const TextStyle(color: Colors.white70),
                      ),
                    ],
                  ),
                ),
                if (_standings) ...[
                  Align(
                    alignment: Alignment.centerLeft,
                    child: AppBackButton(
                      label: 'Mijn teams',
                      onPressed: () => setState(() => _standings = false),
                    ),
                  ),
                  const Expanded(child: NevoboStandenTab()),
                ] else if (_selectedTeamId == null &&
                    !_showAllTeams &&
                    directoryTeams.length != 1)
                  Expanded(
                    child: _buildTeamDirectory(
                      directoryTeams,
                      withIds: withIds,
                      sourceMemberships: roleSourceMemberships,
                    ),
                  )
                else ...[
                  if (directoryTeams.length > 1) _buildBackToTeamsButton(),
                  _buildModeSwitcher(),
                  _buildTeamContextHeader(
                    title: contextTitle,
                    subtitle: contextSubtitle,
                    code: _showAllTeams ? 'ALL' : _teamCode(selectedTeam!),
                  ),
                  if (_focusedSessionId != null || _focusedMatchKey != null)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: AppBackButton(
                          label: _focusedSessionId != null
                              ? 'Alle trainingen'
                              : 'Alle wedstrijden',
                          onPressed: () => setState(_clearFocus),
                        ),
                      ),
                    ),
                  Expanded(
                    child: IndexedStack(
                      index: _mainTabController.index,
                      children: [
                        // Wedstrijden
                        _buildWedstrijdenContent(
                          isAdmin: isAdmin,
                          allMemberships: scopedMemberships,
                          viewingAsProfileId: userContext.viewingAsProfileId,
                          attendanceProfileId: userContext.attendanceProfileId,
                          withIds: scopedWithIds,
                        ),
                        // Trainingen
                        _buildTrainingenContent(
                          isAdmin: isAdmin,
                          teams: trainingTeams,
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  TeamMembership? _teamById(List<TeamMembership> teams, int? teamId) {
    if (teamId == null) return null;
    for (final team in teams) {
      if (team.teamId == teamId) return team;
    }
    return null;
  }

  Widget _buildTeamDirectory(
    List<TeamMembership> teams, {
    required List<({NevoboTeam team, int? teamId})> withIds,
    required List<TeamMembership> sourceMemberships,
  }) {
    if (teams.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'Er zijn nog geen teams aan dit account gekoppeld.',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.textSecondary),
          ),
        ),
      );
    }

    final ctx = AppUserContext.of(context);
    final resolved = resolveMatchTeamCodes(
      matchTeams: matchAccessTeamMemberships(
        widget.manageableTeams,
        viewingAsProfileId: ctx.viewingAsProfileId,
      ),
      codeByTeamId: _codeByTeamIdFromWithIds(withIds),
    );
    final codes = ctx.hasFullAdminRights && resolved.codes.isEmpty
        ? withIds.map((e) => e.team.code.toUpperCase()).toSet().toList()
        : resolved.codes;
    return ListView(
      padding: EdgeInsets.fromLTRB(
        16,
        22,
        16,
        24 + MediaQuery.paddingOf(context).bottom,
      ),
      children: [
        ClubSectionBanner.teams(
          onPressed: teams.length > 1
              ? () {
                  setState(() {
                    _selectedTeamId = null;
                    _showAllTeams = true;
                    _clearFocus();
                  });
                }
              : null,
        ),
        const SizedBox(height: 12),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(
            Icons.emoji_events_outlined,
            color: AppColors.darkBlue,
          ),
          title: const Text(
            'Standen en uitslagen',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => setState(() => _standings = true),
        ),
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
                  (team) => _TeamDirectoryRow(
                    code: _teamCode(team),
                    title: team.displayLabel,
                    subtitle: _teamRoleLabel(
                      team,
                      sourceMemberships: sourceMemberships,
                    ),
                    onTap: () {
                      setState(() {
                        _selectedTeamId = team.teamId;
                        _showAllTeams = false;
                        _clearFocus();
                      });
                    },
                  ),
                )
                .toList(),
          ),
        ),
        if (codes.isNotEmpty) ...[
          const SizedBox(height: 22),
          const Text(
            'Volgende wedstrijd',
            style: TextStyle(
              fontSize: 21,
              fontWeight: FontWeight.w800,
              color: AppColors.darkBlue,
            ),
          ),
          const SizedBox(height: 10),
          NevoboWedstrijdenTab(
            key: ValueKey('next:${ctx.attendanceProfileId}:$codes'),
            teamCodes: codes,
            teamIdByCode: {
              for (final e in withIds)
                if (e.teamId != null) e.team.code.toUpperCase(): e.teamId!,
            },
            nextOnly: true,
          ),
        ],
      ],
    );
  }

  Widget _buildBackToTeamsButton() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 16, 0),
      child: Align(
        alignment: Alignment.centerLeft,
        child: AppBackButton(
          onPressed: () {
            setState(() {
              _selectedTeamId = null;
              _showAllTeams = false;
              _clearFocus();
            });
          },
          label: 'Mijn teams',
        ),
      ),
    );
  }

  Widget _buildTeamContextHeader({
    required String title,
    required String subtitle,
    required String code,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
      child: Row(
        children: [
          _TeamMark(code: code),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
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
        ],
      ),
    );
  }

  Widget _buildModeSwitcher() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
      child: GlassCard(
        padding: const EdgeInsets.all(4),
        showBorder: false,
        showShadow: false,
        child: TabBar(
          controller: _mainTabController,
          dividerColor: Colors.transparent,
          indicator: BoxDecoration(
            color: AppColors.darkBlue,
            borderRadius: BorderRadius.circular(AppColors.cardRadius),
          ),
          indicatorSize: TabBarIndicatorSize.tab,
          labelColor: Colors.white,
          unselectedLabelColor: AppColors.textSecondary,
          tabs: const [
            Tab(text: 'Wedstrijden'),
            Tab(text: 'Trainingen'),
          ],
        ),
      ),
    );
  }

  String _teamCode(TeamMembership team) {
    final code = (team.nevoboCode ?? '').trim();
    if (code.isNotEmpty) return NevoboApi.displayTeamCode(code);
    final words = team.teamName
        .replaceFirst(RegExp(r'^Minerva\\s+', caseSensitive: false), '')
        .trim()
        .split(RegExp(r'\\s+'));
    final fallback = words
        .where((word) => word.isNotEmpty)
        .map((word) => word[0])
        .join();
    if (fallback.isEmpty) return 'TEAM';
    return fallback.length <= 3 ? fallback : fallback.substring(0, 3);
  }

  String _singleRoleLabel(String rawRole) {
    return switch (rawRole.trim().toLowerCase()) {
      'player' || 'speler' || 'lid' => 'Speler',
      'trainer' => 'Trainer',
      'coach' => 'Coach',
      'guardian' => 'Ouder/verzorger',
      'trainingslid' => 'Trainingslid',
      'admin' => 'Beheerder',
      _ => rawRole,
    };
  }

  String _teamRoleLabel(
    TeamMembership team, {
    List<TeamMembership> sourceMemberships = const [],
  }) {
    final roles = sourceMemberships
        .where((membership) => membership.teamId == team.teamId)
        .map((membership) => _singleRoleLabel(membership.role))
        .where((role) => role.trim().isNotEmpty)
        .toSet()
        .toList();
    final role = roles.isEmpty
        ? _singleRoleLabel(team.role)
        : roles.join(' · ');
    final tag = (team.memberTag ?? '').trim();
    return tag.isEmpty ? role : '$role · $tag';
  }

  Widget _buildTrainingenContent({
    required bool isAdmin,
    required List<TeamMembership> teams,
  }) {
    return TrainingsTab(
      key: ValueKey(
        'training:$_focusedSessionId:${teams.map((team) => team.teamId).join(',')}',
      ),
      focusedSessionId: _focusedSessionId,
      manageableTeams: teams,
      viewRole: TrainingTabViewRole.player,
      suppressRoleEmptyState: isAdmin,
    );
  }

  Widget _buildWedstrijdenContent({
    required bool isAdmin,
    required List<TeamMembership> allMemberships,
    required String? viewingAsProfileId,
    required String attendanceProfileId,
    required List<({NevoboTeam team, int? teamId})> withIds,
  }) {
    final codeByTeamId = _codeByTeamIdFromWithIds(withIds);

    if (isAdmin) {
      final adminCodes =
          withIds
              .map((e) => e.team.code.trim().toUpperCase())
              .where((c) => c.isNotEmpty)
              .toSet()
              .toList()
            ..sort(NevoboApi.compareTeamCodes);
      final viewState = resolveMatchWedstrijdenViewState(
        matchTeams: const [],
        resolvedCodes: adminCodes,
        isGlobalAdmin: true,
      );
      if (viewState == MatchWedstrijdenViewState.adminNoValidCodes) {
        return const _MatchAdminNoCodesContent();
      }
      final teamIdByCode = <String, int>{};
      for (final e in withIds) {
        if (e.teamId != null) {
          teamIdByCode[e.team.code.trim().toUpperCase()] = e.teamId!;
        }
      }
      return _matchesOverview(
        teamCodes: adminCodes,
        child: NevoboWedstrijdenTab(
          key: ValueKey(
            'admin:$attendanceProfileId:$adminCodes:$_focusedMatchKey',
          ),
          focusedMatchKey: _focusedMatchKey,
          teamCodes: adminCodes,
          teamIdByCode: teamIdByCode,
        ),
      );
    }

    final matchTeams = matchAccessTeamMemberships(
      allMemberships,
      viewingAsProfileId: viewingAsProfileId,
    );
    final resolution = resolveMatchTeamCodes(
      matchTeams: matchTeams,
      codeByTeamId: codeByTeamId,
    );
    final viewState = resolveMatchWedstrijdenViewState(
      matchTeams: matchTeams,
      resolvedCodes: resolution.codes,
      isGlobalAdmin: false,
    );

    switch (viewState) {
      case MatchWedstrijdenViewState.notLinked:
        return const _MatchAccessEmptyContent();
      case MatchWedstrijdenViewState.missingTeamCode:
        return _MatchTeamCodeMissingContent(matchTeams: matchTeams);
      case MatchWedstrijdenViewState.adminNoValidCodes:
        return const _MatchAdminNoCodesContent();
      case MatchWedstrijdenViewState.showMatches:
        final teamIdByCode = <String, int>{};
        for (final e in withIds) {
          if (e.teamId != null) {
            teamIdByCode[e.team.code.trim().toUpperCase()] = e.teamId!;
          }
        }
        return _matchesOverview(
          teamCodes: resolution.codes,
          child: NevoboWedstrijdenTab(
            key: ValueKey(
              '$attendanceProfileId:${resolution.codes}:$_focusedMatchKey',
            ),
            focusedMatchKey: _focusedMatchKey,
            teamCodes: resolution.codes,
            teamIdByCode: teamIdByCode,
          ),
        );
    }
  }

  Widget _matchesOverview({
    required List<String> teamCodes,
    required Widget child,
  }) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Row(
            children: [
              const Icon(
                Icons.view_agenda_outlined,
                size: 18,
                color: AppColors.darkBlue,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  teamCodes.length == 1
                      ? 'Wedstrijden van ${NevoboApi.displayTeamCode(teamCodes.first)}'
                      : 'Gecombineerd wedstrijdschema van ${teamCodes.length} teams',
                  style: const TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(child: child),
      ],
    );
  }
}

class _TeamDirectoryRow extends StatelessWidget {
  final String code;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _TeamDirectoryRow({
    required this.code,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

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
              _TeamMark(code: code),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        color: AppColors.onBackground,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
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

class _TeamMark extends StatelessWidget {
  final String code;

  const _TeamMark({required this.code});

  @override
  Widget build(BuildContext context) {
    return TeamCodeBadge(code: code);
  }
}

/// Lege staat voor Wedstrijden zonder speler/trainer/coach-koppeling.
class _MatchAccessEmptyContent extends StatelessWidget {
  const _MatchAccessEmptyContent();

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
            Icons.emoji_events_outlined,
            size: 48,
            color: AppColors.textSecondary.withValues(alpha: 0.7),
          ),
          const SizedBox(height: 16),
          Text(
            matchAccessEmptyMessage,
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
        ],
      ),
    );
  }
}

/// Lege staat: gekoppeld team(s) zonder Nevobo-code.
class _MatchTeamCodeMissingContent extends StatelessWidget {
  final List<TeamMembership> matchTeams;

  const _MatchTeamCodeMissingContent({required this.matchTeams});

  Future<void> _refresh(BuildContext context) async {
    final ctx = AppUserContext.of(context);
    await ctx.reloadUserContext?.call();
  }

  @override
  Widget build(BuildContext context) {
    final sortedTeams = List<TeamMembership>.from(matchTeams)
      ..sort(
        (a, b) => NevoboApi.compareTeamNames(
          a.teamName,
          b.teamName,
          volleystarsLast: true,
        ),
      );

    return RefreshIndicator(
      color: AppColors.primary,
      onRefresh: () => _refresh(context),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(20),
        children: [
          const SizedBox(height: 80),
          Icon(
            Icons.link_off,
            size: 48,
            color: AppColors.textSecondary.withValues(alpha: 0.7),
          ),
          const SizedBox(height: 16),
          Text(
            matchTeamCodeMissingHeadline(sortedTeams.length),
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
              color: AppColors.onBackground,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 12),
          ...sortedTeams.map(
            (m) => Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                '- ${m.displayLabel}',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 14,
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            matchTeamCodeMissingTcHint,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: AppColors.textSecondary,
              fontSize: 14,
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
        ],
      ),
    );
  }
}

/// Lege staat voor global admin zonder teams met geldige Nevobo-code.
class _MatchAdminNoCodesContent extends StatelessWidget {
  const _MatchAdminNoCodesContent();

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
            Icons.emoji_events_outlined,
            size: 48,
            color: AppColors.textSecondary.withValues(alpha: 0.7),
          ),
          const SizedBox(height: 16),
          Text(
            matchAdminNoValidCodesMessage,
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
        ],
      ),
    );
  }
}
