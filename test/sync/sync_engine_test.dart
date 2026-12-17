import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:duka_pos/src/auth/permission.dart';
import 'package:duka_pos/src/core/errors.dart';
import 'package:duka_pos/src/data/database.dart';
import 'package:duka_pos/src/hub/device_link.dart';
import 'package:duka_pos/src/hub/hub_client.dart';
import 'package:duka_pos/src/sync/sync_engine.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

void main() {
  late AppDatabase db;
  late FakeHubClient hub;
  late SyncEngine engine;

  const link = DeviceLink(
    hubUrl: 'https://hub.test',
    deviceToken: 't',
    deviceId: 1,
    deviceName: 'Till',
    deviceType: 'till',
    receiptPrefix: 'TILL1',
    shopName: 'Test Duka',
    staffName: '',
  );

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    hub = FakeHubClient();
    engine = SyncEngine(db, hub);
  });

  tearDown(() => db.close());

  List<SyncRecord> sent() => [for (final b in hub.syncBatches) ...b];
  SyncRecord one(String entity) => sent().singleWhere((r) => r.entity == entity);
  Future<String> uuidOf(String table, int id) async =>
      (await db.customSelect('SELECT uuid FROM $table WHERE id = $id').getSingle()).read<String>('uuid');
  Future<int> outboxSize() async => (await db.select(db.syncOutbox).get()).length;
  Future<String?> state(String key) async =>
      (await (db.select(db.syncState)..where((s) => s.key.equals(key))).getSingleOrNull())?.value;

  Future<int> addProduct(String name) async {
    final taxB = await (db.select(db.taxClasses)..where((t) => t.code.equals('B'))).getSingle();
    return db
        .into(db.products)
        .insert(ProductsCompanion.insert(name: name, taxClassId: taxB.id, sellPriceCents: 10000));
  }

  test('refuses to run before sync is switched on', () async {
    expect(() => engine.syncNow(link), throwsStateError);
    expect(hub.syncBatches, isEmpty);
  });

  test('the first sync sends every existing row once, referring to others by uuid', () async {
    await db.into(db.shopSettingsTable).insert(ShopSettingsTableCompanion.insert(shopName: 'Test Duka'));
    final owner = await db.into(db.users).insert(UsersCompanion.insert(name: 'Brian', pinHash: 'hash'));
    await db
        .into(db.userPermissions)
        .insert(UserPermissionsCompanion.insert(userId: owner, permission: Permission.sell));
    final p = await addProduct('Socket');
    await db.into(db.productBarcodes).insert(ProductBarcodesCompanion.insert(productId: p, barcode: '6001'));
    final sale = await db
        .into(db.sales)
        .insert(
          SalesCompanion.insert(
            status: SaleStatus.paid,
            userId: owner,
            totalCents: 10000,
            vatCents: 1379,
            receiptNumber: const Value('TILL1-1'),
          ),
        );
    await db
        .into(db.saleLines)
        .insert(
          SaleLinesCompanion.insert(
            saleId: sale,
            productId: p,
            productName: 'Socket',
            unit: 'pc',
            qtyMilli: 1000,
            unitPriceCents: 10000,
            taxCode: 'B',
            taxRateBp: 1600,
            lineTotalCents: 10000,
            vatCents: 1379,
          ),
        );
    await db
        .into(db.payments)
        .insert(PaymentsCompanion.insert(saleId: sale, method: PaymentMethod.cash, amountCents: 10000));
    await db
        .into(db.stockLedger)
        .insert(
          StockLedgerCompanion.insert(
            productId: p,
            qtyDeltaMilli: -1000,
            reason: LedgerReason.sale,
            reference: Value('sale:$sale'),
            userId: Value(owner),
          ),
        );
    await db.into(db.shiftLogs).insert(ShiftLogsCompanion.insert(userId: owner, event: ShiftEvent.login));

    await engine.enable(receiptPrefix: 'TILL1');
    final count = await engine.syncNow(link);

    expect(sent().map((r) => r.entity), [
      'shop_settings',
      'tax_classes', 'tax_classes', 'tax_classes', 'tax_classes', 'tax_classes', // seeded A-E
      'users',
      'products',
      'sales',
      'sale_lines',
      'payments',
      'stock_ledger',
      'shift_logs',
    ]);
    expect(count, sent().length);

    expect(one('shop_settings').uuid, 'shop');
    expect(one('shop_settings').payload, isNot(contains('logo')));

    final user = one('users').payload;
    expect(user['pin_hash'], 'hash');
    expect(user['permissions'], ['sell']);

    final product = one('products').payload;
    expect(product['barcodes'], ['6001']);
    expect(product['tax_class_uuid'], matches(RegExp(r'^[0-9a-f-]{36}$')));

    final saleUuid = await uuidOf('sales', sale);
    expect(one('sales').payload['status'], 'paid');
    expect(one('sales').payload['user_uuid'], await uuidOf('users', owner));
    expect(one('sales').payload['receipt_number'], 'TILL1-1');
    expect(one('sale_lines').payload['sale_uuid'], saleUuid);
    expect(one('payments').payload['sale_uuid'], saleUuid);

    final ledger = one('stock_ledger').payload;
    expect(ledger['sale_uuid'], saleUuid);
    expect(ledger['reference'], isNull, reason: 'a local id means nothing on other devices');
    expect(ledger['product_uuid'], await uuidOf('products', p));

    expect(await outboxSize(), 0);
    expect(await state(SyncKeys.initialPush), isNull);
    expect(await state(SyncKeys.lastSyncAt), isNotNull);
  });

  test('later syncs send only what changed, each row once', () async {
    await engine.enable(receiptPrefix: 'TILL1');
    await engine.syncNow(link);
    hub.syncBatches.clear();

    final p = await addProduct('Bulb');
    await (db.update(
      db.products,
    )..where((x) => x.id.equals(p))).write(const ProductsCompanion(sellPriceCents: Value(9900)));
    await db.into(db.productBarcodes).insert(ProductBarcodesCompanion.insert(productId: p, barcode: '6002'));
    expect(await outboxSize(), 3);

    await engine.syncNow(link);
    expect(sent(), hasLength(1));
    expect(one('products').payload['sell_price_cents'], 9900);
    expect(one('products').payload['barcodes'], ['6002']);
    expect(await outboxSize(), 0);
  });

  test('a failed push keeps the changes and remembers why', () async {
    await engine.enable(receiptPrefix: 'TILL1');
    await engine.syncNow(link);
    await addProduct('Bulb');

    hub.error = const UserInputException(DioHubClient.deviceRevokedMessage);
    await expectLater(engine.syncNow(link), throwsA(isA<UserInputException>()));
    expect(await outboxSize(), 1);
    expect(await state(SyncKeys.lastError), DioHubClient.deviceRevokedMessage);

    hub.error = null;
    await engine.syncNow(link);
    expect(await outboxSize(), 0);
    expect(await state(SyncKeys.lastError), isNull);
  });

  test('large backlogs go in batches', () async {
    await engine.enable(receiptPrefix: 'TILL1');
    await engine.syncNow(link);
    hub.syncBatches.clear();

    final p = await addProduct('Rice');
    await db.batch((b) {
      for (var i = 0; i < SyncEngine.batchSize + 20; i++) {
        b.insert(
          db.stockLedger,
          StockLedgerCompanion.insert(productId: p, qtyDeltaMilli: 1000, reason: LedgerReason.stockIn),
        );
      }
    });

    await engine.syncNow(link);
    expect(hub.syncBatches.map((b) => b.length), [SyncEngine.batchSize, 21]);
    expect(await outboxSize(), 0);
  });

  test('status follows the outbox and the last result', () async {
    expect((await engine.watchStatus().first).enabled, isFalse);
    await engine.enable(receiptPrefix: 'TILL1');
    await addProduct('Bulb');
    final before = await engine.watchStatus().first;
    expect(before.enabled, isTrue);
    expect(before.pending, 1);
    await engine.syncNow(link);
    final after = await engine.watchStatus().first;
    expect(after.pending, 0);
    expect(after.lastSyncAt, isNotNull);
  });

  test('records the Hub refuses are shown and offered again until it takes them', () async {
    await engine.enable(receiptPrefix: 'TILL1');
    await engine.syncNow(link);
    final p = await addProduct('Bulb');
    final uuid = await uuidOf('products', p);
    hub.refuse = (r) => r.uuid == uuid ? 'product_limit' : null;

    await engine.syncNow(link);
    var status = await engine.watchStatus().first;
    expect((status.refusedProducts, status.refusedSales), (1, 0));
    expect(await outboxSize(), 0);

    // Next run sends it again; still refused.
    hub.syncBatches.clear();
    await engine.syncNow(link);
    expect(one('products').uuid, uuid);
    expect((await engine.watchStatus().first).refusedProducts, 1);

    // The shop subscribed: the Hub takes it and the message goes.
    hub.refuse = null;
    await engine.syncNow(link);
    expect(hub.hubRecords[('products', uuid)], isNotNull);
    status = await engine.watchStatus().first;
    expect(status.refusedProducts, 0);
    expect(await state(SyncKeys.rejected), isNull);
  });
}
