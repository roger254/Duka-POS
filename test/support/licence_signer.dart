import 'dart:convert';

import 'package:cryptography/cryptography.dart';

/// Signs licences the way the Hub does (`billing.LicenceSigner`), with a fixed test-only key.
class TestLicenceSigner {
  static final _seed = List<int>.generate(32, (i) => i + 1);

  static Future<String> publicKeyB64() async {
    final pair = await Ed25519().newKeyPairFromSeed(_seed);
    return base64.encode((await pair.extractPublicKey()).bytes);
  }

  static String _b64(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

  static Future<String> sign({
    String status = 'trial',
    String? plan,
    required DateTime paidUntil,
    int graceDays = 7,
    required DateTime issuedAt,
    int shop = 1,
    int? maxProducts,
  }) async {
    final payload = {
      'grace_until': paidUntil.add(Duration(days: graceDays)).toUtc().toIso8601String(),
      'issued_at': issuedAt.toUtc().toIso8601String(),
      'max_devices': 3,
      'max_products': ?maxProducts,
      'paid_until': paidUntil.toUtc().toIso8601String(),
      'plan': plan,
      'shop': shop,
      'status': status,
      'v': 1,
    };
    final body = _b64(utf8.encode(jsonEncode(payload)));
    final pair = await Ed25519().newKeyPairFromSeed(_seed);
    final sig = await Ed25519().sign(ascii.encode(body), keyPair: pair);
    return '$body.${_b64(sig.bytes)}';
  }
}
