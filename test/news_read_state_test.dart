import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:minerva_app/ui/home/home_tab.dart';
import 'package:minerva_app/ui/app_user_context.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const userId = '00000000-0000-0000-0000-000000000001';

  final reads = <int>{};
  final writes = <int>[];
  bool fail = false;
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
          final table = request.url.pathSegments.last;
          data = [];
          if (table == 'home_news') {
            data = [
              for (var i = 4; i > 0; i--)
                {
                  'news_id': i,
                  'title': 'Artikel $i',
                  'description': 'Verslag',
                  'pinned': i == 2,
                  'created_at': DateTime.utc(2026, 1, i).toIso8601String(),
                },
            ];
          } else if (table == 'home_news_reads') {
            if (request.method == 'POST') {
              final body = jsonDecode(request.body);
              expect(body['user_id'], userId);
              final id = body['news_id'] as int;
              writes.add(id);
              if (fail) {
                return http.Response(
                  '{"message":"rejected","code":"42501"}',
                  403,
                  request: request,
                );
              }
              reads.add(id);
            } else {
              expect(request.url.queryParameters['user_id'], 'eq.$userId');
              data = [
                if (!request.url.queryParameters.containsKey('news_id'))
                  for (int id = 504; id > 4; id--) {'news_id': id}
                else
                  for (final id in reads) {'news_id': id},
              ];
            }
          }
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
    'Alleen openen markeert een bericht, niet vegen of de lijst bekijken',
    (tester) async {
      reads.clear();
      writes.clear();
      fail = false;
      Future<void> start() async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: AppUserContext(
                key: UniqueKey(),
                profileId: userId,
                loggedInProfileId: userId,
                email: 'test@example.org',
                displayName: 'Test',
                isGlobalAdmin: false,
                memberships: const [],
                committees: const [],
                child: const HomeTab(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      Future<void> tap(String text) async {
        await tester.tap(find.text(text).first);
        await tester.pumpAndSettle();
      }

      await start();
      expect(find.text('● 4 nieuw'), findsOneWidget);
      await tester.drag(find.text('Artikel 2'), const Offset(-650, 0));
      await tester.pumpAndSettle();
      expect(writes, isEmpty);
      await tap('Artikel 4');
      await tap('Sluiten');
      expect(writes, [4]);
      expect(find.text('● 3 nieuw'), findsOneWidget);
      await start();
      expect(find.text('● 3 nieuw'), findsOneWidget);
      await tap('Al het nieuws');
      expect(writes, [4]);
      await tap('Meer…');
      await tap('Sluiten');
      expect(writes, [4, 2]);
      await start();
      expect(find.text('● 2 nieuw'), findsOneWidget);
      expect(find.byIcon(Icons.push_pin), findsOneWidget);
      fail = true;
      await tap('Artikel 3');
      await tap('Sluiten');
      expect(writes, [4, 2, 3]);
      expect(find.text('● 2 nieuw'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );
}
