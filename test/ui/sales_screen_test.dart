import 'package:duka_pos/src/auth/auth_service.dart';
import 'package:duka_pos/src/auth/session.dart';
import 'package:duka_pos/src/core/money.dart';
import 'package:duka_pos/src/core/quantity.dart';
import 'package:duka_pos/src/data/database.dart';
import 'package:duka_pos/src/hub/hub_client.dart';
import 'package:duka_pos/src/hub/hub_config.dart';
import 'package:duka_pos/src/inventory/inventory_service.dart';
import 'package:duka_pos/src/sales/sales_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/seed_products.dart';
import '../support/test_app.dart';

/// [cashierId] sells 2 bulbs (KES 300, cash 500) and then 1 socket (KES 350, exact).
Future<(int, int, int)> seedSales(AppDatabase db, int cashierId, int bulbId) async {
  final user = await (db.select(db.users)..where((u) => u.id.equals(cashierId))).getSingle();
  final brian = Session(user: user, permissions: await AuthService(db, const FakePinHasher()).permissionsOf(user));
  final inv = InventoryService(db);
  final bulb = (await inv.getProduct(bulbId))!;
  final socket = (await inv.findByBarcode('6002222000014'))!;
  final sales = SalesService(db);
  final first = await sales.checkoutCash(brian, const Cart().add(bulb, Quantity.units(2)), tendered: Money.shillings(500));
  final second = await sales.checkoutCash(brian, const Cart().add(socket), tendered: Money.shillings(350));
  return (first, second, socket.product.id);
}

void main() {
  testWidgets('cashier sees today\'s sales and details, but cannot cancel', (tester) async {
    final db = memoryDb();
    final ids = await tester.runAsync(() => seedShop(db));
    final bulbId = await tester.runAsync(() => seedBulb(db, ids!.ownerId));
    final (first, second, _) = (await tester.runAsync(() => seedSales(db, ids!.cashierId, bulbId!)))!;
    // The owner also sells something; Brian must not see it.
    final (ownerSale, _, _) = (await tester.runAsync(() => seedSales(db, ids!.ownerId, bulbId!)))!;
    await pumpApp(tester, db);
    await loginAs(tester, ids!.cashierId, '1357');
    await backToHome(tester);
    await tapKey(tester, 'tile-sales');

    expect(find.text('2 sales · KES 650.00'), findsOneWidget);
    expect(find.byKey(Key('sale-$first')), findsOneWidget);
    expect(find.byKey(Key('sale-$second')), findsOneWidget);
    expect(find.byKey(Key('sale-$ownerSale')), findsNothing);
    expect(tester.widget<IconButton>(find.byKey(const Key('sales-next-day'))).onPressed, isNull);

    await tapKey(tester, 'sale-$first');
    expect(find.text('Served by Brian'), findsOneWidget);
    expect(find.text('Bulb 9W'), findsOneWidget);
    expect(find.text('Cash KES 500.00, change KES 200.00'), findsOneWidget);
    expect(find.byKey(const Key('sale-cancel')), findsNothing);

    await tester.pageBack();
    await tester.pumpAndSettle();
    await tapKey(tester, 'sales-prev-day');
    expect(find.text('No sales on this day.'), findsOneWidget);
    await closeApp(tester, db);
  });

  testWidgets('owner cancels a sale with a reason; stock returns and the day total drops', (tester) async {
    final db = memoryDb();
    final ids = await tester.runAsync(() => seedShop(db));
    final bulbId = await tester.runAsync(() => seedBulb(db, ids!.ownerId));
    final (first, _, _) = (await tester.runAsync(() => seedSales(db, ids!.cashierId, bulbId!)))!;
    await pumpApp(tester, db);
    await loginAs(tester, ids!.ownerId, '2580');
    await tapKey(tester, 'tile-sales');
    await tapKey(tester, 'sale-$first');

    await tapKey(tester, 'sale-cancel');
    expect(find.text('The items go back into stock. Give KES 300.00 back to the customer.'), findsOneWidget);
    await tapKey(tester, 'sale-cancel-confirm');
    expect(find.text('Say why the sale is being cancelled.'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('sale-cancel-reason')), 'Wrong bulb');
    await tapKey(tester, 'sale-cancel-confirm');
    expect(find.text('Cancelled by Amina: Wrong bulb'), findsOneWidget);
    expect(find.byKey(const Key('sale-cancel')), findsNothing);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('1 sale · KES 350.00'), findsOneWidget);
    expect(find.text('Cancelled'), findsOneWidget);

    final bulb = await tester.runAsync(() => InventoryService(db).getProduct(bulbId!));
    expect(bulb!.onHand, Quantity.units(3)); // 3 seeded, 2 sold, 2 returned
    await closeApp(tester, db);
  });

  testWidgets('cashier can check status of an awaiting M-Pesa sale and settle it', (tester) async {
    final db = memoryDb();
    final ids = await tester.runAsync(() => seedShop(db));
    final bulbId = await tester.runAsync(() => seedBulb(db, ids!.ownerId));
    late int pendingSaleId;
    await tester.runAsync(() async {
      final user = await (db.select(db.users)..where((u) => u.id.equals(ids!.cashierId))).getSingle();
      final cashier = Session(user: user, permissions: await AuthService(db, const FakePinHasher()).permissionsOf(user));
      final bulb = (await InventoryService(db).getProduct(bulbId!))!;
      final sales = SalesService(db);
      final started = await sales.startMpesaSale(cashier, const Cart().add(bulb, Quantity.units(2)));
      await sales.setMpesaRequestId(started.saleId, 77);
      pendingSaleId = started.saleId;
    });

    final hubStore = InMemoryHubConfigStore(const HubConfig(url: 'https://hub.example.test', apiKey: 'dk_test'));
    final hubClient = FakeHubClient()
      ..statusQueue.add(
        const StkStatus(
          requestId: 77,
          saleRef: 'S-1',
          amount: 300,
          phone: '254712051960',
          status: StkPushStatus.paid,
          resultCode: 0,
          mpesaReceipt: 'MPESA777',
          paidAmount: 300,
        ),
      );

    await pumpApp(tester, db, hubStore: hubStore, hubClient: hubClient);
    await loginAs(tester, ids!.cashierId, '1357');
    await backToHome(tester);
    await tapKey(tester, 'tile-sales');

    expect(find.text('Awaiting M-Pesa'), findsOneWidget);
    expect(find.text('0 sales · KES 0.00'), findsOneWidget);

    await tapKey(tester, 'sale-$pendingSaleId');
    expect(find.text('Waiting for M-Pesa confirmation.'), findsOneWidget);
    await tapKey(tester, 'sale-check-mpesa');

    expect(find.text('M-Pesa MPESA777'), findsOneWidget);
    final bulb = await tester.runAsync(() => InventoryService(db).getProduct(bulbId!));
    expect(bulb!.onHand, Quantity.units(1)); // 3 seeded - 2 sold
    await closeApp(tester, db);
  });
}
