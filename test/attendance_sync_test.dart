import 'package:flutter_test/flutter_test.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/attendance_sync.dart';

void main() {
  testWidgets('bundelt wijzigingen en negeert oudere antwoorden', (tester) async {
    final sync = AttendanceSync();
    final reads = <int>[];
    Future<void> reload() async => reads.add(sync.revision);
    void finish() => sync.finish(reload, () => fail('unexpected failure'));

    sync.begin();
    sync.begin();
    finish();
    await tester.pump(const Duration(seconds: 1));
    expect(reads, isEmpty);
    finish();
    await tester.pump(const Duration(milliseconds: 200));
    sync.begin();
    finish();
    await tester.pump(const Duration(milliseconds: 400));
    expect(reads, hasLength(1));
    expect(sync.accepts(reads.first), isTrue);
    sync.begin();
    expect(sync.accepts(reads.first), isFalse);
    finish();
    expect(sync.accepts(reads.first), isFalse);
    sync.dispose();
    await tester.pump(const Duration(seconds: 1));
    expect(reads, hasLength(1));
  });
}
