import 'package:duka_pos/src/auth/auth_service.dart';
import 'package:duka_pos/src/auth/session.dart';
import 'package:duka_pos/src/core/money.dart';
import 'package:duka_pos/src/core/quantity.dart';
import 'package:duka_pos/src/data/database.dart';
import 'package:duka_pos/src/inventory/inventory_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/test_app.dart';

/// Adds "Bulb 9W" (reorder at 5, 3 in stock) and "Socket double" (no stock), as the owner.
Future<int> seedBulb(AppDatabase db, int ownerId) async {
  final inv = InventoryService(db);
  final user = await (db.select(db.users)..where((u) => u.id.equals(ownerId))).getSingle();
  final owner = Session(user: user, permissions: await AuthService(db, const FakePinHasher()).permissionsOf(user));
  final id = await inv.createProduct(
    owner,
    ProductInput(
      name: 'Bulb 9W',
      taxClassId: (await inv.defaultTaxClass()).id,
      sellPrice: Money.shillings(150),
      reorderLevel: Quantity.units(5),
      barcodes: ['6001111000017'],
    ),
  );
  await inv.stockIn(owner, id, Quantity.units(3));
  await inv.createProduct(
    owner,
    ProductInput(
      name: 'Socket double',
      taxClassId: (await inv.defaultTaxClass()).id,
      sellPrice: Money.shillings(350),
      barcodes: ['6002222000014'],
    ),
  );
  return id;
}

void main() {
  testWidgets('owner adds a product; VAT hint and barcode chip shown; list shows price', (tester) async {
    final db = memoryDb();
    final ids = await tester.runAsync(() => seedShop(db));
    await pumpApp(tester, db);
    await loginAs(tester, ids!.ownerId, '2580');

    await tapKey(tester, 'tile-products');
    expect(find.text('No products yet. Tap "New product" to add one.'), findsOneWidget);

    await tapKey(tester, 'product-add');
    await tester.enterText(find.byKey(const Key('product-name')), 'Socket double');
    await tester.enterText(find.byKey(const Key('product-price')), '116');
    await tester.pump();
    expect(find.text('Includes VAT KES 16.00'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('product-barcode')), '6002222');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(find.byKey(const Key('barcode-6002222')), findsOneWidget);

    await tapKey(tester, 'product-save');
    expect(find.text('Socket double'), findsOneWidget);
    expect(find.text('KES 116.00 / pc'), findsOneWidget);

    final p = await db.select(db.products).getSingle();
    expect(p.sellPriceCents, 11600);
    await closeApp(tester, db);
  });

  testWidgets('stock in: unknown barcode -> create product -> receive quantity', (tester) async {
    final db = memoryDb();
    final ids = await tester.runAsync(() => seedShop(db));
    await pumpApp(tester, db);
    await loginAs(tester, ids!.ownerId, '2580');
    await tapKey(tester, 'tile-stock-in');

    await tester.enterText(find.byKey(const Key('stockin-reference')), 'DN-7');
    // A USB scanner types the code and presses Enter.
    await tester.enterText(find.byKey(const Key('scan-search')), '6009999');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.text('Product not found'), findsOneWidget);

    await tapKey(tester, 'create-from-scan');
    expect(find.byKey(const Key('barcode-6009999')), findsOneWidget); // pre-filled
    await tester.enterText(find.byKey(const Key('product-name')), 'Extension cable 5m');
    await tester.enterText(find.byKey(const Key('product-price')), '850');
    await tapKey(tester, 'product-save');

    // Back on Receive stock with the new product selected.
    expect(find.text('In stock now: 0 pc'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('stockin-qty')), '12');
    await tapKey(tester, 'stockin-save');
    expect(find.textContaining('+12 pc  Extension cable 5m  (now 12 pc)'), findsOneWidget);

    final ledger = await db.select(db.stockLedger).getSingle();
    expect((ledger.qtyDeltaMilli, ledger.reference), (12000, 'DN-7'));
    await closeApp(tester, db);
  });

  testWidgets('stock in: scanning the next item into the quantity box switches product', (tester) async {
    final db = memoryDb();
    final ids = await tester.runAsync(() => seedShop(db));
    final bulbId = await tester.runAsync(() => seedBulb(db, ids!.ownerId));
    await pumpApp(tester, db);
    await loginAs(tester, ids!.ownerId, '2580');
    await tapKey(tester, 'tile-stock-in');

    await tester.enterText(find.byKey(const Key('scan-search')), 'Bulb');
    await tester.pumpAndSettle();
    await tapKey(tester, 'stockin-pick-$bulbId');
    expect(find.text('In stock now: 3 pc'), findsOneWidget);

    // Scanner types the NEXT item's EAN-13 into the focused quantity box + Enter.
    await tester.enterText(find.byKey(const Key('stockin-qty')), '6002222000014');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(find.text('Socket double'), findsOneWidget); // switched product
    expect(find.text('In stock now: 0 pc'), findsOneWidget);
    expect(await db.select(db.stockLedger).get(), hasLength(1)); // only the seeded 3 bulbs
    await closeApp(tester, db);
  });

  testWidgets('stock levels: low-stock filter, history and adjustment', (tester) async {
    final db = memoryDb();
    final ids = await tester.runAsync(() => seedShop(db));
    final bulbId = await tester.runAsync(() => seedBulb(db, ids!.ownerId));
    await pumpApp(tester, db);
    await loginAs(tester, ids!.ownerId, '2580');
    await tapKey(tester, 'tile-stock-levels');

    expect(find.text('Low stock (1)'), findsOneWidget);
    await tapKey(tester, 'stock-low-only');
    expect(find.text('Bulb 9W'), findsOneWidget);

    await tapKey(tester, 'stock-$bulbId');
    expect(find.byKey(const Key('stock-on-hand')), findsOneWidget);
    expect(find.text('3 pc'), findsOneWidget);
    expect(find.textContaining('Received  +3 pc'), findsOneWidget);

    await tapKey(tester, 'stock-adjust');
    await tester.enterText(find.byKey(const Key('adjust-qty')), '1');
    await tapKey(tester, 'adjust-save');
    expect(find.text('Say why the stock is being adjusted.'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('adjust-reason')), 'Damaged');
    await tapKey(tester, 'adjust-save');
    expect(find.text('2 pc'), findsOneWidget);
    expect(find.textContaining('Adjusted  -1 pc'), findsOneWidget);
    await closeApp(tester, db);
  });

  testWidgets('storekeeper can receive stock but has no Adjust button', (tester) async {
    final db = memoryDb();
    final ids = await tester.runAsync(() => seedShop(db));
    final bulbId = await tester.runAsync(() => seedBulb(db, ids!.ownerId));
    await pumpApp(tester, db);
    await loginAs(tester, ids!.storekeeperId, '1470');

    expect(find.byKey(const Key('tile-stock-in')), findsOneWidget);
    expect(find.byKey(const Key('tile-staff')), findsNothing);

    await tapKey(tester, 'tile-stock-levels');
    await tapKey(tester, 'stock-$bulbId');
    expect(find.byKey(const Key('stock-adjust')), findsNothing);
    await closeApp(tester, db);
  });
}
