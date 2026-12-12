/// Prints receipts directly on an Epson network receipt printer (ESC/POS,
/// raw TCP port 9100). Supports the Epson TM-U220 (impact, 76 mm paper)
/// and the TM-m30III (thermal, 80 mm paper); works on most Epson TM printers.
library;

import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:image/image.dart' as img;

import 'models.dart';
import 'storage.dart';
import 'receipt.dart' show formatDate, formatDateTime, lineDetail;
import 'settings.dart';

export 'printer_transport.dart' show sendToNetworkPrinter, openPrinterPage;

const _esc = 0x1B;
const _gs = 0x1D;

class EscPosBuilder {
  final int width;

  /// Thermal printer (TM-m30III): raster logo at full resolution and text
  /// in code page PC858, which has the euro sign and accented letters.
  final bool thermal;

  /// Spaces printed in front of every left-aligned line. The printer
  /// prints on the full 80 mm area, centred on the paper, so on narrower
  /// paper both sides stick out: a margin of 8 with 32 characters per
  /// line brings the text back onto 58 mm paper.
  final int margin;
  final _bytes = <int>[];
  int _align = 0;

  /// Width of the print area in dots (thermal only). Font A is 12 dots per
  /// character, so 32 characters = 384 dots = 58 mm paper and 48 characters
  /// = 576 dots = 80 mm paper.
  int get printDots => (width * 12).clamp(96, 576);

  EscPosBuilder(this.width, {this.thermal = false, this.margin = 0}) {
    _bytes.addAll([_esc, 0x40]); // initialize
    if (thermal) {
      _bytes.addAll([_esc, 0x74, 19]); // code page PC858
      if (margin == 0) {
        // Fix the print area ourselves, so text and logo fit the paper even
        // when the printer's own paper width setting does not match:
        // GS L = left margin 0, GS W = print area width.
        final d = printDots;
        _bytes.addAll([_gs, 0x4C, 0, 0, _gs, 0x57, d & 0xFF, d >> 8]);
      }
    }
  }

  /// Unicode -> PC858 for the characters that occur on receipts.
  static const _pc858 = {
    'Ç': 0x80, 'ü': 0x81, 'é': 0x82, 'â': 0x83, 'ä': 0x84, 'à': 0x85,
    'å': 0x86, 'ç': 0x87, 'ê': 0x88, 'ë': 0x89, 'è': 0x8A, 'ï': 0x8B,
    'î': 0x8C, 'ì': 0x8D, 'Ä': 0x8E, 'Å': 0x8F, 'É': 0x90, 'ô': 0x93,
    'ö': 0x94, 'ò': 0x95, 'û': 0x96, 'ù': 0x97, 'Ö': 0x99, 'Ü': 0x9A,
    'á': 0xA0, 'í': 0xA1, 'ó': 0xA2, 'ú': 0xA3, 'ñ': 0xA4, 'Ñ': 0xA5,
    'Á': 0xB5, 'Â': 0xB6, 'À': 0xB7, 'ã': 0xC6, 'Ã': 0xC7, '€': 0xD5,
    'Ê': 0xD2, 'Ë': 0xD3, 'È': 0xD4, 'Í': 0xD6, 'Î': 0xD7, 'Ï': 0xD8,
    'Ó': 0xE0, 'ß': 0xE1, 'Ô': 0xE2, 'Ò': 0xE3, 'õ': 0xE4, 'Õ': 0xE5,
    'Ú': 0xE9, 'Û': 0xEA, 'Ù': 0xEB,
  };

  /// Encodes [s] for a thermal printer in PC858; characters it does not
  /// have fall back to the ASCII transliteration.
  static List<int> pc858(String s) {
    final out = <int>[];
    for (final ch in s.split('')) {
      final c = _pc858[ch];
      if (c != null) {
        out.add(c);
      } else {
        out.addAll(ascii(ch).codeUnits);
      }
    }
    return out;
  }

  /// Impact printers have no reliable accented characters / euro sign
  /// across code pages, so text is reduced to plain ASCII.
  static String ascii(String s) {
    const map = {
      'à': 'a', 'á': 'a', 'â': 'a', 'ä': 'a', 'ã': 'a', 'å': 'a',
      'è': 'e', 'é': 'e', 'ê': 'e', 'ë': 'e',
      'ì': 'i', 'í': 'i', 'î': 'i', 'ï': 'i',
      'ò': 'o', 'ó': 'o', 'ô': 'o', 'ö': 'o', 'õ': 'o',
      'ù': 'u', 'ú': 'u', 'û': 'u', 'ü': 'u',
      'ç': 'c', 'ñ': 'n', 'ß': 'ss',
      'À': 'A', 'Á': 'A', 'Ä': 'A', 'È': 'E', 'É': 'E', 'Ë': 'E',
      'Ï': 'I', 'Ö': 'O', 'Ü': 'U', 'Ç': 'C', 'Ñ': 'N',
      '€': 'EUR', '‘': "'", '’': "'", '“': '"', '”': '"', '–': '-', '—': '-',
    };
    final b = StringBuffer();
    for (final ch in s.split('')) {
      final r = map[ch];
      if (r != null) {
        b.write(r);
      } else if (ch.codeUnitAt(0) < 128) {
        b.write(ch);
      } else {
        b.write('?');
      }
    }
    return b.toString();
  }

  void _write(String s) =>
      _bytes.addAll(thermal ? pc858(s) : ascii(s).codeUnits);

  void align(int a) {
    _align = a;
    _bytes.addAll([_esc, 0x61, a]); // 0 left, 1 center
  }

  String get _indent => _align == 0 ? ' ' * margin : '';
  void bold(bool on) => _bytes.addAll([_esc, 0x45, on ? 1 : 0]);
  void doubleHeight(bool on) => _bytes.addAll([_esc, 0x21, on ? 0x10 : 0x00]);

  void text(String s) {
    for (final line in _wrap(s)) {
      _write(_indent + line);
      _bytes.add(0x0A);
    }
  }

  void row(String left, String right) {
    final space = width - right.length - 1;
    final lines = _wrap(left, space);
    for (var i = 0; i < lines.length; i++) {
      if (i == lines.length - 1) {
        _write(_indent + lines[i].padRight(space + 1) + right);
      } else {
        _write(_indent + lines[i]);
      }
      _bytes.add(0x0A);
    }
  }

  /// Prints [src] as an 8-dot double-density bit image (ESC *), which
  /// 9-pin impact printers like the TM-U220 support. Double density has
  /// twice the horizontal resolution, so the image is squashed vertically
  /// by half to keep its proportions.
  void image(img.Image src, {int maxDots = 180}) {
    if (thermal) return _raster(src);
    final w = (src.width * 2).clamp(8, maxDots);
    final rows = (src.height * w / src.width / 2).round().clamp(1, 400);
    final r = img.copyResize(src,
        width: w, height: rows, interpolation: img.Interpolation.average);

    bool dark(int x, int y) {
      final p = r.getPixel(x, y);
      final lum =
          0.299 * p.rNormalized + 0.587 * p.gNormalized + 0.114 * p.bNormalized;
      // Anything clearly darker than white prints, so coloured parts of a
      // logo (like a yellow '&') are not lost.
      return p.aNormalized > 0.5 && lum < 0.8;
    }

    _bytes.addAll([_esc, 0x33, 16]); // line spacing = one 8-dot band
    for (var y = 0; y < rows; y += 8) {
      _bytes.addAll([_esc, 0x2A, 1, w & 0xFF, w >> 8]);
      for (var x = 0; x < w; x++) {
        var b = 0;
        for (var bit = 0; bit < 8; bit++) {
          final yy = y + bit;
          if (yy < rows && dark(x, yy)) b |= 0x80 >> bit;
        }
        _bytes.add(b);
      }
      _bytes.add(0x0A);
    }
    _bytes.addAll([_esc, 0x32]); // default line spacing
  }

  /// Prints [src] as a raster image (GS v 0) at the thermal printer's
  /// 203 dpi. A logo up to [maxDots] wide is printed pixel for pixel
  /// (sharpest); a larger one is scaled down by area coverage, so edges
  /// stay crisp. 80 mm paper is 576 dots wide.
  void _raster(img.Image src, {int maxDots = 512}) {
    if (maxDots > printDots) maxDots = printDots; // never wider than paper
    final sw = src.width, sh = src.height;
    // Ink first (anything clearly darker than white, so coloured parts of
    // the logo like a yellow '&' print), then scale the ink mask.
    final ink = List<bool>.filled(sw * sh, false);
    for (var y = 0; y < sh; y++) {
      for (var x = 0; x < sw; x++) {
        final p = src.getPixel(x, y);
        final lum = 0.299 * p.rNormalized +
            0.587 * p.gNormalized +
            0.114 * p.bNormalized;
        ink[y * sw + x] = p.aNormalized > 0.5 && lum < 0.8;
      }
    }
    final w0 = sw.clamp(1, maxDots);
    final h = sw <= maxDots ? sh : (sh * w0 / sw).round().clamp(1, 1200);
    bool dark(int x, int y) {
      if (sw <= maxDots) return ink[y * sw + x];
      final x0 = x * sw ~/ w0, x1 = ((x + 1) * sw ~/ w0).clamp(x0 + 1, sw);
      final y0 = y * sh ~/ h, y1 = ((y + 1) * sh ~/ h).clamp(y0 + 1, sh);
      var n = 0;
      for (var yy = y0; yy < y1; yy++) {
        for (var xx = x0; xx < x1; xx++) {
          if (ink[yy * sw + xx]) n++;
        }
      }
      return n * 2 >= (x1 - x0) * (y1 - y0);
    }

    final w = (w0 + 7) ~/ 8 * 8; // whole bytes per row
    final left = (w - w0) ~/ 2;
    final bytesPerRow = w ~/ 8;
    _bytes.addAll([
      _gs, 0x76, 0x30, 0, //
      bytesPerRow & 0xFF, bytesPerRow >> 8, h & 0xFF, h >> 8,
    ]);
    for (var y = 0; y < h; y++) {
      for (var xb = 0; xb < bytesPerRow; xb++) {
        var b = 0;
        for (var bit = 0; bit < 8; bit++) {
          final x = xb * 8 + bit - left;
          if (x >= 0 && x < w0 && dark(x, y)) b |= 0x80 >> bit;
        }
        _bytes.add(b);
      }
    }
  }

  void divider() => text('-' * width);
  void feed(int lines) => _bytes.addAll([_esc, 0x64, lines]);

  /// Feeds paper to the cutter and cuts (ignored without autocutter).
  void cut() => _bytes.addAll([_gs, 0x56, 0x42, 0x00]);

  List<String> _wrap(String s, [int? w]) {
    final max = w ?? width;
    final out = <String>[];
    for (final para in s.split('\n')) {
      var line = '';
      for (final word in para.split(' ')) {
        if (word.isEmpty) continue;
        if (line.isEmpty) {
          line = word;
        } else if (line.length + 1 + word.length <= max) {
          line = '$line $word';
        } else {
          out.add(line);
          line = word;
        }
        while (line.length > max) {
          out.add(line.substring(0, max));
          line = line.substring(max);
        }
      }
      out.add(line);
    }
    return out;
  }

  List<int> get bytes => _bytes;
}

List<int> buildEscPosReceipt({
  required Settings settings,
  required List<CartLine> lines,
  required int receiptNo,
  required DateTime time,
  img.Image? logo,
  int discountPercent = 0,
  int voucherCents = 0,
  List<String> voucherNotes = const [],
  InvoiceInfo? invoice,
}) {
  final p = EscPosBuilder(settings.receiptWidth,
      thermal: settings.thermalPrinter, margin: settings.receiptMargin);
  final t = saleTotals(lines, discountPercent: discountPercent);

  p.align(1);
  if (logo != null) {
    p.image(logo);
    p.feed(1); // space between logo and date
  }
  if (invoice != null) {
    p.bold(true);
    p.doubleHeight(true);
    p.text('FACTUUR');
    p.doubleHeight(false);
    p.bold(false);
    p.align(0);
    p.divider();
    p.text(settings.invoiceName.trim());
    if (settings.invoiceAddress.trim().isNotEmpty) {
      p.text(settings.invoiceAddress.trim());
    }
    if (settings.vatNumber.trim().isNotEmpty) p.row('BTW', settings.vatNumber.trim());
    if (settings.kvkNumber.trim().isNotEmpty) p.row('KVK', settings.kvkNumber.trim());
    if (settings.iban.trim().isNotEmpty) p.row('Bank', settings.iban.trim());
    p.divider();
    p.bold(true);
    p.row('Factuurnummer', invoice.number);
    p.bold(false);
    p.row('Factuurdatum', formatDate(time));
    p.row('Leverdatum', formatDate(time));
    p.row('Bon', '$receiptNo');
    p.divider();
    p.bold(true);
    p.text('Aan:');
    p.bold(false);
    p.text(invoice.customerName.trim());
    if (invoice.customerAddress.trim().isNotEmpty) {
      p.text(invoice.customerAddress.trim());
    }
    if (invoice.customerVat.trim().isNotEmpty) {
      p.row('BTW', invoice.customerVat.trim());
    }
  } else {
    if (settings.address.trim().isNotEmpty) p.text(settings.address.trim());
    p.text(formatDateTime(time));
    p.align(0);
  }
  p.divider();
  for (final l in lines) {
    p.text(l.product.displayName);
    final detail = invoice != null
        ? '  ${lineDetail(l)} (${l.product.vatPercent}%)'
        : '  ${lineDetail(l)}';
    p.row(detail, money(l.totalCents));
  }
  p.divider();
  if (t.discount > 0) {
    p.row('Subtotaal', money(t.subtotal));
    p.row('Personeelskorting ${t.discountPercent}%', money(-t.discount));
  }
  if (invoice != null) {
    // A full invoice shows the amount excluding VAT and the VAT per rate.
    final ex = exVatByRate(t);
    final vat = t.vatByRate;
    final rates = t.byRate.keys.toList()..sort();
    for (final r in rates) {
      p.row('Excl. btw $r%', money(ex[r]!));
    }
    for (final r in rates) {
      p.row('Btw $r%', money(vat[r]!));
    }
  }
  p.bold(true);
  p.doubleHeight(true);
  p.row('TOTAAL EUR', money(t.total));
  p.doubleHeight(false);
  p.bold(false);
  if (voucherCents > 0) {
    p.row('Cadeaubon', money(-voucherCents));
    p.bold(true);
    p.row('Te betalen', money(t.total - voucherCents));
    p.bold(false);
  }
  for (final note in voucherNotes) {
    for (final line in note.split('\n')) {
      p.text(line);
    }
  }
  p.divider();

  if (invoice == null) {
    for (final e in t.vatByRate.entries) {
      p.row('Waarvan btw ${e.key}%', money(e.value));
    }
  } else if (invoice.paid) {
    p.text('Voldaan op ${formatDate(time)}.');
  } else {
    p.text('Wij verzoeken u het bedrag van EUR ${money(t.total)} binnen '
        '${settings.paymentDays} dagen over te maken op '
        '${settings.iban.trim()} t.n.v. ${settings.invoiceName.trim()}, '
        'o.v.v. ${invoice.number}.');
  }
  if (settings.openingHours.trim().isNotEmpty) {
    p.feed(1);
    p.align(1);
    p.text(settings.openingHours.trim());
    p.align(0);
  }
  if (settings.footer.trim().isNotEmpty) {
    p.feed(1);
    p.align(1);
    p.text(settings.footer.trim());
    p.align(0);
  }
  p.cut(); // GS V 66 already feeds the last line past the cutter
  return p.bytes;
}

List<int> buildEscPosTest(Settings settings, {img.Image? logo}) {
  final p = EscPosBuilder(settings.receiptWidth,
      thermal: settings.thermalPrinter, margin: settings.receiptMargin);
  p.align(1);
  if (logo != null) p.image(logo);
  p.bold(true);
  p.text('TESTBON');
  p.bold(false);
  p.align(0);
  p.text('1234567890' * 10);
  p.text('^ ${settings.receiptWidth} tekens per regel ingesteld');
  p.row('Links', 'rechts');
  p.cut();
  return p.bytes;
}

/// The receipt logo: a logo chosen in the settings (logo.png in the app
/// folder), otherwise the built-in Graan & Zo logo.
Future<img.Image?> loadLogo() async {
  final own = await readBytes('logo.png');
  if (own != null) return img.decodeImage(own);
  try {
    final data = await rootBundle.load('assets/logo.png');
    return img.decodeImage(data.buffer.asUint8List());
  } catch (_) {
    return null;
  }
}

/// Saves a chosen image as the receipt logo. Returns false if the file
/// is not a readable image.
Future<bool> saveLogo(Uint8List bytes) async {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) return false;
  await writeBytes('logo.png', img.encodePng(decoded));
  return true;
}

Future<void> removeLogo() async {
  await deleteStored('logo.png');
}
