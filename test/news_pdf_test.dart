import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:minerva_app/models/news_item.dart';
import 'package:minerva_app/ui/home/news_pdf.dart';

void main() {
  test('recognizes PDFs with uppercase extensions and signed query strings', () {
    expect(const NewsLink(url: 'https://example.com/verslag.PDF?token=abc').isPdf, isTrue);
    expect(const NewsLink(url: 'https://example.com/photo.png').isPdf, isFalse);
    expect(const NewsLink(url: 'https://example.com/?file=test.pdf').isPdf, isFalse);
  });
  test('validates PDF header and size before uploading', () {
    final header = Uint8List.fromList('%PDF-1.7'.codeUnits);
    expect(validateNewsPdf('verslag.pdf', header), isNull);
    expect(validateNewsPdf('verslag.PDF', header), isNull);
    expect(validateNewsPdf('verslag.txt', header), isNotNull);
    expect(validateNewsPdf('verslag.pdf', Uint8List(10)), isNotNull);
    final oversized = Uint8List(newsPdfLimit + 1)..setAll(0, header);
    expect(validateNewsPdf('verslag.pdf', oversized), contains('20 MB'));
  });
}
