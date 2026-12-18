import 'dart:io';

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
    return db
        .into(db.products)
        .insert(ProductsCompanion.insert(name: name, taxClassId: taxB.id, sellPriceCents: priceCents));
  }

  Future<int> addLedger(int productId, int deltaMilli, [LedgerReason reason = LedgerReason.stockIn]) {
    return db
        .into(db.stockLedger)
        .insert(StockLedgerCompanion.insert(productId: productId, qtyDeltaMilli: deltaMilli, reason: reason));
  }

  test('seeds the five KRA tax classes on first open', () async {
    final rows = await db.select(db.taxClasses).get();
    expect(rows.map((r) => r.code), ['A', 'B', 'C', 'D', 'E']);
    expect(rows.firstWhere((r) => r.code == 'B').rateBp, 1600);
  });

  test('foreign keys are enforced (product needs a real tax class)', () async {
    expect(
      () => db.into(db.products).insert(ProductsCompanion.insert(name: 'Ghost', taxClassId: 999, sellPriceCents: 100)),
      throwsA(isA<SqliteException>()),
    );
  });

  test('negative prices are refused by a CHECK constraint', () async {
    expect(() => addProduct(priceCents: -1), throwsA(isA<SqliteException>()));
  });

  test('a barcode can belong to only one product', () async {
    final a = await addProduct(name: 'A');
    final b = await addProduct(name: 'B');
    await db.into(db.productBarcodes).insert(ProductBarcodesCompanion.insert(productId: a, barcode: '6161100000017'));
    expect(
      () => db.into(db.productBarcodes).insert(ProductBarcodesCompanion.insert(productId: b, barcode: '6161100000017')),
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
      final row =
          await (db.selectOnly(db.stockLedger)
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
        (db.update(
          db.stockLedger,
        )..where((e) => e.id.equals(id))).write(const StockLedgerCompanion(qtyDeltaMilli: Value(5000))),
        throwsA(isA<SqliteException>().having((e) => e.message, 'message', contains('append-only'))),
      );
    });

    test('DELETE is refused by trigger (append-only)', () async {
      final p = await addProduct();
      await addLedger(p, 1000);
      await expectLater(
        db.delete(db.stockLedger).go(),
        throwsA(isA<SqliteException>().having((e) => e.message, 'message', contains('append-only'))),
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
      await db.into(db.userPermissions).insert(UserPermissionsCompanion.insert(userId: u, permission: Permission.sell));
      expect(
        () =>
            db.into(db.userPermissions).insert(UserPermissionsCompanion.insert(userId: u, permission: Permission.sell)),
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

  group('sales', () {
    Future<(int, int)> addSale() async {
      final u = await db.into(db.users).insert(UsersCompanion.insert(name: 'Brian', pinHash: 'x'));
      final p = await addProduct();
      final sale = await db
          .into(db.sales)
          .insert(SalesCompanion.insert(status: SaleStatus.paid, userId: u, totalCents: 45000, vatCents: 6207));
      await db
          .into(db.saleLines)
          .insert(
            SaleLinesCompanion.insert(
              saleId: sale,
              productId: p,
              productName: 'Socket 13A',
              unit: 'pc',
              qtyMilli: 1000,
              unitPriceCents: 45000,
              taxCode: 'B',
              taxRateBp: 1600,
              lineTotalCents: 45000,
              vatCents: 6207,
            ),
          );
      await db
          .into(db.payments)
          .insert(PaymentsCompanion.insert(saleId: sale, method: PaymentMethod.cash, amountCents: 45000));
      return (sale, u);
    }

    test('sale lines cannot be edited or deleted', () async {
      await addSale();
      final appendOnly = throwsA(isA<SqliteException>().having((e) => e.message, 'message', contains('append-only')));
      await expectLater(db.customStatement('UPDATE sale_lines SET qty_milli = 2000'), appendOnly);
      await expectLater(db.delete(db.saleLines).go(), appendOnly);
      await expectLater(db.customStatement('UPDATE payments SET amount_cents = 1'), appendOnly);
      await expectLater(db.delete(db.payments).go(), appendOnly);
    });

    test('the sale header itself can be marked cancelled', () async {
      final (sale, u) = await addSale();
      await (db.update(db.sales)..where((s) => s.id.equals(sale))).write(
        SalesCompanion(
          status: const Value(SaleStatus.cancelled),
          cancelledBy: Value(u),
          cancelReason: const Value('Wrong item'),
        ),
      );
      expect((await db.select(db.sales).getSingle()).status, SaleStatus.cancelled);
    });
  });

  const latest = 13;

  test('schemaVersion is $latest (bump it with a migration on every schema change)', () {
    expect(db.schemaVersion, latest);
  });

  /// Turns a freshly created (latest) database back into the shape of [version]
  /// by removing everything added after it, so a test can fake an older file.
  /// (The v1 users table is rebuilt by the v1 test itself.)
  Future<void> downgradeTo(AppDatabase d, int version) async {
    if (version < 13) {
      await d.customStatement('DROP TABLE app_log');
    }
    if (version < 12) {
      for (final c in ['open_time', 'close_time']) {
        await d.customStatement('ALTER TABLE shop_settings DROP COLUMN $c');
      }
    }
    if (version < 11) {
      final objects = await d
          .customSelect(
            "SELECT type, name FROM sqlite_master WHERE (type = 'trigger' AND name LIKE 'sync\\_%' ESCAPE '\\') "
            "OR (type = 'index' AND name LIKE '%\\_uuid\\_idx' ESCAPE '\\')",
          )
          .get();
      for (final o in objects) {
        await d.customStatement('DROP ${o.read<String>('type').toUpperCase()} ${o.read<String>('name')}');
      }
      await d.customStatement('DROP TABLE sync_outbox');
      await d.customStatement('DROP TABLE sync_state');
      for (final t in [
        'tax_classes',
        'products',
        'stock_ledger',
        'users',
        'sales',
        'sale_lines',
        'payments',
        'shift_logs',
      ]) {
        await d.customStatement('ALTER TABLE $t DROP COLUMN uuid');
      }
      await d.customStatement('ALTER TABLE sales DROP COLUMN receipt_number');
    }
    if (version < 10) {
      await d.customStatement('DROP TABLE shift_logs');
    }
    if (version < 9) {
      for (final c in ['brand_background', 'show_intro', 'dashboard_layout']) {
        await d.customStatement('ALTER TABLE shop_settings DROP COLUMN $c');
      }
    }
    if (version < 8) {
      await d.customStatement('DROP TABLE product_photos');
      await d.customStatement('ALTER TABLE products DROP COLUMN category');
      await d.customStatement('ALTER TABLE users DROP COLUMN high_contrast');
    }
    if (version < 7) {
      await d.customStatement('ALTER TABLE sale_lines DROP COLUMN unit_cost_cents');
    }
    if (version < 6) {
      await d.customStatement('ALTER TABLE users DROP COLUMN theme_choice');
    }
    if (version < 5) {
      await d.customStatement('ALTER TABLE sales DROP COLUMN mpesa_request_id');
    }
    if (version < 4) {
      for (final c in ['phone', 'location', 'kra_pin', 'receipt_footer']) {
        await d.customStatement('ALTER TABLE shop_settings DROP COLUMN $c');
      }
    }
    if (version < 3) {
      // Their triggers and indexes go with them.
      await d.customStatement('DROP TABLE payments');
      await d.customStatement('DROP TABLE sale_lines');
      await d.customStatement('DROP TABLE sales');
    }
  }

  final uuidPattern = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');

  test('a v11 database file is upgraded to v12: shop keeps its settings, no hours yet, still syncs', () async {
    final dir = await Directory.systemTemp.createTemp('duka_migration');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/duka_pos.sqlite');

    final old = AppDatabase(NativeDatabase(file));
    await downgradeTo(old, 11);
    await old.customStatement("INSERT INTO shop_settings (id, shop_name, phone) VALUES (1, 'Mama Duka', '0712')");
    await old.customStatement("INSERT INTO sync_state (key, value) VALUES ('enabled', '1')");
    await old.customStatement('PRAGMA user_version = 11');
    await old.close();

    final upgraded = AppDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);
    final s = await upgraded.select(upgraded.shopSettingsTable).getSingle();
    expect((s.shopName, s.phone, s.openTime, s.closeTime), ('Mama Duka', '0712', null, null));

    // Setting the hours is a shop settings change, so it is queued for the Hub.
    await upgraded
        .update(upgraded.shopSettingsTable)
        .write(const ShopSettingsTableCompanion(openTime: Value('08:00'), closeTime: Value('19:00')));
    final queued = await upgraded.select(upgraded.syncOutbox).get();
    expect(queued.map((e) => (e.entity, e.rowId)), [('shop_settings', 1)]);
    final version = await upgraded.customSelect('PRAGMA user_version').getSingle();
    expect(version.data.values.single, latest);
  });

  test('a v10 database file is upgraded to v11: every row gets its own uuid, guards stay', () async {
    final dir = await Directory.systemTemp.createTemp('duka_migration');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/duka_pos.sqlite');

    final old = AppDatabase(NativeDatabase(file));
    await downgradeTo(old, 10);
    for (final sql in [
      "INSERT INTO users (id, name, pin_hash, is_owner, active) VALUES (1, 'Amina', 'h', 1, 1)",
      "INSERT INTO products (id, name, tax_class_id, sell_price_cents) VALUES (1, 'Bulb', 2, 15000)",
      "INSERT INTO products (id, name, tax_class_id, sell_price_cents) VALUES (2, 'Cable', 2, 12000)",
      "INSERT INTO stock_ledger (product_id, qty_delta_milli, reason) VALUES (1, 5000, 'stockIn')",
      "INSERT INTO stock_ledger (product_id, qty_delta_milli, reason) VALUES (2, 3000, 'stockIn')",
      "INSERT INTO sales (id, status, user_id, total_cents, vat_cents) VALUES (1, 'paid', 1, 15000, 2069)",
      'INSERT INTO sale_lines (sale_id, product_id, product_name, unit, qty_milli, unit_price_cents, tax_code, '
          "tax_rate_bp, line_total_cents, vat_cents) VALUES (1, 1, 'Bulb', 'pc', 1000, 15000, 'B', 1600, 15000, 2069)",
      "INSERT INTO payments (sale_id, method, amount_cents) VALUES (1, 'cash', 15000)",
      "INSERT INTO shift_logs (user_id, event) VALUES (1, 'login')",
    ]) {
      await old.customStatement(sql);
    }
    await old.customStatement('PRAGMA user_version = 10');
    await old.close();

    final upgraded = AppDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);
    final seen = <String>{};
    for (final t in [
      'tax_classes',
      'products',
      'stock_ledger',
      'users',
      'sales',
      'sale_lines',
      'payments',
      'shift_logs',
    ]) {
      final rows = await upgraded.customSelect('SELECT uuid FROM $t').get();
      expect(rows, isNotEmpty, reason: t);
      for (final r in rows) {
        final u = r.read<String?>('uuid');
        expect(u, matches(uuidPattern), reason: t);
        expect(seen.add(u!), isTrue, reason: 'duplicate uuid in $t');
      }
    }
    // The append-only guards are back after the fill-in.
    await expectLater(upgraded.customStatement('UPDATE stock_ledger SET note = 1'), throwsA(isA<SqliteException>()));
    await expectLater(upgraded.customStatement('UPDATE payments SET reference = 1'), throwsA(isA<SqliteException>()));
    final sale = await upgraded.select(upgraded.sales).getSingle();
    expect(sale.receiptNumber, isNull);
    // Not linked: nothing queued for the Hub.
    expect(await upgraded.select(upgraded.syncOutbox).get(), isEmpty);
    final version = await upgraded.customSelect('PRAGMA user_version').getSingle();
    expect(version.data.values.single, latest);
  });

  test('a v12 database file is upgraded to v13: the app_log table exists and starts empty', () async {
    final dir = await Directory.systemTemp.createTemp('duka_migration');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/duka_pos.sqlite');

    final old = AppDatabase(NativeDatabase(file));
    await downgradeTo(old, 12);
    await old.customStatement("INSERT INTO shop_settings (id, shop_name) VALUES (1, 'Mama Duka')");
    await old.customStatement('PRAGMA user_version = 12');
    await old.close();

    final upgraded = AppDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);
    // The shop's data is untouched.
    expect((await upgraded.select(upgraded.shopSettingsTable).getSingle()).shopName, 'Mama Duka');
    // The new table is there and usable.
    expect(await upgraded.select(upgraded.appLog).get(), isEmpty);
    await upgraded.into(upgraded.appLog).insert(AppLogCompanion.insert(source: 'sync', message: 'no network'));
    expect((await upgraded.select(upgraded.appLog).getSingle()).message, 'no network');
    final version = await upgraded.customSelect('PRAGMA user_version').getSingle();
    expect(version.data.values.single, latest);
  });

  group('sync (schema v11)', () {
    Future<List<(String, int)>> outbox() async => [
      for (final e in await (db.select(db.syncOutbox)..orderBy([(o) => OrderingTerm.asc(o.id)])).get())
        (e.entity, e.rowId),
    ];

    Future<void> setFlag(String key) => db.into(db.syncState).insert(SyncStateCompanion.insert(key: key, value: '1'));

    test('new rows get a uuid by themselves, never the same twice', () async {
      final a = await addProduct(name: 'A');
      final b = await addProduct(name: 'B');
      final rows = await (db.select(db.products)..where((p) => p.id.isIn([a, b]))).get();
      expect(rows.map((p) => p.uuid), everyElement(matches(uuidPattern)));
      expect(rows.first.uuid, isNot(rows.last.uuid));
      final taxes = await db.select(db.taxClasses).get();
      expect(taxes.map((t) => t.uuid), everyElement(matches(uuidPattern)));
    });

    test('changes are queued only while sync is enabled, and never while applying', () async {
      await addProduct(name: 'Before linking');
      expect(await outbox(), isEmpty);

      await setFlag('enabled');
      final p = await addProduct(name: 'After linking');
      await db.into(db.productBarcodes).insert(ProductBarcodesCompanion.insert(productId: p, barcode: '6001'));
      await addLedger(p, 2000);
      final userId = await db.into(db.users).insert(UsersCompanion.insert(name: 'Brian', pinHash: 'h'));
      await db
          .into(db.userPermissions)
          .insert(UserPermissionsCompanion.insert(userId: userId, permission: Permission.sell));
      await (db.update(
        db.products,
      )..where((x) => x.id.equals(p))).write(const ProductsCompanion(sellPriceCents: Value(9900)));
      expect(await outbox(), [
        ('products', p),
        ('products', p), // the barcode queues its product
        ('stock_ledger', 1),
        ('users', userId),
        ('users', userId), // the permission queues its person
        ('products', p),
      ]);

      await db.delete(db.syncOutbox).go();
      await setFlag('applying');
      await addProduct(name: 'From the Hub');
      expect(await outbox(), isEmpty);
    });
  });

  test('a v9 database file is upgraded to v10: shift_logs table is created and usable', () async {
    final dir = await Directory.systemTemp.createTemp('duka_migration');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/duka_pos.sqlite');

    final old = AppDatabase(NativeDatabase(file));
    await downgradeTo(old, 9);
    await old.customStatement(
      "INSERT INTO users (id, name, pin_hash, is_owner, active) VALUES (1, 'Amina', 'h', 1, 1)",
    );
    await old.customStatement('PRAGMA user_version = 9');
    await old.close();

    final upgraded = AppDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);
    await upgraded.into(upgraded.shiftLogs).insert(ShiftLogsCompanion.insert(userId: 1, event: ShiftEvent.login));
    final rows = await upgraded.select(upgraded.shiftLogs).get();
    expect(rows.length, 1);
    expect((rows.single.userId, rows.single.event), (1, ShiftEvent.login));
    final version = await upgraded.customSelect('PRAGMA user_version').getSingle();
    expect(version.data.values.single, latest);
  });

  test('a v8 database file is upgraded to v9: shop keeps its name, tour on, default dashboard', () async {
    final dir = await Directory.systemTemp.createTemp('duka_migration');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/duka_pos.sqlite');

    final old = AppDatabase(NativeDatabase(file));
    await downgradeTo(old, 8);
    await old.customStatement("INSERT INTO shop_settings (id, shop_name) VALUES (1, 'Mama Duka')");
    await old.customStatement('PRAGMA user_version = 8');
    await old.close();

    final upgraded = AppDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);
    final s = await upgraded.select(upgraded.shopSettingsTable).getSingle();
    expect((s.shopName, s.brandBackground, s.showIntro, s.dashboardLayout), ('Mama Duka', null, true, null));
    final version = await upgraded.customSelect('PRAGMA user_version').getSingle();
    expect(version.data.values.single, latest);
  });

  test('a v7 database file is upgraded to v8: products get no category, users normal contrast, photos work', () async {
    final dir = await Directory.systemTemp.createTemp('duka_migration');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/duka_pos.sqlite');

    final old = AppDatabase(NativeDatabase(file));
    await downgradeTo(old, 7);
    await old.customStatement("INSERT INTO users (name, pin_hash, is_owner) VALUES ('Amina', 'h', 1)");
    await old.customStatement(
      "INSERT INTO products (name, tax_class_id, sell_price_cents) SELECT 'Bulb', id, 15000 FROM tax_classes LIMIT 1",
    );
    await old.customStatement('PRAGMA user_version = 7');
    await old.close();

    final upgraded = AppDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);
    final product = await upgraded.select(upgraded.products).getSingle();
    expect((product.name, product.category), ('Bulb', null));
    final user = await upgraded.select(upgraded.users).getSingle();
    expect((user.name, user.highContrast), ('Amina', false));
    await upgraded
        .into(upgraded.productPhotos)
        .insert(ProductPhotosCompanion.insert(productId: Value(product.id), image: Uint8List.fromList([1, 2, 3])));
    expect((await upgraded.select(upgraded.productPhotos).getSingle()).image, [1, 2, 3]);
    final version = await upgraded.customSelect('PRAGMA user_version').getSingle();
    expect(version.data.values.single, latest);
  });

  test('a v6 database file is upgraded to v7; old sale lines keep no cost', () async {
    final dir = await Directory.systemTemp.createTemp('duka_migration');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/duka_pos.sqlite');

    final old = AppDatabase(NativeDatabase(file));
    await downgradeTo(old, 6);
    await old.customStatement("INSERT INTO users (name, pin_hash, is_owner) VALUES ('Amina', 'h', 1)");
    await old.customStatement(
      "INSERT INTO sales (status, user_id, total_cents, vat_cents) VALUES ('paid', 1, 15000, 2069)",
    );
    await old.customStatement(
      "INSERT INTO products (name, tax_class_id, sell_price_cents) SELECT 'Bulb', id, 15000 FROM tax_classes LIMIT 1",
    );
    await old.customStatement(
      'INSERT INTO sale_lines (sale_id, product_id, product_name, unit, qty_milli, unit_price_cents, tax_code, '
      "tax_rate_bp, line_total_cents, vat_cents) SELECT 1, id, 'Bulb', 'pc', 1000, 15000, 'B', 1600, 15000, 2069 "
      'FROM products LIMIT 1',
    );
    await old.customStatement('PRAGMA user_version = 6');
    await old.close();

    final upgraded = AppDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);
    final lines = await upgraded.select(upgraded.saleLines).get();
    expect(lines.map((l) => (l.productName, l.unitCostCents)), [('Bulb', null)]);
    final version = await upgraded.customSelect('PRAGMA user_version').getSingle();
    expect(version.data.values.single, latest);
  });

  test('a v5 database file is upgraded to v6 and keeps users, with no theme chosen', () async {
    final dir = await Directory.systemTemp.createTemp('duka_migration');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/duka_pos.sqlite');

    final old = AppDatabase(NativeDatabase(file));
    await downgradeTo(old, 5);
    await old.customStatement(
      "INSERT INTO users (name, pin_hash, is_owner, language_code) VALUES ('Amina', 'h', 1, 'sw')",
    );
    await old.customStatement('PRAGMA user_version = 5');
    await old.close();

    final upgraded = AppDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);
    final amina = await upgraded.select(upgraded.users).getSingle();
    expect((amina.name, amina.languageCode, amina.themeChoice), ('Amina', 'sw', null));
    await upgraded.update(upgraded.users).write(const UsersCompanion(themeChoice: Value(ThemeChoice.light)));
    expect((await upgraded.select(upgraded.users).getSingle()).themeChoice, ThemeChoice.light);
    final version = await upgraded.customSelect('PRAGMA user_version').getSingle();
    expect(version.data.values.single, latest);
  });

  test('a v4 database file is upgraded to v5 and gains mpesa_request_id', () async {
    final dir = await Directory.systemTemp.createTemp('duka_migration');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/duka_pos.sqlite');

    final old = AppDatabase(NativeDatabase(file));
    await downgradeTo(old, 4);
    await old.customStatement("INSERT INTO users (name, pin_hash, is_owner) VALUES ('Amina', 'h', 1)");
    await old.customStatement(
      "INSERT INTO sales (status, user_id, total_cents, vat_cents) VALUES ('paid', 1, 15000, 2069)",
    );
    await old.customStatement('PRAGMA user_version = 4');
    await old.close();

    final upgraded = AppDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);
    final sale = await upgraded.select(upgraded.sales).getSingle();
    expect((sale.totalCents, sale.mpesaRequestId), (15000, null));
    final version = await upgraded.customSelect('PRAGMA user_version').getSingle();
    expect(version.data.values.single, latest);
  });

  test('a v3 database file is upgraded to v4 and keeps the shop settings', () async {
    final dir = await Directory.systemTemp.createTemp('duka_migration');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/duka_pos.sqlite');

    final old = AppDatabase(NativeDatabase(file));
    await downgradeTo(old, 3);
    await old.customStatement("INSERT INTO shop_settings (id, shop_name) VALUES (1, 'Mama Njeri Hardware')");
    await old.customStatement('PRAGMA user_version = 3');
    await old.close();

    final upgraded = AppDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);
    final settings = await upgraded.select(upgraded.shopSettingsTable).getSingle();
    expect((settings.shopName, settings.phone, settings.kraPin), ('Mama Njeri Hardware', null, null));
    await upgraded
        .update(upgraded.shopSettingsTable)
        .write(const ShopSettingsTableCompanion(phone: Value('0712345678'), receiptFooter: Value('Karibu tena')));
    expect((await upgraded.select(upgraded.shopSettingsTable).getSingle()).phone, '0712345678');
    final version = await upgraded.customSelect('PRAGMA user_version').getSingle();
    expect(version.data.values.single, latest);
  });

  test('a v2 database file is upgraded and can record a sale', () async {
    final dir = await Directory.systemTemp.createTemp('duka_migration');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/duka_pos.sqlite');

    final old = AppDatabase(NativeDatabase(file));
    await old.customStatement('PRAGMA foreign_keys = OFF');
    await downgradeTo(old, 2);
    await old.customStatement("INSERT INTO users (name, pin_hash, is_owner) VALUES ('Amina', 'h', 1)");
    await old.customStatement('PRAGMA user_version = 2');
    await old.close();

    final upgraded = AppDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);
    final amina = await upgraded.select(upgraded.users).getSingle();
    final sale = await upgraded
        .into(upgraded.sales)
        .insert(SalesCompanion.insert(status: SaleStatus.paid, userId: amina.id, totalCents: 0, vatCents: 0));
    expect(sale, 1);
    // The guards were created by the upgrade too.
    final triggers = await upgraded
        .customSelect("SELECT name FROM sqlite_master WHERE type = 'trigger' AND name LIKE 'sale_lines%'")
        .get();
    expect(triggers, hasLength(2));
    final version = await upgraded.customSelect('PRAGMA user_version').getSingle();
    expect(version.data.values.single, latest);
  });

  // Reproduces the real bug: a test shop created with schema v1 crashed with
  // "no such column: language_code" after the app gained that column.
  test('a v1 database file is upgraded to the latest and keeps its data', () async {
    final dir = await Directory.systemTemp.createTemp('duka_migration');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/duka_pos.sqlite');

    // Build a v1-shaped file: today's schema, with `users` swapped back to its v1
    // definition (no language_code), and user_version set to 1.
    final old = AppDatabase(NativeDatabase(file));
    await old.customStatement('PRAGMA foreign_keys = OFF');
    await downgradeTo(old, 1);
    await old.customStatement('DROP TABLE user_permissions');
    await old.customStatement('DROP TABLE users');
    await old.customStatement(
      'CREATE TABLE "users" ("id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT, '
      '"name" TEXT NOT NULL UNIQUE CHECK(length("name") >= 1 AND length("name") <= 40), '
      '"pin_hash" TEXT NOT NULL, '
      '"is_owner" INTEGER NOT NULL DEFAULT 0 CHECK ("is_owner" IN (0, 1)), '
      '"active" INTEGER NOT NULL DEFAULT 1 CHECK ("active" IN (0, 1)), '
      '"created_at" INTEGER NOT NULL DEFAULT (CAST(strftime(\'%s\', CURRENT_TIMESTAMP) AS INTEGER)))',
    );
    await old.customStatement(
      'CREATE TABLE "user_permissions" ("user_id" INTEGER NOT NULL REFERENCES users (id) ON DELETE CASCADE, '
      '"permission" TEXT NOT NULL, PRIMARY KEY ("user_id", "permission"))',
    );
    await old.customStatement("INSERT INTO users (name, pin_hash, is_owner) VALUES ('Amina', 'h', 1)");
    await old.customStatement('PRAGMA user_version = 1');
    await old.close();

    // Open with the current app: onUpgrade must add the column.
    final upgraded = AppDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);
    final amina = await upgraded.select(upgraded.users).getSingle();
    expect((amina.name, amina.isOwner, amina.languageCode), ('Amina', true, null));

    await (upgraded.update(
      upgraded.users,
    )..where((u) => u.id.equals(amina.id))).write(const UsersCompanion(languageCode: Value('sw')));
    expect((await upgraded.select(upgraded.users).getSingle()).languageCode, 'sw');

    final version = await upgraded.customSelect('PRAGMA user_version').getSingle();
    expect(version.data.values.single, latest);
    expect(await upgraded.select(upgraded.sales).get(), isEmpty);
  });
}
