import 'package:duka_pos/src/core/quantity.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('parses whole and fractional units', () {
    expect(Quantity.tryParse('3'), const Quantity.units(3));
    expect(Quantity.tryParse('2.5'), const Quantity.milli(2500));
    expect(Quantity.tryParse('0.125'), const Quantity.milli(125));
    expect(Quantity.tryParse('-1'), const Quantity.milli(-1000));
  });

  test('rejects more than 3 decimals and junk', () {
    for (final bad in ['', '1.2345', 'x', '1..2']) {
      expect(Quantity.tryParse(bad), isNull, reason: bad);
    }
  });

  test('formats without trailing zeros', () {
    expect(const Quantity.units(3).format(), '3');
    expect(const Quantity.milli(2500).format(), '2.5');
    expect(const Quantity.milli(125).format(), '0.125');
    expect(const Quantity.milli(-1250).format(), '-1.25');
    expect(const Quantity.units(1200).format(), '1,200');
  });

  test('arithmetic and sign helpers', () {
    final q = const Quantity.units(5) - const Quantity.units(7);
    expect(q, const Quantity.units(-2));
    expect(q.isNegative, isTrue);
    expect((-q).isPositive, isTrue);
    expect(Quantity.zero.isZero, isTrue);
  });
}
