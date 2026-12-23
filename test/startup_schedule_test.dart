import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minerva_app/data/local_data_cache.dart';
import 'package:minerva_app/ui/startup_schedule.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final start = DateTime.now().toUtc().add(const Duration(days: 1));
  final fixture = {
    'start': start.toIso8601String(),
    'summary': 'Minerva HS1 - Test HS1',
    'location': 'Sporthal',
  };
  int retries = 0;
  Widget screen(String id) => MaterialApp(
    home: StartupSchedule(
      key: ValueKey(id),
      accountId: id,
      failed: true,
      retry: () => retries++,
    ),
  );

  testWidgets(
    'Only fresh, unique upcoming fixtures for this account are visible',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      await LocalDataCache.write('schedule_v1_a', [
        fixture,
        fixture,
        {'start': 'bad', 'summary': 'Invalid'},
        {'start': '2020-01-01', 'summary': 'Old'},
      ]);
      await tester.pumpWidget(screen('a'));
      await tester.pumpAndSettle();
      expect(find.text('Minerva HS1 - Test HS1'), findsOneWidget);
      expect(find.text('Old'), findsNothing);
      expect(find.text('Invalid'), findsNothing);
      await tester.tap(find.byTooltip('Opnieuw proberen'));
      expect(retries, 1);
      await tester.pumpWidget(screen('b'));
      await tester.pumpAndSettle();
      expect(find.text('Minerva HS1 - Test HS1'), findsNothing);
      expect(find.text('Opnieuw proberen'), findsOneWidget);
    },
  );

  testWidgets('Expired cache offers retry without showing old fixtures', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'minerva_offline_v1:schedule_v1_a': jsonEncode({
        'saved_at': DateTime.now()
            .subtract(const Duration(hours: 13))
            .toIso8601String(),
        'data': [fixture],
      }),
    });
    await tester.pumpWidget(screen('a'));
    await tester.pumpAndSettle();
    expect(find.text('Opnieuw proberen'), findsOneWidget);
    expect(find.text('Minerva HS1 - Test HS1'), findsNothing);
  });
}
