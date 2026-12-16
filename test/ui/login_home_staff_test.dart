import 'package:duka_pos/src/auth/auth_service.dart';
import 'package:duka_pos/src/auth/permission.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/test_app.dart';

void main() {
  testWidgets('cashier: wrong PIN message, then sees only cashier tiles, then locks', (tester) async {
    final db = memoryDb();
    final ids = await tester.runAsync(() => seedShop(db));
    await pumpApp(tester, db);

    expect(find.text('Who is using the till?'), findsOneWidget);
    await tapKey(tester, 'login-user-${ids!.cashierId}');

    await typePin(tester, '9999');
    expect(find.text('Wrong PIN. 4 attempts left.'), findsOneWidget);

    await typePin(tester, '1357');
    // Cashiers land straight on Sell.
    expect(find.text('Scan or search for a product to start a sale.'), findsOneWidget);
    await backToHome(tester);
    expect(find.byKey(const Key('tile-sell')), findsOneWidget);
    expect(find.byKey(const Key('tile-stock-levels')), findsOneWidget);
    expect(find.byKey(const Key('tile-staff')), findsNothing);
    expect(find.byKey(const Key('tile-products')), findsNothing);

    await tapKey(tester, 'home-lock');
    expect(find.text('Who is using the till?'), findsOneWidget);
    await closeApp(tester, db);
  });

  testWidgets('owner-only shop: PIN pad shows straight away and logs back in after locking', (tester) async {
    final db = memoryDb();
    await tester.runAsync(
      () => AuthService(
        db,
        const FakePinHasher(),
      ).completeSetup(shopName: 'Solo Duka', themeSeedArgb: 0xFF1F6F43, ownerName: 'Amina', pin: '2580'),
    );
    await pumpApp(tester, db);

    // One account: no "who are you" step.
    expect(find.text('Who is using the till?'), findsNothing);
    await typePin(tester, '2580');
    expect(find.byKey(const Key('tile-staff')), findsOneWidget);

    await tapKey(tester, 'home-lock');
    await typePin(tester, '2580');
    expect(find.byKey(const Key('tile-staff')), findsOneWidget);
    await closeApp(tester, db);
  });

  testWidgets('PIN can be typed on a physical keyboard', (tester) async {
    final db = memoryDb();
    final ids = await tester.runAsync(() => seedShop(db));
    await pumpApp(tester, db);
    await tapKey(tester, 'login-user-${ids!.ownerId}');

    for (final key in [
      LogicalKeyboardKey.digit2,
      LogicalKeyboardKey.digit5,
      LogicalKeyboardKey.digit8,
      LogicalKeyboardKey.digit0,
    ]) {
      await tester.sendKeyEvent(key);
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('tile-staff')), findsOneWidget);
    await closeApp(tester, db);
  });

  testWidgets('a person switches to Kiswahili; it is remembered after locking', (tester) async {
    final db = memoryDb();
    final ids = await tester.runAsync(() => seedShop(db));
    await pumpApp(tester, db);
    await loginAs(tester, ids!.cashierId, '1357');
    await backToHome(tester);
    expect(find.text('Sell'), findsOneWidget);

    await tapKey(tester, 'home-user-menu');
    await tapKey(tester, 'lang-sw');
    expect(find.text('Uza'), findsOneWidget);
    expect(find.text('Sell'), findsNothing);

    // Lock: the login screen goes back to the device/default language...
    await tapKey(tester, 'home-lock');
    expect(find.text('Who is using the till?'), findsOneWidget);
    // ...and Brian gets Kiswahili again as soon as he logs in.
    await loginAs(tester, ids.cashierId, '1357');
    await backToHome(tester);
    expect(find.text('Uza'), findsOneWidget);

    final brian = await (db.select(db.users)..where((u) => u.id.equals(ids.cashierId))).getSingle();
    expect(brian.languageCode, 'sw');
    await closeApp(tester, db);
  });

  testWidgets('a barcode scanned into the PIN pad is ignored, not counted as a wrong PIN', (tester) async {
    final db = memoryDb();
    final ids = await tester.runAsync(() => seedShop(db));
    await pumpApp(tester, db);
    await tapKey(tester, 'login-user-${ids!.cashierId}');

    // USB scanner = keyboard: 13 digits of an EAN-13, then Enter.
    for (final ch in '6001234567890'.split('')) {
      await tester.sendKeyEvent(LogicalKeyboardKey(LogicalKeyboardKey.digit0.keyId + int.parse(ch)));
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('That looked like a barcode scan, not a PIN. Type your PIN.'), findsOneWidget);

    // Still 5 attempts: the first real wrong PIN leaves 4.
    await typePin(tester, '9999');
    expect(find.text('Wrong PIN. 4 attempts left.'), findsOneWidget);
    await closeApp(tester, db);
  });

  testWidgets('owner adds a storekeeper from the Staff screen', (tester) async {
    final db = memoryDb();
    final ids = await tester.runAsync(() => seedShop(db));
    await pumpApp(tester, db);
    await tapKey(tester, 'login-user-${ids!.ownerId}');
    await typePin(tester, '2580');

    await tapKey(tester, 'tile-staff');
    expect(find.text('Brian'), findsOneWidget);
    expect(find.text('Cashier'), findsOneWidget);

    await tapKey(tester, 'staff-add');
    await tester.enterText(find.byKey(const Key('staff-name')), 'Otieno');
    await tester.enterText(find.byKey(const Key('staff-pin')), '3690');
    await tapKey(tester, 'preset-storekeeper');
    await tapKey(tester, 'staff-save');

    expect(find.text('Otieno'), findsOneWidget);
    expect(find.text('Storekeeper'), findsNWidgets(2)); // seeded Wanjiru + Otieno

    final user = await (db.select(db.users)..where((u) => u.name.equals('Otieno'))).getSingle();
    final perms = await (db.select(db.userPermissions)..where((p) => p.userId.equals(user.id))).get();
    expect(perms.map((p) => p.permission).toSet(), RolePreset.storekeeper.permissions);
    await closeApp(tester, db);
  });

  testWidgets('owner deactivates a cashier, who disappears from the login screen', (tester) async {
    final db = memoryDb();
    final ids = await tester.runAsync(() => seedShop(db));
    await pumpApp(tester, db);
    await tapKey(tester, 'login-user-${ids!.ownerId}');
    await typePin(tester, '2580');

    await tapKey(tester, 'tile-staff');
    await tapKey(tester, 'staff-${ids.cashierId}');
    await tapKey(tester, 'staff-toggle-active');
    expect(find.text('Deactivated - Cashier'), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    await tapKey(tester, 'home-lock');
    expect(find.text('Who is using the till?'), findsOneWidget);
    expect(find.byKey(Key('login-user-${ids.cashierId}')), findsNothing);
    expect(find.byKey(Key('login-user-${ids.storekeeperId}')), findsOneWidget);
    await closeApp(tester, db);
  });
}
