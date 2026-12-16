/// Customers put on hold ("in de wacht"): their cart is set aside so another
/// customer can be served. Saved on this device, so a reload keeps them.
library;

import 'dart:convert';

import 'models.dart';
import 'storage.dart';
import 'vouchers.dart';

const _file = 'held_sales.json';

class HeldSale {
  final DateTime time;
  final List<CartLine> lines;
  final int discountPercent;

  /// Value of a handed-in gift voucher in cents.
  final int voucherCents;

  /// Scanned gift vouchers handed in by this customer.
  final List<ScannedVoucher> scanned;

  const HeldSale({
    required this.time,
    required this.lines,
    this.discountPercent = 0,
    this.voucherCents = 0,
    this.scanned = const [],
  });

  Map<String, dynamic> toJson() => {
        'time': time.toIso8601String(),
        'discount': discountPercent,
        'voucher': voucherCents,
        'scanned': [for (final v in scanned) v.toJson()],
        'lines': [
          for (final l in lines)
            {
              'product': l.product.toJson(),
              'unit_price': l.unitPriceCents,
              'grams': l.grams,
              'quantity': l.quantity,
            }
        ],
      };

  factory HeldSale.fromJson(Map<String, dynamic> j) => HeldSale(
        time: DateTime.parse(j['time'] as String),
        // Older saves hold true/false (the fixed 10% staff discount).
        discountPercent: j['discount'] == true
            ? 10
            : (j['discount'] is int ? j['discount'] as int : 0),
        voucherCents: (j['voucher'] ?? 0) as int,
        scanned: [
          for (final v in (j['scanned'] ?? []) as List)
            ScannedVoucher.fromJson(Map<String, dynamic>.from(v as Map))
        ],
        lines: [
          for (final l in j['lines'] as List)
            CartLine(
              product: Product.fromJson(
                  Map<String, dynamic>.from((l as Map)['product'] as Map)),
              unitPriceCents: l['unit_price'] as int,
              grams: l['grams'] as int?,
              quantity: l['quantity'] as int,
            )
        ],
      );
}

String encodeHeld(List<HeldSale> list) =>
    jsonEncode([for (final h in list) h.toJson()]);

List<HeldSale> decodeHeld(String? text) {
  if (text == null || text.trim().isEmpty) return [];
  try {
    return [
      for (final e in jsonDecode(text) as List)
        HeldSale.fromJson(Map<String, dynamic>.from(e as Map))
    ];
  } catch (_) {
    return [];
  }
}

Future<List<HeldSale>> loadHeld() async => decodeHeld(await readText(_file));

Future<void> saveHeld(List<HeldSale> list) =>
    writeText(_file, encodeHeld(list));
