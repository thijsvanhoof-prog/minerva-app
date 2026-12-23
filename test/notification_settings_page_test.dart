import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:minerva_app/ui/notifications/notification_settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  var failWrite = false;
  var row = <String, dynamic>{};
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
        var status = 200;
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
        } else if (request.method == 'POST') {
          if (failWrite) {
            status = 400;
            data = {'code': '42501', 'message': 'Save rejected'};
          } else {
            row = {...row, ...jsonDecode(request.body) as Map<String, dynamic>};
            data = row;
          }
        } else {
          data = [row];
        }
        return http.Response(
          jsonEncode(data),
          status,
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
  setUp(() {
    failWrite = false;
    row = {
      'user_id': userId,
      'notify_enabled': true,
      'categories': <String, dynamic>{},
      'match_team_scope': 'all',
      'favorite_team_codes': ['HS1'],
    };
  });

  Future<void> openSettings(WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      const MaterialApp(home: NotificationSettingsPage()),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'category switches save to the signed-in account without changing favorites',
    (tester) async {
      await openSettings(tester);
      await tester.tap(find.text('Wijzigingen van wedstrijden'));
      await tester.pumpAndSettle();
      expect(row['categories']['match_changes'], isFalse);
      expect(row['categories']['training_changes'], isTrue);
      expect(row['user_id'], userId);
      expect(row['favorite_team_codes'], ['HS1']);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('save failure restores the confirmed switch value', (
    tester,
  ) async {
    await openSettings(tester);
    failWrite = true;
    await tester.tap(find.text('Wijzigingen van wedstrijden'));
    await tester.pumpAndSettle();
    final tile = tester.widget<SwitchListTile>(
      find.widgetWithText(SwitchListTile, 'Wijzigingen van wedstrijden'),
    );
    expect(tile.value, isTrue);
    expect(find.text('Opslaan mislukt. Probeer het opnieuw.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('favorite team scope is saved on a narrow screen', (
    tester,
  ) async {
    await openSettings(tester);
    await tester.scrollUntilVisible(
      find.text('Alle teams'),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Alle teams'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Alleen mijn favoriete teams').last);
    await tester.pumpAndSettle();
    expect(row['match_team_scope'], 'favorites');
    expect(row['favorite_team_codes'], ['HS1']);
    expect(find.text('Favorieten: HS1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
