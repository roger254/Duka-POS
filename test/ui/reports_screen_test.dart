import 'package:duka_pos/src/auth/auth_service.dart';
import 'package:duka_pos/src/auth/session.dart';
import 'package:duka_pos/src/core/money.dart';
import 'package:duka_pos/src/core/quantity.dart';
import 'package:duka_pos/src/data/database.dart';
import 'package:duka_pos/src/inventory/inventory_service.dart';
import 'package:duka_pos/src/sales/sales_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/seed_products.dart';
import '../support/test_app.dart';

Future<Session> _session(AppDatabase db, int userId) async {
  final user = await (db.select(db.users)..where((u) => u.id.equals(userId))).getSingle();
  return Session(user: user, permissions: await AuthService(db, const FakePinHasher()).permissionsOf(user));
}

String _value(WidgetTester tester, String key) => tester.widget<Text>(find.byKey(Key('$key-value'))).data!;

void main() {
  testWidgets('owner sees today\'s takings by method, cashier and best seller', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    final bulbId = (await tester.runAsync(() => seedBulb(db, ids.ownerId)))!;
    await tester.runAsync(() async {
      final brian = await _session(db, ids.cashierId);
      final amina = await _session(db, ids.ownerId);
      final bulb = (await InventoryService(db).getProduct(bulbId))!;
      final sales = SalesService(db);
      // Brian: 2 bulbs cash (300). Amina: 1 bulb M-Pesa (150), plus one cancelled cash sale.
      await sales.checkoutCash(brian, const Cart().add(bulb, Quantity.units(2)), tendered: Money.shillings(500));
      final m = await sales.startMpesaSale(amina, const Cart().add(bulb));
      await sales.completeMpesaSale(amina, m.saleId, receipt: 'ULE2U6A2ZJ');
      final wrong = await sales.checkoutCash(amina, const Cart().add(bulb), tendered: Money.shillings(150));
      await sales.cancelSale(amina, wrong, reason: 'Mistake');
    });

    await pumpApp(tester, db);
    await loginAs(tester, ids.ownerId, '2580');
    await tapKey(tester, 'tile-reports');

    expect(_value(tester, 'report-total'), 'KES 450.00');
    expect(_value(tester, 'report-count'), '2');
    expect(_value(tester, 'report-average'), 'KES 225.00');
    expect(_value(tester, 'report-cancelled'), 'KES 150.00');
    expect(find.text('1 cancelled sale'), findsOneWidget);
    expect(_value(tester, 'report-method-cash'), 'KES 300.00');
    expect(_value(tester, 'report-method-mpesa'), 'KES 150.00');
    expect(_value(tester, 'report-cashier-${ids.cashierId}'), 'KES 300.00');
    expect(_value(tester, 'report-cashier-${ids.ownerId}'), 'KES 150.00');
    expect(_value(tester, 'report-product-$bulbId'), 'KES 450.00');
    expect(find.text('3 pc'), findsOneWidget);
    // Today is the newest day: no going forward.
    expect(tester.widget<IconButton>(find.byKey(const Key('report-next'))).onPressed, isNull);

    // Yesterday was empty; this month includes today's sales.
    await tapKey(tester, 'report-prev');
    expect(find.text('No sales in this period.'), findsOneWidget);
    await tapKey(tester, 'report-next');
    await tapKey(tester, 'report-range-month');
    expect(_value(tester, 'report-total'), 'KES 450.00');
    await closeApp(tester, db);
  });

  testWidgets('a cashier without the reports permission has no Reports tile', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    await pumpApp(tester, db);
    await loginAs(tester, ids.cashierId, '1357');
    expect(find.byKey(const Key('tile-reports')), findsNothing);
    await closeApp(tester, db);
  });

  testWidgets('reports show in Swahili', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    await pumpApp(tester, db, locale: const Locale('sw'));
    await loginAs(tester, ids.ownerId, '2580');
    await tapKey(tester, 'tile-reports');
    expect(find.text('Hakuna mauzo katika kipindi hiki.'), findsOneWidget);
    expect(find.text('Wiki'), findsOneWidget);
    await closeApp(tester, db);
  });
}
