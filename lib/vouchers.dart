/// Gift vouchers with a barcode. The balance lives in the database, so every
/// till sees the same. Only a logged-in member of staff can read or change
/// it; the till logs in once per device with a dashboard account.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;

import 'models.dart';
import 'storage.dart';

const _url = 'https://gxlbqxdloucaisnxmpky.supabase.co';
const _key = 'sb_publishable_1GtIrj9YZq1nuI206Fztfg_cod8_0e1';
const _loginFile = 'voucher_login.json';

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

/// A message for the cashier.
class VoucherException implements Exception {
  final String message;
  VoucherException(this.message);
  @override
  String toString() => message;
}

/// Thrown when this device has to log in (again).
class VoucherLoginNeeded implements Exception {}

class VoucherApi {
  static String? _token;
  static DateTime _tokenUntil = DateTime.fromMillisecondsSinceEpoch(0);

  static Future<http.Response> _post(String path, Map<String, dynamic> body,
      {String? token}) async {
    try {
      return await http
          .post(
            Uri.parse('$_url$path'),
            headers: {
              'apikey': _key,
              if (token != null) 'Authorization': 'Bearer $token',
              'Content-Type': 'application/json',
            },
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 15));
    } catch (_) {
      throw VoucherException('Geen verbinding met de database');
    }
  }

  static Future<void> _keep(http.Response res) async {
    final j = jsonDecode(res.body) as Map<String, dynamic>;
    _token = j['access_token'] as String;
    _tokenUntil = DateTime.now()
        .add(Duration(seconds: ((j['expires_in'] ?? 3600) as int) - 60));
    // Only the refresh token is stored, never the password.
    await writeText(
        _loginFile, jsonEncode({'refresh_token': j['refresh_token']}));
  }

  /// Logs in with the user name (or e-mail address) of the dashboard.
  static Future<void> login(String user, String password) async {
    final u = user.trim().toLowerCase();
    final res = await _post('/auth/v1/token?grant_type=password', {
      'email': u.contains('@') ? u : 'medewerker+$u@graanenzo.nl',
      'password': password,
    });
    if (res.statusCode != 200) {
      throw VoucherException('Inlognaam of wachtwoord klopt niet');
    }
    await _keep(res);
  }

  static Future<String> _accessToken() async {
    if (_token != null && DateTime.now().isBefore(_tokenUntil)) return _token!;
    final text = await readText(_loginFile);
    String? refresh;
    try {
      refresh = (jsonDecode(text ?? '{}') as Map)['refresh_token'] as String?;
    } catch (_) {
      refresh = null;
    }
    if (refresh == null) throw VoucherLoginNeeded();
    final res = await _post(
        '/auth/v1/token?grant_type=refresh_token', {'refresh_token': refresh});
    if (res.statusCode == 400 || res.statusCode == 401) {
      throw VoucherLoginNeeded();
    }
    if (res.statusCode != 200) {
      throw VoucherException('Database niet bereikbaar (${res.statusCode})');
    }
    await _keep(res);
    return _token!;
  }

  static Future<dynamic> _rpc(String name, Map<String, dynamic> body) async {
    final token = await _accessToken();
    final res = await _post('/rest/v1/rpc/$name', body, token: token);
    if (res.statusCode == 401) {
      _token = null;
      throw VoucherLoginNeeded();
    }
    final text = utf8.decode(res.bodyBytes);
    if (res.statusCode != 200) {
      String? message;
      try {
        message = (jsonDecode(text) as Map)['message'] as String?;
      } catch (_) {
        message = null;
      }
      throw VoucherException(message ?? 'Mislukt (${res.statusCode})');
    }
    return jsonDecode(text);
  }

  static Future<VoucherStatus> status(String code) async {
    final j = await _rpc('cadeaubon_status', {'p_code': code})
        as Map<String, dynamic>;
    final until = j['geldig_tot'] as String?;
    return VoucherStatus(j['status'] as String, (j['saldo_cent'] ?? 0) as int,
        until == null ? null : DateTime.parse(until));
  }

  /// Activates the [bought] vouchers and takes the amounts off the
  /// [redeemed] ones, all or nothing.
  static Future<List<VoucherResult>> book({
    required String saleId,
    required Map<String, int> bought,
    required Map<String, int> redeemed,
  }) async {
    List<Map<String, dynamic>> list(Map<String, int> m) => [
          for (final e in m.entries) {'code': e.key, 'bedrag_cent': e.value}
        ];
    final j = await _rpc('cadeaubon_boeken', {
      'p': {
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
