import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:duka_pos/src/auth/auth_service.dart';
import 'package:duka_pos/src/auth/permission.dart';
import 'package:duka_pos/src/auth/session.dart';
import 'package:duka_pos/src/core/money.dart';
import 'package:duka_pos/src/core/quantity.dart';
import 'package:duka_pos/src/data/database.dart';
import 'package:duka_pos/src/inventory/inventory_service.dart';
import 'package:duka_pos/src/reports/report_service.dart';
import 'package:duka_pos/src/sales/sales_service.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

void main() {
  group('ReportPeriod', () {
    test('a week runs Monday to Monday', () {
      // 17 Dec 2026 is a Thursday.
      final week = ReportPeriod.containing(ReportRange.week, DateTime(2026, 12, 17, 15, 30));
      expect(week.from, DateTime(2026, 12, 14));
      expect(week.to, DateTime(2026, 12, 21));
      expect(week.lastDay, DateTime(2026, 12, 20));
    });

    test('months and weeks cross year ends correctly', () {
      final dec = ReportPeriod.containing(ReportRange.month, DateTime(2026, 12, 31));
      expect((dec.from, dec.to), (DateTime(2026, 12), DateTime(2027)));
      expect(dec.shift(1).from, DateTime(2027));
      expect(dec.shift(-12).from, DateTime(2025, 12));

      // The week of Thu 1 Jan 2027 starts on Mon 28 Dec 2026.
      final week = ReportPeriod.containing(ReportRange.week, DateTime(2027));
      expect(week.from, DateTime(2026, 12, 28));
      expect(week.shift(-1).from, DateTime(2026, 12, 21));
    });

    test('a day contains its own midnight but not the next', () {
      final day = ReportPeriod.containing(ReportRange.day, DateTime(2026, 3, 1, 9));
      expect(day.contains(DateTime(2026, 3, 1)), isTrue);
      expect(day.contains(DateTime(2026, 3, 1, 23, 59, 59)), isTrue);
      expect(day.contains(DateTime(2026, 3, 2)), isFalse);
      expect(day.shift(-1).from, DateTime(2026, 2, 28)); // 2026 is not a leap year
    });
  });

  group('ReportService', () {
    late AppDatabase db;
    late InventoryService inv;
    late SalesService sales;
    late ReportService reports;
    late Session owner;
    late Session cashier;
    late Session manager;
    late ProductView bulb; // KES 150
    late ProductView cable; // KES 120 per metre

    Future<Session> staff(String name, Set<Permission> perms) async {
      final id = await StaffService(
        db,
        const FakePinHasher(),
      ).addStaff(owner, name: name, pin: '2468', permissions: perms);
      final user = await (db.select(db.users)..where((u) => u.id.equals(id))).getSingle();
      return Session(user: user, permissions: perms);
    }

    Future<ProductView> product(String name, int shillings, {String unit = 'pc', int? cost}) async {
      final tax = await inv.defaultTaxClass();
      final id = await inv.createProduct(
        owner,
        ProductInput(
          name: name,
          taxClassId: tax.id,
          sellPrice: Money.shillings(shillings),
          unit: unit,
          costPrice: cost == null ? null : Money.shillings(cost),
        ),
      );
      await inv.stockIn(owner, id, Quantity.units(500));
      return (await inv.getProduct(id))!;
    }

    Future<int> cash(Session who, Cart cart) => sales.checkoutCash(who, cart, tendered: cart.total);

    Future<void> moveTo(int saleId, DateTime when) =>
        (db.update(db.sales)..where((s) => s.id.equals(saleId))).write(SalesCompanion(createdAt: Value(when)));

    final today = ReportPeriod.containing(ReportRange.day, DateTime.now());

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      inv = InventoryService(db);
      sales = SalesService(db);
      reports = ReportService(db);
      owner = await AuthService(
        db,
        const FakePinHasher(),
      ).completeSetup(shopName: 'Test Duka', themeSeedArgb: 0xFF1F6F43, ownerName: 'Amina', pin: '2580');
      cashier = await staff('Brian', RolePreset.cashier.permissions);
      manager = await staff('Wanjiru', RolePreset.manager.permissions);
      bulb = await product('Bulb 9W', 150);
      cable = await product('Cable 2.5mm', 120, unit: 'm');
    });
    tearDown(() => db.close());

    test('custom report: by product, cashier, payment and day over a date range', () async {
      await cash(cashier, const Cart().add(bulb, Quantity.units(2)));
      final mpesa = await sales.startMpesaSale(manager, const Cart().add(cable, Quantity.units(1)).add(bulb));
      await sales.completeMpesaSale(manager, mpesa.saleId, receipt: 'ULE2U6A2ZJ');
      final old = await cash(cashier, const Cart().add(bulb));
      final now = DateTime.now();
      final todayStart = DateTime(now.year, now.month, now.day);
      await moveTo(old, todayStart.subtract(const Duration(days: 3)));

      Future<List<CustomRow>> run(CustomGroup g, {int daysBack = 0}) => reports.customReport(
        owner,
        from: todayStart.subtract(Duration(days: daysBack)),
        to: todayStart.add(const Duration(days: 1)),
        group: g,
      );

      // Today only: the 3-day-old sale is left out.
      expect((await run(CustomGroup.product)).map((r) => (r.label, r.sales, r.quantity, r.total)), [
        ('Bulb 9W', 2, Quantity.units(3), Money.shillings(450)),
        ('Cable 2.5mm', 1, Quantity.units(1), Money.shillings(120)),
      ]);
      expect((await run(CustomGroup.cashier)).map((r) => (r.label, r.sales, r.total)), [
        ('Brian', 1, Money.shillings(300)),
        ('Wanjiru', 1, Money.shillings(270)),
      ]);
      expect((await run(CustomGroup.payment)).map((r) => (r.label, r.total)), [
        ('cash', Money.shillings(300)),
        ('mpesa', Money.shillings(270)),
      ]);
      expect((await run(CustomGroup.category)).single.label, isNull);

      // A week: two days with sales, oldest first.
      final days = await run(CustomGroup.day, daysBack: 6);
      expect(days.map((r) => (r.sales, r.total)), [(1, Money.shillings(150)), (2, Money.shillings(570))]);

      await expectLater(
        run(CustomGroup.product).then(
          (_) => reports.customReport(
            cashier,
            from: todayStart,
            to: todayStart.add(const Duration(days: 1)),
            group: CustomGroup.product,
          ),
        ),
        throwsA(isA<PermissionDenied>()),
      );
    });

    test('an empty period reports zeros', () async {
      final r = await reports.salesReport(owner, today);
      expect(r.isEmpty, isTrue);
      expect((r.saleCount, r.total, r.averageSale), (0, Money.zero, Money.zero));
      expect(r.byCashier, isEmpty);
      expect(r.topProducts, isEmpty);
    });

    test('totals, VAT, payment methods, cashiers and best sellers', () async {
      // Brian: 2 bulbs (300) in cash. Wanjiru: 2.5 m cable (300) + 1 bulb (150) by M-Pesa.
      await cash(cashier, const Cart().add(bulb, Quantity.units(2)));
      final mpesa = await sales.startMpesaSale(manager, const Cart().add(cable, Quantity.tryParse('2.5')!).add(bulb));
      await sales.completeMpesaSale(manager, mpesa.saleId, receipt: 'ULE2U6A2ZJ');

      final r = await reports.salesReport(owner, today);
      expect(r.saleCount, 2);
      expect(r.total, Money.shillings(750));
      // VAT 16 % inclusive per line: 300 -> 41.38, 300 -> 41.38, 150 -> 20.69
      expect(r.vat, Money.cents(10345));
      expect(r.netOfVat, Money.cents(64655));
      expect(r.averageSale, Money.shillings(375));
      expect(r.byMethod, {PaymentMethod.cash: Money.shillings(300), PaymentMethod.mpesa: Money.shillings(450)});

      expect(r.byCashier.map((c) => (c.name, c.saleCount, c.total)), [
        ('Wanjiru', 1, Money.shillings(450)),
        ('Brian', 1, Money.shillings(300)),
      ]);

      // Bulb: 3 pcs = 450; cable: 2.5 m = 300.
      expect(r.topProducts.map((p) => (p.name, p.quantity, p.total, p.unit)), [
        ('Bulb 9W', Quantity.units(3), Money.shillings(450), 'pc'),
        ('Cable 2.5mm', Quantity.tryParse('2.5')!, Money.shillings(300), 'm'),
      ]);
    });

    test('cancelled and awaiting sales are counted but not added to takings', () async {
      await cash(cashier, const Cart().add(bulb));
      final cancelled = await cash(cashier, const Cart().add(cable, Quantity.units(2)));
      await sales.cancelSale(owner, cancelled, reason: 'Wrong item');
      await sales.startMpesaSale(cashier, const Cart().add(bulb)); // never paid

      final r = await reports.salesReport(owner, today);
      expect((r.saleCount, r.total), (1, Money.shillings(150)));
      expect((r.cancelledCount, r.cancelledTotal), (1, Money.shillings(240)));
      expect(r.awaitingCount, 1);
      expect(r.byMethod, {PaymentMethod.cash: Money.shillings(150)}); // cancelled cash not counted
      expect(r.topProducts.single.name, 'Bulb 9W');
    });

    test('a sale belongs to the day it was started; week and month include it', () async {
      final yesterday = today.shift(-1);
      final old = await cash(cashier, const Cart().add(bulb));
      await moveTo(old, yesterday.from.add(const Duration(hours: 18)));
      await cash(cashier, const Cart().add(cable));

      expect((await reports.salesReport(owner, today)).total, Money.shillings(120));
      expect((await reports.salesReport(owner, yesterday)).total, Money.shillings(150));

      final now = DateTime.now();
      final month = await reports.salesReport(owner, ReportPeriod.containing(ReportRange.month, now));
      final expected = yesterday.from.month == now.month ? 270 : 120;
      expect(month.total, Money.shillings(expected));
    });

    test('best sellers stop at ten and use the current product name', () async {
      var cart = const Cart();
      for (var i = 1; i <= 12; i++) {
        cart = cart.add(await product('Item $i', i));
      }
      await cash(cashier, cart);
      await inv.updateProduct(
        owner,
        bulb.product.id,
        ProductInput(name: 'Bulb 9W LED', taxClassId: bulb.taxClass.id, sellPrice: Money.shillings(150)),
      );
      await cash(cashier, const Cart().add(bulb));

      final top = (await reports.salesReport(owner, today)).topProducts;
      expect(top, hasLength(ReportService.topProductLimit));
      expect(top.first.name, 'Bulb 9W LED');
      expect(top.map((p) => p.name), isNot(contains('Item 2'))); // the two smallest drop off
      expect(top.map((p) => p.name), isNot(contains('Item 1')));
    });

    test('trend per day, busy hours and change against the week before', () async {
      // Week of Mon 7 Dec 2026. Tue 9:15 and Tue 18:40, Fri 18:05; the week before has one sale.
      final week = ReportPeriod.containing(ReportRange.week, DateTime(2026, 12, 7));
      await moveTo(await cash(cashier, const Cart().add(bulb)), DateTime(2026, 12, 8, 9, 15));
      await moveTo(await cash(cashier, const Cart().add(bulb)), DateTime(2026, 12, 8, 18, 40));
      await moveTo(await cash(cashier, const Cart().add(cable)), DateTime(2026, 12, 11, 18, 5));
      await moveTo(await cash(cashier, const Cart().add(bulb, Quantity.units(2))), DateTime(2026, 12, 3, 12));

      final r = await reports.salesReport(owner, week);
      expect(r.trend.map((m) => m.cents), [0, 30000, 0, 0, 12000, 0, 0]);
      expect(r.busyHours[1][9], 1); // Tuesday 9:00
      expect(r.busyHours[1][18] + r.busyHours[4][18], 2); // evenings
      expect((r.previousTotal, r.previousSaleCount), (Money.shillings(300), 1));
      expect(r.totalChange, closeTo(0.4, 1e-9)); // 420 vs 300
      expect(r.countChange, 2.0); // 3 vs 1

      final day = await reports.salesReport(owner, ReportPeriod.containing(ReportRange.day, DateTime(2026, 12, 8)));
      expect(day.trend, hasLength(24));
      expect(day.trend[18].cents, 15000);
      expect(day.totalChange, isNull); // nothing the day before
    });

    test('gross profit uses the cost copied at sale time and says how much it covers', () async {
      // Lamp: KES 1,160 incl. 16% VAT = 1,000 + 160 VAT; cost 700.
      final lamp = await product('Lamp', 1160, cost: 700);
      await cash(cashier, const Cart().add(lamp, Quantity.units(2)).add(bulb)); // bulb has no cost price

      // A later cost change must not rewrite the profit of that sale.
      final tax = await inv.defaultTaxClass();
      await inv.updateProduct(
        owner,
        lamp.product.id,
        ProductInput(
          name: 'Lamp',
          taxClassId: tax.id,
          sellPrice: Money.shillings(1160),
          costPrice: Money.shillings(900),
        ),
      );

      final r = await reports.salesReport(owner, today);
      expect((r.profit!.netSales, r.profit!.cost), (Money.shillings(2000), Money.shillings(1400)));
      expect((r.profit!.coveredLines, r.profit!.allLines), (1, 2));
      expect(r.grossProfit, Money.shillings(600));
      expect(r.margin, closeTo(0.3, 1e-9));
    });

    test('no cost prices means no profit figure', () async {
      await cash(cashier, const Cart().add(bulb));
      final r = await reports.salesReport(owner, today);
      expect((r.profit, r.grossProfit, r.margin), (null, null, null));
    });

    test('custom report shows profit per product and day only where cost is known', () async {
      final lamp = await product('Lamp', 1160, cost: 700); // 1,000 excl. VAT
      await cash(cashier, const Cart().add(lamp, Quantity.units(2)).add(bulb));
      final now = DateTime.now();
      final from = DateTime(now.year, now.month, now.day);
      Future<List<CustomRow>> run(CustomGroup g) =>
          reports.customReport(owner, from: from, to: from.add(const Duration(days: 1)), group: g);

      expect((await run(CustomGroup.product)).map((r) => (r.label, r.profit)), [
        ('Lamp', Money.shillings(600)),
        ('Bulb 9W', null),
      ]);
      expect((await run(CustomGroup.day)).single.profit, Money.shillings(600));
      expect((await run(CustomGroup.category)).single.profit, Money.shillings(600));
      expect((await run(CustomGroup.cashier)).single.profit, isNull);
    });

    test('refunds are counted against the cashier who made the sale', () async {
      await cash(cashier, const Cart().add(bulb));
      final refunded = await cash(cashier, const Cart().add(bulb, Quantity.units(2)));
      await sales.cancelSale(owner, refunded, reason: 'Wrong item');
      final managerOnlyRefund = await cash(manager, const Cart().add(cable));
      await sales.cancelSale(owner, managerOnlyRefund, reason: 'Customer left');

      final r = await reports.salesReport(owner, today);
      final brian = r.byCashier.firstWhere((c) => c.userId == cashier.user.id);
      expect(
        (brian.saleCount, brian.total, brian.refundCount, brian.refundTotal),
        (1, Money.shillings(150), 1, Money.shillings(300)),
      );
      // Someone with only refunds still appears, after the people who took money.
      expect(r.byCashier.last.userId, manager.user.id);
      expect((r.byCashier.last.saleCount, r.byCashier.last.refundCount), (0, 1));
    });

    test('needs the reports permission', () async {
      expect(() => reports.salesReport(cashier, today), throwsA(isA<PermissionDenied>()));
      expect((await reports.salesReport(manager, today)).isEmpty, isTrue);
    });

    test('the live report updates after a new sale', () async {
      final stream = reports.watchSalesReport(owner, today);
      final seen = <Money>[];
      final sub = stream.listen((r) => seen.add(r.total));
      await pumpEventQueue();
      await cash(cashier, const Cart().add(bulb));
      await pumpEventQueue();
      await sub.cancel();
      expect(seen.first, Money.zero);
      expect(seen.last, Money.shillings(150));
    });
  });
}
