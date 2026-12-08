/// The "Baktotaal" menu and the screen to add or change a product.
library;

import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;

import 'baktotaal.dart';
import 'models.dart';
import 'numpad.dart';
import 'onscreen_keyboard.dart';

/// Shows the menu. Returns the product to put on the receipt, or null.
Future<Product?> showBaktotaalMenu(BuildContext context) async {
  var items = await loadBakItems();
  if (!context.mounted) return null;
  return showDialog<Product>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setD) {
      Future<void> store(List<BakItem> next) async {
        try {
          await saveBakItems(next);
          setD(() => items = next);
        } catch (_) {
          if (!ctx.mounted) return;
          await showDialog<void>(
            context: ctx,
            builder: (c) => AlertDialog(
              title: const Text('Bewaren mislukt'),
              content: const Text('Waarschijnlijk is de opslag vol. Gebruik '
                  'minder eigen foto\'s.'),
              actions: [
                FilledButton(
                    onPressed: () => Navigator.pop(c),
                    child: const Text('OK')),
              ],
            ),
          );
        }
      }

      Future<void> edit(int index, {bool thenSell = false}) async {
        final result = await _editItem(ctx, items[index]);
        if (result == null) return;
        final next = List.of(items);
        if (result.remove) {
          next.removeAt(index);
        } else {
          next[index] = result.item!;
        }
        await store(next);
        final item = result.item;
        if (thenSell && item != null && item.priceCents > 0 && ctx.mounted) {
          Navigator.pop(ctx, item.product);
        }
      }

      Widget tile(int i) {
        final item = items[i];
        return SizedBox(
          width: 180,
          child: Card(
            clipBehavior: Clip.antiAlias,
            color: Colors.white,
            child: InkWell(
              onTap: () => item.priceCents > 0
                  ? Navigator.pop(ctx, item.product)
                  : edit(i, thenSell: true),
              onLongPress: () => edit(i),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Stack(children: [
                  _photo(item, 140),
                  Positioned(
                    right: 0,
                    top: 0,
                    child: IconButton(
                      tooltip: 'Wijzigen',
                      icon: const Icon(Icons.edit, color: Colors.black54),
                      onPressed: () => edit(i),
                    ),
                  ),
                ]),
                Padding(
                  padding: const EdgeInsets.fromLTRB(6, 4, 6, 8),
                  child: Text(
                      '${item.name}\n'
                      '${item.priceCents > 0 ? euro(item.priceCents) : 'Prijs invullen'}',
                      textAlign: TextAlign.center,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style:
                          const TextStyle(fontSize: 16, color: Colors.black)),
                ),
              ]),
            ),
          ),
        );
      }

      return AlertDialog(
        title: const Text('Baktotaal'),
        content: SizedBox(
          width: 780,
          child: SingleChildScrollView(
            child: Wrap(spacing: 8, runSpacing: 8, children: [
              for (var i = 0; i < items.length; i++) tile(i),
            ]),
          ),
        ),
        actions: [
          TextButton.icon(
            onPressed: () async {
              final result = await _editItem(ctx, null);
              if (result?.item != null) {
                await store([...items, result!.item!]);
              }
            },
            icon: const Icon(Icons.add),
            label: const Text('Product toevoegen'),
          ),
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Sluiten')),
        ],
      );
    }),
  );
}

Widget _photo(BakItem item, double height) {
  Widget none() => SizedBox(
      height: height,
      width: double.infinity,
      child: const Icon(Icons.image_outlined, size: 48, color: Colors.grey));
  if (item.image != null) {
    return Image.memory(base64Decode(item.image!),
        height: height,
        width: double.infinity,
        fit: BoxFit.contain,
        gaplessPlayback: true,
        errorBuilder: (_, __, ___) => none());
  }
  if (item.asset != null) {
    return Image.asset(item.asset!,
        height: height,
        width: double.infinity,
        fit: BoxFit.contain,
        errorBuilder: (_, __, ___) => none());
  }
  return none();
}

/// Makes a chosen photo small enough to keep on the device.
Future<String> _smallJpeg(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes,
      targetWidth: 360, allowUpscaling: false);
  final picture = (await codec.getNextFrame()).image;
  final data =
      await picture.toByteData(format: ui.ImageByteFormat.rawRgba);
  final rgba = Uint8List.fromList(data!.buffer.asUint8List());
  // Transparent parts become white (the colours are premultiplied).
  for (var i = 0; i < rgba.length; i += 4) {
    final white = 255 - rgba[i + 3];
    if (white == 0) continue;
    for (var c = 0; c < 3; c++) {
      rgba[i + c] = (rgba[i + c] + white).clamp(0, 255);
    }
    rgba[i + 3] = 255;
  }
  final small = img.Image.fromBytes(
      width: picture.width,
      height: picture.height,
      bytes: rgba.buffer,
      numChannels: 4);
  return base64Encode(img.encodeJpg(small, quality: 80));
}

class _Edit {
  final BakItem? item;
  final bool remove;
  const _Edit({this.item, this.remove = false});
}

/// Add ([old] is null) or change a product: name, price and photo.
Future<_Edit?> _editItem(BuildContext context, BakItem? old) {
  final name = TextEditingController(text: old?.name ?? '');
  final price = TextEditingController(
      text: (old?.priceCents ?? 0) > 0 ? money(old!.priceCents) : '');
  var asset = old?.asset;
  var image = old?.image;
  var onPrice = old != null;
  var busy = false;
  String? error;
  return showDialog<_Edit>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setD) {
      final cents = parseEuro(price.text);
      final priceOk = price.text.trim().isEmpty || (cents != null && cents >= 0);
      final valid = name.text.trim().isNotEmpty && priceOk && !busy;
      void save() => Navigator.pop(
          ctx,
          _Edit(
              item: BakItem(name.text.trim(),
                  priceCents: cents ?? 0, asset: asset, image: image)));

      Future<void> upload() async {
        final picked = await FilePicker.platform
            .pickFiles(type: FileType.image, withData: true);
        final bytes = picked?.files.single.bytes;
        if (bytes == null) {
          if (picked != null) setD(() => error = 'Foto kon niet worden gelezen');
          return;
        }
        setD(() {
          busy = true;
          error = null;
        });
        try {
          final small = await _smallJpeg(bytes);
          setD(() {
            image = small;
            asset = null;
            busy = false;
          });
        } catch (_) {
          setD(() {
            busy = false;
            error = 'Deze foto kan niet worden gebruikt';
          });
        }
      }

      return AlertDialog(
        scrollable: true,
        title: Text(old == null ? 'Product toevoegen' : 'Product wijzigen'),
        content: SizedBox(
          width: 640,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              SizedBox(
                  width: 140,
                  child: busy
                      ? const Center(child: CircularProgressIndicator())
                      : _photo(
                          BakItem('', asset: asset, image: image), 110)),
              const SizedBox(width: 16),
              OutlinedButton.icon(
                onPressed: busy ? null : upload,
                icon: const Icon(Icons.upload),
                label: const Text('Afbeelding uploaden'),
              ),
            ]),
            if (error != null)
              Text(error!, style: TextStyle(color: Colors.red.shade700)),
            TextField(
              controller: name,
              autofocus: old == null,
              keyboardType: TextInputType.none, // ingebouwd toetsenbord, niet dat van de iPad
              onTap: () => setD(() => onPrice = false),
              onChanged: (_) => setD(() {}),
              decoration: const InputDecoration(labelText: 'Naam'),
            ),
            TextField(
              controller: price,
              keyboardType: TextInputType.none, // ingebouwd toetsenbord, niet dat van de iPad
              onTap: () => setD(() => onPrice = true),
              onChanged: (_) => setD(() {}),
              decoration: const InputDecoration(
                  labelText: 'Prijs (incl. 21% btw)', prefixText: '€ '),
            ),
            const SizedBox(height: 8),
            if (onPrice)
              SizedBox(
                width: 300,
                child: NumPad(
                  controller: price,
                  decimal: true,
                  keyHeight: 44,
                  onChanged: () => setD(() {}),
                ),
              )
            else
              OnScreenKeyboard(
                controller: name,
                autoCapitalize: true,
                onChanged: () => setD(() {}),
                onEnter: () => setD(() => onPrice = true),
                onClose: () => setD(() => onPrice = true),
              ),
          ]),
        ),
        actions: [
          if (old != null)
            TextButton(
                onPressed: () async {
                  final sure = await showDialog<bool>(
                    context: ctx,
                    builder: (c) => AlertDialog(
                      title: Text('"${old.name}" verwijderen?'),
                      actions: [
                        TextButton(
                            onPressed: () => Navigator.pop(c, false),
                            child: const Text('Annuleren')),
                        FilledButton(
                            onPressed: () => Navigator.pop(c, true),
                            child: const Text('Verwijderen')),
                      ],
                    ),
                  );
                  if (sure == true && ctx.mounted) {
                    Navigator.pop(ctx, const _Edit(remove: true));
                  }
                },
                child: const Text('Verwijderen')),
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Annuleren')),
          FilledButton(
              onPressed: valid ? save : null, child: const Text('Bewaren')),
        ],
      );
    }),
  );
}
