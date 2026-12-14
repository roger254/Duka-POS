import 'package:drift/native.dart';
import 'package:duka_pos/src/auth/auth_service.dart';
import 'package:duka_pos/src/auth/permission.dart';
import 'package:duka_pos/src/auth/pin_hasher.dart';
import 'package:duka_pos/src/auth/session.dart';
import 'package:duka_pos/src/data/database.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

void main() {
  late AppDatabase db;
  late FakeClock clock;
  late AuthService auth;
  late StaffService staff;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    clock = FakeClock();
    auth = AuthService(db, const FakePinHasher(), clock: clock.call);
    staff = StaffService(db, const FakePinHasher());
  });
  tearDown(() => db.close());

  Future<Session> setUpShop() => auth.completeSetup(
    shopName: 'Mwangi Electricals',
    themeSeedArgb: 0xFF1565C0,
    ownerName: 'Mwangi',
    pin: '2580',
  );

  group('validatePin', () {
    test('accepts 4-6 digit non-trivial PINs', () {
      expect(validatePin('2580'), isNull);
      expect(validatePin('739164'), isNull);
    });
    test('rejects bad PINs', () {
      for (final bad in ['123', '1234567', '12a4', '0000', '1234', '9876', '']) {
        expect(validatePin(bad), isNotNull, reason: bad);
      }
    });
  });

  group('first-run setup', () {
    test('creates shop settings and owner with every permission', () async {
      expect(await auth.isSetUp(), isFalse);
      final session = await setUpShop();
      expect(await auth.isSetUp(), isTrue);
      expect(session.user.isOwner, isTrue);
      expect(Permission.values.every(session.can), isTrue);
      final settings = await db.select(db.shopSettingsTable).getSingle();
      expect(settings.shopName, 'Mwangi Electricals');
      expect(settings.themeSeedArgb, 0xFF1565C0);
    });

    test('cannot run twice', () async {
      await setUpShop();
      expect(setUpShop, throwsA(isA<AuthInputException>()));
    });

    test('weak PIN is refused and nothing is saved', () async {
      await expectLater(
        auth.completeSetup(shopName: 'X', themeSeedArgb: 0, ownerName: 'Y', pin: '1111'),
        throwsA(isA<AuthInputException>()),
      );
      expect(await auth.isSetUp(), isFalse);
      expect(await db.select(db.users).get(), isEmpty);
    });
  });

  group('login', () {
    test('right PIN logs in, wrong PIN counts down', () async {
      final owner = (await setUpShop()).user;
      expect(await auth.login(owner.id, '2580'), isA<LoginOk>());
      final wrong = await auth.login(owner.id, '0001');
      expect(wrong, isA<LoginWrongPin>().having((r) => r.attemptsLeft, 'left', 4));
    });

    test('5 wrong PINs lock for 30 s, even the right PIN is refused while locked', () async {
      final owner = (await setUpShop()).user;
      for (var i = 0; i < 4; i++) {
        expect(await auth.login(owner.id, '0001'), isA<LoginWrongPin>());
      }
      final fifth = await auth.login(owner.id, '0001');
      expect(fifth, isA<LoginLockedOut>().having((r) => r.remaining, 'lock', const Duration(seconds: 30)));
      expect(await auth.login(owner.id, '2580'), isA<LoginLockedOut>());

      clock.advance(const Duration(seconds: 31));
      expect(await auth.login(owner.id, '2580'), isA<LoginOk>());
    });

    test('lockout doubles on repeated failures, capped at 5 minutes', () async {
      final owner = (await setUpShop()).user;
      Duration? lastLock;
      for (var i = 0; i < 12; i++) {
        final r = await auth.login(owner.id, '0001');
        if (r is LoginLockedOut) {
          lastLock = r.remaining;
          clock.advance(r.remaining + const Duration(seconds: 1));
        }
      }
      expect(lastLock, const Duration(minutes: 5));
    });

    test('deactivated staff cannot log in', () async {
      final owner = await setUpShop();
      final id = await staff.addStaff(owner, name: 'Akinyi', pin: '4826', permissions: {Permission.sell});
      await staff.setActive(owner, id, active: false);
      expect(await auth.login(id, '4826'), isA<LoginUnknownUser>());
    });
  });

  group('staff management', () {
    test('owner adds a cashier who gets exactly the granted permissions', () async {
      final owner = await setUpShop();
      final id = await staff.addStaff(
        owner,
        name: 'Akinyi',
        pin: '4826',
        permissions: RolePreset.cashier.permissions,
      );
      final result = await auth.login(id, '4826') as LoginOk;
      expect(result.session.can(Permission.sell), isTrue);
      expect(result.session.can(Permission.manageUsers), isFalse);
      expect(result.session.can(Permission.adjustStock), isFalse);
    });

    test('a cashier cannot add staff (checked in the service, not just the UI)', () async {
      final owner = await setUpShop();
      final id = await staff.addStaff(owner, name: 'Akinyi', pin: '4826', permissions: {Permission.sell});
      final cashier = (await auth.login(id, '4826') as LoginOk).session;
      expect(
        () => staff.addStaff(cashier, name: 'Hacker', pin: '7391', permissions: Permission.values.toSet()),
        throwsA(isA<PermissionDenied>()),
      );
    });

    test('owner cannot be deactivated or have permissions edited', () async {
      final owner = await setUpShop();
      expect(() => staff.setActive(owner, owner.user.id, active: false), throwsA(isA<AuthInputException>()));
      expect(() => staff.setPermissions(owner, owner.user.id, {}), throwsA(isA<AuthInputException>()));
    });

    test('permissions can be changed and are listed per staff member', () async {
      final owner = await setUpShop();
      final id = await staff.addStaff(owner, name: 'Otieno', pin: '4826', permissions: {Permission.sell});
      await staff.setPermissions(owner, id, {Permission.stockIn, Permission.viewStockLevels});
      final list = await staff.watchStaff().first;
      expect(list.map((m) => m.user.name), ['Mwangi', 'Otieno']); // owner first
      expect(list[1].permissions, {Permission.stockIn, Permission.viewStockLevels});
    });

    test('duplicate staff names are refused with a friendly message', () async {
      final owner = await setUpShop();
      await staff.addStaff(owner, name: 'Otieno', pin: '4826', permissions: {});
      expect(
        () => staff.addStaff(owner, name: ' Otieno ', pin: '7391', permissions: {}),
        throwsA(isA<AuthInputException>()),
      );
    });

    test('staff can change their own PIN; only owner changes owner PIN', () async {
      final owner = await setUpShop();
      final id = await staff.addStaff(owner, name: 'Otieno', pin: '4826', permissions: {});
      final otieno = (await auth.login(id, '4826') as LoginOk).session;
      await staff.resetPin(otieno, id, '7391');
      expect(await auth.login(id, '7391'), isA<LoginOk>());
      expect(() => staff.resetPin(otieno, owner.user.id, '1357'), throwsA(isA<PermissionDenied>()));
    });
  });

  test('real bcrypt hashes and verifies (cost 4 for speed)', () async {
    const hasher = BcryptPinHasher(logRounds: 4);
    final h = await hasher.hash('2580');
    expect(h, startsWith(r'$2'));
    expect(h, isNot(contains('2580')));
    expect(await hasher.verify('2580', h), isTrue);
    expect(await hasher.verify('2581', h), isFalse);
  });
}
