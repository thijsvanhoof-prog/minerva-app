import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minerva_app/models/news_item.dart';
import 'package:minerva_app/ui/home/club_news.dart';

void main() {
  NewsItem item(int day, {bool pinned = false}) => NewsItem(
    id: '$day',
    title: 'Bericht $day',
    body: 'Wedstrijdverslag',
    date: DateTime(2026, 10, day),
    author: 'Club',
    category: NewsCategory.bestuur,
    pinned: pinned,
    links: const [NewsLink(url: 'https://example.org/verslag.pdf')],
  );

  testWidgets(
    'Clubnieuws: vegen, openen, vastzetten en weer losmaken',
    (tester) async {
      String? opened;
      Future<void> show(List<NewsItem> items) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 360,
                child: ListView(
                  children: [
                    ClubNews(
                      items: orderedNews(items),
                      unread: 1,
                      onOpen: (n) => opened = n.id,
                      onAll: () => opened = 'all',
                      onAdd: () => opened = 'add',
                      image: (_) => const SizedBox(),
                      dateLabel: (_) => 'maandag',
                      isUnread: (_) => false,
                    ),
                    const SizedBox(height: 1000),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      final items = [for (var i = 9; i > 0; i--) item(i)];
      await show([
        ...items.take(7),
        item(2, pinned: true),
        item(1, pinned: true),
      ]);
      final pages = find.byType(PageView);
      expect(find.text('1 van 3'), findsOneWidget);
      await tester.tap(pages);
      expect(opened, '2');
      await tester.drag(pages, const Offset(-300, 0));
      await tester.pumpAndSettle();
      expect(find.text('2 van 3'), findsOneWidget);
      await tester.tap(pages);
      expect(opened, '1');
      await tester.tap(find.byTooltip('Volgend bericht'));
      await tester.pumpAndSettle();
      expect(find.text('3 van 3'), findsOneWidget);
      await tester.tap(pages);
      expect(opened, '9');
      final archive = find.descendant(
        of: find.byType(ClubNews),
        matching: find.byType(ListView),
      );
      final top = tester.getTopLeft(pages);
      await tester.drag(archive, const Offset(0, -500));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(pages), top);
      await tester.tap(find.text('Bericht 3'));
      expect(opened, '3');
      await show([item(9, pinned: true), ...items.skip(1)]);
      expect(find.byTooltip('Volgend bericht'), findsNothing);
      expect(find.text('Bericht 9'), findsOneWidget);
      await show(items);
      expect(find.byIcon(Icons.push_pin), findsNothing);
      await tester.tap(pages);
      expect(opened, '9');
      await tester.tap(find.text('Al het nieuws'));
      expect(opened, 'all');
      await tester.tap(find.byTooltip('Nieuwsbericht toevoegen'));
      expect(opened, 'add');
      await tester.drag(pages, const Offset(0, -150));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.byType(ClubNews)).dy, lessThan(0));
      await tester.drag(pages, const Offset(0, 1200));
      await tester.pumpAndSettle();
      await show([]);
      expect(find.text('Nog geen nieuwsberichten'), findsOneWidget);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );
}
