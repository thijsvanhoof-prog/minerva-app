import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minerva_app/ui/app_loading_gate.dart';

class _Requests extends StatefulWidget {
  final List<Future<void>> Function() requests;
  const _Requests(this.requests);
  @override
  State<_Requests> createState() => _RequestsState();
}

class _RequestsState extends State<_Requests> {
  @override
  void initState() {
    super.initState();
    for (final future in widget.requests()) {
      unawaited(AppLoadingGate.track(context, future));
    }
  }

  @override
  Widget build(BuildContext context) => const Text('App content');
}

void main() {
  testWidgets('waits for every request, retaining the mounted app', (
    tester,
  ) async {
    final first = Completer<void>();
    final second = Completer<void>();
    await tester.pumpWidget(
      MaterialApp(
        home: AppLoadingGate(
          child: _Requests(() => [first.future, second.future]),
        ),
      ),
    );
    expect(find.byType(AppLoadingScreen), findsOneWidget);
    first.complete();
    await tester.pump();
    expect(find.byType(AppLoadingScreen), findsOneWidget);
    second.complete();
    await tester.pump();
    await tester.pump();
    expect(find.byType(AppLoadingScreen), findsNothing);
    expect(find.text('App content'), findsOneWidget);
  });

  testWidgets('error permits a fresh successful attempt', (tester) async {
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: AppLoadingGate(
          child: _Requests(
            () => [
              ++calls == 1
                  ? Future<void>.error(StateError('offline'))
                  : Future<void>.value(),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Opnieuw proberen'), findsOneWidget);
    await tester.tap(find.text('Opnieuw proberen'));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(calls, 2);
    expect(find.byType(AppLoadingScreen), findsNothing);
  });

  testWidgets(
    'timeout does not reveal incomplete data or accept stale results',
    (tester) async {
      final old = Completer<void>();
      final fresh = Completer<void>();
      var calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: AppLoadingGate(
            timeout: const Duration(seconds: 1),
            child: _Requests(() => [++calls == 1 ? old.future : fresh.future]),
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('Opnieuw proberen'), findsOneWidget);
      await tester.tap(find.text('Opnieuw proberen'));
      await tester.pump();
      old.complete();
      await tester.pump();
      expect(find.byType(AppLoadingScreen), findsOneWidget);
      fresh.complete();
      await tester.pump();
      await tester.pump();
      expect(find.byType(AppLoadingScreen), findsNothing);
    },
  );
}
