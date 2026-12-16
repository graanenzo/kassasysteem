/// Gift vouchers with a barcode. The balance lives in the database, so every
/// till sees the same. A till may only read or change it with the secret key
/// barcode, scanned once per device. The key is never in this code.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;

import 'models.dart';
import 'storage.dart';

const _url = 'https://gxlbqxdloucaisnxmpky.supabase.co';
const _key = 'sb_publishable_1GtIrj9YZq1nuI206Fztfg_cod8_0e1';
const _keyFile = 'voucher_key.json';

/// The key barcode: 20 digits starting with 98.
bool isKeyCode(String code) => RegExp(r'^98\d{18}$').hasMatch(code);

/// Voucher barcodes: 13 digits, starting with 99, with an EAN-13 check digit.
bool isVoucherCode(String code) {
  if (!RegExp(r'^99\d{11}$').hasMatch(code)) return false;
  var sum = 0;
  for (var i = 0; i < 12; i++) {
    sum += int.parse(code[i]) * (i.isEven ? 1 : 3);
  }
  return (10 - sum % 10) % 10 == int.parse(code[12]);
}

/// The last four digits, as shown on screen and receipt.
String shortCode(String code) =>
    code.length > 4 ? code.substring(code.length - 4) : code;

/// A scanned voucher that the customer hands in.
class ScannedVoucher {
  final String code;

  /// Balance when it was scanned, in cents.
  final int balanceCents;

  const ScannedVoucher(this.code, this.balanceCents);

  Map<String, dynamic> toJson() => {'code': code, 'balance': balanceCents};

  factory ScannedVoucher.fromJson(Map<String, dynamic> j) =>
      ScannedVoucher(j['code'] as String, j['balance'] as int);
}

/// How much of each balance is used to pay [dueCents], in the given order.
List<int> allocateVouchers(List<int> balances, int dueCents) {
  var left = dueCents < 0 ? 0 : dueCents;
  return [
    for (final b in balances)
      () {
        final used = voucherUsed(b, left);
        left -= used;
        return used;
      }()
  ];
}

class VoucherStatus {
  /// 'nieuw' (not sold yet), 'actief', 'leeg' or 'verlopen'.
  final String status;
  final int balanceCents;
  final DateTime? validUntil;

  const VoucherStatus(this.status, this.balanceCents, this.validUntil);
}

/// Balance of a voucher after a sale, for the receipt.
class VoucherResult {
  final String code;
  final int balanceCents;
  final DateTime validUntil;

  const VoucherResult(this.code, this.balanceCents, this.validUntil);

  factory VoucherResult.fromJson(Map<String, dynamic> j) => VoucherResult(
      j['code'] as String,
      j['saldo_cent'] as int,
      DateTime.parse(j['geldig_tot'] as String));

  /// Line on the receipt. No euro sign: the PDF font cannot print it.
  String get receiptLine {
    String two(int n) => n.toString().padLeft(2, '0');
    return 'Bon ..${shortCode(code)}: saldo ${money(balanceCents)}\n'
        'geldig t/m ${two(validUntil.day)}-${two(validUntil.month)}-'
        '${validUntil.year}';
  }
}

/// Date as dd-mm-yyyy.
String shortDate(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-${d.year}';

/// One issued voucher in the overview.
class IssuedVoucher {
  final String number; // last four digits
  final String name;
  final int amountCents;
  final int balanceCents;
  final DateTime issued;
  final DateTime validUntil;
  final DateTime? lastUsed;

  IssuedVoucher.fromJson(Map<String, dynamic> j)
      : number = j['nummer'] as String,
        name = (j['naam'] ?? '') as String,
        amountCents = j['bedrag_cent'] as int,
        balanceCents = j['saldo_cent'] as int,
        issued = DateTime.parse(j['uitgegeven'] as String),
        validUntil = DateTime.parse(j['geldig_tot'] as String),
        lastUsed = j['laatst_gebruikt'] == null
            ? null
            : DateTime.parse(j['laatst_gebruikt'] as String);

  bool expired(DateTime now) =>
      validUntil.isBefore(DateTime(now.year, now.month, now.day));

  /// 'Verlopen', 'Op', 'Deels gebruikt' or 'Actief'.
  String status(DateTime now) {
    if (balanceCents <= 0) return 'Op';
    if (expired(now)) return 'Verlopen';
    return balanceCents < amountCents ? 'Deels gebruikt' : 'Actief';
  }
}

/// A message for the cashier.
class VoucherException implements Exception {
  final String message;
  VoucherException(this.message);
  @override
  String toString() => message;
}

/// Thrown when this device has no valid key barcode (yet).
class VoucherKeyNeeded implements Exception {}

class VoucherApi {
  /// The key barcode kept on this device; throws [VoucherKeyNeeded] without.
  static Future<String> storedKey() => _storedKey();

  static Future<String> _storedKey() async {
    try {
      final j = jsonDecode(await readText(_keyFile) ?? '{}') as Map;
      final key = j['key'] as String?;
      if (key != null) return key;
    } catch (_) {
      // Unreadable: scan the key again.
    }
    throw VoucherKeyNeeded();
  }

  static Future<dynamic> _rpc(String name, Map<String, dynamic> body) async {
    http.Response res;
    try {
      res = await http
          .post(
            Uri.parse('$_url/rest/v1/rpc/$name'),
            headers: {
              'apikey': _key,
              'Authorization': 'Bearer $_key',
              'Content-Type': 'application/json',
            },
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 15));
    } catch (_) {
      throw VoucherException('Geen verbinding met de database');
    }
    final text = utf8.decode(res.bodyBytes);
    if (res.statusCode != 200) {
      String? message;
      try {
        message = (jsonDecode(text) as Map)['message'] as String?;
      } catch (_) {
        message = null;
      }
      if (message == 'GEEN_TOEGANG') throw VoucherKeyNeeded();
      throw VoucherException(message ?? 'Mislukt (${res.statusCode})');
    }
    return jsonDecode(text);
  }

  /// Checks the scanned key barcode and keeps it on this device.
  static Future<void> saveKey(String key) async {
    try {
      await _rpc('cadeaubon_status', {'p_code': '', 'p_sleutel': key});
    } on VoucherKeyNeeded {
      throw VoucherException('Deze sleutelbarcode is niet (meer) geldig');
    }
    await writeText(_keyFile, jsonEncode({'key': key}));
  }

  static Future<VoucherStatus> status(String code) async {
    final j = await _rpc('cadeaubon_status',
            {'p_code': code, 'p_sleutel': await _storedKey()})
        as Map<String, dynamic>;
    final until = j['geldig_tot'] as String?;
    return VoucherStatus(j['status'] as String, (j['saldo_cent'] ?? 0) as int,
        until == null ? null : DateTime.parse(until));
  }

  /// All issued vouchers, newest first.
  static Future<List<IssuedVoucher>> overview() async {
    final j = await _rpc(
        'cadeaubon_overzicht', {'p_sleutel': await _storedKey()}) as List;
    return [
      for (final e in j)
        IssuedVoucher.fromJson(Map<String, dynamic>.from(e as Map))
    ];
  }

  /// Activates the [bought] vouchers and takes the amounts off the
  /// [redeemed] ones, all or nothing.
  static Future<List<VoucherResult>> book({
    required String saleId,
    required Map<String, int> bought,
    required Map<String, int> redeemed,
    Map<String, String> names = const {},
  }) async {
    List<Map<String, dynamic>> list(Map<String, int> m) => [
          for (final e in m.entries)
            {
              'code': e.key,
              'bedrag_cent': e.value,
              if (names[e.key] != null) 'naam': names[e.key],
            }
        ];
    final key = await _storedKey();
    final j = await _rpc('cadeaubon_boeken', {
      'p': {
        'sleutel': key,
        'verkoop_id': saleId,
        'kopen': list(bought),
        'inleveren': list(redeemed),
      }
    }) as List;
    return [
      for (final e in j)
        VoucherResult.fromJson(Map<String, dynamic>.from(e as Map))
    ];
  }
}
