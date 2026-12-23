import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minerva_app/ui/components/club_section_banner.dart';

void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('Team- en takenstroken met grote tekst op $platform', (
      tester,
    ) async {
      final taps = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: platform),
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(
                disableAnimations: true,
                textScaler: TextScaler.linear(1.5),
              ),
              child: SizedBox(
                width: 288,
                child: ListView(
                  children: [
                    ClubSectionBanner.teams(onPressed: () => taps.add('teams')),
                    const SizedBox(height: 24),
                    ClubSectionBanner.tasks(onPressed: () => taps.add('taken')),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final name in ['teams', 'taken']) {
        expect(
          find.image(AssetImage('assets/branding/$name.png')),
          findsOneWidget,
        );
      }
      await tester.tap(find.text('Al jouw teams'));
      await tester.tap(find.text('Overzicht'));
      expect(taps, ['teams', 'taken']);
      expect(tester.takeException(), isNull);
    });
  }
}
