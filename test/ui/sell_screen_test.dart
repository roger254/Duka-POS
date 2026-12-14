import 'package:duka_pos/src/data/database.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/seed_products.dart';
import '../support/test_app.dart';

/// Simulates the USB scanner: it "types" the code into the focused box and presses Enter.
Future<void> scan(WidgetTester tester, String code) async {
  await tester.enterText(find.byKey(const Key('scan-search')), code);
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pumpAndSettle();
}

/// The pdf package compresses on a background isolate (`Isolate.run`) and yields
/// with short real delays. Widget tests run on a fake clock, so give it some real
/// time, then pump the fake clock so the waiting code continues.
Future<void> letPdfFinish(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump(const Duration(milliseconds: 10));
  }
}

void main() {
  testWidgets('cashier scans, edits quantity, pays cash and gets change', (tester) async {
    final db = memoryDb();
    final ids = await tester.runAsync(() => seedShop(db));
    final bulbId = await tester.runAsync(() => seedBulb(db, ids!.ownerId));
    final sharer = FakeReceiptSharer();
    await pumpApp(tester, db, sharer: sharer);
    await loginAs(tester, ids!.cashierId, '1357');
    await tapKey(tester, 'tile-sell');

    expect(tester.widget<FilledButton>(find.byKey(const Key('sell-pay-cash'))).onPressed, isNull);

    await scan(tester, '6001111000017');
    await scan(tester, '6001111000017');
    await scan(tester, '6002222000014');
    expect(tester.widget<Text>(find.byKey(const Key('sell-total'))).data, 'KES 650.00'); // 2 x 150 + 350
    expect(find.textContaining('Only 0 pc in stock'), findsOneWidget); // socket has no stock

    // Tap the bulb line, set quantity to 3.
    await tapKey(tester, 'cart-line-$bulbId');
    await tester.enterText(find.byKey(const Key('cart-qty-field')), '3');
    await tapKey(tester, 'cart-qty-save');
    expect(tester.widget<Text>(find.byKey(const Key('sell-total'))).data, 'KES 800.00');
    expect(find.text('Includes VAT KES 110.35'), findsOneWidget); // 450*16/116=62.07 + 350*16/116=48.28

    await tapKey(tester, 'sell-pay-cash');
    // A barcode scanned into the cash box is refused, not taken as KES 6 billion.
    await tester.enterText(find.byKey(const Key('cash-tendered')), '6001111000017');
    await tester.pump();
    await tapKey(tester, 'cash-complete');
    expect(find.text('That looks like a barcode, not an amount. Enter the cash received.'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('cash-tendered')), '500');
    await tester.pump();
    expect(find.text('Still needed: KES 300.00'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byKey(const Key('cash-complete'))).onPressed, isNull);

    await tester.enterText(find.byKey(const Key('cash-tendered')), '1000');
    await tester.pump();
    expect(find.text('Change: KES 200.00'), findsOneWidget);
    await tapKey(tester, 'cash-complete');

    // Sale-complete dialog: big change amount and receipt buttons.
    expect(find.text('Give change'), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const Key('done-change'))).data, 'KES 200.00');
    await tapKey(tester, 'done-share-image');
    await letPdfFinish(tester);
    await tapKey(tester, 'done-share-pdf');
    await letPdfFinish(tester);
    expect(sharer.shared.map((s) => s.$1), ['receipt-1.png', 'receipt-1.pdf']);
    expect(String.fromCharCodes(sharer.shared.last.$2.take(5)), '%PDF-');

    await tapKey(tester, 'done-new-sale');
    expect(find.text('Scan or search for a product to start a sale.'), findsOneWidget);

    final sale = await db.select(db.sales).getSingle();
    expect((sale.status, sale.totalCents, sale.vatCents), (SaleStatus.paid, 80000, 11035));
    expect(await db.select(db.saleLines).get(), hasLength(2));
    await closeApp(tester, db);
  });

  testWidgets('search by name with several matches lets you pick; unknown code says so', (tester) async {
    final db = memoryDb();
    final ids = await tester.runAsync(() => seedShop(db));
    final bulbId = await tester.runAsync(() => seedBulb(db, ids!.ownerId));
    await pumpApp(tester, db);
    await loginAs(tester, ids!.ownerId, '2580');
    await tapKey(tester, 'tile-sell');

    await scan(tester, '9999999999999');
    expect(find.text('No product matches "9999999999999".'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('scan-search')), 'b');
    await tester.pumpAndSettle();
    await tapKey(tester, 'sell-pick-$bulbId');
    expect(find.byKey(Key('cart-line-$bulbId')), findsOneWidget);

    // Exact cash via the quick button.
    await tapKey(tester, 'sell-pay-cash');
    await tapKey(tester, 'cash-quick-0');
    await tapKey(tester, 'cash-complete');
    expect(find.text('No change to give'), findsOneWidget);
    await tapKey(tester, 'done-new-sale');
    await closeApp(tester, db);
  });
}
