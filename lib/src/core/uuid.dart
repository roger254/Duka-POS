import 'dart:math';

final _random = Random.secure();

/// A random (version 4) UUID such as `3f2b8c1e-9d4a-4f6b-8e2a-1c7d5b9e0f43`.
/// Gives every synced row the same identity on every device (schema v11).
String newUuid() {
  final b = List<int>.generate(16, (_) => _random.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40; // version 4
  b[8] = (b[8] & 0x3f) | 0x80; // RFC 4122 variant
  final hex = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-'
      '${hex.substring(16, 20)}-${hex.substring(20)}';
}

/// The same thing in SQLite, for filling in rows that existed before schema v11.
/// Every call of randomblob() is new, so each row gets its own value.
const String sqlNewUuid =
    "lower(hex(randomblob(4)) || '-' || hex(randomblob(2)) || '-4' || substr(hex(randomblob(2)), 2) || '-' || "
    "substr('89ab', 1 + (abs(random()) % 4), 1) || substr(hex(randomblob(2)), 2) || '-' || hex(randomblob(6)))";
