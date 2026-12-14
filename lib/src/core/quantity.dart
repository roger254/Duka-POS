import 'fixed_point.dart';

/// A stock quantity stored as whole thousandths of the product's unit.
///
/// 1 piece = Quantity.units(1) = 1000 milli. 2.5 metres of cable = 2500 milli.
/// Storing thousandths now means metres/rolls/kg (planned later) need no schema change.
///
/// Dart idea: an *extension type* is a zero-cost wrapper. At runtime it IS an `int`
/// (no object allocated), but the compiler stops you mixing it up with Money or a
/// plain int, like a Java value class that costs nothing.
extension type const Quantity._(int milli) {
  const Quantity.milli(int milli) : this._(milli);

  /// Whole units: Quantity.units(3) == 3 pieces.
  const Quantity.units(int units) : this._(units * 1000);

  static const Quantity zero = Quantity._(0);

  /// Parses "3", "2.5", "0.125". Null if invalid or more than 3 decimals.
  static Quantity? tryParse(String input) {
    final v = parseFixed(input, 3);
    return v == null ? null : Quantity._(v);
  }

  Quantity operator +(Quantity other) => Quantity._(milli + other.milli);
  Quantity operator -(Quantity other) => Quantity._(milli - other.milli);
  Quantity operator -() => Quantity._(-milli);
  bool operator <(Quantity other) => milli < other.milli;
  bool operator <=(Quantity other) => milli <= other.milli;
  bool operator >(Quantity other) => milli > other.milli;
  bool operator >=(Quantity other) => milli >= other.milli;

  bool get isZero => milli == 0;
  bool get isNegative => milli < 0;
  bool get isPositive => milli > 0;

  /// "3", "2.5", "-1.25" (no trailing zeros, no thousands separator for small counts).
  String format() => formatFixed(milli, 3, trimZeros: true);
}
