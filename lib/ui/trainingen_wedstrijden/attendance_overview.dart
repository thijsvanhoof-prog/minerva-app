import 'package:flutter/material.dart';

import 'package:minerva_app/ui/app_colors.dart';

enum AttendanceOverviewTone { present, notPlaying, declined, pending }

class AttendanceOverviewCategory {
  final String label;
  final List<String> names;
  final Set<String> trainerNames;
  final AttendanceOverviewTone tone;

  const AttendanceOverviewCategory({
    required this.label,
    required this.names,
    this.trainerNames = const {},
    required this.tone,
  });

  int get trainerCount => names.where(trainerNames.contains).length;
  int get playerCount => names.length - trainerCount;

  String get summary {
    final parts = <String>[];
    if (playerCount > 0) {
      parts.add('$playerCount ${playerCount == 1 ? 'speler' : 'spelers'}');
    }
    if (trainerCount > 0) {
      parts.add(
        '$trainerCount ${trainerCount == 1 ? 'trainer/coach' : 'trainers/coaches'}',
      );
    }
    return parts.join(' · ');
  }

  String get playerSummary =>
      '$playerCount ${playerCount == 1 ? 'speler' : 'spelers'}';

  String get trainerSummary =>
      '$trainerCount ${trainerCount == 1 ? 'trainer/coach' : 'trainers/coaches'}';
}

class AttendanceOverview extends StatelessWidget {
  final List<AttendanceOverviewCategory> categories;
  final bool expanded;
  final VoidCallback onToggle;

  const AttendanceOverview({
    super.key,
    required this.categories,
    required this.expanded,
    required this.onToggle,
  });

  @override
  Widget build(BuildContext context) {
    final details = categories
        .where((category) => category.names.isNotEmpty)
        .toList();
    final summaries = categories.take(3).toList();
    if (summaries.isEmpty) return const SizedBox.shrink();

    return LayoutBuilder(
      builder: (context, constraints) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              onTap: onToggle,
              borderRadius: BorderRadius.circular(AppColors.cardRadius),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Text(
                      'Aanwezigheid',
                      style: Theme.of(context).textTheme.labelLarge?.copyWith(
                        color: AppColors.onBackground,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const Spacer(),
                    Icon(
                      expanded ? Icons.expand_less : Icons.expand_more,
                      size: 19,
                      color: AppColors.textSecondary,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: summaries
                  .map(
                    (category) => Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 3),
                        child: Column(
                          children: [
                            Container(
                              width: 10,
                              height: 10,
                              decoration: BoxDecoration(
                                color: _toneColor(category.tone),
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(height: 5),
                            Text(
                              '${category.names.length}',
                              style: const TextStyle(
                                color: AppColors.onBackground,
                                fontSize: 18,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              category.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: AppColors.textSecondary,
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 5),
                            Text(
                              category.playerSummary,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: AppColors.onBackground,
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Text(
                              category.trainerSummary,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: AppColors.textSecondary,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  )
                  .toList(),
            ),
            if (expanded && details.isNotEmpty) ...[
              const SizedBox(height: 10),
              Divider(
                color: AppColors.darkBlue.withValues(alpha: 0.1),
                height: 1,
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 12,
                runSpacing: 10,
                children: details
                    .map(
                      (category) => SizedBox(
                        width: constraints.maxWidth >= 660
                            ? (constraints.maxWidth - 24) / 3
                            : (constraints.maxWidth - 12) / 2,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Container(
                                  width: 7,
                                  height: 7,
                                  decoration: BoxDecoration(
                                    color: _toneColor(category.tone),
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    category.label,
                                    style: TextStyle(
                                      color: _toneColor(category.tone),
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 3),
                            ...category.names.map(
                              (name) => Padding(
                                padding: const EdgeInsets.only(bottom: 2),
                                child: Text(
                                  name,
                                  style: const TextStyle(
                                    color: AppColors.textSecondary,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                    .toList(),
              ),
            ],
          ],
        );
      },
    );
  }

  Color _toneColor(AttendanceOverviewTone tone) {
    return switch (tone) {
      AttendanceOverviewTone.present => AppColors.success,
      AttendanceOverviewTone.notPlaying => AppColors.darkBlue,
      AttendanceOverviewTone.declined => AppColors.error,
      AttendanceOverviewTone.pending => AppColors.textSecondary,
    };
  }
}
