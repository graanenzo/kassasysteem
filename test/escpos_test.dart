import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:kassasysteem/escpos.dart';
import 'package:kassasysteem/invoice_api.dart';
import 'package:kassasysteem/sales_sync.dart';
import 'package:kassasysteem/models.dart';
import 'package:kassasysteem/settings.dart';

void main() {
  test('ascii transliteration', () {
    expect(EscPosBuilder.ascii('Crème brûlée €'), 'Creme brulee EUR');
  });

  test('receipt builds and ends with cut', () {
    const p = Product(
        plu: 4, name: 'Amandelen bruin', unit: SaleUnit.kg, priceCents: 1700);
    final bytes = buildEscPosReceipt(
      settings: Settings(),
      lines: [CartLine(product: p, unitPriceCents: 425, grams: 250)],
      receiptNo: 1,
      time: DateTime(2026, 11, 13, 12, 0),
    );
    expect(bytes.sublist(bytes.length - 4), [0x1D, 0x56, 0x42, 0x00]);
    expect(String.fromCharCodes(bytes), contains('TOTAAL EUR'));
  });

  test('logo becomes ESC * bit image bands', () {
    final logo = img.Image(width: 100, height: 50);
    img.fill(logo, color: img.ColorRgb8(0, 0, 0));
    final b = EscPosBuilder(33)..image(logo);
    final bytes = b.bytes;
    // capped at 180 dots wide, 45 rows -> 6 bands of ESC * 1
    var bands = 0;
    for (var i = 0; i + 2 < bytes.length; i++) {
      if (bytes[i] == 0x1B && bytes[i + 1] == 0x2A && bytes[i + 2] == 1) bands++;
    }
    expect(bands, 6);
  });

  test('thermal: logo becomes one GS v 0 raster image', () {
    final logo = img.Image(width: 100, height: 50);
    img.fill(logo, color: img.ColorRgb8(0, 0, 0));
    final bytes = (EscPosBuilder(48, thermal: true)..image(logo)).bytes;
    final i = String.fromCharCodes(bytes).indexOf('\x1Dv0');
    expect(i, greaterThan(0));
    // printed pixel for pixel: 100 dots centred in 104 (13 bytes), 50 rows
    expect(bytes.sublist(i + 3, i + 8), [0, 13, 0, 50, 0]);
    expect(bytes.length, i + 8 + 13 * 50);
    final row = bytes.sublist(i + 8, i + 8 + 13);
    expect(row.first, 0x3F);
    expect(row.last, 0xFC);
    expect(row.sublist(1, 12).every((b) => b == 0xFF), isTrue);
  });

  test('thermal: a wide logo is scaled down to 512 dots', () {
    final logo = img.Image(width: 1000, height: 100);
    img.fill(logo, color: img.ColorRgb8(0, 0, 0));
    final bytes = (EscPosBuilder(48, thermal: true)..image(logo)).bytes;
    final i = String.fromCharCodes(bytes).indexOf('\x1Dv0');
    expect(bytes.sublist(i + 3, i + 8), [0, 64, 0, 51, 0]);
    expect(bytes.sublist(i + 8).every((b) => b == 0xFF), isTrue);
  });

  test('thermal: euro sign and accents in PC858', () {
    expect(EscPosBuilder.pc858('€ é ë'), [0xD5, 0x20, 0x82, 0x20, 0x89]);
    final bytes = (EscPosBuilder(48, thermal: true)..text('Crème €')).bytes;
    expect(bytes.sublist(0, 5), [0x1B, 0x40, 0x1B, 0x74, 19]);
    expect(bytes, containsAllInOrder([0x43, 0x72, 0x8A, 0x6D, 0x65, 0x20, 0xD5]));
  });

  test('thermal receipt from settings', () {
    const p = Product(
        plu: 4, name: 'Crème', unit: SaleUnit.piece, priceCents: 100);
    final bytes = buildEscPosReceipt(
      settings: Settings(printerModel: printerThermal, receiptWidth: 48),
      lines: [CartLine(product: p, unitPriceCents: 100)],
      receiptNo: 1,
      time: DateTime(2026, 12, 10, 12, 0),
    );
    expect(bytes.sublist(2, 5), [0x1B, 0x74, 19]);
    expect(bytes, contains(0x8A)); // è
    expect(bytes.sublist(bytes.length - 4), [0x1D, 0x56, 0x42, 0x00]);
  });

  test('printer model survives save/load and old settings stay impact', () {
    final s = Settings(printerModel: printerThermal);
    expect(Settings.fromJson(s.toJson()).thermalPrinter, isTrue);
    expect(Settings.fromJson({}).printerModel, printerImpact);
    expect(defaultReceiptWidth(printerThermal), 48);
  });

  test('address and opening hours: defaults once for old settings', () {
    final old = Settings.fromJson({'address': '', 'footer': 'Bedankt'});
    expect(old.address, defaultShopAddress);
    expect(old.openingHours, defaultOpeningHours);
    final emptied = Settings.fromJson({'address': '', 'openingHours': ''});
    expect(emptied.address, '');
    expect(emptied.openingHours, '');
    final bytes = String.fromCharCodes(buildEscPosReceipt(
      settings: Settings(),
      lines: const [],
      receiptNo: 1,
      time: DateTime(2026, 12, 10),
    ));
    expect(bytes, contains('Oosteinde 7'));
    expect(bytes, contains('di t/m vr 10:00 - 17:00'));
  });

  test('staff discount on receipt and VAT over discounted amount', () {
    const a = Product(
        plu: 1, name: 'Granola', unit: SaleUnit.piece, priceCents: 265);
    const b = Product(
        plu: 2, name: 'Tas', unit: SaleUnit.piece, priceCents: 1000,
        vatPercent: 21);
    final lines = [
      CartLine(product: a, unitPriceCents: 265),
      CartLine(product: b, unitPriceCents: 1000),
    ];
    final t = saleTotals(lines, discountPercent: 10);
    expect(t.subtotal, 1265);
    expect(t.discount, 27 + 100);
    expect(t.total, 1138);
    expect(t.byRate, {9: 238, 21: 900});

    final text = String.fromCharCodes(buildEscPosReceipt(
      settings: Settings(),
      lines: lines,
      receiptNo: 2,
      time: DateTime(2026, 11, 19, 12, 0),
      discountPercent: 10,
    ));
    expect(text, contains('Personeelskorting 10%'));
    expect(text, contains('-1,27'));
    expect(text, contains('11,38'));

    expect(saleTotals(lines).discount, 0);
  });

  test('invoice has number, VAT numbers, VAT per rate and payment text', () {
    const a = Product(
        plu: 1, name: 'Granola', unit: SaleUnit.piece, priceCents: 1090);
    const b = Product(
        plu: 2,
        name: 'Handzeep',
        unit: SaleUnit.piece,
        priceCents: 1210,
        vatPercent: 21);
    final text = String.fromCharCodes(buildEscPosReceipt(
      settings: Settings(),
      lines: [
        CartLine(product: a, unitPriceCents: 1090),
        CartLine(product: b, unitPriceCents: 1210),
      ],
      receiptNo: 12,
      time: DateTime(2026, 11, 23, 10, 0),
      invoice: const InvoiceInfo(
          number: 'K2026-0001',
          customerName: 'Nursia BV',
          customerAddress: 'Scheepstimmermanslaan 5-B\n3016 AC Rotterdam',
          paid: false),
    ));
    expect(text, contains('FACTUUR'));
    expect(text, contains('K2026-0001'));
    expect(text, contains('NL858035091B01'));
    expect(text, contains('Nursia BV'));
    expect(text, contains('Excl. btw 9%'));
    expect(text, contains('10,00')); // 10,90 incl. 9%
    expect(text, contains('Btw 21%'));
    expect(text, contains('2,10')); // 12,10 incl. 21%
    expect(text, contains('o.v.v.'));
    expect(text, contains('binnen 7 dagen'));
  });

  test('lines for the invoice program are excluding VAT', () {
    const a = Product(
        plu: 1, name: 'Granola', unit: SaleUnit.piece, priceCents: 1090);
    const b = Product(
        plu: 4, name: 'Amandelen', unit: SaleUnit.kg, priceCents: 1700);
    final l = invoiceProgramLines([
      CartLine(product: a, unitPriceCents: 1090, quantity: 2),
      CartLine(product: b, unitPriceCents: 425, grams: 250),
    ], 0);
    expect(l[0]['quantity'], 2);
    expect(l[0]['unit_price'], 10.0);
    expect(l[0]['vat_rate'], 0.09);
    expect(l[1]['unit'], 'kg');
    expect(l[1]['quantity'], 0.25);
    expect(l[1]['unit_price'], 15.5963);
  });

  test('sale payload for the database', () {
    const a = Product(
        plu: 917, name: 'Appelsap', unit: SaleUnit.piece, priceCents: 159,
        ean: '8718182795226');
    const b = Product(
        plu: 4, name: 'Amandelen', unit: SaleUnit.kg, priceCents: 1700);
    final id = newSaleId();
    expect(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$').hasMatch(id), isTrue);
    final p = salePayload(
        id: id,
        time: DateTime(2026, 11, 23, 9),
        receiptNo: 7,
        method: 'bon',
        lines: [
          CartLine(product: a, unitPriceCents: 159, quantity: 2),
          CartLine(product: b, unitPriceCents: 265, grams: 156),
        ],
        discountPercent: 0);
    final r = p['regels'] as List;
    expect(r[0]['aantal'], 2);
    expect(r[0]['bedrag'], 3.18);
    expect(r[1]['aantal'], 0.156);
    expect(r[1]['prijs'], 17.0);
    expect(p['totaal'], 5.83);
  });

  test('thermal: print area is fixed to the receipt width (32 = 58 mm)', () {
    final bytes = EscPosBuilder(32, thermal: true).bytes;
    // GS L 0 0, GS W 384 (0x0180)
    expect(bytes.sublist(bytes.length - 8),
        [0x1D, 0x4C, 0, 0, 0x1D, 0x57, 0x80, 0x01]);
  });

  test('thermal: logo is scaled down to the print area', () {
    final logo = img.Image(width: 500, height: 100);
    img.fill(logo, color: img.ColorRgb8(0, 0, 0));
    final bytes = (EscPosBuilder(32, thermal: true)..image(logo)).bytes;
    var i = 0;
    while (!(bytes[i] == 0x1D && bytes[i + 1] == 0x76 && bytes[i + 2] == 0x30)) {
      i++;
    }
    expect(bytes[i + 4] + bytes[i + 5] * 256, 384 ~/ 8); // bytes per row
  });

  test('margin indents left-aligned lines only and skips the fixed print area',
      () {
    final p = EscPosBuilder(32, thermal: true, margin: 8)
      ..text('Links')
      ..align(1)
      ..text('Midden')
      ..align(0)
      ..row('Totaal', '3,40');
    final out = String.fromCharCodes(p.bytes);
    expect(out, contains('        Links\n'));
    expect(out, contains('Midden\n'));
    expect(out, isNot(contains(' Midden')));
    expect(out, contains('        Totaal${' ' * 22}3,40\n'));
    expect(out, isNot(contains('\x1DW'))); // no GS W when margin is used
  });
}
