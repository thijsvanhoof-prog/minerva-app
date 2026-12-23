import 'dart:async';
import 'package:minerva_app/ui/app_ui.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/nevobo_api.dart';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:minerva_app/data/local_data_cache.dart';
import 'package:minerva_app/ui/app_user_context.dart';
import 'package:minerva_app/ui/tasks/my_tasks_tab.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/trainings_tab.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/nevobo_wedstrijden_tab.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _profileId = '00000000-0000-0000-0000-000000000001';
const _teams = [
  TeamMembership(
    teamId: 1,
    role: 'player',
    teamName: 'Minerva HS1',
    nevoboCode: 'HS1',
  ),
];

void main() {
  bool scrolling = false;
  final matchReads = <Uri>[];
  final attendanceRequests = <http.Request>[];
  final pending = <Completer<void>>[];
  final saved = <Map<String, dynamic>>[];
  int reads = 0;
  int sessions = 0;
  final starts = List.generate(
    20,
    (i) => DateTime.now().toUtc().add(Duration(days: i + 1)).toIso8601String(),
  );
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      anonKey: 'test-key',
      authOptions: const FlutterAuthClientOptions(
        detectSessionInUri: false,
        localStorage: EmptyLocalStorage(),
      ),
      httpClient: MockClient((request) async {
        Object data = <dynamic>[];
        if (request.url.path == '/auth/v1/token') {
          data = {
            'access_token': 'test-token',
            'refresh_token': 'test-refresh',
            'token_type': 'bearer',
            'expires_in': 3600,
            'user': {
              'id': _profileId,
              'aud': 'authenticated',
              'email': 'test@example.org',
              'app_metadata': {},
              'user_metadata': {},
              'created_at': '2026-01-01T00:00:00Z',
            },
          };
        } else if (request.url.pathSegments.last ==
            'get_visible_team_members_with_roles') {
          data = [
            {'team_id': 1, 'profile_id': _profileId, 'role': 'player'},
          ];
        } else if (scrolling) {
          final table = request.url.pathSegments.last;
          if (table == 'match_availability' && request.method == 'GET') {
            matchReads.add(request.url);
          }
          if (table == 'sessions') {
            sessions++;
            data = [
              for (var i = 0; i < starts.length; i++)
                {
                  'session_id': i + 1,
                  'team_id': 1,
                  'session_type': 'training',
                  'title': 'Training',
                  'start_datetime': starts[i],
                  'location': 'Sporthal $i',
                  'is_cancelled': false,
                },
            ];
          } else if (request.method == 'POST' &&
              (table == 'attendance' || table == 'match_availability')) {
            final wait = Completer<void>();
            pending.add(wait);
            await wait.future;
            saved.add(jsonDecode(request.body) as Map<String, dynamic>);
          } else if (table == 'get_visible_training_attendance' ||
              table == 'match_availability') {
            if (table == 'get_visible_training_attendance' ||
                (request.url.queryParameters['match_key'] ?? '').startsWith(
                  'in.',
                )) {
              reads++;
            }
            data = saved;
          }
        } else if (request.url.path == '/rest/v1/sessions') {
          final start = DateTime.now().toUtc().add(const Duration(days: 7));
          data = [
            {
              'session_id': 42,
              'team_id': 1,
              'session_type': 'training',
              'title': 'Training',
              'start_datetime': start.toIso8601String(),
              'end_timestamp': start
                  .add(const Duration(hours: 2))
                  .toIso8601String(),
              'location': 'De Dillenburcht',
              'is_cancelled': false,
            },
          ];
        } else if (request.url.path ==
            '/rest/v1/rpc/get_visible_training_attendance') {
          attendanceRequests.add(request);
          data = [
            {'session_id': 42, 'person_id': _profileId, 'status': 'playing'},
          ];
        } else if (request.url.path == '/rest/v1/club_tasks') {
          data = {
            'task_id': 42,
            'title': 'Fluiten',
            'type': 'fluiten',
            'starts_at': DateTime.now()
                .toUtc()
                .add(const Duration(days: 7))
                .toIso8601String(),
            'ends_at': null,
            'location': 'De Dillenburcht',
          };
        }
        return http.Response(
          jsonEncode(data),
          200,
          request: request,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    await Supabase.instance.client.auth.signInWithPassword(
      email: 'test@example.org',
      password: 'test-password',
    );
    await LocalDataCache.write('nevobo_matches_HS1', [
      for (var i = 0; i < starts.length; i++)
        {
          'summary': 'Minerva HS 1 - Test $i HS 1',
          'start': starts[i],
          'location': 'Sporthal $i',
        },
    ]);
    final team = NevoboApi.teamFromCode('HS1')!;
    await LocalDataCache.write('nevobo_standings_HS1', [
      {'team_name': 'Test HS 1'},
    ]);
    await http.runWithClient(() async {
      await NevoboApi.fetchMatchesForTeam(team: team);
      await NevoboApi.fetchStandingsForTeam(team: team);
    }, () => MockClient((_) async => http.Response('', 404)));
  });
  tearDownAll(() => Supabase.instance.dispose());

  Widget app(Widget child) => MaterialApp(
    home: AppUserContext(
      profileId: _profileId,
      email: 'test@example.org',
      displayName: 'Test',
      isGlobalAdmin: false,
      memberships: _teams,
      committees: const [],
      loggedInProfileId: _profileId,
      child: child,
    ),
  );

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final training in [true, false]) {
      testWidgets(
        '$platform ${training ? "trainingen" : "wedstrijden"}: scrollpositie bij drie aanmeldingen',
        (tester) async {
          scrolling = true;
          pending.clear();
          saved.clear();
          reads = sessions = 0;
          addTearDown(() {
            scrolling = false;
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = platform == TargetPlatform.android
              ? const Size(600, 800)
              : const Size(600, 844);
          final theme = AppUI.theme();
          await tester.pumpWidget(
            app(
              Theme(
                data: theme.copyWith(platform: platform),
                child: Scaffold(
                  body: training
                      ? const TrainingsTab(
                          manageableTeams: _teams,
                          viewRole: TrainingTabViewRole.player,
                        )
                      : const NevoboWedstrijdenTab(
                          teamCodes: ['HS1'],
                          teamIdByCode: {'HS1': 1},
                        ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.runAsync(() async {
            await Future<void>.delayed(Duration.zero);
          });
          await tester.pumpAndSettle();
          final list = find.byType(ListView).first;
          final scroll = tester
              .state<ScrollableState>(
                find
                    .descendant(of: list, matching: find.byType(Scrollable))
                    .first,
              )
              .position;
          final initialReads = reads;
          expect(
            initialReads,
            greaterThan(0),
            reason: tester
                .widgetList<Text>(find.byType(Text))
                .take(8)
                .map((w) => w.data)
                .join(','),
          );
          final buttons = find.text('Aanmelden');
          expect(buttons, findsWidgets);
          scroll.jumpTo(900);
          await tester.pumpAndSettle();
          expect(scroll.pixels, greaterThan(300));
          double offset = 0;
          double y = 0;
          late Finder anchor;
          void checkPosition() {
            expect(scroll.pixels, closeTo(offset, .5));
            expect(tester.getCenter(anchor).dy, closeTo(y, .5));
            expect(find.byType(CircularProgressIndicator), findsNothing);
          }

          for (var i = 0; i < 3; i++) {
            if (i > 0) {
              scroll.jumpTo(scroll.pixels + 350);
              await tester.pumpAndSettle();
            }
            final button = find
                .widgetWithText(OutlinedButton, 'Aanmelden')
                .hitTestable()
                .first;
            final index = buttons.evaluate().toList().indexOf(
              find.descendant(of: button, matching: buttons).evaluate().single,
            );
            anchor = buttons.at(index);
            offset = scroll.pixels;
            y = tester.getCenter(anchor).dy;
            expect(tester.widget<OutlinedButton>(button).onPressed, isNotNull);
            await tester.tap(anchor);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 100));
            checkPosition();
            expect(
              pending,
              hasLength(i + 1),
              reason:
                  'offset $offset at $y, saved ${find.text("Jouw status: aangemeld").evaluate().length}',
            );
          }
          for (final index in [1, 2, 0]) {
            pending[index].complete();
            await tester.pump(const Duration(milliseconds: 100));
            await tester.pump();
            checkPosition();
          }
          await tester.pump(const Duration(milliseconds: 500));
          await tester.pumpAndSettle();
          checkPosition();
          expect(reads, initialReads + 1);
          expect(sessions, training ? 1 : 0);
          expect(
            saved
                .map((row) => row[training ? 'session_id' : 'match_key'])
                .toSet(),
            hasLength(3),
          );
          expect(find.text('Jouw status: aangemeld'), findsWidgets);
        },
      );
    }
  }

  testWidgets('Only the expanded training fetches other members', (
    tester,
  ) async {
    attendanceRequests.clear();
    await tester.pumpWidget(
      app(
        const TrainingsTab(
          manageableTeams: _teams,
          viewRole: TrainingTabViewRole.player,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      attendanceRequests.single.url.queryParameters['person_id'],
      'eq.$_profileId',
    );
    expect(find.text('Jouw status: aangemeld'), findsOneWidget);
    await tester.tap(find.text('De Dillenburcht').first);
    await tester.pumpAndSettle();
    expect(attendanceRequests, hasLength(2));
    final request = attendanceRequests.last;
    expect(request.url.queryParameters.containsKey('person_id'), isFalse);
    expect(jsonDecode(request.body)['p_session_ids'], [42]);
    expect(find.text('Aanwezigheid opnieuw laden'), findsNothing);
    expect(find.text('Aanwezigheid ophalen...'), findsNothing);
    expect(find.textContaining('Niet gereageerd'), findsWidgets);
  });

  testWidgets('Two teams share one lookup for legacy match keys', (
    tester,
  ) async {
    scrolling = true;
    addTearDown(() => scrolling = false);
    matchReads.clear();
    await LocalDataCache.write('nevobo_matches_DS1', [
      {'summary': 'Minerva DS 1 - Test DS 1', 'start': starts.first},
    ]);
    await LocalDataCache.write('nevobo_standings_DS1', [
      {'team_name': 'Test DS 1'},
    ]);
    await http.runWithClient(() async {
      final team = NevoboApi.teamFromCode('DS1')!;
      await NevoboApi.fetchMatchesForTeam(team: team);
      await NevoboApi.fetchStandingsForTeam(team: team);
    }, () => MockClient((_) async => http.Response('', 404)));
    await tester.pumpWidget(
      app(
        const Scaffold(
          body: NevoboWedstrijdenTab(
            teamCodes: ['HS1', 'DS1'],
            teamIdByCode: {'HS1': 1, 'DS1': 2},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(matchReads, hasLength(2));
    final combined = matchReads
        .map((uri) => uri.queryParameters['or'])
        .whereType<String>()
        .single;
    expect(combined, contains('nevobo_match:HS1:'));
    expect(combined, contains('nevobo_match:DS1:'));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Specifieke training overschrijft geen volledige aanwezigheids-cache',
    (tester) async {
      const cacheKey = 'training_attendance_${_profileId}_1';
      final allAttendance = [
        {'session_id': 42, 'person_id': _profileId, 'status': 'playing'},
        {'session_id': 43, 'person_id': _profileId, 'status': 'declined'},
      ];
      await LocalDataCache.write(cacheKey, allAttendance);
      await tester.pumpWidget(
        app(
          const TrainingsTab(
            manageableTeams: _teams,
            focusedSessionId: 42,
            viewRole: TrainingTabViewRole.player,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(await LocalDataCache.read(cacheKey), allAttendance);
      expect(find.textContaining('De Dillenburcht'), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Specifieke taak heeft een eigen cache naast het teamschema', (
    tester,
  ) async {
    const fullKey = 'match_tasks_v2_${_profileId}_1_all';
    await LocalDataCache.write(fullKey, {'marker': 'full team schedule'});
    await tester.pumpWidget(
      app(
        const MyTasksTab(
          requestedTaskId: 42,
          requestedTeamId: 1,
          navigationRequest: 1,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(await LocalDataCache.read(fullKey), {
      'marker': 'full team schedule',
    });
    expect(
      await LocalDataCache.read('match_tasks_v2_${_profileId}_1_42'),
      isA<Map>(),
    );
    expect(find.text('Alle teamtaken'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
