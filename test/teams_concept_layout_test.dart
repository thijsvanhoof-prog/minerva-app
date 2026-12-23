import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minerva_app/ui/app_user_context.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/nevobo_wedstrijden_tab.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/trainings_tab.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/trainingen_wedstrijden_tab.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _anonKey =
    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.'
    'eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImV4YW1wbGUiLCJyb2xlIjoiYW5vbiIsImlhdCI6MTY0NTk2MzUwMCwiZXhwIjoxOTYxNTM5NTAwfQ.'
    'dc_X5iR_VP_qT0zsjJtcB6NSHBiivr7-7R5yNYC9j0';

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

  for (final isTraining in [true, false]) {
    testWidgets(
      'Actie nodig opent exact ${isTraining ? 'training' : 'wedstrijd'} en kan focus wissen',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        const teams = [
          TeamMembership(
            teamId: 1,
            role: 'player',
            teamName: 'Heren 1',
            nevoboCode: 'HS1',
          ),
          TeamMembership(
            teamId: 2,
            role: 'coach',
            teamName: 'Dames 2',
            nevoboCode: 'DS2',
          ),
        ];
        Future<void> openTarget(
          int request,
          int sessionId,
          String matchKey,
        ) async {
          await tester.pumpWidget(
            MaterialApp(
              home: AppUserContext(
                profileId: 'profile-1',
                email: 'test@minerva.nl',
                displayName: 'Test',
                isGlobalAdmin: false,
                memberships: teams,
                committees: const [],
                loggedInProfileId: 'profile-1',
                child: TrainingenWedstrijdenTab(
                  manageableTeams: teams,
                  requestedTeamId: 1,
                  initialTabIndex: isTraining ? 1 : 0,
                  navigationRequest: request,
                  requestedSessionId: isTraining ? sessionId : null,
                  requestedMatchKey: isTraining ? null : matchKey,
                ),
              ),
            ),
          );
          await tester.pump();
        }

        void expectTarget(int? sessionId, String? matchKey) {
          if (isTraining) {
            expect(
              tester
                  .widget<TrainingsTab>(find.byType(TrainingsTab))
                  .focusedSessionId,
              sessionId,
            );
          } else {
            expect(
              tester
                  .widget<NevoboWedstrijdenTab>(
                    find.byType(NevoboWedstrijdenTab),
                  )
                  .focusedMatchKey,
              matchKey,
            );
          }
        }

        const firstKey = 'nevobo_match:HS1:2026-12-01T18:00:00Z';
        const secondKey = 'nevobo_match:HS1:2026-12-08T18:00:00Z';
        await openTarget(1, 42, firstKey);
        expectTarget(isTraining ? 42 : null, isTraining ? null : firstKey);
        expect(tester.takeException(), isNull);
        await openTarget(2, 43, secondKey);
        expectTarget(isTraining ? 43 : null, isTraining ? null : secondKey);
        final label = isTraining ? 'Alle trainingen' : 'Alle wedstrijden';
        await tester.tap(find.text(label));
        await tester.pump();
        expectTarget(null, null);
        expect(find.text(label), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  }

  testWidgets('Teams toont conceptlijst en wedstrijd-trainingwissel', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const teams = [
      TeamMembership(
        teamId: 1,
        role: 'player',
        teamName: 'Heren 1',
        nevoboCode: 'HS1',
      ),
      TeamMembership(
        teamId: 2,
        role: 'coach',
        teamName: 'Dames 2',
        nevoboCode: 'DS2',
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: AppUserContext(
          profileId: 'profile-1',
          email: 'test@minerva.nl',
          displayName: 'Test',
          isGlobalAdmin: false,
          memberships: teams,
          committees: const [],
          loggedInProfileId: 'profile-1',
          child: const TrainingenWedstrijdenTab(manageableTeams: teams),
        ),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('Mijn teams'), findsOneWidget);
    expect(find.text('Heren 1'), findsOneWidget);
    expect(find.text('Dames 2'), findsOneWidget);
    expect(find.text('Al jouw teams'), findsOneWidget);
    expect(find.byIcon(Icons.chevron_right), findsWidgets);

    await tester.tap(find.text('Heren 1'));
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('Mijn teams'), findsOneWidget);
    expect(find.text('Wedstrijden'), findsOneWidget);
    expect(find.text('Trainingen'), findsOneWidget);

    await tester.tap(find.text('Trainingen'));
    await tester.pump();
    expect(find.text('Spelers'), findsNothing);
    expect(find.text('Trainers'), findsNothing);

    await tester.tap(find.text('Mijn teams'));
    await tester.pump();
    await tester.tap(find.text('Dames 2'));
    await tester.pump();
    await tester.tap(find.text('Trainingen'));
    await tester.pump();

    expect(find.byTooltip('Training toevoegen'), findsOneWidget);
    expect(find.byTooltip('Training wijzigen'), findsOneWidget);
    expect(find.byTooltip('Trainingen selecteren'), findsOneWidget);
  });

  testWidgets('Teams slaat de teamkeuze over bij één gekoppeld team', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const teams = [
      TeamMembership(
        teamId: 1,
        role: 'player',
        teamName: 'Heren 1',
        nevoboCode: 'HS1',
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: AppUserContext(
          profileId: 'profile-1',
          email: 'test@minerva.nl',
          displayName: 'Test',
          isGlobalAdmin: false,
          memberships: teams,
          committees: const [],
          loggedInProfileId: 'profile-1',
          child: const TrainingenWedstrijdenTab(manageableTeams: teams),
        ),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('Mijn teams'), findsNothing);
    expect(find.text('Wedstrijden'), findsOneWidget);
    expect(find.text('Trainingen'), findsOneWidget);
    expect(find.text('Heren 1'), findsWidgets);
  });
}
