import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kassasysteem/baktotaal.dart';
import 'package:kassasysteem/models.dart';

void main() {
  test('tien producten met foto', () {
    final items = decodeBakItems(null);
    expect(items.length, 10);
    expect(items.last.priceCents, 50);
    for (final i in items) {
      expect(File(i.asset!).existsSync(), isTrue, reason: i.asset);
    }
  });

  test('prijs en eigen foto blijven bewaard', () {
    const own = BakItem('Garde', priceCents: 495, image: 'abc');
    final back = decodeBakItems(encodeBakItems([own])).single;
    expect(back.name, 'Garde');
    expect(back.priceCents, 495);
    expect(back.image, 'abc');
    expect(decodeBakItems(encodeBakItems([])), isEmpty);
  });

  test('nieuw product komt eenmalig bij een bewaarde lijst', () {
    const own = BakItem('Garde', priceCents: 495);
    final next = withLaterItems([own], {});
    expect(next.map((i) => i.name), ['Garde', 'Bakvorm rond kraft']);
    expect(withLaterItems(next, {}).length, 2);
    // Eenmaal gezien en daarna verwijderd: komt niet terug.
    expect(withLaterItems([own], {laterBakItems.first.asset!}).length, 1);
  });

  test('bakspullen hebben 21% btw', () {
    const item = BakItem('Garde', priceCents: 1210);
    final t = saleTotals(
        [CartLine(product: item.product, unitPriceCents: 1210)]);
    expect(t.vatByRate, {21: 210});
  });
}
