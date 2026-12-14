/// Shared parsing/formatting for whole-number "fixed point" values
/// (money in cents, quantities in thousandths). No doubles anywhere:
/// `0.1 + 0.2 != 0.3` in floating point, which is unacceptable for money.
library;

/// Largest number of digits we accept, so values stay far below the
/// 64-bit int limit (9.2 * 10^18) even after multiplying price * quantity.
const int _maxDigits = 13;

/// Parses user text such as "1,234.5", " -20 ", "0.125" into an integer
/// scaled by 10^[decimals]. Returns null for anything invalid, including
/// more decimal places than allowed (we never silently round user input).
int? parseFixed(String input, int decimals) {
  var s = input.trim().replaceAll(',', '').replaceAll(' ', '');
  if (s.isEmpty) return null;

  var negative = false;
  if (s.startsWith('-')) {
    negative = true;
    s = s.substring(1);
  }

  final parts = s.split('.');
  if (parts.length > 2) return null;
  final whole = parts[0];
  final frac = parts.length == 2 ? parts[1] : '';

  if (whole.isEmpty && frac.isEmpty) return null;
  if (frac.length > decimals) return null;
  if (!_isDigits(whole) || !_isDigits(frac)) return null;
  if (whole.length > _maxDigits) return null;

  final scaled = int.parse('${whole.isEmpty ? '0' : whole}${frac.padRight(decimals, '0')}');
  return negative ? -scaled : scaled;
}

/// Formats a scaled integer: formatFixed(123450, 2) == "1,234.50".
/// With [trimZeros], trailing fractional zeros are dropped: 2500 (3 dp) -> "2.5".
String formatFixed(int value, int decimals, {bool trimZeros = false, bool grouping = true}) {
  final negative = value < 0;
  final digits = value.abs().toString().padLeft(decimals + 1, '0');
  final whole = digits.substring(0, digits.length - decimals);
  var frac = digits.substring(digits.length - decimals);
  if (trimZeros) frac = frac.replaceFirst(RegExp(r'0+$'), '');

  final wholeText = grouping ? _group(whole) : whole;
  final body = frac.isEmpty ? wholeText : '$wholeText.$frac';
  return negative ? '-$body' : body;
}

bool _isDigits(String s) => s.codeUnits.every((c) => c >= 0x30 && c <= 0x39);

String _group(String digits) {
  final out = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) out.write(',');
    out.write(digits[i]);
  }
  return out.toString();
}

/// Integer division rounding half away from zero: divRound(5, 10) == 1, divRound(-5, 10) == -1.
int divRound(int numerator, int denominator) {
  assert(denominator > 0, 'denominator must be positive');
  final half = denominator ~/ 2;
  return numerator >= 0
      ? (numerator + half) ~/ denominator
      : -((-numerator + half) ~/ denominator);
}
