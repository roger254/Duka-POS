import 'package:duka_pos/src/data/database.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/test_app.dart';

/// Starts the app in a window as wide as a till PC, so the sidebar is used.
/// (pumpApp sets the phone-sized default, so the size is changed after it.)
Future<void> _pumpWide(WidgetTester tester, AppDatabase db) async {
  await pumpApp(tester, db);
  tester.view.physicalSize = const Size(1366, 800);
  await tester.pumpAndSettle();
}

Brightness _brightness(WidgetTester tester) => Theme.of(tester.element(find.byKey(const Key('tile-sell')))).brightness;

void main() {
  testWidgets('owner on a wide screen starts on the Dashboard and switches screens from the sidebar', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    await _pumpWide(tester, db);
    await loginAs(tester, ids.ownerId, '2580');

    // Dashboard first, every allowed screen in the sidebar, no back button.
    expect(find.byKey(const Key('welcome-banner')), findsOneWidget);
    expect(find.byKey(const Key('dash-kpis')), findsOneWidget);
    for (final id in [
      'dashboard',
      'sell',
      'sales',
      'products',
      'stock-in',
      'stock-levels',
      'reports',
      'staff',
      'shop',
    ]) {
      expect(find.byKey(Key('tile-$id')), findsOneWidget, reason: id);
    }
    expect(find.text('MENU'), findsOneWidget);
    expect(find.text('ACCOUNT'), findsOneWidget);
    expect(find.byType(BackButton), findsNothing);

    // A dashboard shortcut opens that screen in the sidebar layout.
    await tapKey(tester, 'dash-open-reports');
    expect(find.byKey(const Key('report-period')), findsOneWidget);

    await tapKey(tester, 'tile-sales');
    expect(find.byKey(const Key('sales-day')), findsOneWidget);
    expect(find.byKey(const Key('report-period')), findsNothing);

    // Not built yet: a message, and the current screen stays.
    await tapKey(tester, 'tile-backup');
    expect(find.byKey(const Key('backup-now')), findsOneWidget);
    expect(find.byKey(const Key('sales-day')), findsNothing);

    // Collapsing hides the labels but keeps the entries.
    await tapKey(tester, 'nav-collapse');
    expect(find.text('MENU'), findsNothing);
    expect(find.byKey(const Key('tile-sales')), findsOneWidget);
    await tapKey(tester, 'nav-collapse');
    expect(find.text('MENU'), findsOneWidget);

    await tapKey(tester, 'home-lock');
    expect(find.byKey(Key('login-user-${ids.ownerId}')), findsOneWidget);
    await closeApp(tester, db);
  });

  testWidgets('a cashier on a wide screen starts on Sell and has no Reports', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    await _pumpWide(tester, db);
    await loginAs(tester, ids.cashierId, '1357');

    expect(find.byKey(const Key('tile-reports')), findsNothing);
    expect(find.byKey(const Key('tile-staff')), findsNothing);
    expect(find.byKey(const Key('tile-sell')), findsOneWidget);
    expect(find.text('Sell'), findsWidgets); // sidebar label + the Sell screen's title
    // Wide Sell screen: the checkout panel (total + pay buttons) sits on the right.
    expect(find.byKey(const Key('sell-total')), findsOneWidget);
    expect(tester.getCenter(find.byKey(const Key('sell-pay-cash'))).dx, greaterThan(1000));
    expect(
      tester.getCenter(find.byKey(const Key('sell-pay-mpesa'))).dy,
      greaterThan(tester.getCenter(find.byKey(const Key('sell-pay-cash'))).dy),
    );
    await closeApp(tester, db);
  });

  testWidgets('saving Shop settings inside the sidebar stays on the screen', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    await _pumpWide(tester, db);
    await loginAs(tester, ids.ownerId, '2580');
    await tapKey(tester, 'tile-shop');
    await tapKey(tester, 'settings-save');

    expect(find.text('Shop settings saved.'), findsOneWidget);
    expect(find.byKey(const Key('settings-save')), findsOneWidget); // still here, home not popped
    expect(find.byKey(const Key('tile-shop')), findsOneWidget);
    await closeApp(tester, db);
  });

  testWidgets('light or dark is remembered per person', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    await _pumpWide(tester, db);
    await loginAs(tester, ids.ownerId, '2580');
    expect(_brightness(tester), Brightness.dark); // nobody has chosen yet

    await tapKey(tester, 'theme-light');
    expect(_brightness(tester), Brightness.light);
    final owner = await tester.runAsync(
      () => (db.select(db.users)..where((u) => u.id.equals(ids.ownerId))).getSingle(),
    );
    expect(owner!.themeChoice, ThemeChoice.light);

    // The cashier never chose, so they still get dark.
    await tapKey(tester, 'home-lock');
    await loginAs(tester, ids.cashierId, '1357');
    expect(_brightness(tester), Brightness.dark);

    // The owner gets light again.
    await tapKey(tester, 'home-lock');
    await loginAs(tester, ids.ownerId, '2580');
    expect(_brightness(tester), Brightness.light);
    await closeApp(tester, db);
  });

  testWidgets('on a phone the app bar button switches light and dark', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    await pumpApp(tester, db);
    await loginAs(tester, ids.ownerId, '2580');

    await tapKey(tester, 'theme-toggle');
    expect(_brightness(tester), Brightness.light);
    await tapKey(tester, 'theme-toggle');
    expect(_brightness(tester), Brightness.dark);
    await closeApp(tester, db);
  });
}
