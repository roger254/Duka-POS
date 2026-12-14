import 'package:drift/native.dart';
import 'package:duka_pos/src/auth/auth_service.dart';
import 'package:duka_pos/src/auth/permission.dart';
import 'package:duka_pos/src/auth/session.dart';
import 'package:duka_pos/src/core/errors.dart';
import 'package:duka_pos/src/core/money.dart';
import 'package:duka_pos/src/core/quantity.dart';
import 'package:duka_pos/src/core/tax.dart';
import 'package:duka_pos/src/data/database.dart';
import 'package:duka_pos/src/inventory/inventory_service.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

void main() {
  late AppDatabase db;
  late InventoryService inv;
  late Session owner;
  late int vatB;

  /// A session for a staff member with exactly [perms].
  Future<Session> staff(String name, Set<Permission> perms) async {
    final id = await StaffService(db, const FakePinHasher()).addStaff(owner, name: name, pin: '2468', permissions: perms);
    final user = await (db.select(db.users)..where((u) => u.id.equals(id))).getSingle();
    return Session(user: user, permissions: perms);
  }

  ProductInput cable({String name = 'Cable 2.5mm red', List<String> barcodes = const [], String? sku}) => ProductInput(
    name: name,
    sku: sku,
    taxClassId: vatB,
    sellPrice: Money.shillings(120),
    costPrice: Money.shillings(90),
    unit: 'm',
    reorderLevel: Quantity.units(10),
    barcodes: barcodes,
  );

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    inv = InventoryService(db);
    owner = await AuthService(db, const FakePinHasher()).completeSetup(
      shopName: 'Test Duka',
      themeSeedArgb: 0xFF1F6F43,
      ownerName: 'Amina',
      pin: '2580',
    );
    vatB = (await inv.defaultTaxClass()).id;
  });
  tearDown(() => db.close());

  group('VAT maths', () {
    test('VAT inside an inclusive price', () {
      expect(vatInInclusive(Money.shillings(116), 1600), Money.shillings(16));
      expect(vatInInclusive(Money.shillings(108), 800), Money.shillings(8));
      expect(vatInInclusive(Money.shillings(100), 0), Money.zero);
      // 99.99 * 16/116 = 13.7917... -> 13.79
      expect(vatInInclusive(Money.cents(9999), 1600), Money.cents(1379));
      expect(formatRate(1600), '16%');
      expect(formatRate(1250), '12.5%');
    });
  });

  group('products', () {
    test('default tax class is B (VAT 16%)', () async {
      final b = await inv.defaultTaxClass();
      expect((b.code, b.rateBp), ('B', 1600));
    });

    test('create, then list with tax class, barcodes and zero stock', () async {
      await inv.createProduct(owner, cable(barcodes: [' 6001234 ', '6001234', 'OWN-1']));
      final list = await inv.watchProducts().first;
      expect(list, hasLength(1));
      final v = list.single;
      expect(v.product.name, 'Cable 2.5mm red');
      expect(v.taxClass.code, 'B');
      expect(v.barcodes, ['6001234', 'OWN-1']); // trimmed, duplicates dropped
      expect(v.onHand, Quantity.zero);
      expect(v.sellPrice, Money.shillings(120));
    });

    test('search by name part, SKU part and whole barcode', () async {
      await inv.createProduct(owner, cable(sku: 'CBL-25R', barcodes: ['6001234']));
      await inv.createProduct(owner, cable(name: 'Socket double', barcodes: ['7009999']));
      Future<List<String>> names(String q) async =>
          [for (final v in await inv.watchProducts(search: q).first) v.product.name];

      expect(await names('cable'), ['Cable 2.5mm red']); // case-insensitive
      expect(await names('25R'), ['Cable 2.5mm red']);
      expect(await names('7009999'), ['Socket double']);
      expect(await names('700'), isEmpty); // barcodes match whole only
      expect(await names(''), hasLength(2));
    });

    test('friendly errors for empty name, duplicate SKU and duplicate barcode', () async {
      await inv.createProduct(owner, cable(sku: 'CBL', barcodes: ['111']));
      await expectLater(
        inv.createProduct(owner, cable(name: '  ')),
        throwsA(isA<UserInputException>().having((e) => e.message, 'message', 'Enter the product name.')),
      );
      await expectLater(
        inv.createProduct(owner, cable(name: 'Other', sku: 'CBL')),
        throwsA(isA<UserInputException>().having((e) => e.message, 'message', contains('already used by'))),
      );
      await expectLater(
        inv.createProduct(owner, cable(name: 'Other', barcodes: ['111'])),
        throwsA(isA<UserInputException>().having((e) => e.message, 'message', contains('already on Cable'))),
      );
    });

    test('update keeps own barcode/SKU, replaces barcode list, can deactivate', () async {
      final id = await inv.createProduct(owner, cable(sku: 'CBL', barcodes: ['111', '222']));
      await inv.updateProduct(
        owner,
        id,
        ProductInput(name: 'Cable red', sku: 'CBL', taxClassId: vatB, sellPrice: Money.shillings(130), barcodes: ['222', '333'], active: false),
      );
      expect(await inv.watchProducts().first, isEmpty); // inactive hidden by default
      final v = (await inv.getProduct(id))!;
      expect(v.product.name, 'Cable red');
      expect(v.barcodes, ['222', '333']);
      expect(v.product.active, isFalse);
      expect(await inv.findByBarcode('111'), isNull);
      expect((await inv.findByBarcode('333'))!.product.id, id);
    });

    test('a cashier cannot create products', () async {
      final cashier = await staff('Brian', RolePreset.cashier.permissions);
      await expectLater(inv.createProduct(cashier, cable()), throwsA(isA<PermissionDenied>()));
    });
  });

  group('stock', () {
    test('stock in adds up; adjustment subtracts; history newest first with user name', () async {
      final id = await inv.createProduct(owner, cable());
      await inv.stockIn(owner, id, Quantity.tryParse('25.5')!, unitCost: Money.shillings(88), reference: 'DN-42');
      await inv.stockIn(owner, id, Quantity.units(10));
      await inv.adjust(owner, id, -Quantity.units(3), reason: 'Cut wrong length');

      final v = (await inv.getProduct(id))!;
      expect(v.onHand.format(), '32.5');

      final history = await inv.watchHistory(id).first;
      expect(history.map((h) => h.$1.reason), [LedgerReason.adjustment, LedgerReason.stockIn, LedgerReason.stockIn]);
      expect(history.first.$2, 'Amina');
      expect(history.last.$1.reference, 'DN-42');
      expect(history.last.$1.unitCostCents, 8800);
    });

    test('low stock: at or below the reorder level', () async {
      final id = await inv.createProduct(owner, cable()); // reorder at 10
      await inv.createProduct(owner, ProductInput(name: 'No level', taxClassId: vatB, sellPrice: Money.shillings(5)));
      expect([for (final v in await inv.watchProducts(lowOnly: true).first) v.product.name], ['Cable 2.5mm red']);
      await inv.stockIn(owner, id, Quantity.units(11));
      expect(await inv.watchProducts(lowOnly: true).first, isEmpty);
      await inv.adjust(owner, id, -Quantity.units(1), reason: 'Damaged');
      expect(await inv.watchProducts(lowOnly: true).first, hasLength(1)); // 10 <= 10
    });

    test('validation and permissions', () async {
      final id = await inv.createProduct(owner, cable());
      await expectLater(inv.stockIn(owner, id, Quantity.zero), throwsA(isA<UserInputException>()));
      // A barcode scanned into a quantity box must never become stock.
      await expectLater(
        inv.stockIn(owner, id, Quantity.units(6001234567890)),
        throwsA(isA<UserInputException>().having((e) => e.message, 'message', contains('looks wrong'))),
      );
      await expectLater(
        inv.adjust(owner, id, -Quantity.units(200000), reason: 'x'),
        throwsA(isA<UserInputException>()),
      );
      await expectLater(inv.adjust(owner, id, Quantity.units(1), reason: '  '), throwsA(isA<UserInputException>()));

      final storekeeper = await staff('Wanjiru', RolePreset.storekeeper.permissions);
      await inv.stockIn(storekeeper, id, Quantity.units(5)); // allowed
      await expectLater(
        inv.adjust(storekeeper, id, -Quantity.units(1), reason: 'Lost'),
        throwsA(isA<PermissionDenied>()),
      );
    });

    test('no stock movements on a deactivated product', () async {
      final id = await inv.createProduct(owner, cable());
      await inv.updateProduct(owner, id, ProductInput(name: 'Cable', taxClassId: vatB, sellPrice: Money.shillings(1), active: false));
      await expectLater(inv.stockIn(owner, id, Quantity.units(1)), throwsA(isA<UserInputException>()));
    });
  });
}
