import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minerva_app/ui/app_user_context.dart';
import 'package:minerva_app/ui/tasks/my_tasks_tab.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _anonKey =
    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.'
    'eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImV4YW1wbGUiLCJyb2xlIjoiYW5vbiIsImlhdCI6MTY0NTk2MzUwMCwiZXhwIjoxOTYxNTM5NTAwfQ.'
    'dc_X5iR_VP_qT0zsjJtcB6NSHbiivr7-7R5yNYC9j0';

class _TestGotrueAsyncStorage extends GotrueAsyncStorage {
  final Map<String, String> _data = {};

  @override
  Future<String?> getItem({required String key}) async => _data[key];

  @override
  Future<void> removeItem({required String key}) async {
    _data.remove(key);
  }

  @override
  Future<void> setItem({required String key, required String value}) async {
    _data[key] = value;
  }
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      anonKey: _anonKey,
      authOptions: FlutterAuthClientOptions(
        localStorage: EmptyLocalStorage(),
        pkceAsyncStorage: _TestGotrueAsyncStorage(),
      ),
    );
  });

  Widget appFor(
    List<TeamMembership> teams, {
    int? taskId,
    int? teamId,
    int navigationRequest = 0,
  }) {
    return MaterialApp(
      home: AppUserContext(
        profileId: 'profile-1',
        email: 'test@minerva.nl',
        displayName: 'Test',
        isGlobalAdmin: false,
        memberships: teams,
        committees: const [],
        loggedInProfileId: 'profile-1',
        child: MyTasksTab(
          requestedTaskId: taskId,
          requestedTeamId: teamId,
          navigationRequest: navigationRequest,
        ),
      ),
    );
  }

  testWidgets('Taakfocus verdwijnt na terug naar teams en ander team kiezen', (
    tester,
  ) async {
    const teams = [
      TeamMembership(teamId: 1, role: 'player', teamName: 'Heren 1'),
      TeamMembership(teamId: 2, role: 'coach', teamName: 'Dames 2'),
    ];
    final taskView = find.byWidgetPredicate(
      (widget) => widget.runtimeType.toString() == '_TeamTasksView',
    );
    await tester.pumpWidget(
      appFor(teams, taskId: 42, teamId: 1, navigationRequest: 1),
    );
    await tester.pump();
    expect((tester.widget(taskView) as dynamic).focusedTaskId, 42);
    await tester.tap(find.text('Mijn teams'));
    await tester.pump();
    await tester.tap(find.text('Dames 2'));
    await tester.pump();
    expect((tester.widget(taskView) as dynamic).focusedTaskId, isNull);
    expect(tester.takeException(), isNull);
  });

  for (final exit in ['Alle teamtaken', 'Overzicht', 'navigation']) {
    testWidgets('Taakfocus verdwijnt via $exit bij een enkel team', (
      tester,
    ) async {
      const teams = [
        TeamMembership(teamId: 1, role: 'player', teamName: 'Heren 1'),
      ];
      final taskView = find.byWidgetPredicate(
        (widget) => widget.runtimeType.toString() == '_TeamTasksView',
      );
      await tester.pumpWidget(
        appFor(teams, taskId: 42, teamId: 1, navigationRequest: 1),
      );
      await tester.pump();
      expect((tester.widget(taskView) as dynamic).focusedTaskId, 42);
      if (exit == 'navigation') {
        await tester.pumpWidget(appFor(teams, navigationRequest: 2));
      } else {
        await tester.tap(find.text(exit));
        await tester.pump();
        if (exit == 'Overzicht') {
          await tester.tap(find.text('Mijn teams'));
        }
      }
      await tester.pump();
      expect((tester.widget(taskView) as dynamic).focusedTaskId, isNull);
      expect(find.text('Alle teamtaken'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Taken toont een teamkeuze bij meerdere gekoppelde teams', (
    tester,
  ) async {
    const teams = [
      TeamMembership(teamId: 1, role: 'player', teamName: 'Heren 1'),
      TeamMembership(teamId: 2, role: 'coach', teamName: 'Dames 2'),
    ];

    await tester.pumpWidget(appFor(teams));
    await tester.pump();

    expect(find.text('Kies een team'), findsOneWidget);
    expect(find.text('Overzicht'), findsOneWidget);
    expect(find.text('Heren 1'), findsOneWidget);
    expect(find.text('Dames 2'), findsOneWidget);

    await tester.tap(find.text('Heren 1'));
    await tester.pump();

    expect(find.text('Kies een team'), findsNothing);
    expect(find.text('Mijn teams'), findsOneWidget);
    expect(find.text('Heren 1'), findsWidgets);
  });

  testWidgets('Taken slaat de teamkeuze over bij één gekoppeld team', (
    tester,
  ) async {
    const teams = [
      TeamMembership(teamId: 1, role: 'player', teamName: 'Heren 1'),
    ];

    await tester.pumpWidget(appFor(teams));
    await tester.pump();

    expect(find.text('Kies een team'), findsNothing);
    expect(find.text('Mijn teams'), findsNothing);
    expect(find.text('Overzicht'), findsOneWidget);
    expect(find.text('Heren 1'), findsWidgets);
  });
}
