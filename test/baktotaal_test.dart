import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kassasysteem/baktotaal.dart';
import 'package:kassasysteem/models.dart';

void main() {
  test('negen producten met foto, nog zonder prijs', () {
    final items = decodeBakItems(null);
    expect(items.length, 9);
    for (final i in items) {
      expect(i.priceCents, 0);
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

  test('bakspullen hebben 21% btw', () {
    const item = BakItem('Garde', priceCents: 1210);
    final t = saleTotals(
        [CartLine(product: item.product, unitPriceCents: 1210)]);
    expect(t.vatByRate, {21: 210});
  });
}
