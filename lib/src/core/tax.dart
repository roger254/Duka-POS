import 'fixed_point.dart';
import 'money.dart';

/// VAT contained in a VAT-INCLUSIVE price (all shelf prices in Duka POS are inclusive).
///
///   VAT = price x rate / (1 + rate)     e.g. KES 116.00 at 16 % -> KES 16.00
///
/// [rateBp] is basis points (1600 = 16 %). Rounded half away from zero to the cent.
/// VERIFY AGAINST OFFICIAL DOCS: KRA eTIMS VSCU specification (rounding of tax
/// amounts per line vs per receipt) before Phase 3 sends anything to KRA.
Money vatInInclusive(Money inclusivePrice, int rateBp) {
  if (rateBp == 0) return Money.zero;
  return Money.cents(divRound(inclusivePrice.cents * rateBp, 10000 + rateBp));
}

/// "16%", "8%", "0%" (rates with decimals show e.g. "12.5%").
String formatRate(int rateBp) => '${formatFixed(rateBp, 2, trimZeros: true)}%';
