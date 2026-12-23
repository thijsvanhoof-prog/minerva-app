import 'package:flutter/material.dart';

import 'package:minerva_app/ui/app_colors.dart';
import 'package:minerva_app/ui/app_navigation_scope.dart';
import 'package:minerva_app/ui/components/profile_avatar.dart';

enum _ProfileMenuAction { profile, settings }

/// Donkerblauwe header die doorloopt vanuit de statusbalk.
/// Gebruik bovenaan elke tab-pagina voor een consistente look.
class TabPageHeader extends StatelessWidget {
  final Widget child;
  final bool showProfileButton;

  const TabPageHeader({
    super.key,
    required this.child,
    this.showProfileButton = true,
  });

  @override
  Widget build(BuildContext context) {
    final topPadding = MediaQuery.paddingOf(context).top;
    final navigation = AppNavigationScope.maybeOf(context);
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(16, topPadding + 12, 16, 12),
      decoration: const BoxDecoration(color: AppColors.darkBlue),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(child: child),
          if (showProfileButton && navigation != null) ...[
            const SizedBox(width: 12),
            PopupMenuButton<_ProfileMenuAction>(
              tooltip: 'Profielmenu openen',
              position: PopupMenuPosition.under,
              offset: const Offset(0, 8),
              color: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppColors.cardRadius),
                side: const BorderSide(color: Color(0xFFD8E0E8)),
              ),
              onSelected: (action) {
                switch (action) {
                  case _ProfileMenuAction.profile:
                    navigation.openProfile();
                  case _ProfileMenuAction.settings:
                    navigation.openSettings();
                }
              },
              itemBuilder: (_) => const [
                PopupMenuItem(
                  value: _ProfileMenuAction.profile,
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      Icons.person_outline,
                      color: AppColors.darkBlue,
                    ),
                    title: Text('Profiel'),
                  ),
                ),
                PopupMenuItem(
                  value: _ProfileMenuAction.settings,
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      Icons.settings_outlined,
                      color: AppColors.darkBlue,
                    ),
                    title: Text('Instellingen'),
                  ),
                ),
              ],
              child: Container(
                width: 42,
                height: 42,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.14),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.24),
                  ),
                ),
                child: const ProfileAvatar(size: 40),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
