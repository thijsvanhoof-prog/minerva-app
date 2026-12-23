import 'package:flutter_test/flutter_test.dart';
import 'package:minerva_app/ui/notifications/notification_preferences.dart';

void main() {
  test('existing users retain their master switch and meetings are opt-in', () {
    final preferences = NotificationPreferences.fromRow({
      'notify_enabled': false,
    });
    expect(preferences.notifyEnabled, isFalse);
    expect(preferences.enabled(NotificationCategory.meetings), isFalse);
    expect(preferences.enabled(NotificationCategory.matchChanges), isTrue);
  });
  test('changing a category preserves the other preferences and favorites', () {
    final previous = NotificationPreferences.fromRow({
      'categories': {'news': false},
      'match_team_scope': 'favorites',
      'favorite_team_codes': ['hs1', 'DS2', 'HS1'],
    });
    final next = previous.copyWith(
      category: NotificationCategory.trainingChanges,
      categoryEnabled: false,
    );
    expect(next.enabled(NotificationCategory.news), isFalse);
    expect(next.enabled(NotificationCategory.trainingChanges), isFalse);
    expect(next.matchScope, MatchNotificationScope.favorites);
    expect(next.favoriteTeamCodes, ['HS1', 'DS2']);
    expect(next.toRow().containsKey('favorite_team_codes'), isFalse);
    final confirmed = NotificationPreferences.fromRow({
      ...next.toRow(),
      'favorite_team_codes': next.favoriteTeamCodes,
    });
    expect(confirmed.toRow(), next.toRow());
  });
}
