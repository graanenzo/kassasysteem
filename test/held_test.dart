import 'package:flutter_test/flutter_test.dart';
import 'package:kassasysteem/held.dart';
import 'package:kassasysteem/models.dart';

void main() {
  test('klant in de wacht blijft na bewaren hetzelfde', () {
    const juice = Product(
        plu: 917,
        name: 'Appelsap',
        unit: SaleUnit.piece,
        priceCents: 159,
        depositCents: 25);
    final held = HeldSale(
        time: DateTime(2026, 12, 8, 14, 13),
        staffDiscount: true,
        voucherCents: 500,
        lines: [
          CartLine(product: juice, unitPriceCents: 159, quantity: 3),
          CartLine(
              product: depositReturnProduct(), unitPriceCents: -25),
          CartLine(product: giftVoucherProduct(1000), unitPriceCents: 1000),
        ]);
    final back = decodeHeld(encodeHeld([held])).single;
    expect(back.staffDiscount, isTrue);
    expect(back.voucherCents, 500);
    expect(saleTotals(withDeposit(back.lines), discountPercent: 10).total,
        saleTotals(withDeposit(held.lines), discountPercent: 10).total);
    expect(isGiftVoucher(back.lines.last.product), isTrue);
  });

  test('niets of onleesbaar geeft een lege lijst', () {
    expect(decodeHeld(null), isEmpty);
    expect(decodeHeld('kapot'), isEmpty);
  });
}
