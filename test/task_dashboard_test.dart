import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:minerva_app/ui/tasks/my_tasks_tab.dart';
import 'package:minerva_app/ui/app_user_context.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const userId = '00000000-0000-0000-0000-000000000001';

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      anonKey: 'test-key',
      authOptions: const FlutterAuthClientOptions(
        localStorage: EmptyLocalStorage(),
      ),
      httpClient: MockClient((request) async {
        Object data;

        if (request.url.path == '/auth/v1/token') {
          data = {
            'access_token': 'test-token',
            'refresh_token': 'test-refresh',
            'token_type': 'bearer',
            'expires_in': 3600,
            'user': {
              'id': userId,
              'aud': 'authenticated',
              'email': 'test@example.org',
              'app_metadata': {},
              'user_metadata': {},
              'created_at': '2026-01-01T00:00:00Z',
            },
          };
        } else {
          data = switch (request.url.pathSegments.last) {
            'club_task_team_assignments' => [
              if (request.url.queryParameters['team_id']?.contains('1') == true)
                {'task_id': 42, 'team_id': 1},
            ],
            'nevobo_home_matches' => [
              {
                'match_key': 'key',
                'team_code': 'DS2',
                'starts_at': DateTime.now()
                    .add(const Duration(days: 2))
                    .toUtc()
                    .toIso8601String(),
                'summary': 'Minerva DS2 - Spirit DS1',
                'location': 'Drunen',
                'linked_team_id': 1,
                'fluiten_task_id': 42,
              },
            ],
            'club_task_signups' => [
              {'task_id': 42, 'profile_id': userId},
            ],
            _ => [],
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
  });
  tearDownAll(() => Supabase.instance.dispose());
  testWidgets(
    'Teamtaken openen, terugkeren en filteren',
    (tester) async {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: AppUserContext(
            profileId: userId,
            loggedInProfileId: userId,
            email: 'test@example.org',
            displayName: 'Test',
            isGlobalAdmin: false,
            memberships: const [
              TeamMembership(
                teamId: 1,
                role: 'player',
                teamName: 'Heren 1',
                nevoboCode: 'HS1',
              ),
              TeamMembership(
                teamId: 2,
                role: 'player',
                teamName: 'Heren 2',
                nevoboCode: 'HS2',
              ),
            ],
            committees: const [],
            child: const MyTasksTab(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Mijn taken'), findsOneWidget);
      await tester.tap(find.textContaining('Fluiten bij'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Alle teamtaken'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('HS2'));
      await tester.pumpAndSettle();
      expect(find.text('Geen aankomende teamtaken.'), findsOneWidget);
      await tester.tap(find.text('Alle'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Fluiten bij'), findsOneWidget);
    },
    variant: const TargetPlatformVariant(<TargetPlatform>{
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );
}
