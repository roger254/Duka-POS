import 'package:duka_pos/src/auth/pin_hasher.dart';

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
