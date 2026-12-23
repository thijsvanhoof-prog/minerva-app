import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minerva_app/ui/app_navigation_scope.dart';
import 'package:minerva_app/ui/components/tab_page_header.dart';
import 'package:minerva_app/ui/settings/settings_page.dart';

void main() {
  for (final selected in ['Profiel', 'Instellingen']) {
    testWidgets(
      'profile menu opens $selected without opening the other destinations',
      (tester) async {
        tester.view.physicalSize = const Size(320, 700);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final calls = <String>[];
        await tester.pumpWidget(
          MaterialApp(
            home: AppNavigationScope(
              openProfile: () => calls.add('Profiel'),
              openSettings: () => calls.add('Instellingen'),
              openContact: () => calls.add('Contact'),
              openTeams: () {},
              openTeamMatches: ({teamId, matchKey}) {},
              openTeamTrainings: ({teamId, sessionId}) {},
              openTasks: () {},
              openTask: ({required taskId, teamId}) {},
              child: const Scaffold(
                body: Column(
                  children: [TabPageHeader(child: Text('Overzicht'))],
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.byTooltip('Profielmenu openen'));
        await tester.pumpAndSettle();
        expect(calls, isEmpty);
        expect(find.text('Profiel'), findsOneWidget);
        expect(find.text('Instellingen'), findsOneWidget);
        expect(find.text('Contact'), findsNothing);
        await tester.tap(find.text(selected));
        await tester.pumpAndSettle();
        expect(calls, [selected]);
        expect(find.text('Contact'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'settings has a notifications entry and returns to the previous screen',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
                ),
                child: const Text('Open instellingen'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open instellingen'));
      await tester.pumpAndSettle();
      expect(find.text('Meldingen'), findsOneWidget);
      expect(find.text('Instellingen'), findsOneWidget);
      await tester.tap(find.text('Terug'));
      await tester.pumpAndSettle();
      expect(find.text('Open instellingen'), findsOneWidget);
      expect(find.byType(SettingsPage), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
