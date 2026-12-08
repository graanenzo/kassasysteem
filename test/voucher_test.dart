import 'package:flutter_test/flutter_test.dart';
import 'package:kassasysteem/models.dart';

void main() {
  test('cadeaubon haalt hooguit het totaal eraf', () {
    expect(voucherUsed(1000, 2500), 1000);
    expect(voucherUsed(5000, 2500), 2500);
    expect(voucherUsed(0, 2500), 0);
    expect(voucherUsed(1000, 0), 0);
  });

  test('verkochte cadeaubon: geen btw en geen korting', () {
    final bread = Product(
        plu: 1, name: 'Brood', unit: SaleUnit.piece, priceCents: 1000);
    final t = saleTotals([
      CartLine(product: bread, unitPriceCents: 1000),
      CartLine(product: giftVoucherProduct(2500), unitPriceCents: 2500),
    ], discountPercent: 10);
    expect(t.discount, 100);
    expect(t.total, 3400);
    expect(t.vatByRate[0], 0);
  });
}
