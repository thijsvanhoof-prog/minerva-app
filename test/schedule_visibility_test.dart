import 'package:flutter_test/flutter_test.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/schedule_visibility.dart';

void main() {
  final start = DateTime(2026, 9, 27, 18);

  test('training blijft zichtbaar tot de ingestelde eindtijd', () {
    final end = DateTime(2026, 9, 27, 21);

    expect(
      isTrainingStillVisible(
        startsAt: start,
        endsAt: end,
        now: DateTime(2026, 9, 27, 20, 59),
      ),
      isTrue,
    );
    expect(
      isTrainingStillVisible(startsAt: start, endsAt: end, now: end),
      isFalse,
    );
  });

  test('training zonder eindtijd gebruikt twee uur als terugval', () {
    expect(
      isTrainingStillVisible(
        startsAt: start,
        now: DateTime(2026, 9, 27, 19, 59),
      ),
      isTrue,
    );
    expect(
      isTrainingStillVisible(startsAt: start, now: DateTime(2026, 9, 27, 20)),
      isFalse,
    );
  });

  test('wedstrijd verdwijnt twee uur na de start', () {
    expect(
      isMatchStillVisible(start, now: DateTime(2026, 9, 27, 19, 59)),
      isTrue,
    );
    expect(isMatchStillVisible(start, now: DateTime(2026, 9, 27, 20)), isFalse);
  });
}
