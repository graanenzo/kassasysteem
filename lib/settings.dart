/// Shop settings (receipt header/footer, printer) and the sales log.
library;

import 'dart:convert';

import 'models.dart';
import 'storage.dart';

/// Address of the shop's Epson receipt printer, used when none is set.
const defaultPrinterIp = '192.168.15.82';

/// Shop address and opening hours, filled in once for settings saved
/// before these defaults existed.
const defaultShopAddress = 'Oosteinde 7\n2969 AS Oud-Alblas';
const defaultOpeningHours =
    'Openingstijden\ndi t/m vr 10:00 - 17:00\nza 9:00 - 17:00';

/// Standaard wachttijd voor het pauzescherm (vergeten af te rekenen).
const defaultPauseSeconds = 20;

const printerImpact = 'tm-u220';
const printerThermal = 'tm-m30iii';

/// Default characters per line: 76 mm impact paper vs 80 mm thermal paper.
int defaultReceiptWidth(String model) => model == printerThermal ? 48 : 33;

class Settings {
  String shopName;
  String address; // multiple lines allowed

  /// Printed at the bottom of the receipt, above the footer text.
  String openingHours;
  String footer;
  String? printerUrl;
  String? printerName;

  /// IP address of an Epson network receipt printer (ESC/POS). When set,
  /// receipts go straight to this printer instead of via Windows printing.
  String printerIp;

  /// Characters per line on the receipt printer.
  int receiptWidth;

  /// Spaces in front of every left-aligned receipt line (see EscPosBuilder).
  int receiptMargin;

  /// Receipt printer type: [printerImpact] (TM-U220, ASCII only, coarse
  /// logo) or [printerThermal] (TM-m30III: sharp logo, euro sign and
  /// accented letters).
  String printerModel;
  bool get thermalPrinter => printerModel == printerThermal;
  int nextReceiptNo;

  // Printed on an invoice (factuur) from the receipt printer.
  String invoiceName;
  String invoiceAddress;
  String vatNumber;
  String kvkNumber;
  String iban;
  int paymentDays;

  /// Seconds without activity (with products in the cart) before the till
  /// asks whether the customer has paid. 0 = off.
  int pauseSeconds;

  Settings({
    this.shopName = 'Mijn Winkel',
    this.address = defaultShopAddress,
    this.openingHours = defaultOpeningHours,
    this.footer = 'Bedankt voor uw bezoek!',
    this.printerUrl,
    this.printerName,
    this.printerIp = defaultPrinterIp,
    this.receiptWidth = 33,
    this.receiptMargin = 0,
    this.printerModel = printerImpact,
    this.nextReceiptNo = 1,
    this.invoiceName = 'Graan & Zo B.V.',
    this.invoiceAddress = 'Oosteinde 7\n2969 AS Oud-Alblas',
    this.vatNumber = 'NL858035091B01',
    this.kvkNumber = '69843090',
    this.iban = 'NL83RABO0324067704',
    this.paymentDays = 7,
    this.pauseSeconds = defaultPauseSeconds,
  });

  Map<String, dynamic> toJson() => {
        'shopName': shopName,
        'address': address,
        'footer': footer,
        'printerUrl': printerUrl,
        'printerName': printerName,
        'printerIp': printerIp,
        'receiptWidth': receiptWidth,
        'receiptMargin': receiptMargin,
        'printerModel': printerModel,
        'openingHours': openingHours,
        'nextReceiptNo': nextReceiptNo,
        'invoiceName': invoiceName,
        'invoiceAddress': invoiceAddress,
        'vatNumber': vatNumber,
        'kvkNumber': kvkNumber,
        'iban': iban,
        'paymentDays': paymentDays,
        'pauseSeconds': pauseSeconds,
      };

  factory Settings.fromJson(Map<String, dynamic> j) => Settings(
        shopName: (j['shopName'] ?? 'Mijn Winkel') as String,
        // Settings saved before opening hours existed get the shop's
        // address and hours once; after that an emptied field stays empty.
        address: !j.containsKey('openingHours') &&
                ((j['address'] as String?) ?? '').trim().isEmpty
            ? defaultShopAddress
            : (j['address'] ?? '') as String,
        openingHours: j.containsKey('openingHours')
            ? (j['openingHours'] ?? '') as String
            : defaultOpeningHours,
        footer: (j['footer'] ?? '') as String,
        printerUrl: j['printerUrl'] as String?,
        printerName: j['printerName'] as String?,
        printerIp: ((j['printerIp'] as String?)?.trim().isNotEmpty ?? false)
            ? j['printerIp'] as String
            : defaultPrinterIp,
        receiptWidth: (j['receiptWidth'] ?? 33) as int,
        receiptMargin: (j['receiptMargin'] ?? 0) as int,
        printerModel: (j['printerModel'] ?? printerImpact) as String,
        nextReceiptNo: (j['nextReceiptNo'] ?? 1) as int,
        invoiceName: (j['invoiceName'] ?? 'Graan & Zo B.V.') as String,
        invoiceAddress:
            (j['invoiceAddress'] ?? 'Oosteinde 7\n2969 AS Oud-Alblas') as String,
        vatNumber: (j['vatNumber'] ?? 'NL858035091B01') as String,
        kvkNumber: (j['kvkNumber'] ?? '69843090') as String,
        iban: (j['iban'] ?? 'NL83RABO0324067704') as String,
        paymentDays: (j['paymentDays'] ?? 7) as int,
        pauseSeconds: (j['pauseSeconds'] ?? defaultPauseSeconds) as int,
      );

  static Future<Settings> load() async {
    final text = await readText('settings.json');
    if (text == null) return Settings();
    return Settings.fromJson(jsonDecode(text) as Map<String, dynamic>);
  }

  Future<void> save() async {
    await writeText('settings.json', jsonEncode(toJson()));
  }
}

/// Append-only log of completed sales (one JSON object per line).
class SalesLog {
  static Future<void> append({
    required int receiptNo,
    required DateTime time,
    required String method,
    required List<CartLine> lines,
    int discountPercent = 0,
    int voucherCents = 0,
    String? invoiceNumber,
  }) async {
    final t = saleTotals(lines, discountPercent: discountPercent);
    final entry = {
      'no': receiptNo,
      'time': time.toIso8601String(),
      'method': method,
      if (invoiceNumber != null) 'invoice': invoiceNumber,
      'total': t.total,
      if (voucherCents > 0) 'voucher': voucherCents,
      if (t.discount > 0) ...{
        'subtotal': t.subtotal,
        'discount': t.discount,
        'discount_percent': t.discountPercent,
      },
      'lines': [
        for (final l in lines)
          {
            'plu': l.product.plu,
            'name': l.product.displayName,
            'qty': l.quantity,
            'grams': l.grams,
            'total': l.totalCents,
          }
      ],
    };
    await appendText('sales.jsonl', '${jsonEncode(entry)}\n');
  }

  /// Marks the sale with [receiptNo] as reopened: it stays in the log for
  /// reference but no longer counts. The corrected sale is logged again
  /// with a new receipt number when it is paid.
  static Future<void> markReopened(int receiptNo) async {
    final text = await readText('sales.jsonl');
    if (text == null) return;
    final lines = const LineSplitter().convert(text);
    // The most recent entry with this number is the one to reopen.
    for (var i = lines.length - 1; i >= 0; i--) {
      if (lines[i].trim().isEmpty) continue;
      final j = jsonDecode(lines[i]) as Map<String, dynamic>;
      if (j['no'] == receiptNo && j['reopened'] != true) {
        j['reopened'] = true;
        j['reopened_at'] = DateTime.now().toIso8601String();
        lines[i] = jsonEncode(j);
        break;
      }
    }
    await writeText('sales.jsonl',
        lines.where((l) => l.trim().isNotEmpty).map((l) => '$l\n').join());
  }

  static Future<int> todayTotal() async {
    final text = await readText('sales.jsonl');
    if (text == null) return 0;
    final now = DateTime.now();
    var sum = 0;
    for (final line in const LineSplitter().convert(text)) {
      if (line.trim().isEmpty) continue;
      final j = jsonDecode(line) as Map<String, dynamic>;
      if (j['reopened'] == true) continue;
      final t = DateTime.parse(j['time'] as String);
      if (t.year == now.year && t.month == now.month && t.day == now.day) {
        sum += j['total'] as int;
      }
    }
    return sum;
  }
}
