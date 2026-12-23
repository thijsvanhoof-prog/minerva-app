import 'package:flutter/material.dart';

import '../data/local_data_cache.dart';
import '../utils/dutch_weekday.dart';
import 'app_colors.dart';
import 'app_loading_gate.dart';

/// Public fixture data only. This view never creates an authenticated context.
class StartupSchedule extends StatefulWidget {
  const StartupSchedule({
    super.key,
    required this.accountId,
    required this.retry,
    required this.failed,
  });

  final String accountId;
  final VoidCallback retry;
  final bool failed;

  @override
  State<StartupSchedule> createState() => _StartupScheduleState();
}

typedef _Fixture = ({DateTime start, String title, String location});

class _StartupScheduleState extends State<StartupSchedule> {
  late final _schedule = _read();

  Future<List<_Fixture>> _read() async {
    final rows = await LocalDataCache.read(
      'schedule_v1_${widget.accountId}',
      maxAge: const Duration(hours: 12),
    );
    final fixtures = <_Fixture>[];
    if (rows is! List) return fixtures;
    final cutoff = DateTime.now().subtract(const Duration(hours: 2));
    final seen = <String>{};
    for (final row in rows.whereType<Map>()) {
      final start = DateTime.tryParse('${row['start']}')?.toLocal();
      final title = row['summary'];
      if (start == null ||
          start.isBefore(cutoff) ||
          title is! String ||
          title.trim().isEmpty ||
          !seen.add('$start|$title')) {
        continue;
      }
      fixtures.add((
        start: start,
        title: title,
        location: (row['location'] ?? '').toString(),
      ));
    }
    return fixtures..sort((a, b) => a.start.compareTo(b.start));
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<_Fixture>>(
    future: _schedule,
    builder: (context, snapshot) {
      final fixtures = snapshot.data ?? const <_Fixture>[];
      if (fixtures.isEmpty) {
        return AppLoadingScreen(
          onRetry: widget.retry,
          reconnecting: !widget.failed,
        );
      }
      return Material(
        color: AppColors.background,
        child: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                color: AppColors.darkBlue,
                padding: const EdgeInsets.all(16),
                child: const Text(
                  'Wedstrijdprogramma',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              ListTile(
                leading: Icon(
                  widget.failed ? Icons.cloud_off_outlined : Icons.sync,
                ),
                title: const Text('Opgeslagen programma'),
                subtitle: Text(
                  widget.failed
                      ? 'Verbinding verbroken'
                      : 'Verbinding maken...',
                ),
                trailing: IconButton(
                  tooltip: 'Opnieuw proberen',
                  icon: const Icon(Icons.refresh),
                  onPressed: widget.retry,
                ),
              ),
              Expanded(
                child: ListView.separated(
                  itemCount: fixtures.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (_, index) {
                    final match = fixtures[index];
                    final d = match.start;
                    String two(int value) => value.toString().padLeft(2, '0');
                    return ListTile(
                      title: Text(match.title),
                      subtitle: Text(
                        [
                          '${dutchWeekday(d)} ${two(d.day)}-${two(d.month)}  ${two(d.hour)}:${two(d.minute)}',
                          if (match.location.isNotEmpty) match.location,
                        ].join('\n'),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}
