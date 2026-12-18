import 'dart:math';

import 'package:drift/drift.dart';

import '../auth/auth_service.dart';
import '../auth/permission.dart';
import '../auth/session.dart';
import '../core/errors.dart';
import '../core/money.dart';
import '../core/quantity.dart';
import '../data/database.dart';
import '../inventory/inventory_service.dart';
import '../sales/sales_service.dart';

/// Fills a database with made-up products, two cashiers and several weeks of
/// sales, so the Reports dashboard has something to show while developing.
///
/// DEBUG BUILDS ONLY (the button is hidden in release builds). Everything goes
/// through the real services, so stock, VAT and payments add up exactly like
/// real sales. It cannot be undone (sales and the stock ledger are append-only),
/// so only use it on a test database.
class DemoData {
  DemoData(this._db, this._staff);
  final AppDatabase _db;
  final StaffService _staff;

  /// Every demo product name starts with this; it also detects a second load.
  static const prefix = 'Demo: ';

  /// Demo cashiers (PINs are for the test till only).
  static const cashiers = [('Demo Wanjiku', '4826'), ('Demo Otieno', '7319')];

  // name, unit, sell price (whole KES), cost (KES), reorder level, starting stock
  static const _products = [
    ('Maize flour 2kg', 'pc', 210, 180, 20, 700),
    ('Sugar 1kg', 'pc', 180, 155, 20, 600),
    ('Cooking oil 1L', 'pc', 340, 290, 10, 400),
    ('Milk 500ml', 'pc', 65, 52, 30, 900),
    ('Bread 400g', 'pc', 70, 58, 15, 700),
    ('Rice 1kg', 'pc', 190, 160, 10, 400),
    ('Soap bar', 'pc', 120, 95, 10, 300),
    ('Tea leaves 250g', 'pc', 150, 120, 8, 250),
    ('Eggs (tray)', 'pc', 450, 390, 5, 160),
    ('Airtime 100', 'pc', 100, 95, 0, 500),
    ('Sukuma wiki', 'kg', 80, 50, 5, 120),
    ('Matches (box)', 'pc', 15, 10, 20, 60),
  ];

  /// Products and their opening stock only: enough to try the products screens and
  /// the stock levels, with no sales and no staff. Returns how many products were added.
  /// Throws if demo data is already loaded.
  Future<int> loadProducts(Session owner) async {
    if (!owner.can(Permission.manageUsers)) throw const PermissionDenied(Permission.manageUsers);
    await _guardNotLoaded();

    final inventory = InventoryService(_db);
    return _db.transaction(() async {
      await _addProducts(owner, inventory);
      return _products.length;
    });
  }

  /// Loads [days] days of sales ending at [now] (today only up to the current time):
  /// the demo products with stock, two demo cashiers, and that history behind them,
  /// so the reports have something to show. Returns how many sales were made.
  /// Throws if demo data is already loaded.
  Future<int> load(Session owner, {DateTime? now, int days = 45, int seed = 7}) async {
    if (!owner.can(Permission.manageUsers)) throw const PermissionDenied(Permission.manageUsers);
    await _guardNotLoaded();

    final end = now ?? DateTime.now();
    final rnd = Random(seed);
    var clock = end;
    final sales = SalesService(_db, clock: () => clock);
    final inventory = InventoryService(_db);

    // One transaction: much faster, and a failure leaves nothing half-loaded.
    return _db.transaction(() async {
      final views = await _addProducts(owner, inventory);

      final sellers = <Session>[owner];
      for (final (name, pin) in cashiers) {
        final id = await _staff.addStaff(owner, name: name, pin: pin, permissions: RolePreset.cashier.permissions);
        final user = await (_db.select(_db.users)..where((u) => u.id.equals(id))).getSingle();
        sellers.add(Session(user: user, permissions: RolePreset.cashier.permissions));
      }

      // Busy mornings, lunch and evenings; weekends busier; slowly growing trade.
      const hourWeights = [0, 0, 0, 0, 0, 0, 1, 3, 5, 4, 3, 3, 5, 6, 4, 3, 4, 6, 8, 7, 4, 2, 0, 0];
      final hours = [
        for (var h = 0; h < 24; h++)
          for (var i = 0; i < hourWeights[h]; i++) h,
      ];
      var count = 0;
      for (var d = days - 1; d >= 0; d--) {
        final day = DateTime(end.year, end.month, end.day - d);
        final weekend = day.weekday >= DateTime.saturday;
        final growth = 1 + (days - d) / days * 0.4;
        final perDay = ((12 + rnd.nextInt(10)) * (weekend ? 1.5 : 1) * growth).round();
        for (var i = 0; i < perDay; i++) {
          final at = DateTime(day.year, day.month, day.day, hours[rnd.nextInt(hours.length)], rnd.nextInt(60));
          if (at.isAfter(end)) continue;
          clock = at;

          var cart = const Cart();
          final lines = 1 + rnd.nextInt(4);
          for (var l = 0; l < lines; l++) {
            // Cheap staples sell more often than eggs or oil.
            final p = views[min(rnd.nextInt(views.length), rnd.nextInt(views.length))];
            cart = cart.add(p, Quantity.units(1 + (rnd.nextDouble() < 0.25 ? rnd.nextInt(3) : 0)));
          }
          // Mostly the cashiers; the owner covers now and then.
          final seller = sellers[rnd.nextDouble() < 0.15 ? 0 : 1 + rnd.nextInt(sellers.length - 1)];

          final int saleId;
          if (rnd.nextDouble() < 0.55) {
            saleId = (await sales.startMpesaSale(seller, cart)).saleId;
            await sales.completeMpesaSale(seller, saleId, receipt: 'DEMO${saleId.toString().padLeft(6, '0')}');
          } else {
            final total = cart.total;
            final tendered = Money.shillings(((total.cents / 100) / 50).ceil() * 50);
            saleId = await sales.checkoutCash(seller, cart, tendered: tendered);
          }
          if (rnd.nextDouble() < 0.03) {
            clock = at.add(const Duration(minutes: 2));
            await sales.cancelSale(owner, saleId, reason: 'Demo: customer changed their mind');
          }
          count++;
        }
      }
      return count;
    });
  }

  /// Throws if the demo products are already there. Both loads add them, so neither
  /// can run twice (stock and sales are append-only and cannot be taken back).
  Future<void> _guardNotLoaded() async {
    final already = await (_db.select(_db.products)..where((p) => p.name.like('$prefix%'))).get();
    if (already.isNotEmpty) throw const UserInputException('Demo data is already loaded.');
  }

  /// Adds the demo products and their opening stock. Returns them as [ProductView]s.
  Future<List<ProductView>> _addProducts(Session owner, InventoryService inventory) async {
    final tax = await inventory.defaultTaxClass();
    final views = <ProductView>[];
    for (final (name, unit, price, cost, reorder, stock) in _products) {
      final id = await inventory.createProduct(
        owner,
        ProductInput(
          name: '$prefix$name',
          taxClassId: tax.id,
          unit: unit,
          sellPrice: Money.shillings(price),
          costPrice: Money.shillings(cost),
          reorderLevel: Quantity.units(reorder),
        ),
      );
      await inventory.stockIn(owner, id, Quantity.units(stock), unitCost: Money.shillings(cost), note: 'Demo data');
      views.add((await inventory.getProduct(id))!);
    }
    return views;
  }
}
