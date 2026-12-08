/// Products without a barcode: a button for the sourdough bread and a menu
/// with pastry (gebak). The pastry list is saved on this device and can be
/// changed at the till.
library;

import 'dart:convert';

import 'models.dart';
import 'storage.dart';

const _file = 'shortcuts.json';

class Shortcut {
  final String name;
  final int priceCents;

  const Shortcut(this.name, this.priceCents);

  /// As a cart product. PLU 0: not an article from the PLU list.
  Product get product => Product(
      plu: 0, name: name, unit: SaleUnit.piece, priceCents: priceCents);

  Map<String, dynamic> toJson() => {'name': name, 'price': priceCents};
}

const sourdough = Shortcut('Zuurdesembrood', 695);

const defaultShortcuts = [
  Shortcut('Appelcake', 295),
  Shortcut('Worteltaart', 395),
  Shortcut('Kurkumakoek', 225),
];

String encodeShortcuts(List<Shortcut> list) =>
    jsonEncode([for (final s in list) s.toJson()]);

/// The saved list; the default list when nothing (readable) was saved.
List<Shortcut> decodeShortcuts(String? text) {
  if (text == null || text.trim().isEmpty) return List.of(defaultShortcuts);
  try {
    return [
      for (final e in jsonDecode(text) as List)
        Shortcut((e as Map)['name'] as String, e['price'] as int)
    ];
  } catch (_) {
    return List.of(defaultShortcuts);
  }
}

Future<List<Shortcut>> loadShortcuts() async =>
    decodeShortcuts(await readText(_file));

Future<void> saveShortcuts(List<Shortcut> list) =>
    writeText(_file, encodeShortcuts(list));
