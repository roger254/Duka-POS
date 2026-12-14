import 'dart:isolate';

import 'package:bcrypt/bcrypt.dart';

/// Turns a PIN into a one-way hash and checks a PIN against a stored hash.
///
/// An abstract class here plays the role of a Java interface: the app uses
/// [BcryptPinHasher]; widget tests plug in a fast fake.
abstract interface class PinHasher {
  Future<String> hash(String pin);
  Future<bool> verify(String pin, String storedHash);
}

/// bcrypt with a cost factor ("log rounds"). Each +1 doubles the work.
/// 10 = the package default; slow enough to make guessing expensive, fast enough
/// (well under a second) on a cheap Android phone. Tests use 4 (the minimum).
///
/// Hashing runs in a separate isolate (Dart's version of a background thread with
/// its own memory) so the UI never freezes while bcrypt works.
class BcryptPinHasher implements PinHasher {
  const BcryptPinHasher({this.logRounds = 10});

  final int logRounds;

  @override
  Future<String> hash(String pin) {
    final rounds = logRounds;
    return Isolate.run(() => BCrypt.hashpw(pin, BCrypt.gensalt(logRounds: rounds)));
  }

  @override
  Future<bool> verify(String pin, String storedHash) {
    return Isolate.run(() => BCrypt.checkpw(pin, storedHash));
  }
}

/// PIN rules: 4 to 6 digits, and not trivially guessable.
/// Returns an error message, or null when the PIN is acceptable.
String? validatePin(String pin) {
  if (!RegExp(r'^\d{4,6}$').hasMatch(pin)) return 'PIN must be 4 to 6 digits.';
  if (pin.split('').toSet().length == 1) return 'PIN cannot be the same digit repeated.';
  const sequences = ['0123456789', '9876543210'];
  if (sequences.any((s) => s.contains(pin))) return 'PIN cannot be a simple sequence like 1234.';
  return null;
}
