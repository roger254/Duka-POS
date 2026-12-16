import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:duka_pos/src/auth/permission.dart';
import 'package:duka_pos/src/data/database.dart';
import 'package:duka_pos/src/hub/device_link.dart';
import 'package:duka_pos/src/sync/sync_apply.dart';
import 'package:duka_pos/src/sync/sync_engine.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

/// Two devices, one (fake) Hub: what the till sends, the phone gets, and back.
void main() {
  late FakeHubClient hub;
  late AppDatabase till;
  late AppDatabase phone;
  late SyncEngine tillSync;
  late SyncEngine phoneSync;

  DeviceLink link(int id, String type, String prefix) => DeviceLink(
    hubUrl: 'https://hub.test',
    deviceToken: 'token-$id',
    deviceId: id,
    deviceName: type,
    deviceType: type,
    receiptPrefix: prefix,
    shopName: 'Test Duka',
    staffName: '',
  );
  final tillLink = link(1, 'till', 'TILL1');
  final phoneLink = link(3, 'phone', 'PH1');

  setUp(() {
    hub = FakeHubClient();
    till = AppDatabase(NativeDatabase.memory());
    phone = AppDatabase(NativeDatabase.memory());
    tillSync = SyncEngine(till, hub);
    phoneSync = SyncEngine(phone, hub);
  });

  tearDown(() async {
    await till.close();
    await phone.close();
  });

  Future<int> taxB(AppDatabase db) async =>
      (await (db.select(db.taxClasses)..where((t) => t.code.equals('B'))).getSingle()).id;

  Future<int> product(AppDatabase db, String name, {int price = 10000}) async => db
      .into(db.products)
      .insert(ProductsCompanion.insert(name: name, taxClassId: await taxB(db), sellPriceCents: price));

  Future<int> sale(AppDatabase db, int userId, int productId, {SaleStatus status = SaleStatus.paid}) async {
    final id = await db
        .into(db.sales)
        .insert(SalesCompanion.insert(status: status, userId: userId, totalCents: 10000, vatCents: 1379));
    await db
        .into(db.saleLines)
        .insert(
          SaleLinesCompanion.insert(
            saleId: id,
            productId: productId,
            productName: 'x',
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
        .into(db.stockLedger)
        .insert(
          StockLedgerCompanion.insert(
            productId: productId,
            qtyDeltaMilli: -1000,
            reason: LedgerReason.sale,
            reference: Value('sale:$id'),
          ),
        );
    return id;
  }

  Future<int?> idByUuid(AppDatabase db, String table, String uuid) async =>
      (await db
              .customSelect('SELECT id FROM $table WHERE uuid = ?', variables: [Variable.withString(uuid)])
              .getSingleOrNull())
          ?.read<int>('id');

  /// A till with a shop, an owner and a product, synced to the Hub.
  Future<({int owner, int product})> tillShop() async {
    await till
        .into(till.shopSettingsTable)
        .insert(ShopSettingsTableCompanion.insert(shopName: 'Test Duka', closeTime: const Value('19:00')));
    final owner = await till
        .into(till.users)
        .insert(UsersCompanion.insert(name: 'Brian', pinHash: 'bcrypt-hash', isOwner: const Value(true)));
    await till
        .into(till.userPermissions)
        .insert(UserPermissionsCompanion.insert(userId: owner, permission: Permission.sell));
    final p = await product(till, 'Socket');
    await till.into(till.productBarcodes).insert(ProductBarcodesCompanion.insert(productId: p, barcode: '6001'));
    await till
        .into(till.stockLedger)
        .insert(StockLedgerCompanion.insert(productId: p, qtyDeltaMilli: 10000, reason: LedgerReason.stockIn));
    await tillSync.enable(receiptPrefix: 'TILL1');
    await tillSync.syncNow(tillLink);
    return (owner: owner, product: p);
  }

  test('a joined phone fills up with the shop, without duplicating its VAT rates', () async {
    final t = await tillShop();
    final tillSale = await sale(till, t.owner, t.product);
    await till.into(till.shiftLogs).insert(ShiftLogsCompanion.insert(userId: t.owner, event: ShiftEvent.login));
    await tillSync.syncNow(tillLink);
    final hubSize = hub.hubRecords.length;

    await phoneSync.enable(receiptPrefix: 'PH1');
    expect(await phone.select(phone.syncOutbox).get(), isEmpty, reason: 'nothing of its own to send');
    await phoneSync.syncNow(phoneLink);

    final shop = await phone.select(phone.shopSettingsTable).getSingle();
    expect((shop.shopName, shop.closeTime), ('Test Duka', '19:00'));
    expect(hub.hubRecords[('shop_settings', 'shop')]!.payload['close_time'], '19:00', reason: 'the Hub needs it');

    final taxes = await phone.select(phone.taxClasses).get();
    expect(taxes, hasLength(5));
    final tillB = await (till.select(till.taxClasses)..where((x) => x.code.equals('B'))).getSingle();
    expect(taxes.singleWhere((x) => x.code == 'B').uuid, tillB.uuid, reason: 'the seeded rate takes the shop uuid');

    final user = await phone.select(phone.users).getSingle();
    expect(user.name, 'Brian');
    expect(user.pinHash, 'bcrypt-hash');
    expect(user.isOwner, isTrue);
    expect((await phone.select(phone.userPermissions).get()).map((x) => x.permission), [Permission.sell]);

    final p = await phone.select(phone.products).getSingle();
    expect(p.name, 'Socket');
    expect((await phone.select(phone.productBarcodes).getSingle()).barcode, '6001');

    final tillSaleUuid = (await (till.select(till.sales)..where((s) => s.id.equals(tillSale))).getSingle()).uuid!;
    final phoneSale = await idByUuid(phone, 'sales', tillSaleUuid);
    expect(phoneSale, isNotNull);
    final moves = await phone.select(phone.stockLedger).get();
    expect(moves.fold(0, (n, m) => n + m.qtyDeltaMilli), 9000);
    expect(moves.where((m) => m.reason == LedgerReason.sale).single.reference, 'sale:$phoneSale');
    expect(await phone.select(phone.saleLines).get(), hasLength(1));
    expect(await phone.select(phone.shiftLogs).get(), hasLength(1));

    expect(await phone.select(phone.syncOutbox).get(), isEmpty, reason: 'pulled rows are not queued back');
    expect(hub.hubRecords.length, hubSize, reason: 'the phone sent nothing back');
  });

  test("the phone's sales reach the till; a sale only moves forward", () async {
    final t = await tillShop();
    await phoneSync.enable(receiptPrefix: 'PH1');
    await phoneSync.syncNow(phoneLink);

    final phoneUser = (await phone.select(phone.users).getSingle()).id;
    final phoneProduct = (await phone.select(phone.products).getSingle()).id;
    final s = await sale(phone, phoneUser, phoneProduct, status: SaleStatus.awaitingPayment);
    final uuid = (await (phone.select(phone.sales)..where((x) => x.id.equals(s))).getSingle()).uuid!;
    await phoneSync.syncNow(phoneLink);
    await tillSync.syncNow(tillLink);

    final tillSale = (await idByUuid(till, 'sales', uuid))!;
    final row = await (till.select(till.sales)..where((x) => x.id.equals(tillSale))).getSingle();
    expect(row.status, SaleStatus.awaitingPayment);
    expect(row.userId, t.owner);
    expect((await till.select(till.stockLedger).get()).where((m) => m.reference == 'sale:$tillSale'), hasLength(1));

    // Paid on the phone: the till follows.
    await (phone.update(phone.sales)..where((x) => x.id.equals(s))).write(
      SalesCompanion(status: const Value(SaleStatus.paid), paidAt: Value(DateTime.utc(2026, 12, 16, 9))),
    );
    await phoneSync.syncNow(phoneLink);
    await tillSync.syncNow(tillLink);
    expect((await (till.select(till.sales)..where((x) => x.id.equals(tillSale))).getSingle()).status, SaleStatus.paid);

    // An older "awaiting payment" copy arriving later changes nothing.
    hub.hubRecords[('sales', uuid)] = (
      entity: 'sales',
      uuid: uuid,
      payload: {...hub.hubRecords[('sales', uuid)]!.payload, 'status': 'awaiting_payment'},
      seq: 999,
      deviceId: 3,
    );
    await tillSync.syncNow(tillLink);
    expect((await (till.select(till.sales)..where((x) => x.id.equals(tillSale))).getSingle()).status, SaleStatus.paid);
  });

  test('a change not yet sent here beats the copy pulled from the Hub', () async {
    final t = await tillShop();
    await phoneSync.enable(receiptPrefix: 'PH1');
    await phoneSync.syncNow(phoneLink);
    final phoneProduct = (await phone.select(phone.products).getSingle()).id;

    await (till.update(
      till.products,
    )..where((x) => x.id.equals(t.product))).write(const ProductsCompanion(sellPriceCents: Value(11000)));
    await tillSync.syncNow(tillLink);
    // The phone changed it later, before hearing about the till's change.
    await (phone.update(
      phone.products,
    )..where((x) => x.id.equals(phoneProduct))).write(const ProductsCompanion(sellPriceCents: Value(12000)));
    await phoneSync.syncNow(phoneLink);
    expect((await phone.select(phone.products).getSingle()).sellPriceCents, 12000);

    await tillSync.syncNow(tillLink);
    expect((await till.select(till.products).getSingle()).sellPriceCents, 12000);
  });

  test('a record whose parent has not arrived stops the pull without moving the cursor', () async {
    await phoneSync.enable(receiptPrefix: 'PH1');
    hub.hubRecords[('payments', 'p-1')] = (
      entity: 'payments',
      uuid: 'p-1',
      payload: {'sale_uuid': 'missing-sale', 'method': 'cash', 'amount_cents': 100},
      seq: 1,
      deviceId: 1,
    );
    await expectLater(phoneSync.syncNow(phoneLink), throwsA(isA<SyncApplyException>()));
    final state = {for (final r in await phone.select(phone.syncState).get()) r.key: r.value};
    expect(state[SyncKeys.pullSeq], isNull);
    expect(state.containsKey(SyncKeys.applying), isFalse);
    expect(state[SyncKeys.lastError], contains('has not arrived yet'));
  });

  test('turning sync off forgets what was waiting', () async {
    await tillShop();
    await product(till, 'Unsent');
    expect(await till.select(till.syncOutbox).get(), isNotEmpty);
    await tillSync.disable();
    expect(await tillSync.isEnabled(), isFalse);
    expect(await till.select(till.syncOutbox).get(), isEmpty);
    await product(till, 'After');
    expect(await till.select(till.syncOutbox).get(), isEmpty);
  });
}
