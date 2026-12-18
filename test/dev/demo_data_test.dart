import 'package:drift/native.dart';
import 'package:duka_pos/src/auth/auth_service.dart';
import 'package:duka_pos/src/core/errors.dart';
import 'package:duka_pos/src/data/database.dart';
import 'package:duka_pos/src/dev/demo_data.dart';
import 'package:duka_pos/src/reports/report_service.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

void main() {
  test('demo data fills several weeks of sales that the reports can show, and loads only once', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final owner = await AuthService(db, const FakePinHasher()).completeSetup(
      shopName: 'Test Duka',
      themeSeedArgb: 0xFF1F6F43,
      ownerName: 'Amina',
      pin: '2580',
    );
    final now = DateTime(2026, 12, 15, 13); // a Tuesday lunchtime
    final demo = DemoData(db, StaffService(db, const FakePinHasher()));

    final count = await demo.load(owner, now: now, days: 14);
    expect(count, greaterThan(200));

    // Nothing is dated after "now", and the oldest sale is 13 days back.
    final all = await db.select(db.sales).get();
    expect(all.every((s) => !s.createdAt.isAfter(now)), isTrue);
    expect(all.map((s) => s.createdAt).reduce((a, b) => a.isBefore(b) ? a : b).day, 2);

    final lastWeek = await ReportService(db).salesReport(owner, ReportPeriod.containing(ReportRange.week, now).shift(-1));
    expect(lastWeek.saleCount, greaterThan(80));
    expect(lastWeek.byMethod.keys, containsAll([PaymentMethod.cash, PaymentMethod.mpesa]));
    expect(lastWeek.byCashier.length, 3); // owner + two demo cashiers
    expect(lastWeek.topProducts, isNotEmpty);
    expect(lastWeek.total.cents, greaterThan(0));

    await expectLater(demo.load(owner, now: now), throwsA(isA<UserInputException>()));
  });

  test('the products-only load adds stock but no sales and no staff, and blocks a second load', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final owner = await AuthService(db, const FakePinHasher()).completeSetup(
      shopName: 'Test Duka',
      themeSeedArgb: 0xFF1F6F43,
      ownerName: 'Amina',
      pin: '2580',
    );
    final demo = DemoData(db, StaffService(db, const FakePinHasher()));

    final count = await demo.loadProducts(owner);
    expect(count, 12);
    expect(await db.select(db.products).get(), hasLength(12));
    // Stock came in for each product, so the stock levels screen has something to show.
    expect(await db.select(db.stockLedger).get(), isNotEmpty);
    // No history and no demo cashiers: that is the other button.
    expect(await db.select(db.sales).get(), isEmpty);
    expect((await db.select(db.users).get()).where((u) => u.name.startsWith('Demo ')), isEmpty);

    // Either load blocks the other (and itself): the ledger is append-only.
    await expectLater(demo.loadProducts(owner), throwsA(isA<UserInputException>()));
    await expectLater(demo.load(owner), throwsA(isA<UserInputException>()));
  });
}
