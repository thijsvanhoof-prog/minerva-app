import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/attendance_overview.dart';

void main() {
  testWidgets('toont drie vaste statuskolommen inclusief nulwaarden', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AttendanceOverview(
            expanded: false,
            onToggle: () {},
            categories: const [
              AttendanceOverviewCategory(
                label: 'Aangemeld',
                names: ['Speler', 'Coach'],
                trainerNames: {'Coach'},
                tone: AttendanceOverviewTone.present,
              ),
              AttendanceOverviewCategory(
                label: 'Afgemeld',
                names: [],
                tone: AttendanceOverviewTone.declined,
              ),
              AttendanceOverviewCategory(
                label: 'Niet gereageerd',
                names: [],
                tone: AttendanceOverviewTone.pending,
              ),
            ],
          ),
        ),
      ),
    );

    expect(find.text('Aangemeld'), findsOneWidget);
    expect(find.text('Afgemeld'), findsOneWidget);
    expect(find.text('Niet gereageerd'), findsOneWidget);
    expect(find.text('1 speler'), findsOneWidget);
    expect(find.text('1 trainer/coach'), findsOneWidget);
    expect(find.text('0 spelers'), findsNWidgets(2));
    expect(find.text('0 trainers/coaches'), findsNWidgets(2));
  });
}
