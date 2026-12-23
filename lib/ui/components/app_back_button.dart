import 'package:flutter/material.dart';
import 'package:minerva_app/ui/app_colors.dart';

class AppBackButton extends StatelessWidget {
  const AppBackButton({
    super.key,
    required this.onPressed,
    this.label = 'Terug',
  });

  final VoidCallback? onPressed;
  final String label;

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        foregroundColor: AppColors.primary,
        minimumSize: const Size(0, 48),
      ),
      icon: const Icon(Icons.arrow_back, size: 18),
      label: Text(label),
    );
  }
}
