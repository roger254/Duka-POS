import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../hub/device_link.dart';
import '../hub/hub_client.dart';
import '../hub/hub_config.dart';
import '../shifts/shift_pass.dart';

/// The Hub's licence public key (base64 of the raw 32-byte Ed25519 key), printed by
/// `python -m app.admin new-licence-key`. Public, so it is safe in the code. The default
/// is the live Hub's key; override with `--dart-define=DUKA_LICENCE_PUBLIC_KEY=...`
/// (an empty value turns licence checks off). If the Hub's signing key changes, change this too.
const kLicencePublicKey = String.fromEnvironment(
  'DUKA_LICENCE_PUBLIC_KEY',
  defaultValue: 'kWuO9GCZqp8nceuoPh0jIkJJqMrMjxV2xkgEEeU2VHs=',
);

enum LicenceState { trial, active, grace, expired, suspended }

/// A shop's subscription as signed by the Hub. The state is worked out from the dates
/// on this device, so it keeps moving while the till is offline.
class Licence {
  const Licence({
    required this.shopId,
    required this.status,
    required this.plan,
    required this.paidUntil,
    required this.graceUntil,
    required this.maxDevices,
    required this.issuedAt,
    this.maxProducts,
  });

  factory Licence.fromPayload(Map<String, dynamic> p) => Licence(
    shopId: (p['shop'] as num).toInt(),
    status: p['status'] as String,
    plan: p['plan'] as String?,
    paidUntil: DateTime.parse(p['paid_until'] as String),
    graceUntil: DateTime.parse(p['grace_until'] as String),
    maxDevices: (p['max_devices'] as num).toInt(),
    issuedAt: DateTime.parse(p['issued_at'] as String),
    maxProducts: (p['max_products'] as num?)?.toInt(),
  );

  final int shopId;

  /// The status when the Hub signed it.
  final String status;

  /// Null while on the free trial.
  final String? plan;
  final DateTime paidUntil;
  final DateTime graceUntil;
  final int maxDevices;
  final DateTime issuedAt;

  /// Active products allowed (the trial's limit), or null for no limit.
  final int? maxProducts;

  bool get onTrial => plan == null;

  /// A clock set back before the Hub signed this licence can't buy extra days.
  DateTime _effective(DateTime now) => now.isBefore(issuedAt) ? issuedAt : now;

  LicenceState stateAt(DateTime now) {
    if (status == 'suspended') return LicenceState.suspended;
    final t = _effective(now);
    if (t.isBefore(paidUntil)) return onTrial ? LicenceState.trial : LicenceState.active;
    if (t.isBefore(graceUntil)) return LicenceState.grace;
    return LicenceState.expired;
  }

  /// Selling stops; viewing, reports and backups still work.
  bool readOnlyAt(DateTime now) => switch (stateAt(now)) {
    LicenceState.expired || LicenceState.suspended => true,
    _ => false,
  };

  /// Whole days until the next change: end of the paid period, or end of the grace.
  int daysLeftAt(DateTime now) {
    final t = _effective(now);
    final end = t.isBefore(paidUntil) ? paidUntil : graceUntil;
    final left = end.difference(t);
    return left.isNegative ? 0 : (left.inSeconds / Duration.secondsPerDay).ceil();
  }
}

/// Checks a Hub licence token `base64url(payload).base64url(signature)` offline.
class LicenceVerifier {
  LicenceVerifier(String publicKeyB64) : _key = SimplePublicKey(base64.decode(publicKeyB64), type: KeyPairType.ed25519);

  final SimplePublicKey _key;

  static List<int> _unb64(String s) => base64Url.decode(base64Url.normalize(s));

  /// The licence, or null when the token is damaged or not signed by our Hub.
  Future<Licence?> verify(String token) async {
    try {
      final parts = token.split('.');
      if (parts.length != 2) return null;
      final ok = await Ed25519().verify(
        ascii.encode(parts[0]),
        signature: Signature(_unb64(parts[1]), publicKey: _key),
      );
      if (!ok) return null;
      final payload = jsonDecode(utf8.decode(_unb64(parts[0]))) as Map<String, dynamic>;
      if (payload['v'] != 1) return null;
      return Licence.fromPayload(payload);
    } on Object {
      return null;
    }
  }
}

/// Keeps the last licence token. Swapped for an in-memory fake in tests.
abstract interface class LicenceStore {
  Future<String?> load();
  Future<void> save(String token);
  Future<void> clear();
}

class SecureLicenceStore implements LicenceStore {
  SecureLicenceStore([FlutterSecureStorage? storage]) : _storage = storage ?? const FlutterSecureStorage();

  static const _key = 'duka_pos_licence';
  final FlutterSecureStorage _storage;

  @override
  Future<String?> load() => _storage.read(key: _key);

  @override
  Future<void> save(String token) => _storage.write(key: _key, value: token);

  @override
  Future<void> clear() => _storage.delete(key: _key);
}

final licenceStoreProvider = Provider<LicenceStore>((ref) => SecureLicenceStore());

final licencePublicKeyProvider = Provider<String>((ref) => kLicencePublicKey);

/// The shop's licence, or null when checks are off, the shop has no Hub yet, or the Hub
/// has no licences set up. Null never blocks anything.
class LicenceNotifier extends AsyncNotifier<Licence?> {
  @override
  Future<Licence?> build() async {
    final key = ref.watch(licencePublicKeyProvider);
    if (key.isEmpty) return null;
    final verifier = LicenceVerifier(key);
    final config = await ref.watch(hubConfigProvider.future);
    final link = await ref.watch(deviceLinkProvider.future);
    final stored = await ref.read(licenceStoreProvider).load();
    final cached = stored == null ? null : await verifier.verify(stored);
    if (config != null || link != null) unawaited(_refresh(verifier, config, link));
    return cached;
  }

  /// Asks the Hub for a fresh licence. Offline or not set up: keep what we have.
  Future<void> _refresh(LicenceVerifier verifier, HubConfig? config, DeviceLink? link) async {
    try {
      final client = ref.read(hubClientProvider);
      final token = config != null ? await client.getLicence(config) : await client.getDeviceLicence(link!);
      final licence = await verifier.verify(token);
      if (licence == null || !ref.mounted) return;
      await ref.read(licenceStoreProvider).save(token);
      state = AsyncData(licence);
    } on Object {
      // Offline, or licences are not set up on this Hub (503).
    }
  }

  /// Forget the licence (for example after leaving a shop).
  Future<void> clear() async {
    await ref.read(licenceStoreProvider).clear();
    state = const AsyncData(null);
  }
}

final licenceProvider = AsyncNotifierProvider<LicenceNotifier, Licence?>(LicenceNotifier.new);

/// The licence as it stands now on this device's clock.
typedef LicenceView = ({LicenceState state, int daysLeft, bool onTrial});

final licenceViewProvider = Provider<LicenceView?>((ref) {
  final licence = ref.watch(licenceProvider).value;
  if (licence == null) return null;
  final now = ref.watch(deviceClockProvider)();
  return (state: licence.stateAt(now), daysLeft: licence.daysLeftAt(now), onTrial: licence.onTrial);
});

/// Products allowed on the free trial when this device has no licence yet.
const kTrialProductLimit = 100;

/// Whether a shop must be on the Hub with a licence to sell (docs/Hub_Required_Plan.md).
/// On whenever licence checks are on; `--dart-define=DUKA_REQUIRE_HUB=false` turns it off.
final hubRequiredProvider = Provider<bool>(
  (ref) =>
      ref.watch(licencePublicKeyProvider).isNotEmpty &&
      const bool.fromEnvironment('DUKA_REQUIRE_HUB', defaultValue: true),
);

/// The Hub is required but this device has no licence: never connected, or never got one.
/// False while the licence is still loading, so the till doesn't flash locked at start.
final licenceMissingProvider = Provider<bool>((ref) {
  if (!ref.watch(hubRequiredProvider)) return false;
  final licence = ref.watch(licenceProvider);
  return licence.hasValue && licence.value == null;
});

/// True when the subscription has ended (after the grace period), was suspended, or the
/// shop has no licence while one is required.
final readOnlyProvider = Provider<bool>((ref) {
  if (ref.watch(licenceMissingProvider)) return true;
  final v = ref.watch(licenceViewProvider);
  return v != null && (v.state == LicenceState.expired || v.state == LicenceState.suspended);
});

/// Whether this device can only join a shop with a code, never start one: the Windows
/// till in the shop. Shops start on the owner's phone (or the website). Defaults to on for
/// desktop builds when the Hub is required; `--dart-define=DUKA_TILL_ONLY=on|off` overrides.
final tillOnlyProvider = Provider<bool>((ref) {
  if (!ref.watch(hubRequiredProvider)) return false;
  return switch (const String.fromEnvironment('DUKA_TILL_ONLY')) {
    'on' => true,
    'off' => false,
    _ => !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS),
  };
});

/// Active products the shop may have, or null for no limit.
final productLimitProvider = Provider<int?>((ref) {
  final licence = ref.watch(licenceProvider).value;
  if (licence != null) return licence.maxProducts;
  return ref.watch(hubRequiredProvider) ? kTrialProductLimit : null;
});
