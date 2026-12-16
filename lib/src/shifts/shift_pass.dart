import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../auth/permission.dart';
import '../auth/session.dart';
import '../hub/device_link.dart';
import '../hub/hub_client.dart';

/// A phone's permission to sell, given by the owner's till through the Hub (multi-device
/// Phase 4). Kept in the OS secure store so it survives restarts and works offline until
/// closing time.
///
/// Clock guard: the phone's own clock can be wrong or moved by hand. So the pass keeps
/// [offset] (Hub clock minus phone clock at the last answer) and judges expiry on the Hub's
/// time. It also keeps [lastSeen], the latest phone time it noticed: if the clock is set
/// back past that, the pass stops working until the Hub is asked again.
class ShiftPass {
  const ShiftPass({
    required this.requestId,
    required this.userUuid,
    required this.status,
    required this.expiresAt,
    required this.offset,
    required this.lastSeen,
  });

  final int requestId;
  final String userUuid;

  /// pending, approved, declined, revoked or expired (the Hub's words).
  final String status;

  /// End of the shift (UTC), once approved.
  final DateTime? expiresAt;
  final Duration offset;
  final DateTime lastSeen;

  /// A clock may drift or sync a little backwards; more than this looks like tampering.
  static const rollbackTolerance = Duration(minutes: 2);

  DateTime hubNow(DateTime deviceNow) => deviceNow.toUtc().add(offset);

  bool clockMovedBack(DateTime deviceNow) => deviceNow.isBefore(lastSeen.subtract(rollbackTolerance));

  bool validFor(String userUuid, DateTime deviceNow) =>
      this.userUuid == userUuid &&
      status == 'approved' &&
      expiresAt != null &&
      !clockMovedBack(deviceNow) &&
      hubNow(deviceNow).isBefore(expiresAt!);

  /// Time left on an approved pass (zero once over).
  Duration remaining(DateTime deviceNow) {
    if (expiresAt == null) return Duration.zero;
    final left = expiresAt!.difference(hubNow(deviceNow));
    return left.isNegative ? Duration.zero : left;
  }

  /// The pass after the Hub answered at phone time [deviceNow].
  static ShiftPass fromHub(ShiftStatus s, String userUuid, DateTime deviceNow) => ShiftPass(
    requestId: s.id,
    userUuid: userUuid,
    status: s.status,
    expiresAt: s.expiresAt?.toUtc(),
    offset: s.serverTime.toUtc().difference(deviceNow.toUtc()),
    lastSeen: deviceNow.toUtc(),
  );

  ShiftPass seenAt(DateTime deviceNow) => deviceNow.toUtc().isAfter(lastSeen)
      ? ShiftPass(
          requestId: requestId,
          userUuid: userUuid,
          status: status,
          expiresAt: expiresAt,
          offset: offset,
          lastSeen: deviceNow.toUtc(),
        )
      : this;

  Map<String, Object?> toJson() => {
    'request_id': requestId,
    'user_uuid': userUuid,
    'status': status,
    'expires_at': expiresAt?.toIso8601String(),
    'offset_ms': offset.inMilliseconds,
    'last_seen': lastSeen.toIso8601String(),
  };

  static ShiftPass fromJson(Map<String, dynamic> j) => ShiftPass(
    requestId: j['request_id'] as int,
    userUuid: j['user_uuid'] as String,
    status: j['status'] as String,
    expiresAt: j['expires_at'] == null ? null : DateTime.parse(j['expires_at'] as String),
    offset: Duration(milliseconds: j['offset_ms'] as int),
    lastSeen: DateTime.parse(j['last_seen'] as String),
  );
}

/// Persists the [ShiftPass]. Swapped for an in-memory fake in tests.
abstract interface class ShiftPassStore {
  Future<ShiftPass?> load();
  Future<void> save(ShiftPass pass);
  Future<void> clear();
}

class SecureShiftPassStore implements ShiftPassStore {
  SecureShiftPassStore([FlutterSecureStorage? storage]) : _storage = storage ?? const FlutterSecureStorage();

  static const _key = 'duka_pos_shift_pass';
  final FlutterSecureStorage _storage;

  @override
  Future<ShiftPass?> load() async {
    final raw = await _storage.read(key: _key);
    if (raw == null || raw.isEmpty) return null;
    try {
      return ShiftPass.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } on Object {
      return null; // damaged entry: ask again
    }
  }

  @override
  Future<void> save(ShiftPass pass) => _storage.write(key: _key, value: jsonEncode(pass.toJson()));

  @override
  Future<void> clear() => _storage.delete(key: _key);
}

final shiftPassStoreProvider = Provider<ShiftPassStore>((ref) => SecureShiftPassStore());

/// The phone clock (tests replace it).
final deviceClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// Whether this person on this device must have a shift pass to sell: on a phone that
/// joined a shop, everyone except the owner and managers (who approve shifts themselves).
bool needsShiftPass(DeviceLink? link, Session? session) =>
    link != null && link.deviceType == 'phone' && session != null && !session.can(Permission.manageUsers);

/// Asks the Hub for a pass, checks on it, and keeps it in the store.
class ShiftPassService {
  ShiftPassService(this._client, this._store, this._clock);

  final HubClient _client;
  final ShiftPassStore _store;
  final DateTime Function() _clock;

  /// The stored pass, with the latest phone time noted (for the clock guard).
  Future<ShiftPass?> current() async {
    final pass = await _store.load();
    if (pass == null) return null;
    final seen = pass.seenAt(_clock());
    if (!identical(seen, pass)) await _store.save(seen);
    return seen;
  }

  Future<ShiftPass> request(DeviceLink link, String userUuid) async {
    final status = await _client.requestShift(link, userUuid);
    final pass = ShiftPass.fromHub(status, userUuid, _clock());
    await _store.save(pass);
    return pass;
  }

  /// Asks the Hub how [pass] stands now (approved, revoked...). Also resets the clock guard.
  Future<ShiftPass> refresh(DeviceLink link, ShiftPass pass) async {
    final status = await _client.getShift(link, pass.requestId);
    final fresh = ShiftPass.fromHub(status, pass.userUuid, _clock());
    await _store.save(fresh);
    return fresh;
  }

  Future<void> clear() => _store.clear();
}

final shiftPassServiceProvider = Provider<ShiftPassService>(
  (ref) =>
      ShiftPassService(ref.watch(hubClientProvider), ref.watch(shiftPassStoreProvider), ref.watch(deviceClockProvider)),
);
