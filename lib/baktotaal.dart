/// "Baktotaal": baking supplies sold without a barcode, chosen from a menu
/// with photos. The list (with prices and own photos) is saved on this device.
library;

import 'dart:convert';

import 'models.dart';
import 'storage.dart';

const _file = 'baktotaal.json';

/// Baking supplies are not food: high VAT rate.
const baktotaalVatPercent = 21;

class BakItem {
  final String name;

  /// 0 until a price has been filled in.
  final int priceCents;

  /// Photo shipped with the app, or [image] as an own photo (JPEG, base64).
  final String? asset;
  final String? image;

  const BakItem(this.name, {this.priceCents = 0, this.asset, this.image});

  Product get product => Product(
      plu: 0,
      name: name,
      unit: SaleUnit.piece,
      priceCents: priceCents,
      vatPercent: baktotaalVatPercent);

  Map<String, dynamic> toJson() => {
        'name': name,
        'price': priceCents,
        if (asset != null) 'asset': asset,
        if (image != null) 'image': image,
      };

  factory BakItem.fromJson(Map<String, dynamic> j) => BakItem(
        j['name'] as String,
        priceCents: (j['price'] ?? 0) as int,
        asset: j['asset'] as String?,
        image: j['image'] as String?,
      );
}

const _dir = 'assets/baktotaal';

const defaultBakItems = [
  BakItem('Deegschraper kunststof', asset: '$_dir/deegkaart.jpg'),
  BakItem('Deegsteker RVS', asset: '$_dir/deegsteker_rvs.jpg'),
  BakItem('Bakvorm rond laag', asset: '$_dir/bakvorm_rond_laag.jpg'),
  BakItem('Bakvorm rond hoog', asset: '$_dir/bakvorm_rond_hoog.jpg'),
  BakItem('Bakvorm rond oranje', asset: '$_dir/bakvorm_oranje.jpg'),
  BakItem('Cakevorm klein', asset: '$_dir/cakevorm_klein.jpg'),
  BakItem('Cakevorm lang', asset: '$_dir/cakevorm_lang.jpg'),
  BakItem('Speculaasplank pop', asset: '$_dir/speculaasplank_pop.jpg'),
  BakItem('Speculaasplank klein', asset: '$_dir/speculaasplank_klein.jpg'),
];

String encodeBakItems(List<BakItem> list) =>
    jsonEncode([for (final i in list) i.toJson()]);

/// The saved list; the default list when nothing (readable) was saved.
List<BakItem> decodeBakItems(String? text) {
  if (text == null || text.trim().isEmpty) return List.of(defaultBakItems);
  try {
    return [
      for (final e in jsonDecode(text) as List)
        BakItem.fromJson(Map<String, dynamic>.from(e as Map))
    ];
  } catch (_) {
    return List.of(defaultBakItems);
  }
}

Future<List<BakItem>> loadBakItems() async =>
    decodeBakItems(await readText(_file));

Future<void> saveBakItems(List<BakItem> list) =>
    writeText(_file, encodeBakItems(list));
