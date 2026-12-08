import 'package:flutter_test/flutter_test.dart';
import 'package:kassasysteem/held.dart';
import 'package:kassasysteem/models.dart';
import 'package:kassasysteem/vouchers.dart';

void main() {
  test('cadeaubon-barcode: 99, 13 cijfers en een kloppend controlecijfer', () {
    expect(isVoucherCode('9900000000013'), isFalse);
    expect(isVoucherCode('9912345678909'), isTrue);
    expect(isVoucherCode('9912345678908'), isFalse);
    expect(isVoucherCode('8718182795219'), isFalse);
    expect(isVoucherCode('2000149004257'), isFalse);
    expect(isVoucherCode('99123'), isFalse);
  });

  test('sleutelbarcode: 98 en 20 cijfers', () {
    expect(isKeyCode('98000000000000000000'), isTrue);
    expect(isKeyCode('9800000000000'), isFalse);
    expect(isKeyCode('99000000000000000000'), isFalse);
    expect(isVoucherCode('98000000000000000000'), isFalse);
  });

  test('overzicht: uitgegeven door, datum en saldo', () {
    final v = IssuedVoucher.fromJson({
      'nummer': '0094',
      'naam': null,
      'bedrag_cent': 1000,
      'saldo_cent': 400,
      'uitgegeven': '2026-12-08',
      'geldig_tot': '2028-12-08',
      'laatst_gebruikt': null,
    });
    expect(v.number, '0094');
    expect(shortDate(v.issued), '08-12-2026');
    expect(v.status(DateTime(2027, 1, 1)), 'Deels gebruikt');
    expect(v.status(DateTime(2029, 1, 1)), 'Verlopen');
    expect(v.expired(DateTime(2028, 12, 8, 17)), isFalse);
    expect(v.expired(DateTime(2028, 12, 9)), isTrue);
    // De medewerker staat niet op de kassabon van de klant.
    expect(giftVoucherProduct(1000, issuedBy: 'Jan').displayName,
        'Cadeaubon');
  });

  test('saldo wordt op volgorde gebruikt, de rest blijft staan', () {
    expect(allocateVouchers([1000, 2500], 1750), [1000, 750]);
    expect(allocateVouchers([2500], 1000), [1000]);
    expect(allocateVouchers([500], 0), [0]);
    expect(allocateVouchers([500], -25), [0]);
    expect(allocateVouchers([], 100), isEmpty);
  });

  test('pas en saldo blijven bewaard bij een klant in de wacht', () {
    final held = HeldSale(
        time: DateTime(2026, 12, 8),
        scanned: const [ScannedVoucher('9912345678909', 1500)],
        lines: [
          CartLine(
              product: giftVoucherProduct(1000, code: '9912345678909'),
              unitPriceCents: 1000)
        ]);
    final back = decodeHeld(encodeHeld([held])).single;
    expect(back.scanned.single.balanceCents, 1500);
    expect(back.lines.single.product.ean, '9912345678909');
    expect(isGiftVoucher(back.lines.single.product), isTrue);
  });

  test('regel op de bon toont alleen de laatste vier cijfers', () {
    final r = VoucherResult('9912345678909', 1500, DateTime(2028, 12, 8));
    expect(r.receiptLine, 'Bon ..8909: saldo 15,00\ngeldig t/m 08-12-2028');
  });
}
