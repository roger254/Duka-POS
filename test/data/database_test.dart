import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:duka_pos/src/auth/permission.dart';
import 'package:duka_pos/src/data/database.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;

  setUp(() {
    // Fresh in-memory SQLite for every test: fast, isolated, nothing on disk.
    db = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() => db.close());

  Future<int> addProduct({String name = 'Socket 13A', int priceCents = 45000}) async {
    final taxB = await (db.select(db.taxClasses)..where((t) => t.code.equals('B'))).getSingle();
    return db.into(db.products).insert(
      ProductsCompanion.insert(name: name, taxClassId: taxB.id, sellPriceCents: priceCents),
    );
  }

  Future<int> addLedger(int productId, int deltaMilli, [LedgerReason reason = LedgerReason.stockIn]) {
    return db.into(db.stockLedger).insert(
      StockLedgerCompanion.insert(productId: productId, qtyDeltaMilli: deltaMilli, reason: reason),
    );
  }

  test('seeds the five KRA tax classes on first open', () async {
    final rows = await db.select(db.taxClasses).get();
    expect(rows.map((r) => r.code), ['A', 'B', 'C', 'D', 'E']);
    expect(rows.firstWhere((r) => r.code == 'B').rateBp, 1600);
  });

  test('foreign keys are enforced (product needs a real tax class)', () async {
    expect(
      () => db.into(db.products).insert(
        ProductsCompanion.insert(name: 'Ghost', taxClassId: 999, sellPriceCents: 100),
      ),
      throwsA(isA<SqliteException>()),
    );
  });

  test('negative prices are refused by a CHECK constraint', () async {
    expect(() => addProduct(priceCents: -1), throwsA(isA<SqliteException>()));
  });

  test('a barcode can belong to only one product', () async {
    final a = await addProduct(name: 'A');
    final b = await addProduct(name: 'B');
    await db.into(db.productBarcodes).insert(
      ProductBarcodesCompanion.insert(productId: a, barcode: '6161100000017'),
    );
    expect(
      () => db.into(db.productBarcodes).insert(
        ProductBarcodesCompanion.insert(productId: b, barcode: '6161100000017'),
      ),
      throwsA(isA<SqliteException>()),
    );
  });

  group('stock ledger', () {
    test('stock = sum of ledger entries', () async {
      final p = await addProduct();
      await addLedger(p, 10000); // +10
      await addLedger(p, -3000, LedgerReason.sale); // -3
      await addLedger(p, 500, LedgerReason.adjustment); // +0.5

      final sum = db.stockLedger.qtyDeltaMilli.sum();
      final row = await (db.selectOnly(db.stockLedger)
            ..addColumns([sum])
            ..where(db.stockLedger.productId.equals(p)))
          .getSingle();
      expect(row.read(sum), 7500);
    });

    test('zero-quantity movements are refused', () async {
      final p = await addProduct();
      expect(() => addLedger(p, 0), throwsA(isA<SqliteException>()));
    });

    test('UPDATE is refused by trigger (append-only)', () async {
      final p = await addProduct();
      final id = await addLedger(p, 1000);
      await expectLater(
        (db.update(db.stockLedger)..where((e) => e.id.equals(id)))
            .write(const StockLedgerCompanion(qtyDeltaMilli: Value(5000))),
        throwsA(
          isA<SqliteException>().having((e) => e.message, 'message', contains('append-only')),
        ),
      );
    });

    test('DELETE is refused by trigger (append-only)', () async {
      final p = await addProduct();
      await addLedger(p, 1000);
      await expectLater(
        db.delete(db.stockLedger).go(),
        throwsA(
          isA<SqliteException>().having((e) => e.message, 'message', contains('append-only')),
        ),
      );
      expect(await db.select(db.stockLedger).get(), hasLength(1));
    });

    test('reason is stored by enum name', () async {
      final p = await addProduct();
      await addLedger(p, -1000, LedgerReason.sale);
      final raw = await db.customSelect('SELECT reason FROM stock_ledger').getSingle();
      expect(raw.read<String>('reason'), 'sale');
    });
  });

  group('users and permissions', () {
    test('permissions are unique per user and removed with the user', () async {
      final u = await db.into(db.users).insert(UsersCompanion.insert(name: 'Wanjiku', pinHash: 'x'));
      await db.into(db.userPermissions).insert(
        UserPermissionsCompanion.insert(userId: u, permission: Permission.sell),
      );
      expect(
        () => db.into(db.userPermissions).insert(
          UserPermissionsCompanion.insert(userId: u, permission: Permission.sell),
        ),
        throwsA(isA<SqliteException>()),
      );

      await (db.delete(db.users)..where((t) => t.id.equals(u))).go();
      expect(await db.select(db.userPermissions).get(), isEmpty);
    });

    test('user names are unique', () async {
      await db.into(db.users).insert(UsersCompanion.insert(name: 'Otieno', pinHash: 'x'));
      expect(
        () => db.into(db.users).insert(UsersCompanion.insert(name: 'Otieno', pinHash: 'y')),
        throwsA(isA<SqliteException>()),
      );
    });
  });

  test('schemaVersion is 1 (bump it with a migration on every schema change)', () {
    expect(db.schemaVersion, 1);
  });
}
