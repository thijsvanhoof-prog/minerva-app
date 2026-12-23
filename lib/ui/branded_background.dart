import 'package:flutter/material.dart';

/// Rustige achtergrond achter alle routes.
class BrandedBackground extends StatelessWidget {
  final Widget child;

  const BrandedBackground({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return ColoredBox(color: const Color(0xFFF6F8FB), child: child);
  }
}
