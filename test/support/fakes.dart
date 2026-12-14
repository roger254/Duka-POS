import 'dart:typed_data';

import 'package:duka_pos/src/auth/pin_hasher.dart';
import 'package:duka_pos/src/sales/receipt.dart';

/// Records what would have been shared, instead of opening the system share sheet
/// (which needs platform plugins that don't exist in `flutter test`).
class FakeReceiptSharer implements ReceiptSharer {
  final List<(String fileName, Uint8List pdf)> shared = [];

  @override
  Future<void> sharePdf(Uint8List pdf, String fileName) async => shared.add((fileName, pdf));

  @override
  Future<void> shareImage(Uint8List pdf, String fileName) async => shared.add((fileName, pdf));
}

/// Instant, NON-secure PIN "hasher" for tests only (real bcrypt takes ~0.1-1 s per call).
class FakePinHasher implements PinHasher {
  const FakePinHasher();

  @override
  Future<String> hash(String pin) async => 'fake:$pin';

  @override
  Future<bool> verify(String pin, String storedHash) async => storedHash == 'fake:$pin';
}

/// A clock tests can move forward by hand, e.g. to skip a 30-second lockout.
class FakeClock {
  FakeClock([DateTime? start]) : now = start ?? DateTime(2026, 12, 14, 9);
  DateTime now;
  DateTime call() => now;
  void advance(Duration d) => now = now.add(d);
}
