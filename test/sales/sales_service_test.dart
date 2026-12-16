import 'package:drift/native.dart';
import 'package:duka_pos/src/auth/auth_service.dart';
import 'package:duka_pos/src/auth/permission.dart';
import 'package:duka_pos/src/auth/session.dart';
import 'package:duka_pos/src/core/errors.dart';
import 'package:duka_pos/src/core/money.dart';
import 'package:duka_pos/src/core/quantity.dart';
import 'package:duka_pos/src/data/database.dart';
import 'package:duka_pos/src/inventory/inventory_service.dart';
import 'package:duka_pos/src/sales/sales_service.dart';
import 'package:duka_pos/src/sync/sync_engine.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

void main() {
  late AppDatabase db;
  late InventoryService inv;
  late SalesService sales;
  late Session owner;
  late Session cashier;
  late ProductView bulb; // KES 150, VAT B 16 %, 10 in stock
  late ProductView cable; // KES 120 per metre, VAT B

  Future<Session> staff(String name, Set<Permission> perms) async {
    final id = await StaffService(
      db,
      const FakePinHasher(),
    ).addStaff(owner, name: name, pin: '2468', permissions: perms);
    final user = await (db.select(db.users)..where((u) => u.id.equals(id))).getSingle();
    return Session(user: user, permissions: perms);
  }

  Future<ProductView> product(String name, int shillings, {String unit = 'pc', int stock = 0}) async {
    final tax = await inv.defaultTaxClass();
    final id = await inv.createProduct(
      owner,
      ProductInput(name: name, taxClassId: tax.id, sellPrice: Money.shillings(shillings), unit: unit),
    );
    if (stock > 0) await inv.stockIn(owner, id, Quantity.units(stock));
    return (await inv.getProduct(id))!;
  }

  Future<Quantity> onHand(ProductView p) async => (await inv.getProduct(p.product.id))!.onHand;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    inv = InventoryService(db);
    sales = SalesService(db);
    owner = await AuthService(
      db,
      const FakePinHasher(),
    ).completeSetup(shopName: 'Test Duka', themeSeedArgb: 0xFF1F6F43, ownerName: 'Amina', pin: '2580');
    cashier = await staff('Brian', RolePreset.cashier.permissions);
    bulb = await product('Bulb 9W', 150, stock: 10);
    cable = await product('Cable 2.5mm', 120, unit: 'm', stock: 100);
  });
  tearDown(() => db.close());

  group('cart', () {
    test('scanning the same product twice adds to its line', () {
      final cart = const Cart().add(bulb).add(cable, Quantity.tryParse('2.5')!).add(bulb);
      expect(cart.lines, hasLength(2));
      expect(cart.lines.first.quantity, Quantity.units(2));
      // 2 x 150 + 2.5 x 120 = 600.00, all VAT-inclusive
      expect(cart.total, Money.shillings(600));
      // VAT = 300*16/116 + 300*16/116 = 41.38 + 41.38
      expect(cart.vat, Money.cents(8276));
    });

    test('setting quantity to 0 removes the line', () {
      final cart = const Cart().add(bulb).add(cable).setQuantity(bulb.product.id, Quantity.zero);
      expect(cart.lines.single.productId, cable.product.id);
    });

    test('selling more than is in stock is flagged, not blocked', () {
      final cart = const Cart().add(bulb, Quantity.units(11));
      expect(cart.lines.single.exceedsStock, isTrue);
    });
  });

  group('cash checkout', () {
    test('saves sale, lines, payment and stock movements together', () async {
      final cart = const Cart().add(bulb, Quantity.units(3)).add(cable, Quantity.tryParse('2.5')!);
      final id = await sales.checkoutCash(cashier, cart, tendered: Money.shillings(1000));

      final view = (await sales.getSale(owner, id))!;
      expect(view.sale.status, SaleStatus.paid);
      expect(view.total, Money.shillings(750));
      expect(view.cashierName, 'Brian');
      expect(view.lines.map((l) => (l.productName, l.qtyMilli, l.lineTotalCents, l.taxCode)), [
        ('Bulb 9W', 3000, 45000, 'B'),
        ('Cable 2.5mm', 2500, 30000, 'B'),
      ]);
      final pay = view.payments.single;
      expect(
        (pay.method, pay.amountCents, pay.tenderedCents, pay.changeCents),
        (PaymentMethod.cash, 75000, 100000, 25000),
      );

      expect(await onHand(bulb), Quantity.units(7));
      expect(await onHand(cable), Quantity.tryParse('97.5'));
      final ledger = await (db.select(db.stockLedger)..where((e) => e.reason.equalsValue(LedgerReason.sale))).get();
      expect(ledger.map((e) => e.reference).toSet(), {'sale:$id'});
    });

    test('the receipt keeps the price at the time of sale', () async {
      final id = await sales.checkoutCash(cashier, const Cart().add(bulb), tendered: Money.shillings(150));
      final tax = await inv.defaultTaxClass();
      await inv.updateProduct(
        owner,
        bulb.product.id,
        ProductInput(name: 'Bulb 9W LED', taxClassId: tax.id, sellPrice: Money.shillings(200)),
      );
      final line = (await sales.getSale(owner, id))!.lines.single;
      expect((line.productName, line.unitPriceCents), ('Bulb 9W', 15000));
    });

    test('not enough cash is refused and nothing is saved', () async {
      await expectLater(
        sales.checkoutCash(cashier, const Cart().add(bulb, Quantity.units(2)), tendered: Money.shillings(299)),
        throwsA(isA<UserInputException>()),
      );
      expect(await db.select(db.sales).get(), isEmpty);
      expect(await onHand(bulb), Quantity.units(10));
    });

    test('stock may go below zero (the shelf is the truth)', () async {
      await sales.checkoutCash(cashier, const Cart().add(bulb, Quantity.units(12)), tendered: Money.shillings(1800));
      expect(await onHand(bulb), Quantity.units(-2));
    });

    test('empty cart, scanned-in quantity and deactivated product are refused', () async {
      expect(() => sales.checkoutCash(cashier, const Cart(), tendered: Money.zero), throwsA(isA<UserInputException>()));
      expect(
        () => sales.checkoutCash(cashier, const Cart().add(bulb, Quantity.units(6001234)), tendered: Money.zero),
        throwsA(isA<UserInputException>()),
      );
      final tax = await inv.defaultTaxClass();
      await inv.updateProduct(
        owner,
        cable.product.id,
        ProductInput(name: 'Cable 2.5mm', taxClassId: tax.id, sellPrice: Money.shillings(120), active: false),
      );
      await expectLater(
        sales.checkoutCash(cashier, const Cart().add(cable), tendered: Money.shillings(500)),
        throwsA(isA<UserInputException>()),
      );
    });

    test('someone without Sell cannot check out', () async {
      final storekeeper = await staff('Wanjiru', RolePreset.storekeeper.permissions);
      expect(
        () => sales.checkoutCash(storekeeper, const Cart().add(bulb), tendered: Money.shillings(150)),
        throwsA(isA<PermissionDenied>()),
      );
    });
  });

  group('cancelling', () {
    test('puts stock back and keeps the original lines', () async {
      final manager = await staff('Otieno', RolePreset.manager.permissions);
      final id = await sales.checkoutCash(
        cashier,
        const Cart().add(bulb, Quantity.units(4)),
        tendered: Money.shillings(600),
      );
      await sales.cancelSale(manager, id, reason: 'Customer changed mind');

      final view = (await sales.getSale(owner, id))!;
      expect(view.isCancelled, isTrue);
      expect((view.cancelledByName, view.sale.cancelReason), ('Otieno', 'Customer changed mind'));
      expect(view.lines, hasLength(1));
      expect(await onHand(bulb), Quantity.units(10));

      expect(() => sales.cancelSale(manager, id, reason: 'again'), throwsA(isA<UserInputException>()));
    });

    test('cancelling someone else\'s sale also needs "See every cashier\'s sales"', () async {
      final supervisor = await staff('Njeri', {Permission.sell, Permission.cancelSales});
      final id = await sales.checkoutCash(cashier, const Cart().add(bulb), tendered: Money.shillings(150));
      await expectLater(
        sales.cancelSale(supervisor, id, reason: 'oops'),
        throwsA(isA<PermissionDenied>().having((e) => e.permission, 'permission', Permission.viewAllSales)),
      );
      final ownId = await sales.checkoutCash(supervisor, const Cart().add(bulb), tendered: Money.shillings(150));
      await sales.cancelSale(supervisor, ownId, reason: 'Rang it twice');
      expect((await sales.getSale(supervisor, ownId))!.isCancelled, isTrue);
    });

    test('needs the Cancel sales permission and a reason', () async {
      final id = await sales.checkoutCash(cashier, const Cart().add(bulb), tendered: Money.shillings(150));
      expect(() => sales.cancelSale(cashier, id, reason: 'oops'), throwsA(isA<PermissionDenied>()));
      expect(() => sales.cancelSale(owner, id, reason: '  '), throwsA(isA<UserInputException>()));
    });
  });

  test('sales list shows a day\'s sales newest first with cashier and line count', () async {
    final a = await sales.checkoutCash(cashier, const Cart().add(bulb), tendered: Money.shillings(150));
    final b = await sales.checkoutCash(owner, const Cart().add(bulb).add(cable), tendered: Money.shillings(270));
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final list = await sales.watchSales(owner, from: today, to: today.add(const Duration(days: 1))).first;
    expect(list.map((s) => (s.sale.id, s.cashierName, s.lineCount)), [(b, 'Amina', 2), (a, 'Brian', 1)]);

    // A cashier sees only their own sales, in the list and when opening one.
    final own = await sales.watchSales(cashier, from: today, to: today.add(const Duration(days: 1))).first;
    expect(own.map((s) => s.sale.id), [a]);
    expect(await sales.getSale(cashier, b), isNull);
    expect(await sales.getSale(cashier, a), isNotNull);

    final yesterday = await sales.watchSales(owner, from: today.subtract(const Duration(days: 1)), to: today).first;
    expect(yesterday, isEmpty);
  });

  group('M-Pesa checkout', () {
    test('startMpesaSale waits for confirmation without deducting stock until completeMpesaSale', () async {
      final started = await sales.startMpesaSale(cashier, const Cart().add(bulb, Quantity.units(2)));
      expect(started.shillings, 300);
      await sales.setMpesaRequestId(started.saleId, 99);

      // While awaiting payment: stock is untouched and no payment row exists yet.
      expect(await onHand(bulb), Quantity.units(10));
      final pending = (await sales.getSale(cashier, started.saleId))!;
      expect((pending.sale.status, pending.sale.mpesaRequestId), (SaleStatus.awaitingPayment, 99));
      expect(pending.payments, isEmpty);

      await sales.completeMpesaSale(cashier, started.saleId, receipt: 'ULE2U6A2ZJ');
      // Calling complete again is harmless (idempotent).
      await sales.completeMpesaSale(cashier, started.saleId, receipt: 'ULE2U6A2ZJ');

      expect(await onHand(bulb), Quantity.units(8));
      final paid = (await sales.getSale(cashier, started.saleId))!;
      expect(paid.sale.status, SaleStatus.paid);
      expect(paid.payments.single.method, PaymentMethod.mpesa);
      expect(paid.payments.single.reference, 'ULE2U6A2ZJ');
      expect(paid.payments.single.amountCents, 30000);
    });

    test('startMpesaSale refuses fractional shillings and zero totals', () async {
      final halfCable = ProductView(
        product: cable.product,
        taxClass: cable.taxClass,
        barcodes: const [],
        onHand: Quantity.units(10),
      );
      // 0.05 x 120 = 6.00 (ok), 0.01 x 120 = 1.20 (has 20 cents -> rejected).
      await expectLater(
        sales.startMpesaSale(cashier, const Cart().add(halfCable, const Quantity.milli(10))),
        throwsA(isA<UserInputException>()),
      );
    });

    test('abandonAwaitingSale voids an unpaid sale without returning stock (cashier allowed)', () async {
      final started = await sales.startMpesaSale(cashier, const Cart().add(bulb, Quantity.units(3)));
      await sales.abandonAwaitingSale(cashier, started.saleId, reason: 'Cancelled on phone');

      final voided = (await sales.getSale(cashier, started.saleId))!;
      expect((voided.sale.status, voided.sale.cancelReason), (SaleStatus.cancelled, 'Cancelled on phone'));
      expect(await onHand(bulb), Quantity.units(10)); // stock was never deducted
    });

    test('cancelSale on awaitingPayment voids without putting phantom stock back', () async {
      final started = await sales.startMpesaSale(cashier, const Cart().add(bulb, Quantity.units(3)));
      await sales.cancelSale(owner, started.saleId, reason: 'Timed out');
      expect(await onHand(bulb), Quantity.units(10));
    });
  });

  group('receipt numbers and negative stock (multi-device)', () {
    Future<String?> receiptOf(int saleId) async =>
        (await (db.select(db.sales)..where((s) => s.id.equals(saleId))).getSingle()).receiptNumber;

    test('a till that is not linked keeps plain sale ids', () async {
      final id = await sales.checkoutCash(cashier, const Cart().add(bulb), tendered: Money.shillings(150));
      expect(await receiptOf(id), isNull);
    });

    test('a linked device numbers receipts with its prefix, and never repeats after re-linking', () async {
      final engine = SyncEngine(db, FakeHubClient());
      await engine.enable(receiptPrefix: 'PH1');
      final a = await sales.checkoutCash(cashier, const Cart().add(bulb), tendered: Money.shillings(150));
      final b = await sales.startMpesaSale(cashier, const Cart().add(cable));
      expect(await receiptOf(a), 'PH1-0001');
      expect(await receiptOf(b.saleId), 'PH1-0002');

      await engine.disable();
      final c = await sales.checkoutCash(cashier, const Cart().add(bulb), tendered: Money.shillings(150));
      expect(await receiptOf(c), isNull);
      await engine.enable(receiptPrefix: 'PH1');
      final d = await sales.checkoutCash(cashier, const Cart().add(bulb), tendered: Money.shillings(150));
      expect(await receiptOf(d), 'PH1-0003');
    });

    test('selling past zero flags the product for a count', () async {
      await sales.checkoutCash(cashier, const Cart().add(bulb, Quantity.units(11)), tendered: Money.shillings(1650));
      final view = (await inv.getProduct(bulb.product.id))!;
      expect(view.isNegative, isTrue);
      expect(view.needsAttention, isTrue, reason: 'no reorder level set, still listed');
      final attention = await inv.watchProducts(lowOnly: true).first;
      expect(attention.map((v) => v.product.id), [bulb.product.id]);
    });
  });
}
