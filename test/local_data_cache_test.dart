import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:minerva_app/data/local_data_cache.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/nevobo_api.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Teams opens a recent schedule without contacting Nevobo', () async {
    SharedPreferences.setMockInitialValues({});
    final team = NevoboApi.teamFromCode('HS1')!;
    await LocalDataCache.write('nevobo_matches_HS1', [
      {'summary': 'Minerva HS 1 - Test HS 1', 'start': '2027-01-03T14:00:00Z'},
    ]);
    final matches = await NevoboApi.fetchMatchesForTeam(team: team);
    expect(matches.single.summary, 'Minerva HS 1 - Test HS 1');
  });

  test(
    'Overview restores scores per team despite missing or corrupt peers',
    () async {
      SharedPreferences.setMockInitialValues({});
      await LocalDataCache.write('competition_v1_DS1', [
        {
          'summary': 'Minerva DS 1 - Test DS 1',
          'start': '2027-01-03T14:00:00Z',
          'eindstand': [3, 1],
        },
      ]);
      await LocalDataCache.write('competition_v1_DS2', ['broken']);
      final results = await Future.wait([
        for (final code in ['DS1', 'DS2', 'HS2'])
          NevoboApi.cachedFixtures(
            NevoboApi.teamFromCode(code)!,
            competition: true,
          ),
      ]);
      expect(results.first.single.eindstand, [3, 1]);
      expect(results[1], isEmpty);
      expect(results[2], isEmpty);
    },
  );

  test('snapshot reports its age without extending its lifetime', () async {
    SharedPreferences.setMockInitialValues({});
    await LocalDataCache.saveSnapshot('calendar', [1]);
    Duration? elapsed;
    expect(
      await LocalDataCache.read('calendar', onAge: (age) => elapsed = age),
      [1],
    );
    expect(elapsed, lessThan(const Duration(minutes: 5)));
  });

  test('snapshot is scoped, expires and tolerates corrupt storage', () async {
    SharedPreferences.setMockInitialValues({'minerva_offline_v1:broken': '{'});
    await LocalDataCache.saveSnapshot('news_a', ['bericht']);
    expect(
      await LocalDataCache.read('news_a', maxAge: const Duration(hours: 1)),
      ['bericht'],
    );
    expect(await LocalDataCache.read('news_b'), isNull);
    expect(await LocalDataCache.read('news_a', maxAge: Duration.zero), isNull);
    expect(await LocalDataCache.read('broken'), isNull);
  });

  test('club schedule preserves order and bounds parallel requests', () async {
    var active = 0;
    var peak = 0;
    final teams = List.generate(11, (i) => i);
    final result = await loadInBatches(teams, (id) async {
      active++;
      if (active > peak) peak = active;
      await Future<void>.delayed(Duration(milliseconds: 11 - id));
      active--;
      return id;
    });
    expect(peak, 4);
    expect(result, teams);
  });

  test('offline cache bewaart geneste data en datums', () async {
    SharedPreferences.setMockInitialValues({});
    final date = DateTime.utc(2026, 10, 3, 18, 30);

    await LocalDataCache.write('test', {
      'matches': [
        {'starts_at': date, 'title': 'Minerva HS 1'},
      ],
    });

    final cached = await LocalDataCache.read('test') as Map<String, dynamic>;
    final matches = cached['matches'] as List<dynamic>;
    final match = Map<String, dynamic>.from(matches.single as Map);
    expect(match['starts_at'], date.toIso8601String());
    expect(match['title'], 'Minerva HS 1');
  });
}
