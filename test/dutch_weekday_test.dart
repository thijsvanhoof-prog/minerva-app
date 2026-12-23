import 'package:flutter_test/flutter_test.dart';
import 'package:minerva_app/utils/dutch_weekday.dart';

void main() {
  test('Dutch weekdays follow the displayed calendar date', () {
    const names = [
      'maandag', 'dinsdag', 'woensdag', 'donderdag',
      'vrijdag', 'zaterdag', 'zondag',
    ];
    for (var i = 0; i < names.length; i++) {
      expect(dutchWeekday(DateTime(2026, 11, 16 + i)), names[i]);
    }
    expect(dutchWeekday(DateTime(2026, 11, 18)), 'woensdag');
    expect(dutchWeekday(DateTime(2027, 1, 1)), 'vrijdag');
  });
}
