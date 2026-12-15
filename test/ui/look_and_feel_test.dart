import 'package:duka_pos/src/core/money.dart';
import 'package:duka_pos/src/core/quantity.dart';
import 'package:duka_pos/src/data/database.dart';
import 'package:duka_pos/src/inventory/inventory_service.dart';
import 'package:duka_pos/src/inventory/inventory_widgets.dart';
import 'package:duka_pos/src/inventory/product_visuals.dart';
import 'package:duka_pos/src/ui/common.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/seed_products.dart';
import '../support/test_app.dart';
import 'sell_screen_test.dart' show scan;

ProductView _view({required int onHandUnits, required int warnUnits}) => ProductView(
  product: Product(
    id: 1,
    name: 'Bulb',
    taxClassId: 1,
    sellPriceCents: Money.shillings(150).cents,
    unit: 'pc',
    reorderLevelMilli: Quantity.units(warnUnits).milli,
    active: true,
    createdAt: DateTime(2026),
    updatedAt: DateTime(2026),
  ),
  taxClass: const TaxClass(id: 1, code: 'B', name: 'VAT 16%', rateBp: 1600, active: true),
  barcodes: const [],
  onHand: Quantity.units(onHandUnits),
);

void main() {
  test('stock health bar: red at or below the warn level, amber up to twice it, green above', () {
    expect(StockHealthBar.measure(_view(onHandUnits: 5, warnUnits: 10)).$2, 0);
    expect(StockHealthBar.measure(_view(onHandUnits: 10, warnUnits: 10)).$2, 0);
    expect(StockHealthBar.measure(_view(onHandUnits: 15, warnUnits: 10)).$2, 1);
    expect(StockHealthBar.measure(_view(onHandUnits: 40, warnUnits: 10)), (1.0, 2));
    expect(StockHealthBar.measure(_view(onHandUnits: -3, warnUnits: 10)), (0.0, 0));
  });

  test('a category always gets the same colour, whatever the spacing or case', () {
    expect(categoryColour(' lighting '), categoryColour('Lighting'));
  });

  test('initials come from the first two words', () {
    expect(InitialsBadge.initials('Demo Wanjiku Mwangi'), 'DW');
    expect(InitialsBadge.initials('bulb'), 'B');
    expect(InitialsBadge.initials('   '), '?');
  });

  testWidgets('after a sale the item shows as a best seller; one tap adds it again', (tester) async {
    final db = memoryDb();
    final ids = await tester.runAsync(() => seedShop(db));
    final bulbId = await tester.runAsync(() => seedBulb(db, ids!.ownerId));
    await pumpApp(tester, db);
    await loginAs(tester, ids!.cashierId, '1357');
    await tapKey(tester, 'tile-sell');
    expect(find.byKey(const Key('quick-pick')), findsNothing); // no sales yet

    await scan(tester, '6001111000017');
    await tapKey(tester, 'sell-pay-cash');
    await tapKey(tester, 'cash-quick-0');
    await tapKey(tester, 'cash-complete');
    await tapKey(tester, 'done-new-sale');

    expect(find.byKey(Key('quick-pick-$bulbId')), findsOneWidget);
    await tapKey(tester, 'quick-pick-$bulbId');
    expect(find.byKey(Key('cart-line-$bulbId')), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const Key('sell-total'))).data, 'KES 150.00');
    await closeApp(tester, db);
  });
}
