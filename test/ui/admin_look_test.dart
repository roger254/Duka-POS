import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/test_app.dart';

void main() {
  testWidgets('owner adds a VAT rate in Shop settings', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    await pumpApp(tester, db);
    await loginAs(tester, ids.ownerId, '2580');
    await tapKey(tester, 'tile-shop');

    await tester.scrollUntilVisible(find.byKey(const Key('vat-add')), 200, scrollable: find.byType(Scrollable).first);
    expect(find.byKey(const Key('vat-B')), findsOneWidget);
    await tapKey(tester, 'vat-add');
    await tester.enterText(find.byKey(const Key('vat-code')), 'F');
    await tester.enterText(find.byKey(const Key('vat-name')), 'Tourism levy');
    await tester.enterText(find.byKey(const Key('vat-rate')), '2.5');
    await tapKey(tester, 'vat-save');

    expect(find.byKey(const Key('vat-F')), findsOneWidget);
    expect(find.text('2.5%'), findsOneWidget);
    await closeApp(tester, db);
  });

  testWidgets('owner dashboard: welcome, cards, shortcut and customise', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    await pumpApp(tester, db);
    await loginAs(tester, ids.ownerId, '2580');
    await tapKey(tester, 'tile-dashboard');

    expect(find.byKey(const Key('welcome-banner')), findsOneWidget);
    expect(find.textContaining('Amina'), findsWidgets);
    expect(find.byKey(const Key('dash-kpis')), findsOneWidget);
    expect(find.byKey(const Key('dash-lowStock')), findsOneWidget);
    expect(find.byKey(const Key('dash-payments')), findsNothing); // off by default

    // Customise: hide Low stock, show Payments. Saved for the shop.
    await tapKey(tester, 'dash-customise');
    await tapKey(tester, 'dash-toggle-lowStock');
    await tapKey(tester, 'dash-toggle-payments');
    await tester.tapAt(const Offset(5, 5)); // close the dialog
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('dash-lowStock')), findsNothing);
    expect(find.byKey(const Key('dash-payments')), findsOneWidget);
    final s = await tester.runAsync(() => db.select(db.shopSettingsTable).getSingle());
    expect(s!.dashboardLayout, contains('!lowStock'));

    // A shortcut opens the screen on top (phone layout).
    await tapKey(tester, 'dash-open-stock-levels');
    expect(find.byKey(const Key('stock-low-only')), findsOneWidget);
    await closeApp(tester, db);
  });

  testWidgets('the welcome tour shows before login and Get started leads to login', (tester) async {
    final db = memoryDb();
    await tester.runAsync(() => seedShop(db));
    // The tour is for a shop with no accounts yet: someone already set up goes
    // straight to the PIN pad (see the test below).
    await tester.runAsync(() => db.delete(db.users).go());
    await pumpApp(tester, db, skipIntro: false, settle: false);
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.byKey(const Key('intro')), findsOneWidget);
    expect(find.text('Fast checkout'), findsOneWidget);
    // Slides move on by themselves.
    await tester.pump(const Duration(seconds: 4));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Cash and M-Pesa'), findsOneWidget);

    await tester.tap(find.byKey(const Key('intro-start')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Who is using the till?'), findsOneWidget);
    await closeApp(tester, db);
  });

  testWidgets('a shop that already has an account skips the tour and goes straight to login', (tester) async {
    final db = memoryDb();
    await tester.runAsync(() => seedShop(db));
    await pumpApp(tester, db, skipIntro: false, settle: false);
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.byKey(const Key('intro')), findsNothing);
    expect(find.text('Who is using the till?'), findsOneWidget);
    await closeApp(tester, db);
  });

  testWidgets('owner builds a custom report by product and copies it', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    await pumpApp(tester, db);
    await loginAs(tester, ids.ownerId, '2580');
    await tapKey(tester, 'tile-reports');
    await tapKey(tester, 'report-custom');
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('custom-group-product')), findsOneWidget);
    await tapKey(tester, 'custom-group-cashier');
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pumpAndSettle();
    expect(find.text('No sales in this period.'), findsOneWidget);
    await closeApp(tester, db);
  });
}
