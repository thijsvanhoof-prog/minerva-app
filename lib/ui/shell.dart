// lib/ui/shell.dart
import 'dart:async';

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform, listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:minerva_app/ui/app_colors.dart';

import 'package:minerva_app/ui/app_navigation_scope.dart';
import 'package:minerva_app/ui/app_user_context.dart';

import 'package:minerva_app/ui/home/home_tab.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/trainingen_wedstrijden_tab.dart';
import 'package:minerva_app/ui/tasks/my_tasks_tab.dart';
import 'package:minerva_app/ui/info/info_tab.dart';
import 'package:minerva_app/profiel/profiel_tab.dart';
import 'package:minerva_app/ui/settings/settings_page.dart';
import 'package:minerva_app/ui/commissies/commissies_tab.dart';
import 'package:minerva_app/ui/shell_navigation.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/nevobo_api.dart';

/// Callbacks voor in-app navigatie (bijv. Commissie → Contact zonder nieuw scherm).
class ShellNavigatorScope extends InheritedWidget {
  final VoidCallback switchToContactTab;

  const ShellNavigatorScope({
    super.key,
    required this.switchToContactTab,
    required super.child,
  });

  static ShellNavigatorScope? of(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<ShellNavigatorScope>();
  }

  @override
  bool updateShouldNotify(ShellNavigatorScope oldWidget) =>
      switchToContactTab != oldWidget.switchToContactTab;

  /// Statische fallback wanneer InheritedWidget niet bereikbaar is (bijv. in dialogs).
  static VoidCallback? _switchToContactTab;

  static void registerSwitchToContactTab(VoidCallback cb) {
    _switchToContactTab = cb;
  }

  static void unregisterSwitchToContactTab() {
    _switchToContactTab = null;
  }

  static void goToContactTab() {
    _switchToContactTab?.call();
  }
}

class Shell extends StatefulWidget {
  static Stopwatch? startup;
  const Shell({super.key});

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  final _opened = <ShellTabId>{};
  int _index = 0;
  List<ShellTabId> _previousTabIds = shellTabIdsForUser(isGuest: true);
  String? _preloadKey;
  int _teamsNavigationRequest = 0;
  int _teamsInitialTabIndex = 0;
  int? _teamsRequestedTeamId;
  int? _teamsRequestedSessionId;
  String? _teamsRequestedMatchKey;
  int _tasksNavigationRequest = 0;
  int? _tasksRequestedTeamId;
  int? _tasksRequestedTaskId;

  @override
  void initState() {
    super.initState();
    ShellNavigatorScope.registerSwitchToContactTab(_switchToContactTab);
    if (Shell.startup != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final timer = Shell.startup;
        if (!mounted || timer == null) return;
        final user = AppUserContext.of(context);
        debugPrint(
          'Minerva interactive: ${timer.elapsedMilliseconds} ms member=${user.profileId.isNotEmpty} teams=${user.memberships.length}',
        );
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final user = AppUserContext.of(context);
    if (user.profileId.trim().isEmpty) return;

    final membershipCodes =
        user.memberships
            .map(
              (membership) =>
                  membership.nevoboCode ??
                  NevoboApi.extractCodeFromTeamName(membership.teamName) ??
                  '',
            )
            .where((code) => code.isNotEmpty)
            .map((code) => code.toUpperCase())
            .toSet()
            .toList()
          ..sort();
    final nextKey = '${user.profileId}|${membershipCodes.join(',')}';
    if (_preloadKey == nextKey) return;
    _preloadKey = nextKey;

    // Home already requests the club calendar. Only warm the user's teams.
    unawaited(NevoboApi.preloadTeamData(membershipCodes));
  }

  @override
  void dispose() {
    ShellNavigatorScope.unregisterSwitchToContactTab();
    super.dispose();
  }

  void _switchToContactTab() {
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const InfoTab()));
  }

  void _openProfile() {
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const ProfielTab()));
  }

  void _openSettings() {
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const SettingsPage()));
  }

  void _switchTo(ShellTabId id, {bool preserveTaskFocus = false}) {
    final userContext = AppUserContext.of(context);
    final isGuest = userContext.profileId.trim().isEmpty;
    final index = shellTabIndexForId(shellTabIdsForUser(isGuest: isGuest), id);
    if (index < 0) return;
    setState(() {
      if (id == ShellTabId.taken && !preserveTaskFocus) {
        _tasksRequestedTaskId = null;
        _tasksRequestedTeamId = null;
        _tasksNavigationRequest++;
      }
      _index = index;
    });
  }

  void _openTeamsSection({
    required int tabIndex,
    int? teamId,
    int? sessionId,
    String? matchKey,
  }) {
    setState(() {
      _teamsInitialTabIndex = tabIndex;
      _teamsRequestedTeamId = teamId;
      _teamsRequestedSessionId = sessionId;
      _teamsRequestedMatchKey = matchKey;
      _teamsNavigationRequest++;
    });
    _switchTo(ShellTabId.teams);
  }

  void _openTask({required int taskId, int? teamId}) {
    setState(() {
      _tasksRequestedTaskId = taskId;
      _tasksRequestedTeamId = teamId;
      _tasksNavigationRequest++;
    });
    _switchTo(ShellTabId.taken, preserveTaskFocus: true);
  }

  Widget _navIcon(IconData icon, {required bool selected}) => Icon(
    icon,
    size: 23,
    color: selected ? AppColors.darkBlue : AppColors.iconMuted,
  );

  /// Profiel en contact blijven bereikbaar via de vaste profielknop.
  List<_NavItem> _buildNavItems({required AppUserContext userContext}) {
    final isGuest = userContext.profileId.trim().isEmpty;

    if (isGuest) {
      return [
        _NavItem(
          page: const HomeTab(showOnlyHighlightsAndNews: true),
          destination: NavigationDestination(
            icon: _navIcon(Icons.home_outlined, selected: false),
            selectedIcon: _navIcon(Icons.home, selected: true),
            label: 'Overzicht',
          ),
        ),
      ];
    }

    return [
      _NavItem(
        page: const HomeTab(),
        destination: NavigationDestination(
          icon: _navIcon(Icons.home_outlined, selected: false),
          selectedIcon: _navIcon(Icons.home, selected: true),
          label: 'Overzicht',
        ),
      ),
      _NavItem(
        page: TrainingenWedstrijdenTab(
          manageableTeams: userContext.memberships,
          initialTabIndex: _teamsInitialTabIndex,
          requestedTeamId: _teamsRequestedTeamId,
          requestedSessionId: _teamsRequestedSessionId,
          requestedMatchKey: _teamsRequestedMatchKey,
          navigationRequest: _teamsNavigationRequest,
        ),
        destination: NavigationDestination(
          icon: _navIcon(Icons.emoji_events_outlined, selected: false),
          selectedIcon: _navIcon(Icons.emoji_events, selected: true),
          label: 'Teams',
        ),
      ),
      _NavItem(
        page: MyTasksTab(
          requestedTaskId: _tasksRequestedTaskId,
          requestedTeamId: _tasksRequestedTeamId,
          navigationRequest: _tasksNavigationRequest,
        ),
        destination: NavigationDestination(
          icon: _navIcon(Icons.task_alt_outlined, selected: false),
          selectedIcon: _navIcon(Icons.task_alt, selected: true),
          label: 'Taken',
        ),
      ),
      _NavItem(
        page: const CommissiesTab(),
        destination: NavigationDestination(
          icon: _navIcon(Icons.badge_outlined, selected: false),
          selectedIcon: _navIcon(Icons.badge, selected: true),
          label: 'Commissies',
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final userContext = AppUserContext.of(context);

    final isGuest = userContext.profileId.trim().isEmpty;
    final tabIds = shellTabIdsForUser(isGuest: isGuest);
    if (!listEquals(_previousTabIds, tabIds)) {
      final remapped = remapShellTabIndex(
        storedIndex: _index,
        previousTabs: _previousTabIds,
        newTabs: tabIds,
      );
      _previousTabIds = tabIds;
      if (remapped != _index) {
        _index = remapped;
      }
    } else {
      _previousTabIds = tabIds;
    }

    final navItems = _buildNavItems(userContext: userContext);

    final selectedIndex = _index.clamp(0, navItems.length - 1);
    // Keep visited tabs mounted for scroll position and pending edits.
    _opened.add(tabIds[selectedIndex]);
    final pages = [
      for (var i = 0; i < navItems.length; i++)
        _opened.contains(tabIds[i])
            ? navItems[i].page
            : const SizedBox.shrink(),
    ];
    final destinations = navItems.map((i) => i.destination).toList();

    // Android 15+: statusBarColor/navigationBarColor/navigationBarDividerColor zijn beëindigd.
    // Op Android alleen brightness; op iOS wel kleuren.
    final overlayStyle = defaultTargetPlatform == TargetPlatform.android
        ? const SystemUiOverlayStyle(
            statusBarIconBrightness: Brightness.light,
            statusBarBrightness: Brightness.dark,
            systemNavigationBarIconBrightness: Brightness.light,
          )
        : SystemUiOverlayStyle(
            statusBarColor: AppColors.darkBlue,
            statusBarIconBrightness: Brightness.light,
            systemNavigationBarColor: Colors.transparent,
            systemNavigationBarDividerColor: Colors.transparent,
            systemNavigationBarIconBrightness: Brightness.light,
          );

    return AppNavigationScope(
      openProfile: _openProfile,
      openSettings: _openSettings,
      openContact: _switchToContactTab,
      openTeams: () => _switchTo(ShellTabId.teams),
      openTeamMatches: ({teamId, matchKey}) =>
          _openTeamsSection(tabIndex: 0, teamId: teamId, matchKey: matchKey),
      openTeamTrainings: ({teamId, sessionId}) =>
          _openTeamsSection(tabIndex: 1, teamId: teamId, sessionId: sessionId),
      openTasks: () => _switchTo(ShellTabId.taken),
      openTask: _openTask,
      child: ShellNavigatorScope(
        switchToContactTab: _switchToContactTab,
        child: AnnotatedRegion<SystemUiOverlayStyle>(
          value: overlayStyle,
          child: Scaffold(
            backgroundColor: Colors.transparent,
            extendBody: false,
            body: SafeArea(
              top: false,
              bottom: false,
              child: Builder(
                builder: (context) {
                  // Kleur alleen de echte systeemstatusbalk. Op web is er geen
                  // inset; een fallback zou daar de paginatitel bedekken.
                  final topInset = MediaQuery.paddingOf(context).top;
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      IndexedStack(index: selectedIndex, children: pages),
                      if (topInset > 0)
                        Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          child: IgnorePointer(
                            child: ColoredBox(
                              color: AppColors.darkBlue,
                              child: SizedBox(height: topInset),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
            bottomNavigationBar: _ShellBottomNavigationBar(
              selectedIndex: selectedIndex,
              onDestinationSelected: (i) => _switchTo(
                shellTabIdsForUser(
                  isGuest: userContext.profileId.trim().isEmpty,
                )[i],
              ),
              destinations: destinations,
            ),
          ),
        ),
      ),
    );
  }
}

class _NavItem {
  final Widget page;
  final NavigationDestination destination;

  const _NavItem({required this.page, required this.destination});
}

/// Custom bottom bar: [FittedBox] houdt lange labels (bijv. Commissies) op één regel
/// ook wanneer het geselecteerde label vet/oranje wordt.
class _ShellBottomNavigationBar extends StatelessWidget {
  final int selectedIndex;
  final ValueChanged<int> onDestinationSelected;
  final List<NavigationDestination> destinations;

  const _ShellBottomNavigationBar({
    required this.selectedIndex,
    required this.onDestinationSelected,
    required this.destinations,
  });

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border(
          top: BorderSide(color: AppColors.darkBlue.withValues(alpha: 0.12)),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 4),
          child: Row(
            children: List.generate(destinations.length, (index) {
              final destination = destinations[index];
              final selected = index == selectedIndex;
              return Expanded(
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap: () => onDestinationSelected(index),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        selected
                            ? (destination.selectedIcon ?? destination.icon)
                            : destination.icon,
                        const SizedBox(height: 4),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            destination.label,
                            maxLines: 1,
                            softWrap: false,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: selected
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                              height: 1.0,
                              color: selected
                                  ? AppColors.darkBlue
                                  : AppColors.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }),
          ),
        ),
      ),
    );
  }
}
