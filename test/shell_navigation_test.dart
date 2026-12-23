import 'package:flutter_test/flutter_test.dart';
import 'package:minerva_app/ui/shell_navigation.dart';

void main() {
  group('shellTabIdsForUser', () {
    test('gast ziet alleen Overzicht in de onderste navigatie', () {
      expect(shellTabIdsForUser(isGuest: true), [ShellTabId.home]);
    });

    test('eigen account ziet vier hoofdtabs', () {
      expect(shellTabIdsForUser(isGuest: false), ownAccountShellTabIds);
      expect(shellTabIdsForUser(isGuest: false).length, 4);
    });
  });

  group('remapShellTabIndex', () {
    test('login op Overzicht blijft Overzicht', () {
      expect(
        remapShellTabIndex(
          storedIndex: 0,
          previousTabs: guestShellTabIds,
          newTabs: ownAccountShellTabIds,
        ),
        shellTabIndexForId(ownAccountShellTabIds, ShellTabId.home),
      );
    });

    test('logout op Teams gaat naar Home', () {
      final idx = remapShellTabIndex(
        storedIndex: shellTabIndexForId(
          ownAccountShellTabIds,
          ShellTabId.teams,
        ),
        previousTabs: ownAccountShellTabIds,
        newTabs: guestShellTabIds,
      );
      expect(idx, shellTabIndexForId(guestShellTabIds, ShellTabId.home));
    });
  });
}
