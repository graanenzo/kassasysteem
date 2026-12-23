/// The secret key barcode of the till, scanned once per device (the same one
/// as for the gift vouchers). It is never in this code. Requests that book or
/// read shop data send it along, so the database can refuse everyone else.
library;

import 'dart:convert';

import 'storage.dart';

const tillKeyFile = 'voucher_key.json';

/// The key kept on this device, or null when none was scanned yet.
Future<String?> readTillKey() async {
  try {
    final j = jsonDecode(await readText(tillKeyFile) ?? '{}') as Map;
    return j['key'] as String?;
  } catch (_) {
    return null; // Unreadable: scan the key again.
  }
}

/// Headers for a Supabase request, with the key when this device has one.
Map<String, String> tillHeaders(String publishableKey, String? tillKey) => {
      'apikey': publishableKey,
      'Authorization': 'Bearer $publishableKey',
      'Content-Type': 'application/json',
      if (tillKey != null) 'x-kassa-sleutel': tillKey,
    };
