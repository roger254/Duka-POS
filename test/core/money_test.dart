import 'package:duka_pos/src/core/money.dart';
import 'package:duka_pos/src/core/quantity.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Money.tryParse', () {
    test('accepts common shop inputs', () {
      expect(Money.tryParse('150'), const Money.cents(15000));
      expect(Money.tryParse('1,234.5'), const Money.cents(123450));
      expect(Money.tryParse(' 1234.50 '), const Money.cents(123450));
      expect(Money.tryParse('0.05'), const Money.cents(5));
      expect(Money.tryParse('.5'), const Money.cents(50));
      expect(Money.tryParse('-20'), const Money.cents(-2000));
    });

    test('rejects garbage and over-precise input instead of rounding', () {
      for (final bad in ['', ' ', '.', '-', 'abc', '1.2.3', '12.345', '1e3', '+5', 'KES 5']) {
        expect(Money.tryParse(bad), isNull, reason: bad);
      }
    });

    test('rejects absurdly large numbers (overflow guard)', () {
      expect(Money.tryParse('99999999999999'), isNull); // 14 digits
      expect(Money.tryParse('9999999999999'), isNotNull); // 13 digits
    });
  });

  group('Money arithmetic and format', () {
    test('adds without floating-point error (0.1 + 0.2 == 0.3)', () {
      final sum = Money.tryParse('0.10')! + Money.tryParse('0.20')!;
      expect(sum, Money.tryParse('0.30'));
    });

    test('formats with KES and thousands separators', () {
      expect(const Money.cents(123450).format(), 'KES 1,234.50');
      expect(const Money.cents(5).format(), 'KES 0.05');
      expect(const Money.cents(-2000).format(), '-KES 20.00');
      expect(const Money.shillings(1000000).format(), 'KES 1,000,000.00');
    });

    test('whole shillings check (needed for M-Pesa)', () {
      expect(const Money.shillings(50).isWholeShillings, isTrue);
      expect(const Money.cents(5050).isWholeShillings, isFalse);
    });

    test('price x fractional quantity rounds half away from zero', () {
      // KES 120.00 per metre x 2.5 m = KES 300.00
      expect(const Money.shillings(120).timesQuantity(Quantity.tryParse('2.5')!), const Money.shillings(300));
      // KES 0.05 x 0.5 = 2.5 cents -> 3 cents
      expect(const Money.cents(5).timesQuantity(Quantity.tryParse('0.5')!), const Money.cents(3));
      // refunds (negative) round symmetrically
      expect(const Money.cents(-5).timesQuantity(Quantity.tryParse('0.5')!), const Money.cents(-3));
    });

    test('comparisons', () {
      expect(const Money.cents(1) > Money.zero, isTrue);
      expect(Money.zero <= Money.zero, isTrue);
    });
  });
}
