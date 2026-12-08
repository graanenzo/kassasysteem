import 'package:flutter_test/flutter_test.dart';
import 'package:kassasysteem/shortcuts.dart';

void main() {
  test('zuurdesembrood en het standaard gebak', () {
    expect(sourdough.priceCents, 695);
    final list = decodeShortcuts(null);
    expect(list.map((s) => s.priceCents), [295, 395, 225]);
  });

  test('bewaren en teruglezen, ook een lege lijst', () {
    final list = decodeShortcuts(encodeShortcuts(const [Shortcut('Scone', 250)]));
    expect(list.single.name, 'Scone');
    expect(list.single.priceCents, 250);
    expect(decodeShortcuts(encodeShortcuts(const [])), isEmpty);
  });
}
