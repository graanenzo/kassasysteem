import 'package:flutter_test/flutter_test.dart';
import 'package:kassasysteem/label_sync.dart';
import 'package:kassasysteem/models.dart';

void main() {
  const juice = Product(
      plu: 917,
      name: 'Appelsap',
      unit: SaleUnit.piece,
      priceCents: 159,
      depositCents: 25);

  test('statiegeld volgt het aantal en krijgt geen korting', () {
    final lines = withDeposit(
        [CartLine(product: juice, unitPriceCents: 159, quantity: 2)]);
    expect(lines.length, 2);
    expect(lines.last.totalCents, 50);
    final t = saleTotals(lines, discountPercent: 10);
    expect(t.discount, 32);
    expect(t.total, 336);
  });

  test('retour trekt 25 cent af, zonder korting', () {
    final t = saleTotals(
        [CartLine(product: depositReturnProduct(), unitPriceCents: -25)],
        discountPercent: 10);
    expect(t.total, -25);
  });

  test('statiegeld uit de database blijft bewaard', () {
    final p = articleFromJson(
        {'plu': 917, 'naam': 'Appelsap', 'prijs': 1.59, 'statiegeld': 0.25});
    expect(p.depositCents, 25);
    expect(Product.fromJson(p.toJson()).depositCents, 25);
    expect(p.copyWith(ean: '1').depositCents, 25);
  });
}
