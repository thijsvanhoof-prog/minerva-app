import 'package:flutter/widgets.dart';

class AppNavigationScope extends InheritedWidget {
  const AppNavigationScope({
    super.key,
    required this.openProfile,
    required this.openSettings,
    required this.openContact,
    required this.openTeams,
    required this.openTeamMatches,
    required this.openTeamTrainings,
    required this.openTasks,
    required this.openTask,
    required super.child,
  });

  final VoidCallback openProfile;
  final VoidCallback openSettings;
  final VoidCallback openContact;
  final VoidCallback openTeams;
  final void Function({int? teamId, String? matchKey}) openTeamMatches;
  final void Function({int? teamId, int? sessionId}) openTeamTrainings;
  final VoidCallback openTasks;
  final void Function({required int taskId, int? teamId}) openTask;

  static AppNavigationScope? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<AppNavigationScope>();
  }

  @override
  bool updateShouldNotify(AppNavigationScope oldWidget) {
    return openProfile != oldWidget.openProfile ||
        openSettings != oldWidget.openSettings ||
        openContact != oldWidget.openContact ||
        openTeams != oldWidget.openTeams ||
        openTeamMatches != oldWidget.openTeamMatches ||
        openTeamTrainings != oldWidget.openTeamTrainings ||
        openTasks != oldWidget.openTasks ||
        openTask != oldWidget.openTask;
  }
}
