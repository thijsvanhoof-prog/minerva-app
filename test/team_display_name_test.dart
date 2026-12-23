import 'package:flutter_test/flutter_test.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/nevobo_api.dart';

void main() {
  group('displayTeamName', () {
    test('voegt Minerva toe aan losse teamcodes', () {
      expect(NevoboApi.displayTeamName('DS1'), 'Minerva DS1');
      expect(NevoboApi.displayTeamName('jb1'), 'Minerva JB1');
      expect(NevoboApi.displayTeamName('Mb1'), 'Minerva MB1');
      expect(NevoboApi.displayTeamName('Hs3'), 'Minerva HS3');
      expect(NevoboApi.displayTeamName('Minerva DS 2'), 'Minerva DS2');
    });

    test('normaliseert beschrijvende lokale teamnamen', () {
      expect(NevoboApi.displayTeamName('Dames 2'), 'Minerva DS2');
      expect(NevoboApi.displayTeamName('Jongens B 1'), 'Minerva JB1');
    });

    test('laat Volley Stars en tegenstanders ongemoeid', () {
      expect(NevoboApi.displayTeamName('Volley Stars'), 'Volley Stars');
      expect(NevoboApi.displayTeamName('VVC Vught DS1'), 'VVC Vught DS1');
    });

    test('toont recreantencode als XR', () {
      expect(NevoboApi.displayTeamName('MR1'), 'Minerva XR1');
      expect(NevoboApi.displayTeamName('Minerva MR1'), 'Minerva XR1');
    });
  });
}
