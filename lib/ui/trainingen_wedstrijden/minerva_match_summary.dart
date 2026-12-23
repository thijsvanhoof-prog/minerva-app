import 'package:flutter/material.dart';
import 'package:minerva_app/ui/app_colors.dart';

class MinervaMatchSummary extends StatelessWidget {
  const MinervaMatchSummary(
    this.summary, {
    super.key,
    this.style,
    this.maxLines = 2,
  });

  final String summary;
  final TextStyle? style;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final base =
        style ??
        const TextStyle(
          color: AppColors.onBackground,
          fontWeight: FontWeight.w800,
        );
    const separator = ' - ';
    final parts = summary.split(separator);
    final spans = <InlineSpan>[];

    for (var index = 0; index < parts.length; index++) {
      if (index > 0) spans.add(TextSpan(text: separator, style: base));
      final part = parts[index];
      final isMinerva = part.toLowerCase().contains('minerva');
      spans.add(
        TextSpan(
          text: part,
          style: isMinerva
              ? base.copyWith(
                  color: AppColors.primary,
                  fontWeight: FontWeight.w900,
                )
              : base,
        ),
      );
    }

    return RichText(
      text: TextSpan(style: base, children: spans),
      overflow: TextOverflow.ellipsis,
      maxLines: maxLines,
    );
  }
}
