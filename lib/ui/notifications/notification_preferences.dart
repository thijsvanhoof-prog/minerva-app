enum NotificationCategory {
  news('news', 'Nieuws'),
  matchChanges('match_changes', 'Wijzigingen van wedstrijden'),
  trainingChanges('training_changes', 'Wijzigingen van trainingen'),
  clubAgenda('club_agenda', 'Clubagenda'),
  events('events', 'Evenementen'),
  meetings('meetings', 'Vergaderingen'),
  matchResults('match_results', 'Uitslagen van wedstrijden'),
  other('other', 'Teamtaken en accountmeldingen');

  const NotificationCategory(this.key, this.label);
  final String key;
  final String label;
}

enum MatchNotificationScope { all, favorites }

class NotificationPreferences {
  const NotificationPreferences({
    this.notifyEnabled = true,
    this.categories = const {},
    this.matchScope = MatchNotificationScope.all,
    this.favoriteTeamCodes = const [],
  });

  final bool notifyEnabled;
  final Map<NotificationCategory, bool> categories;
  final MatchNotificationScope matchScope;
  final List<String> favoriteTeamCodes;

  bool enabled(NotificationCategory category) =>
      categories[category] ?? category != NotificationCategory.meetings;

  factory NotificationPreferences.fromRow(Map<String, dynamic> row) {
    final raw = row['categories'] as Map? ?? const {};
    return NotificationPreferences(
      notifyEnabled: row['notify_enabled'] as bool? ?? true,
      categories: {
        for (final category in NotificationCategory.values)
          if (raw[category.key] is bool) category: raw[category.key] as bool,
      },
      matchScope: row['match_team_scope'] == 'favorites'
          ? MatchNotificationScope.favorites
          : MatchNotificationScope.all,
      favoriteTeamCodes: (row['favorite_team_codes'] as List? ?? const [])
          .map((code) => code.toString().trim().toUpperCase())
          .where((code) => code.isNotEmpty)
          .toSet()
          .toList(),
    );
  }

  Map<String, dynamic> toRow() => {
    'notify_enabled': notifyEnabled,
    'categories': {
      for (final category in NotificationCategory.values)
        category.key: enabled(category),
    },
    'match_team_scope': matchScope.name,
  };

  NotificationPreferences copyWith({
    bool? notifyEnabled,
    NotificationCategory? category,
    bool? categoryEnabled,
    MatchNotificationScope? matchScope,
  }) => NotificationPreferences(
    notifyEnabled: notifyEnabled ?? this.notifyEnabled,
    categories: {
      ...categories,
      if (category != null && categoryEnabled != null)
        category: categoryEnabled,
    },
    matchScope: matchScope ?? this.matchScope,
    favoriteTeamCodes: favoriteTeamCodes,
  );
}
