import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:minerva_app/models/news_item.dart';
import 'package:minerva_app/ui/home/news_pdf.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

// Everything uses reserved .invalid hosts and in-memory responses. No .env,
// production credentials, storage writes, news publishing, or push calls.
const _host = 'pdf-test.invalid';
const _user = '00000000-0000-0000-0000-000000000072';
const _picker = MethodChannel('miguelruivo.flutter.plugins.filepicker');

Uint8List _testPdf() {
  final objects = <String>[
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>',
    for (final contents in [6, 7])
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] '
          '/Resources << /Font << /F1 5 0 R >> >> /Contents $contents 0 R >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
    for (final page in [1, 2])
      () {
        final text =
            'BT /F1 18 Tf 40 740 Td (Minerva testverslag pagina $page) Tj ET';
        return '<< /Length ${text.length} >>\nstream\n$text\nendstream';
      }(),
  ];
  var pdf = '%PDF-1.4\n';
  final offsets = <int>[];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(pdf.length);
    pdf += '${i + 1} 0 obj\n${objects[i]}\nendobj\n';
  }
  final start = pdf.length;
  pdf += 'xref\n0 ${objects.length + 1}\n0000000000 65535 f \n';
  for (final offset in offsets) {
    pdf += '${offset.toString().padLeft(10, '0')} 00000 n \n';
  }
  pdf +=
      'trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\n'
      'startxref\n$start\n%%EOF\n';
  return Uint8List.fromList(ascii.encode(pdf));
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final bytes = _testPdf();
  final requests = <http.Request>[];
  final downloads = <Uri>[];
  var uploadFails = false;
  var signFails = false;
  var downloadFails = false;
  var signCount = 0;
  List<Map<String, Object?>>? selection;
  Completer<void>? uploadGate;
  late Directory cache;

  setUpAll(() async {
    cache = await Directory.systemTemp.createTemp('minerva-pdf-test-');
    if (Platform.isMacOS && Platform.environment['PDFIUM_PATH'] == null) {
      final config = File('.dart_tool/package_config.json').absolute;
      final packages =
          (jsonDecode(await config.readAsString()) as Map)['packages'] as List;
      final package =
          packages.singleWhere((p) => p['name'] == 'pdfium_flutter') as Map;
      final root = config.uri.resolve(
        '${(package['rootUri'] as String).replaceFirst(RegExp(r'/$'), '')}/',
      );
      final binary = root.resolve(
        'darwin/PDFium.xcframework/macos-arm64_x86_64/PDFium.framework/Versions/A/PDFium',
      );
      if (!File.fromUri(binary).existsSync()) {
        throw StateError(
          'Bundled PDFium missing. Set PDFIUM_PATH to the local PDFium library.',
        );
      }
      Pdfrx.pdfiumModulePath = binary.toFilePath();
    }
    await pdfrxInitialize(tmpPath: cache.path);
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://$_host',
      anonKey: 'fake-test-key',
      authOptions: const FlutterAuthClientOptions(
        localStorage: EmptyLocalStorage(),
        autoRefreshToken: false,
      ),
      httpClient: MockClient((request) async {
        expect(request.url.host, _host);
        requests.add(request);
        Object response;
        var status = 200;
        if (request.url.path == '/auth/v1/token') {
          response = {
            'access_token': 'fake-token',
            'refresh_token': 'fake-refresh',
            'token_type': 'bearer',
            'expires_in': 86400,
            'user': {
              'id': _user,
              'aud': 'authenticated',
              'email': 'test@pdf-test.invalid',
              'app_metadata': {},
              'user_metadata': {},
              'created_at': '2026-01-01T00:00:00Z',
            },
          };
        } else if (request.url.path.startsWith(
          '/storage/v1/object/sign/news-documents/',
        )) {
          signCount++;
          status = signFails ? 403 : 200;
          response = signFails
              ? {'message': 'Test access denied', 'statusCode': '403'}
              : {
                  'signedURL':
                      '/object/sign/news-documents/test.pdf?token=$signCount',
                };
        } else if (request.url.path.startsWith(
          '/storage/v1/object/news-documents/',
        )) {
          if (uploadGate != null) await uploadGate!.future;
          status = uploadFails ? 403 : 200;
          response = uploadFails
              ? {'message': 'Test upload denied', 'statusCode': '403'}
              : {'Key': request.url.path};
        } else {
          throw StateError(
            'Unexpected request: ${request.method} ${request.url.path}',
          );
        }
        return http.Response(
          jsonEncode(response),
          status,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    await Supabase.instance.client.auth.signInWithPassword(
      email: 'test@pdf-test.invalid',
      password: 'fake-password',
    );
    Pdfrx.createHttpClient = () => MockClient((request) async {
      expect(request.url.host, _host);
      downloads.add(request.url);
      return downloadFails
          ? http.Response('Test unavailable', 404)
          : http.Response.bytes(
              bytes,
              200,
              headers: {'content-type': 'application/pdf'},
            );
    });
  });

  tearDownAll(() async {
    await Supabase.instance.dispose();
    await PdfrxEntryFunctions.instance.stopBackgroundWorker();
    await cache.delete(recursive: true);
  });

  setUp(() {
    requests.clear();
    downloads.clear();
    uploadFails = signFails = downloadFails = false;
    uploadGate = null;
    selection = [
      {
        'name': 'wedstrijdverslag.pdf',
        'size': bytes.length,
        'bytes': bytes,
        'path': '/test/verslag.pdf',
      },
    ];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(_picker, (
      call,
    ) async {
      expect(call.method, 'custom');
      expect(call.arguments['allowedExtensions'], ['pdf']);
      expect(call.arguments['withData'], isTrue);
      expect(call.arguments['allowMultipleSelection'], isFalse);
      return selection;
    });
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(_picker, null);
    expect(
      requests.every(
        (r) =>
            !r.url.path.contains('home_news') &&
            !r.url.path.contains('functions'),
      ),
      isTrue,
    );
  });

  Future<void> pumpUntil(WidgetTester tester, bool Function() ready) async {
    for (var i = 0; i < 150 && !ready(); i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
    expect(ready(), isTrue);
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    group(platform.name, () {
      void check(String name, WidgetTesterCallback body) =>
          testWidgets(name, body, variant: TargetPlatformVariant({platform}));

      check('upload succeeds once, keeps filename and stored reference', (
        tester,
      ) async {
        final added = <NewsLink>[];
        final busy = <bool>[];
        uploadGate = Completer<void>();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: NewsPdfUploadButton(onAdded: added.add, onBusy: busy.add),
            ),
          ),
        );
        await tester.tap(find.text('PDF toevoegen'));
        await tester.pump();
        await tester.pump();
        expect(find.text('PDF uploaden...'), findsOneWidget);
        expect(
          tester.widget<OutlinedButton>(find.byType(OutlinedButton)).onPressed,
          isNull,
        );
        expect(added, isEmpty);
        uploadGate!.complete();
        await tester.pumpAndSettle();
        expect(added.single.label, 'wedstrijdverslag.pdf');
        expect(
          added.single.url,
          startsWith(
            'https://$_host/storage/v1/object/public/news-documents/$_user/',
          ),
        );
        expect(added.single.url, endsWith('.pdf'));
        expect(busy, [true, false]);
        final upload = requests.single;
        expect(upload.headers['content-type'], contains('multipart/form-data'));
        expect(upload.body, contains('content-type: application/pdf'));
        expect(upload.body, contains(ascii.decode(bytes)));
      });

      for (final scenario in [
        'cancel',
        'invalid',
        'oversize',
        'upload error',
      ]) {
        check('$scenario does not add a broken attachment', (tester) async {
          final added = <NewsLink>[];
          if (scenario == 'cancel') selection = null;
          if (scenario == 'invalid') selection!.single['bytes'] = Uint8List(10);
          if (scenario == 'oversize') {
            selection!.single['bytes'] = Uint8List(newsPdfLimit + 1)
              ..setAll(0, bytes);
          }
          uploadFails = scenario == 'upload error';
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: NewsPdfUploadButton(onAdded: added.add, onBusy: (_) {}),
              ),
            ),
          );
          await tester.tap(find.text('PDF toevoegen'));
          await tester.pumpAndSettle();
          expect(added, isEmpty);
          expect(find.text('PDF toevoegen'), findsOneWidget);
          expect(requests.length, scenario == 'upload error' ? 1 : 0);
          if (scenario == 'invalid') {
            expect(find.text('Kies een geldig PDF-bestand.'), findsOneWidget);
          }
          if (scenario == 'oversize') {
            expect(find.textContaining('20 MB'), findsOneWidget);
          }
          if (scenario == 'upload error') {
            expect(find.textContaining('PDF uploaden mislukt'), findsOneWidget);
            uploadFails = false;
            await tester.tap(find.text('PDF toevoegen'));
            await tester.pumpAndSettle();
            expect(added, hasLength(1));
          }
        });
      }

      check('opens a signed two-page PDF in app and returns', (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const NewsPdfPage(
                        url:
                            'https://$_host/storage/v1/object/public/news-documents/$_user/verslag.pdf',
                      ),
                    ),
                  ),
                  child: const Text('Lees het wedstrijdverslag'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Lees het wedstrijdverslag'));
        await pumpUntil(
          tester,
          () => find.byType(PdfViewer).evaluate().isNotEmpty,
        );
        final viewer = tester.widget<PdfViewer>(find.byType(PdfViewer));
        final listenable = viewer.documentRef.resolveListenable();
        await pumpUntil(tester, () => listenable.document != null);
        expect(listenable.document!.pages.length, 2);
        final rendered = await tester.runAsync(
          () =>
              listenable.document!.pages.first.render(width: 300, height: 424),
        );
        expect(rendered, isNotNull);
        expect(rendered!.pixels.toSet().length, greaterThan(2));
        rendered.dispose();
        expect(downloads, isNotEmpty);
        expect(
          downloads.every((uri) => uri.queryParameters.containsKey('token')),
          isTrue,
        );
        expect(requests.single.url.path, endsWith('/$_user/verslag.pdf'));
        expect(jsonDecode(requests.single.body)['expiresIn'], 3600);
        expect(viewer.params.scaleEnabled, isTrue);
        await tester.pump(const Duration(milliseconds: 300));
        final transforms = find.descendant(
          of: find.byType(PdfViewer),
          matching: find.byType(Transform),
        );
        List<double> matrices() => tester
            .widgetList<Transform>(transforms)
            .expand((widget) => widget.transform.storage)
            .toList();
        final beforeZoom = matrices();
        final center = tester.getCenter(find.byType(PdfViewer));
        final first = await tester.startGesture(
          center - const Offset(40, 0),
          pointer: 1,
        );
        final second = await tester.startGesture(
          center + const Offset(40, 0),
          pointer: 2,
        );
        await tester.pump();
        await first.moveTo(center - const Offset(90, 0));
        await second.moveTo(center + const Offset(90, 0));
        await tester.pump();
        expect(matrices(), isNot(equals(beforeZoom)));
        await first.up();
        await second.up();
        await tester.drag(find.byType(PdfViewer), const Offset(0, -400));
        await tester.pump(const Duration(milliseconds: 500));
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('Terug'));
        await tester.pumpAndSettle();
        expect(find.byType(NewsPdfPage), findsNothing);
      });

      check('signed-link failure offers retry', (tester) async {
        signFails = true;
        await tester.pumpWidget(
          const MaterialApp(
            home: NewsPdfPage(
              url:
                  'https://$_host/storage/v1/object/public/news-documents/$_user/retry.pdf',
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.text('PDF niet beschikbaar. Opnieuw proberen'),
          findsOneWidget,
        );
        expect(downloads, isEmpty);
        signFails = false;
        await tester.tap(find.text('PDF niet beschikbaar. Opnieuw proberen'));
        await pumpUntil(
          tester,
          () => find.byType(PdfViewer).evaluate().isNotEmpty,
        );
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      });

      check('download failure can retry and load the document', (tester) async {
        downloadFails = true;
        await tester.pumpWidget(
          const MaterialApp(
            home: NewsPdfPage(
              url:
                  'https://$_host/storage/v1/object/public/news-documents/$_user/download-retry.pdf',
            ),
          ),
        );
        final retry = find.text(
          'PDF kon niet worden geopend. Opnieuw proberen',
        );
        await pumpUntil(tester, () => retry.evaluate().isNotEmpty);
        downloadFails = false;
        await tester.tap(retry);
        await pumpUntil(tester, () {
          final viewers = find.byType(PdfViewer);
          return viewers.evaluate().isNotEmpty &&
              tester
                      .widget<PdfViewer>(viewers)
                      .documentRef
                      .resolveListenable()
                      .document !=
                  null;
        });
        expect(retry, findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      });
    });
  }
}
