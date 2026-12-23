const matchVisibilityAfterStart = Duration(hours: 2);
const fallbackTrainingDuration = Duration(hours: 2);

DateTime trainingEndsAt(DateTime startsAt, DateTime? endsAt) {
  return endsAt ?? startsAt.add(fallbackTrainingDuration);
}

bool isTrainingStillVisible({
  required DateTime startsAt,
  DateTime? endsAt,
  DateTime? now,
}) {
  return trainingEndsAt(startsAt, endsAt).isAfter(now ?? DateTime.now());
}

bool isMatchStillVisible(DateTime startsAt, {DateTime? now}) {
  return startsAt.add(matchVisibilityAfterStart).isAfter(now ?? DateTime.now());
}
