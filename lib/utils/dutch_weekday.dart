/// Use the same local date as the accompanying displayed date.
String dutchWeekday(DateTime date) => const [
  'maandag',
  'dinsdag',
  'woensdag',
  'donderdag',
  'vrijdag',
  'zaterdag',
  'zondag',
][date.weekday - 1];
