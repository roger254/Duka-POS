import 'package:drift/native.dart';
import 'package:duka_pos/src/auth/auth_service.dart';
import 'package:duka_pos/src/auth/session.dart';
import 'package:duka_pos/src/core/errors.dart';
import 'package:duka_pos/src/data/database.dart';
import 'package:duka_pos/src/shop/shop_settings_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

void main() {
  late AppDatabase db;
  late ShopSettingsRepository repo;
  late Session owner;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    repo = ShopSettingsRepository(db);
    owner = await AuthService(
      db,
      const FakePinHasher(),
    ).completeSetup(shopName: 'Test Duka', themeSeedArgb: 0xFF1F6F43, ownerName: 'Amina', pin: '2580');
  });
  tearDown(() => db.close());

  Future<ShopSettings> settings() async => (await repo.watch().first)!;

  test('receipt details are trimmed, the KRA PIN upper-cased, blanks clear them', () async {
    await repo.update(
      owner,
      phone: ' 0712 345678 ',
      location: 'Moi Avenue',
      kraPin: 'p051234567x',
      receiptFooter: 'Karibu',
    );
    final s = await settings();
    expect((s.phone, s.location, s.kraPin, s.receiptFooter), ('0712 345678', 'Moi Avenue', 'P051234567X', 'Karibu'));

    // null = leave alone; '' = remove.
    await repo.update(owner, shopName: 'Test Duka 2', phone: '');
    final t = await settings();
    expect((t.shopName, t.phone, t.kraPin), ('Test Duka 2', null, 'P051234567X'));
  });

  test('a KRA PIN or phone that looks wrong is refused with a clear message', () async {
    expect(() => repo.update(owner, kraPin: '12345'), throwsA(isA<UserInputException>()));
    expect(() => repo.update(owner, phone: '07-12'), throwsA(isA<UserInputException>()));
    expect((await settings()).kraPin, isNull);
  });

  test('opening hours are stored as HH:mm, blanks clear them, nonsense is refused', () async {
    await repo.update(owner, openTime: '8:00', closeTime: '19.30');
    var s = await settings();
    expect((s.openTime, s.closeTime), ('08:00', '19:30'));

    for (final bad in ['25:00', '7pm', '19:60', '1900']) {
      expect(() => repo.update(owner, closeTime: bad), throwsA(isA<UserInputException>()), reason: bad);
    }
    await repo.update(owner, openTime: '');
    s = await settings();
    expect((s.openTime, s.closeTime), (null, '19:30'));
  });
}
