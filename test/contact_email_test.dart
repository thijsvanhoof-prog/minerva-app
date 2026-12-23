import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:minerva_app/ui/info/info_tab.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.flutter.io/url_launcher');
  final calls = <MethodCall>[];
  var launchSucceeds = true;
  var launchThrows = false;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      anonKey: 'test-key',
      authOptions: const FlutterAuthClientOptions(
        localStorage: EmptyLocalStorage(),
      ),
      httpClient: MockClient((request) async {
        final data = request.url.path.endsWith('committee_contact_settings')
            ? [
                {
                  'committee_key': 'bestuur',
                  'contact_emails': ['bestuur@example.org'],
                  'show_in_contact': true,
                },
              ]
            : [];
        return http.Response(
          jsonEncode(data),
          200,
          request: request,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
  });

  tearDownAll(() async => Supabase.instance.dispose());

  setUp(() {
    calls.clear();
    launchSucceeds = true;
    launchThrows = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'canLaunch') return false;
          if (call.method == 'launch') {
            if (launchThrows) {
              throw PlatformException(code: 'ACTIVITY_NOT_FOUND');
            }
            return launchSucceeds;
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  Future<void> openContact(WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: InfoTab()));
    await tester.pumpAndSettle();
    expect(find.text('Bestuur'), findsOneWidget);
    await tester.tap(find.text('Bestuur'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('bestuur@example.org'));
    await tester.pumpAndSettle();
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets(
      'Contact opent mail zonder blokkerende detectie op $platform',
      (tester) async {
        await openContact(tester);
        final launches = calls.where((call) => call.method == 'launch');
        expect(launches, hasLength(1));
        expect(launches.single.arguments['url'], 'mailto:bestuur@example.org');
        expect(launches.single.arguments['useWebView'], isFalse);
        expect(launches.single.arguments['useSafariVC'], isFalse);
        expect(calls.where((call) => call.method == 'canLaunch'), isEmpty);
        expect(find.byType(AlertDialog), findsNothing);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(platform),
    );

    for (final throwsError in [false, true]) {
      testWidgets(
        'Contact biedt kopiëren bij mailfout op $platform (exception: $throwsError)',
        (tester) async {
          launchSucceeds = false;
          launchThrows = throwsError;
          String? copiedText;
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            (call) async {
              if (call.method == 'Clipboard.setData') {
                copiedText = call.arguments['text'] as String;
              }
              return null;
            },
          );
          addTearDown(
            () => tester.binding.defaultBinaryMessenger
                .setMockMethodCallHandler(SystemChannels.platform, null),
          );

          await openContact(tester);
          expect(find.text('E-mail openen lukt niet'), findsOneWidget);
          expect(find.byType(SelectableText), findsOneWidget);
          await tester.tap(find.text('Adres kopiëren'));
          await tester.pumpAndSettle();
          expect(copiedText, 'bestuur@example.org');
          expect(find.byType(AlertDialog), findsNothing);
          expect(find.text('E-mailadres gekopieerd.'), findsOneWidget);
          await tester.pump(const Duration(seconds: 5));
          expect(tester.takeException(), isNull);
        },
        variant: TargetPlatformVariant.only(platform),
      );
    }
  }
}
