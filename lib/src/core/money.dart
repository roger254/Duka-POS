import 'fixed_point.dart';
import 'quantity.dart';

/// Kenyan shillings stored as whole cents (1 KES = 100 cents). Never a double.
///
/// Project rule: money is integer KES cents everywhere (DB, maths, API).
/// See quantity.dart for what an "extension type" is.
extension type const Money._(int cents) {
  const Money.cents(int cents) : this._(cents);

  /// Whole shillings: Money.shillings(150) == KES 150.00.
  const Money.shillings(int shillings) : this._(shillings * 100);

  static const Money zero = Money._(0);

  /// Parses "1,234.5" / "1234.50" / "-20". Null if invalid or more than 2 decimals.
  static Money? tryParse(String input) {
    final v = parseFixed(input, 2);
    return v == null ? null : Money._(v);
  }

  Money operator +(Money other) => Money._(cents + other.cents);
  Money operator -(Money other) => Money._(cents - other.cents);
  Money operator -() => Money._(-cents);
  Money operator *(int factor) => Money._(cents * factor);
  bool operator <(Money other) => cents < other.cents;
  bool operator <=(Money other) => cents <= other.cents;
  bool operator >(Money other) => cents > other.cents;
  bool operator >=(Money other) => cents >= other.cents;

  bool get isZero => cents == 0;
  bool get isNegative => cents < 0;

  /// M-Pesa only accepts whole shillings (VERIFY AGAINST OFFICIAL DOCS: Daraja STK Push).
  bool get isWholeShillings => cents % 100 == 0;

  /// Price per unit x quantity, e.g. KES 120/metre x 2.5 m = KES 300.00.
  /// Rounded half away from zero to the nearest cent.
  Money timesQuantity(Quantity quantity) => Money._(divRound(cents * quantity.milli, 1000));

  /// "1,234.50" (no currency symbol).
  String formatAmount() => formatFixed(cents, 2);

  /// "KES 1,234.50" / "-KES 20.00".
  String format() => isNegative ? '-KES ${(-this).formatAmount()}' : 'KES ${formatAmount()}';
}
