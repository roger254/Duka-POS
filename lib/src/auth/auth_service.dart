import 'package:drift/drift.dart';

import '../core/errors.dart';
import '../data/database.dart';
import 'permission.dart';
import 'pin_hasher.dart';
import 'session.dart';

/// Result of a login attempt.
///
/// Dart idea: a `sealed` class has a fixed set of subclasses, so a `switch`
/// over it must handle every case (the compiler checks it), like a Java sealed
/// interface + pattern-matching switch.
sealed class LoginResult {
  const LoginResult();
}

class LoginOk extends LoginResult {
  const LoginOk(this.session);
  final Session session;
}

class LoginWrongPin extends LoginResult {
  const LoginWrongPin(this.attemptsLeft);
  final int attemptsLeft;
}

class LoginLockedOut extends LoginResult {
  const LoginLockedOut(this.remaining);
  final Duration remaining;
}

class LoginUnknownUser extends LoginResult {
  const LoginUnknownUser();
}

/// Thrown for invalid input the user can fix (bad PIN, duplicate name...).
class AuthInputException extends UserInputException {
  const AuthInputException(super.message);
}

/// First-run setup and login.
class AuthService {
  AuthService(this._db, this._hasher, {DateTime Function()? clock}) : _now = clock ?? DateTime.now;

  final AppDatabase _db;
  final PinHasher _hasher;
  final DateTime Function() _now;

  /// Wrong PINs allowed before a lockout. Lockout starts at 30 s and doubles
  /// with each further wrong PIN, up to 5 minutes. Kept in memory: restarting
  /// the app resets it, which is acceptable for a shop till.
  static const int maxAttempts = 5;
  static const Duration firstLockout = Duration(seconds: 30);
  static const Duration maxLockout = Duration(minutes: 5);

  final Map<int, _Attempts> _attempts = {};

  /// True once the setup wizard has been completed (shop settings + owner exist).
  Future<bool> isSetUp() async {
    final settings = await _db.select(_db.shopSettingsTable).getSingleOrNull();
    return settings != null;
  }

  /// Creates the shop settings and the owner account in ONE transaction:
  /// either both are saved or neither is.
  Future<Session> completeSetup({
    required String shopName,
    required int themeSeedArgb,
    Uint8List? logo,
    required String ownerName,
    required String pin,
  }) async {
    final name = ownerName.trim();
    final shop = shopName.trim();
    if (shop.isEmpty) throw const AuthInputException('Enter the shop name.');
    if (name.isEmpty) throw const AuthInputException('Enter the owner name.');
    final pinError = validatePin(pin);
    if (pinError != null) throw AuthInputException(pinError);
    if (await isSetUp()) throw const AuthInputException('This shop is already set up.');

    final hash = await _hasher.hash(pin);
    final ownerId = await _db.transaction(() async {
      await _db
          .into(_db.shopSettingsTable)
          .insert(
            ShopSettingsTableCompanion.insert(
              id: const Value(1),
              shopName: shop,
              themeSeedArgb: Value(themeSeedArgb),
              logo: Value(logo),
            ),
          );
      return _db.into(_db.users).insert(UsersCompanion.insert(name: name, pinHash: hash, isOwner: const Value(true)));
    });
    final owner = await (_db.select(_db.users)..where((u) => u.id.equals(ownerId))).getSingle();
    return Session(user: owner, permissions: Permission.values.toSet());
  }

  /// Active users for the login screen, owner first, then by name.
  Stream<List<User>> watchLoginUsers() {
    return (_db.select(_db.users)
          ..where((u) => u.active.equals(true))
          ..orderBy([(u) => OrderingTerm.desc(u.isOwner), (u) => OrderingTerm.asc(u.name)]))
        .watch();
  }

  Future<LoginResult> login(int userId, String pin) async {
    final user = await (_db.select(
      _db.users,
    )..where((u) => u.id.equals(userId) & u.active.equals(true))).getSingleOrNull();
    if (user == null) return const LoginUnknownUser();

    final attempts = _attempts.putIfAbsent(userId, _Attempts.new);
    final now = _now();
    final lockedUntil = attempts.lockedUntil;
    if (lockedUntil != null && now.isBefore(lockedUntil)) {
      return LoginLockedOut(lockedUntil.difference(now));
    }

    if (await _hasher.verify(pin, user.pinHash)) {
      _attempts.remove(userId);
      return LoginOk(Session(user: user, permissions: await permissionsOf(user)));
    }

    attempts.failures++;
    if (attempts.failures >= maxAttempts) {
      final extra = attempts.failures - maxAttempts; // 0, 1, 2...
      final seconds = firstLockout.inSeconds * (1 << extra.clamp(0, 10));
      final lock = Duration(seconds: seconds.clamp(0, maxLockout.inSeconds));
      attempts.lockedUntil = now.add(lock);
      return LoginLockedOut(lock);
    }
    return LoginWrongPin(maxAttempts - attempts.failures);
  }

  Future<Set<Permission>> permissionsOf(User user) async {
    if (user.isOwner) return Permission.values.toSet();
    final rows = await (_db.select(_db.userPermissions)..where((p) => p.userId.equals(user.id))).get();
    return rows.map((r) => r.permission).toSet();
  }
}

class _Attempts {
  int failures = 0;
  DateTime? lockedUntil;
}

/// A staff member plus their granted permissions, for the staff screen.
class StaffMember {
  const StaffMember(this.user, this.permissions);
  final User user;
  final Set<Permission> permissions;
}

/// Adding and managing staff. Every method checks the *actor's* permission,
/// so a cashier can't call these even if a screen bug exposed a button.
class StaffService {
  StaffService(this._db, this._hasher);

  final AppDatabase _db;
  final PinHasher _hasher;

  void _require(Session actor) {
    if (!actor.can(Permission.manageUsers)) throw const PermissionDenied(Permission.manageUsers);
  }

  Stream<List<StaffMember>> watchStaff() {
    final query = _db.select(_db.users).join([
      leftOuterJoin(_db.userPermissions, _db.userPermissions.userId.equalsExp(_db.users.id)),
    ])..orderBy([OrderingTerm.desc(_db.users.isOwner), OrderingTerm.asc(_db.users.name)]);

    return query.watch().map((rows) {
      final byId = <int, StaffMember>{};
      for (final row in rows) {
        final user = row.readTable(_db.users);
        final perm = row.readTableOrNull(_db.userPermissions)?.permission;
        final member = byId.putIfAbsent(user.id, () => StaffMember(user, <Permission>{}));
        if (perm != null) member.permissions.add(perm);
      }
      return byId.values.toList();
    });
  }

  Future<int> addStaff(
    Session actor, {
    required String name,
    required String pin,
    required Set<Permission> permissions,
  }) async {
    _require(actor);
    final trimmed = name.trim();
    if (trimmed.isEmpty) throw const AuthInputException('Enter a name.');
    final pinError = validatePin(pin);
    if (pinError != null) throw AuthInputException(pinError);
    final exists = await (_db.select(_db.users)..where((u) => u.name.equals(trimmed))).getSingleOrNull();
    if (exists != null) throw AuthInputException('"$trimmed" already exists. Use another name.');

    final hash = await _hasher.hash(pin);
    return _db.transaction(() async {
      final id = await _db.into(_db.users).insert(UsersCompanion.insert(name: trimmed, pinHash: hash));
      await _writePermissions(id, permissions);
      return id;
    });
  }

  Future<void> setPermissions(Session actor, int userId, Set<Permission> permissions) async {
    _require(actor);
    final target = await _get(userId);
    if (target.isOwner) throw const AuthInputException('The owner always has every permission.');
    await _db.transaction(() async {
      await (_db.delete(_db.userPermissions)..where((p) => p.userId.equals(userId))).go();
      await _writePermissions(userId, permissions);
    });
  }

  Future<void> setActive(Session actor, int userId, {required bool active}) async {
    _require(actor);
    final target = await _get(userId);
    if (target.isOwner) throw const AuthInputException('The owner account cannot be deactivated.');
    if (target.id == actor.user.id) throw const AuthInputException('You cannot deactivate yourself.');
    await (_db.update(_db.users)..where((u) => u.id.equals(userId))).write(UsersCompanion(active: Value(active)));
  }

  Future<void> resetPin(Session actor, int userId, String newPin) async {
    final changingOwnPin = actor.user.id == userId;
    if (!changingOwnPin) _require(actor);
    final target = await _get(userId);
    if (target.isOwner && !changingOwnPin) {
      throw const AuthInputException("Only the owner can change the owner's PIN.");
    }
    final pinError = validatePin(newPin);
    if (pinError != null) throw AuthInputException(pinError);
    final hash = await _hasher.hash(newPin);
    await (_db.update(_db.users)..where((u) => u.id.equals(userId))).write(UsersCompanion(pinHash: Value(hash)));
  }

  /// Everyone may choose their own screen language; nobody else's.
  /// Returns the updated user so the caller can refresh the session.
  Future<User> setOwnLanguage(Session actor, String? languageCode) async {
    if (languageCode != null && !const {'en', 'sw'}.contains(languageCode)) {
      throw const AuthInputException('Unsupported language.');
    }
    await (_db.update(
      _db.users,
    )..where((u) => u.id.equals(actor.user.id))).write(UsersCompanion(languageCode: Value(languageCode)));
    return _get(actor.user.id);
  }

  /// Everyone may choose light or dark screens for themselves (null = default).
  Future<User> setOwnTheme(Session actor, ThemeChoice? choice) async {
    await (_db.update(
      _db.users,
    )..where((u) => u.id.equals(actor.user.id))).write(UsersCompanion(themeChoice: Value(choice)));
    return _get(actor.user.id);
  }

  /// Everyone may switch high contrast (stronger text and borders) on for themselves.
  Future<User> setOwnHighContrast(Session actor, bool on) async {
    await (_db.update(
      _db.users,
    )..where((u) => u.id.equals(actor.user.id))).write(UsersCompanion(highContrast: Value(on)));
    return _get(actor.user.id);
  }

  Future<User> _get(int userId) => (_db.select(_db.users)..where((u) => u.id.equals(userId))).getSingle();

  Future<void> _writePermissions(int userId, Set<Permission> permissions) async {
    await _db.batch((b) {
      b.insertAll(_db.userPermissions, [
        for (final p in permissions) UserPermissionsCompanion.insert(userId: userId, permission: p),
      ]);
    });
  }
}
