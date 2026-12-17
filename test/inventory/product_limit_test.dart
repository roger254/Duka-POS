import 'package:drift/native.dart';
import 'package:duka_pos/src/auth/auth_service.dart';
import 'package:duka_pos/src/auth/session.dart';
import 'package:duka_pos/src/core/errors.dart';
import 'package:duka_pos/src/core/money.dart';
import 'package:duka_pos/src/data/database.dart';
import 'package:duka_pos/src/inventory/inventory_service.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

void main() {
  late AppDatabase db;
  late Session owner;
  late int vat;
  int? limit;

  InventoryService inv() => InventoryService(db, productLimit: () => limit);

  ProductInput item(String name, {bool active = true}) =>
      ProductInput(name: name, taxClassId: vat, sellPrice: Money.shillings(50), active: active);

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    owner = await AuthService(
      db,
      const FakePinHasher(),
    ).completeSetup(shopName: 'Test Duka', themeSeedArgb: 0xFF1F6F43, ownerName: 'Amina', pin: '2580');
    vat = (await inv().defaultTaxClass()).id;
    limit = 2;
  });
  tearDown(() => db.close());

  test('the trial stops new active products at the limit', () async {
    await inv().createProduct(owner, item('A'));
    final b = await inv().createProduct(owner, item('B'));
    await expectLater(inv().createProduct(owner, item('C')), throwsA(isA<ProductLimitReached>()));
    // Switched-off products don't count, and editing an active one is fine.
    await inv().createProduct(owner, item('Old stock', active: false));
    await inv().updateProduct(owner, b, item('B renamed'));

    // Switching one off makes room; switching it back on when full is refused.
    await inv().updateProduct(owner, b, item('B renamed', active: false));
    await inv().createProduct(owner, item('C'));
    await expectLater(inv().updateProduct(owner, b, item('B renamed')), throwsA(isA<ProductLimitReached>()));
  });

  test('no limit (paid plan, or the Hub is not required)', () async {
    limit = null;
    for (final name in ['A', 'B', 'C', 'D']) {
      await inv().createProduct(owner, item(name));
    }
    expect(await db.select(db.products).get(), hasLength(4));
  });
}
