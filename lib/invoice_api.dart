/// Gets the next invoice number from Supabase and stores the invoice there.
/// One counter for all tills (laptop and iPad), so a number is never used
/// twice. Numbers look like K2026-0001.
library;

import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;

import 'models.dart';
import 'receipt.dart' show lineDetail;

const _supabaseUrl = 'https://gxlbqxdloucaisnxmpky.supabase.co';
const _publishableKey = 'sb_publishable_1GtIrj9YZq1nuI206Fztfg_cod8_0e1';

double _eur(int cents) => cents / 100;

/// Registers the invoice and returns its number. Throws with a readable
/// message when Supabase cannot be reached: without a number no invoice.
Future<String> createInvoice({
  required List<CartLine> lines,
  required int discountPercent,
  required int receiptNo,
  required String customerName,
  required String customerAddress,
  required String customerVat,
  required bool paid,
}) async {
  final t = saleTotals(lines, discountPercent: discountPercent);
  final vat = t.vatByRate;
  final ex = exVatByRate(t);
  final body = {
    'p': {
      'kassa': kIsWeb ? 'iPad (web)' : 'laptop',
      'bonnummer': receiptNo,
      'klant_naam': customerName,
      'klant_adres': customerAddress,
      'klant_btw': customerVat,
      'betaald': paid,
      'totaal': _eur(t.total),
      'btw': [
        for (final r in t.byRate.keys)
          {'tarief': r, 'excl': _eur(ex[r]!), 'btw': _eur(vat[r]!), 'incl': _eur(t.byRate[r]!)}
      ],
      'regels': [
        for (final l in lines)
          {
            'plu': l.product.plu,
            'naam': l.product.displayName,
            'aantal': l.quantity,
            'gram': l.grams,
            'detail': lineDetail(l),
            'prijs': _eur(l.unitPriceCents),
            'totaal': _eur(l.totalCents),
            'btw': l.product.vatPercent,
          }
      ],
      if (discountPercent > 0) 'korting_pct': discountPercent,
    }
  };
  final http.Response res;
  try {
    res = await http
        .post(
          Uri.parse('$_supabaseUrl/rest/v1/rpc/kassa_factuur_aanmaken'),
          headers: {
            'apikey': _publishableKey,
            'Authorization': 'Bearer $_publishableKey',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 15));
  } catch (_) {
    throw Exception('Geen verbinding met de database. Zonder internet kan er '
        'geen factuurnummer worden uitgegeven; probeer het opnieuw.');
  }
  if (res.statusCode != 200) {
    var msg = 'status ${res.statusCode}';
    try {
      msg = (jsonDecode(utf8.decode(res.bodyBytes)) as Map)['message']?.toString() ?? msg;
    } catch (_) {}
    throw Exception('Factuurnummer ophalen mislukt: $msg');
  }
  return jsonDecode(utf8.decode(res.bodyBytes)) as String;
}

/// A customer of the invoice program (only id, name and town are shared
/// with the till).
class InvoiceCustomer {
  final String id;
  final String name;
  final String town;
  const InvoiceCustomer(this.id, this.name, this.town);
}

Map<String, String> get _headers => {
      'apikey': _publishableKey,
      'Authorization': 'Bearer $_publishableKey',
      'Content-Type': 'application/json',
    };

Future<http.Response> _rpc(String name, Object body) async {
  final http.Response res;
  try {
    res = await http
        .post(Uri.parse('$_supabaseUrl/rest/v1/rpc/$name'),
            headers: _headers, body: jsonEncode(body))
        .timeout(const Duration(seconds: 15));
  } catch (_) {
    throw Exception('Geen verbinding met de database; probeer het opnieuw.');
  }
  if (res.statusCode != 200) {
    var msg = 'status ${res.statusCode}';
    try {
      msg = (jsonDecode(utf8.decode(res.bodyBytes)) as Map)['message']?.toString() ?? msg;
    } catch (_) {}
    throw Exception(msg);
  }
  return res;
}

/// Customers of the invoice program, for "Naar factuurprogramma".
Future<List<InvoiceCustomer>> fetchInvoiceCustomers() async {
  final res = await _rpc('kassa_factuurklanten', {});
  return [
    for (final m in jsonDecode(utf8.decode(res.bodyBytes)) as List)
      InvoiceCustomer(m['id'] as String, (m['naam'] ?? '') as String,
          (m['plaats'] ?? '') as String)
  ];
}

/// Invoice lines as the invoice program wants them: price per unit
/// excluding VAT, VAT as a fraction (0.09 / 0.21). Weighed products become
/// kilos with a price per kg.
List<Map<String, dynamic>> invoiceProgramLines(
    List<CartLine> lines, int discountPercent) {
  double ex(int cents, int vat, [bool full = false]) {
    final f = full ? 1 : 1 - discountPercent / 100;
    return double.parse((cents / 100 * f / (1 + vat / 100)).toStringAsFixed(4));
  }
  return [
    for (final l in lines)
      if (l.grams != null)
        {
          'description': l.product.displayName,
          'unit': 'kg',
          'quantity': double.parse((l.grams! * l.quantity / 1000).toStringAsFixed(3)),
          'unit_price': ex(l.product.priceCents, l.product.vatPercent),
          'vat_rate': l.product.vatPercent / 100,
        }
      else
        {
          'description': l.product.displayName,
          'unit': null,
          'quantity': l.quantity,
          'unit_price': ex(l.unitPriceCents, l.product.vatPercent,
              hasNoDiscount(l.product)),
          'vat_rate': l.product.vatPercent / 100,
        }
  ];
}

/// A customer who is not yet in the invoice program; created there together
/// with the invoice.
class NewInvoiceCustomer {
  final String name;
  final String address;
  final String town;
  final String email;
  const NewInvoiceCustomer(
      {required this.name, this.address = '', this.town = '', this.email = ''});
}

/// Puts the sale in the "To do" of the invoice program for [customer], or
/// for [newCustomer], who is then added to the invoice program first. The
/// invoice gets its number there, when it is made.
Future<void> sendToInvoiceProgram({
  InvoiceCustomer? customer,
  NewInvoiceCustomer? newCustomer,
  required List<CartLine> lines,
  required int discountPercent,
  required int receiptNo,
  String note = '',
}) async {
  assert((customer == null) != (newCustomer == null));
  final t = saleTotals(lines, discountPercent: discountPercent);
  await _rpc('kassa_factuur_klaarzetten', {
    'p': {
      if (customer != null) 'customer_id': customer.id,
      if (newCustomer != null)
        'nieuwe_klant': {
          'naam': newCustomer.name,
          'adres': newCustomer.address,
          'plaats': newCustomer.town,
          'email': newCustomer.email,
        },
      'kassa': kIsWeb ? 'iPad (web)' : 'laptop',
      'bonnummer': receiptNo,
      'note': note,
      'total_incl': t.total / 100,
      'lines': invoiceProgramLines(lines, discountPercent),
    }
  });
}
