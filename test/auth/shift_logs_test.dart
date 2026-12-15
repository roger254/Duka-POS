import 'package:duka_pos/src/auth/shift_log_repository.dart';
import 'package:duka_pos/src/data/database.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/test_app.dart';

void main() {
  test('ShiftLogRepository records and filters login/logout events', () async {
    final db = memoryDb();
    addTearDown(db.close);
    final ids = await seedShop(db);
    final repo = ShiftLogRepository(db);
    final now = DateTime.now();
    final yesterday = now.subtract(const Duration(days: 1));

    await repo.record(ids.ownerId, ShiftEvent.login, at: yesterday);
    await repo.record(ids.cashierId, ShiftEvent.login, at: now, deviceLabel: 'Counter PC');
    await repo.record(ids.cashierId, ShiftEvent.logout, at: now.add(const Duration(minutes: 1)));

    final today = DateTime(now.year, now.month, now.day);
    final todayRows = await repo.watchRecent(from: today, to: today.add(const Duration(days: 1))).first;
    expect(todayRows.map((e) => (e.userName, e.log.event, e.log.deviceLabel)), [
      ('Brian', ShiftEvent.logout, null),
      ('Brian', ShiftEvent.login, 'Counter PC'),
    ]);

    final ownerOnly = await repo.watchRecent(userId: ids.ownerId).first;
    expect(ownerOnly.length, 1);
    expect(ownerOnly.single.log.event, ShiftEvent.login);
  });

  testWidgets('logging in and locking records shift logs shown under Staff', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    await pumpApp(tester, db);

    await loginAs(tester, ids.ownerId, '2580');
    await tapKey(tester, 'home-lock');
    await loginAs(tester, ids.ownerId, '2580');

    await tapKey(tester, 'tile-staff');
    await tapKey(tester, 'staff-shift-logs');
    await tester.pumpAndSettle();

    expect(find.text('Shift logs'), findsOneWidget);
    expect(find.text('Logged in'), findsNWidgets(2));
    expect(find.text('Logged out'), findsOneWidget);
    expect(find.byKey(const Key('shift-preset-0')), findsOneWidget);
    await closeApp(tester, db);
  });

  testWidgets('opening a staff person shows their recent sales and activity', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    await tester.runAsync(() async {
      await db.into(db.sales).insert(
            SalesCompanion.insert(
              status: SaleStatus.paid,
              userId: ids.cashierId,
              totalCents: 25000,
              vatCents: 3448,
            ),
          );
      await ShiftLogRepository(db).record(ids.cashierId, ShiftEvent.login);
    });
    await pumpApp(tester, db);
    await loginAs(tester, ids.ownerId, '2580');

    await tapKey(tester, 'tile-staff');
    await tester.tap(find.text('Brian'));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(find.byKey(const Key('staff-activity-card')), 300);
    expect(find.byKey(const Key('staff-sales-card')), findsOneWidget);
    expect(find.textContaining('1 paid sale'), findsOneWidget);
    expect(find.byKey(const Key('staff-activity-card')), findsOneWidget);
    expect(find.text('Logged in'), findsOneWidget);
    await closeApp(tester, db);
  });
}
