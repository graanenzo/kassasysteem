import 'package:flutter_test/flutter_test.dart';
import 'package:kassasysteem/brood.dart';
import 'package:kassasysteem/held.dart';
import 'package:kassasysteem/models.dart';

void main() {
  test('toeslag en cadeauverpakking krijgen geen korting', () {
    const bread = Product(
        plu: 1, name: 'Brood', unit: SaleUnit.piece, priceCents: 1000);
    final t = saleTotals([
      CartLine(product: bread, unitPriceCents: 1000),
      CartLine(product: giftWrapProduct(), unitPriceCents: 25),
      CartLine(product: surchargeProduct(150, vatPercent: 9), unitPriceCents: 150),
    ], discountPercent: 15);
    expect(t.discount, 150);
    expect(t.total, 1025);
  });

  test('oude wachtstand met personeelskorting blijft 10%', () {
    final old = decodeHeld(
        '[{"time":"2026-12-16T10:00:00","discount":true,"lines":[]}]');
    expect(old.single.discountPercent, 10);
  });

  test('melding telt alleen wat nog opgehaald moet worden', () {
    Reservation r(int id, String date, {bool done = false}) =>
        Reservation.fromJson({
          'regel_id': id,
          'ordernummer': '$id',
          'aantal': 2,
          'datum': date,
          'afgehaald_op': done ? '2026-12-16T10:00:00Z' : null,
        });
    expect(
        openCount([
          r(1, '2026-12-16'),
          r(2, '2026-12-18', done: true),
          r(3, '2026-12-11'),
        ], DateTime(2026, 12, 16, 15)),
        2);
  });

  test('eerste afhaaldag is vandaag of later', () {
    Reservation r(int id, String date) => Reservation.fromJson({
          'regel_id': id,
          'ordernummer': '$id',
          'aantal': 1,
          'datum': date
        });
    final days =
        pickupDays([r(1, '2026-12-19'), r(2, '2026-12-11'), r(3, '2026-12-18')]);
    expect(firstDay(days, DateTime(2026, 12, 16, 15)), DateTime(2026, 12, 18));
    expect(dayLabel(days.last), 'Zaterdag 19 december');
  });
}
