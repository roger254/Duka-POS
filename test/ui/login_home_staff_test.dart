import 'package:duka_pos/src/auth/auth_service.dart';
import 'package:duka_pos/src/auth/permission.dart';
import 'package:duka_pos/src/data/database.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/test_app.dart';

/// Owner "Amina" (PIN 2580) and cashier "Brian" (PIN 1357).
Future<({int ownerId, int cashierId})> seedShop(AppDatabase db) async {
  const hasher = FakePinHasher();
  final owner = await AuthService(db, hasher).completeSetup(
    shopName: 'Test Duka',
    themeSeedArgb: 0xFF1F6F43,
    ownerName: 'Amina',
    pin: '2580',
  );
  final cashierId = await StaffService(db, hasher).addStaff(
    owner,
    name: 'Brian',
    pin: '1357',
    permissions: RolePreset.cashier.permissions,
  );
  return (ownerId: owner.user.id, cashierId: cashierId);
}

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
    expect(find.byKey(const Key('tile-sell')), findsOneWidget);
    expect(find.byKey(const Key('tile-stock-levels')), findsOneWidget);
    expect(find.byKey(const Key('tile-staff')), findsNothing);
    expect(find.byKey(const Key('tile-products')), findsNothing);

    await tapKey(tester, 'tile-sell');
    expect(find.text('Sell is coming in Phase 2.'), findsOneWidget);

    await tapKey(tester, 'home-lock');
    expect(find.text('Who is using the till?'), findsOneWidget);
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
    await tester.enterText(find.byKey(const Key('staff-name')), 'Wanjiru');
    await tester.enterText(find.byKey(const Key('staff-pin')), '1470');
    await tapKey(tester, 'preset-storekeeper');
    await tapKey(tester, 'staff-save');

    expect(find.text('Wanjiru'), findsOneWidget);
    expect(find.text('Storekeeper'), findsOneWidget);

    final user = await (db.select(db.users)..where((u) => u.name.equals('Wanjiru'))).getSingle();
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
    // Only the owner is left, so the login screen goes straight to the PIN pad.
    expect(find.text('Hello Amina, enter your PIN'), findsOneWidget);
    await closeApp(tester, db);
  });
}
