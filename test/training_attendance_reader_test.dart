import 'package:flutter_test/flutter_test.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/training_attendance_reader.dart';

void main() {
  for (final total in [0, 500, 1000, 1001, 7427]) {
    test('Loads all $total rows once, in order', () async {
      final rows = List<AttendanceRow>.generate(total, (i) => {'id': i});
      final actual = await readTrainingPages((from, to) async {
        expect(to - from, lessThan(1000));
        return rows.skip(from).take(to - from + 1).toList();
      });
      expect(actual, rows);
    });
  }

  test(
    'Never returns the first page as a complete result after failure',
    () async {
      await expectLater(
        readTrainingPages((from, to) async {
          if (from != 0) throw StateError('offline');
          return List<AttendanceRow>.filled(to + 1, {'id': 1});
        }),
        throwsStateError,
      );
    },
  );
}
