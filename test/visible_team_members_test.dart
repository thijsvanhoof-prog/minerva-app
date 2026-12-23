import 'package:flutter_test/flutter_test.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/visible_team_members.dart';

void main() {
  test('Oude reacties tellen alleen bij het actuele team en in de historie', () {
    const roster = VisibleTeamMembers(
      profileIdsByTeamId: {1: ['ander'], 2: ['speler']},
      trainerProfileIdsByTeamId: {},
    );
    expect(roster.includesResponse(1, 'speler'), isFalse);
    expect(roster.includesResponse(1, 'ander'), isTrue);
    expect(roster.includesResponse(2, ' Speler '), isTrue);
    expect(roster.includesResponse(3, 'speler'), isFalse);
    expect(roster.includesResponse(null, 'speler'), isTrue);
  });

  test('Een mislukte ledencontrole wist geen opgeslagen reacties', () {
    const roster = VisibleTeamMembers(
      loaded: false,
      profileIdsByTeamId: {},
      trainerProfileIdsByTeamId: {},
    );
    expect(roster.includesResponse(1, 'speler'), isTrue);
  });
}
