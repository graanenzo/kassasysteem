import 'package:flutter_test/flutter_test.dart';
import 'package:kassasysteem/models.dart';

void main() {
  test('cadeaubon haalt hooguit het totaal eraf', () {
    expect(voucherUsed(1000, 2500), 1000);
    expect(voucherUsed(5000, 2500), 2500);
    expect(voucherUsed(0, 2500), 0);
    expect(voucherUsed(1000, 0), 0);
  });
}
