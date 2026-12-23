import 'package:flutter/material.dart';
import '../app_colors.dart';

class ClubSectionBanner extends StatelessWidget {
  const ClubSectionBanner.teams({super.key, required this.onPressed})
    : title = 'Mijn teams',
      action = 'Al jouw teams',
      asset = 'assets/branding/teams.png',
      maxImageWidth = 192,
      bottomAligned = false;

  const ClubSectionBanner.tasks({
    super.key,
    required this.onPressed,
    this.title = 'Mijn taken',
  }) : action = 'Overzicht',
       asset = 'assets/branding/taken.png',
       maxImageWidth = 192,
       bottomAligned = true;

  const ClubSectionBanner.committees({
    super.key,
    required this.action,
    required this.onPressed,
  }) : title = 'Mijn commissies',
       asset = 'assets/branding/commissies.png',
       maxImageWidth = 126,
       bottomAligned = false;

  final String title;
  final String action;
  final String asset;
  final double maxImageWidth;
  final bool bottomAligned;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = (constraints.maxWidth * .46).clamp(0.0, maxImageWidth);
        return Stack(
          clipBehavior: Clip.none,
          children: [
            Container(
              alignment: Alignment.centerLeft,
              constraints: const BoxConstraints(minHeight: 116),
              padding: EdgeInsets.fromLTRB(16, 12, width, 8),
              decoration: BoxDecoration(
                color: const Color(0xffe6f1fb),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.w800,
                      color: AppColors.darkBlue,
                    ),
                  ),
                  if (onPressed != null)
                    TextButton(
                      style: TextButton.styleFrom(
                        padding: EdgeInsets.zero,
                        foregroundColor: AppColors.primary,
                      ),
                      onPressed: onPressed,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              action,
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const Icon(Icons.chevron_right, size: 18),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            Positioned(
              right: 4,
              top: -12,
              bottom: bottomAligned ? 0 : -8,
              width: width,
              child: TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: 1),
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 400),
                curve: Curves.easeOutCubic,
                builder: (_, value, child) => Transform.scale(
                  scale: .92 + .08 * value,
                  alignment: Alignment.bottomCenter,
                  child: child,
                ),
                child: Image.asset(
                  asset,
                  alignment: bottomAligned ? Alignment.bottomCenter : Alignment.center,
                  fit: BoxFit.contain,
                  excludeFromSemantics: true,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
