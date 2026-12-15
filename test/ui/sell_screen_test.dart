import 'package:duka_pos/src/data/database.dart';
import 'package:duka_pos/src/hub/hub_client.dart';
import 'package:duka_pos/src/hub/hub_config.dart';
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

    // View the receipt on screen (works on a till with nowhere to share to).
    // Plain tap: a spinner shows while the PDF is built, so pumpAndSettle would wait forever.
    await tester.tap(find.byKey(const Key('done-view-receipt')));
    await tester.pump();
    await letPdfFinish(tester);
    expect(sharer.previews, 1);
    expect(find.byKey(const Key('receipt-image')), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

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

  testWidgets('owner configures Hub in Shop settings; cashier completes M-Pesa sale', (tester) async {
    final db = memoryDb();
    final ids = await tester.runAsync(() => seedShop(db));
    await tester.runAsync(() => seedBulb(db, ids!.ownerId));
    final hubStore = InMemoryHubConfigStore();
    final hubClient = FakeHubClient()
      ..statusQueue.addAll([
        const StkStatus(
          requestId: 10,
          saleRef: 'S-1',
          amount: 150,
          phone: '254712051960',
          status: StkPushStatus.pending,
        ),
        const StkStatus(
          requestId: 10,
          saleRef: 'S-1',
          amount: 150,
          phone: '254712051960',
          status: StkPushStatus.paid,
          resultCode: 0,
          mpesaReceipt: 'ULE2U6A2ZJ',
          paidAmount: 150,
        ),
      ]);
    final sharer = FakeReceiptSharer();

    await pumpApp(tester, db, sharer: sharer, hubStore: hubStore, hubClient: hubClient);
    await loginAs(tester, ids!.ownerId, '2580');

    // Without Hub configured, M-Pesa explains where to set it up.
    await tapKey(tester, 'tile-sell');
    await scan(tester, '6001111000017');
    await tapKey(tester, 'sell-pay-mpesa');
    expect(find.text('Set up the Hub in Shop settings before taking M-Pesa payments.'), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();

    // Configure Hub in Shop settings and test connection.
    await tapKey(tester, 'tile-shop');
    await tester.enterText(find.byKey(const Key('settings-hub-url')), 'https://hub.example.test/');
    await tester.enterText(find.byKey(const Key('settings-hub-key')), 'dk_test_key');
    await tapKey(tester, 'settings-hub-test');
    expect(find.text('Connected to Test Duka. M-Pesa is ready.'), findsOneWidget);
    await tapKey(tester, 'settings-save');
    expect(hubStore.config, const HubConfig(url: 'https://hub.example.test', apiKey: 'dk_test_key'));

    // Back to Sell: cart is still there; start M-Pesa checkout.
    await tapKey(tester, 'tile-sell');
    await tapKey(tester, 'sell-pay-mpesa');

    // Rejects a scanned barcode in the phone box.
    await tester.enterText(find.byKey(const Key('mpesa-phone')), '6001111000017');
    await tapKey(tester, 'mpesa-send');
    expect(find.text('Enter a Safaricom number like 0712 345678.'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('mpesa-phone')), '0712051960');
    await tester.tap(find.byKey(const Key('mpesa-send')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(hubClient.pushes.single, (saleRef: 'S-1', amount: 150, phone: '254712051960'));
    expect(find.text('Prompt sent to 254712051960. Ask the customer to enter their M-Pesa PIN.'), findsOneWidget);

    // First poll (3s): still pending; second poll (3s): paid -> SaleDoneDialog.
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Prompt sent to 254712051960. Ask the customer to enter their M-Pesa PIN.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();

    expect(find.text('Paid by M-Pesa'), findsOneWidget);
    expect(find.text('Receipt: ULE2U6A2ZJ'), findsOneWidget);
    await tapKey(tester, 'done-share-pdf');
    await letPdfFinish(tester);
    expect(sharer.shared.map((s) => s.$1), ['receipt-1.pdf']);

    await tapKey(tester, 'done-new-sale');
    final sale = await db.select(db.sales).getSingle();
    expect(sale.status, SaleStatus.paid);
    final payment = await db.select(db.payments).getSingle();
    expect((payment.method, payment.reference, payment.amountCents), (PaymentMethod.mpesa, 'ULE2U6A2ZJ', 15000));
    await closeApp(tester, db);
  });

  testWidgets('cancelled M-Pesa prompt voids the awaiting sale and keeps cart for retry', (tester) async {
    final db = memoryDb();
    final ids = await tester.runAsync(() => seedShop(db));
    await tester.runAsync(() => seedBulb(db, ids!.ownerId));
    final hubStore = InMemoryHubConfigStore(const HubConfig(url: 'https://hub.example.test', apiKey: 'dk_test'));
    final hubClient = FakeHubClient()
      ..statusQueue.add(
        const StkStatus(
          requestId: 10,
          saleRef: 'S-1',
          amount: 150,
          phone: '254712051960',
          status: StkPushStatus.cancelled,
          resultCode: 1032,
        ),
      );

    await pumpApp(tester, db, hubStore: hubStore, hubClient: hubClient);
    await loginAs(tester, ids!.cashierId, '1357');
    await scan(tester, '6001111000017');
    await tapKey(tester, 'sell-pay-mpesa');
    await tester.enterText(find.byKey(const Key('mpesa-phone')), '0712051960');
    await tapKey(tester, 'mpesa-send');

    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text('The customer cancelled the M-Pesa prompt.'), findsOneWidget);
    expect(find.byKey(const Key('mpesa-retry')), findsOneWidget);

    await tapKey(tester, 'mpesa-retry');
    expect(find.byKey(const Key('mpesa-phone')), findsOneWidget);
    // Close dialog via Cancel so we inspect the sale state.
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    final sale = await db.select(db.sales).getSingle();
    expect(sale.status, SaleStatus.cancelled);
    await closeApp(tester, db);
  });
}
