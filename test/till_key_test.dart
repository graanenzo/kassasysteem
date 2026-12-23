import 'package:flutter_test/flutter_test.dart';
import 'package:kassasysteem/till_key.dart';

void main() {
  test('sleutel gaat mee als die op dit apparaat staat', () {
    expect(tillHeaders('pub', '98123')['x-kassa-sleutel'], '98123');
  });

  test('zonder sleutel geen sleutelkop', () {
    final h = tillHeaders('pub', null);
    expect(h.containsKey('x-kassa-sleutel'), isFalse);
    expect(h['apikey'], 'pub');
  });
}
