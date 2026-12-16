import 'package:drift/drift.dart';

import '../auth/permission.dart';
import '../auth/session.dart';
import '../core/errors.dart';
import '../core/money.dart';
import '../core/quantity.dart';
import '../core/tax.dart';
import '../data/database.dart';
import '../inventory/inventory_service.dart';
import '../sync/sync_engine.dart' show SyncKeys;

/// One product line in the cart the cashier is building.
///
/// Dart idea: immutable value class. Changing the quantity makes a NEW line
/// (`copyWith`), the same way you'd treat a Java record or Python frozen dataclass.
class CartLine {
  const CartLine({required this.product, required this.quantity});

  final ProductView product;
  final Quantity quantity;

  int get productId => product.product.id;
  Money get unitPrice => product.sellPrice;

  /// VAT-inclusive line total, rounded to the cent.
  Money get total => unitPrice.timesQuantity(quantity);
  Money get vat => vatInInclusive(total, product.taxClass.rateBp);

  /// True when this sale would take stock below zero. Allowed (the shelf is the
  /// truth, the count may be wrong), but the cart shows a warning.
  bool get exceedsStock => quantity > product.onHand;

  CartLine copyWith({Quantity? quantity}) => CartLine(product: product, quantity: quantity ?? this.quantity);
}

/// The cart: an ordered list of lines, one per product.
class Cart {
  const Cart([this.lines = const []]);

  final List<CartLine> lines;

  bool get isEmpty => lines.isEmpty;
  Money get total => lines.fold(Money.zero, (sum, l) => sum + l.total);
  Money get vat => lines.fold(Money.zero, (sum, l) => sum + l.vat);
  Quantity get itemCount => lines.fold(Quantity.zero, (sum, l) => sum + l.quantity);

  /// Scanning the same product again adds to its line instead of a new line.
  Cart add(ProductView product, [Quantity quantity = const Quantity.units(1)]) {
    final i = lines.indexWhere((l) => l.productId == product.product.id);
    if (i < 0) return Cart([...lines, CartLine(product: product, quantity: quantity)]);
    final updated = [...lines];
    updated[i] = lines[i].copyWith(quantity: lines[i].quantity + quantity);
    return Cart(updated);
  }

  /// Sets the quantity of one line; 0 or less removes it.
  Cart setQuantity(int productId, Quantity quantity) {
    if (!quantity.isPositive) return remove(productId);
    return Cart([for (final l in lines) l.productId == productId ? l.copyWith(quantity: quantity) : l]);
  }

  Cart remove(int productId) => Cart([
    for (final l in lines)
      if (l.productId != productId) l,
  ]);
}

/// A finished sale as lists and receipts show it.
class SaleView {
  const SaleView({
    required this.sale,
    required this.cashierName,
    required this.lines,
    required this.payments,
    this.cancelledByName,
  });

  final Sale sale;
  final String cashierName;
  final String? cancelledByName;
  final List<SaleLine> lines;
  final List<Payment> payments;

  Money get total => Money.cents(sale.totalCents);
  Money get vat => Money.cents(sale.vatCents);
  bool get isCancelled => sale.status == SaleStatus.cancelled;
}

/// Short summary row for the sales list.
typedef SaleSummary = ({Sale sale, String cashierName, int lineCount});

/// Checkout, cash payment, sales history and cancelling.
///
/// Everything that moves money or stock happens inside ONE database transaction:
/// either the sale, its lines, its payment and its stock movements are all saved,
/// or none are (a power cut mid-sale leaves no half sale).
class SalesService {
  /// [clock] is only replaced by the demo-data loader (to date sales in the past).
  SalesService(this._db, {DateTime Function()? clock}) : _now = clock ?? DateTime.now;
  final DateTime Function() _now;
  final AppDatabase _db;

  /// Largest quantity on one line; catches a barcode scanned into a quantity box.
  static const Quantity maxLineQuantity = InventoryService.maxMovement;

  /// Biggest single M-Pesa payment allowed by the Hub (whole shillings).
  static const int maxMpesaShillings = 250000;

  void _require(Session actor, Permission p) {
    if (!actor.can(p)) throw PermissionDenied(p);
  }

  void _validateCart(Session actor, Cart cart) {
    _require(actor, Permission.sell);
    if (cart.isEmpty) throw const UserInputException('The cart is empty.');
    for (final line in cart.lines) {
      if (!line.quantity.isPositive) throw const UserInputException('Every quantity must be more than 0.');
      if (line.quantity > maxLineQuantity) {
        throw UserInputException('${line.quantity.format()} of ${line.product.product.name} looks wrong.');
      }
    }
  }

  Future<(List<(Product, TaxClass, Quantity, Money, Money)>, Money, Money)> _priceCart(Cart cart) async {
    final priced = <(Product, TaxClass, Quantity, Money, Money)>[];
    var total = Money.zero;
    var vat = Money.zero;
    for (final line in cart.lines) {
      final (product, tax) = await _sellable(line.productId);
      final lineTotal = Money.cents(product.sellPriceCents).timesQuantity(line.quantity);
      final lineVat = vatInInclusive(lineTotal, tax.rateBp);
      priced.add((product, tax, line.quantity, lineTotal, lineVat));
      total += lineTotal;
      vat += lineVat;
    }
    return (priced, total, vat);
  }

  Future<void> _insertSaleLines(int saleId, List<(Product, TaxClass, Quantity, Money, Money)> priced) async {
    for (final (product, tax, qty, lineTotal, lineVat) in priced) {
      await _db
          .into(_db.saleLines)
          .insert(
            SaleLinesCompanion.insert(
              saleId: saleId,
              productId: product.id,
              productName: product.name,
              unit: product.unit,
              qtyMilli: qty.milli,
              unitPriceCents: product.sellPriceCents,
              taxCode: tax.code,
              taxRateBp: tax.rateBp,
              lineTotalCents: lineTotal.cents,
              vatCents: lineVat.cents,
              unitCostCents: Value(product.costPriceCents),
            ),
          );
    }
  }

  Future<void> _deductStock(int saleId, int userId, List<(int productId, int qtyMilli)> lines) async {
    for (final (productId, qtyMilli) in lines) {
      await _db
          .into(_db.stockLedger)
          .insert(
            StockLedgerCompanion.insert(
              productId: productId,
              qtyDeltaMilli: -qtyMilli,
              reason: LedgerReason.sale,
              reference: Value(saleReference(saleId)),
              userId: Value(userId),
            ),
          );
    }
  }

  /// Records a paid cash sale and returns its id.
  ///
  /// Prices, names and tax are read again from the database at this moment and
  /// copied onto the sale lines, so the receipt never changes later.
  /// [tendered] is what the customer handed over; it must cover the total.
  Future<int> checkoutCash(Session actor, Cart cart, {required Money tendered}) async {
    _validateCart(actor, cart);

    return _db.transaction(() async {
      final (priced, total, vat) = await _priceCart(cart);
      if (tendered < total) {
        throw UserInputException('Cash received (${tendered.format()}) is less than the total (${total.format()}).');
      }

      final now = _now();
      final saleId = await _db
          .into(_db.sales)
          .insert(
            SalesCompanion.insert(
              receiptNumber: Value(await _nextReceiptNumber()),
              status: SaleStatus.paid,
              userId: actor.user.id,
              totalCents: total.cents,
              vatCents: vat.cents,
              createdAt: Value(now),
              paidAt: Value(now),
            ),
          );
      await _insertSaleLines(saleId, priced);
      await _deductStock(saleId, actor.user.id, [for (final (p, _, qty, _, _) in priced) (p.id, qty.milli)]);

      // A zero total (free items only) records no payment: amounts must be > 0.
      if (total.cents > 0) {
        await _db
            .into(_db.payments)
            .insert(
              PaymentsCompanion.insert(
                saleId: saleId,
                method: PaymentMethod.cash,
                amountCents: total.cents,
                tenderedCents: Value(tendered.cents),
                changeCents: Value((tendered - total).cents),
              ),
            );
      }
      return saleId;
    });
  }

  /// Linked devices number receipts per device, "TILL1-0042" or "PH1-0007" (prefix from
  /// the Hub, so two devices never print the same number). A till that isn't linked
  /// returns null and keeps showing the sale id. Call inside the sale's transaction.
  Future<String?> _nextReceiptNumber() async {
    Future<String?> read(String key) async =>
        (await (_db.select(_db.syncState)..where((s) => s.key.equals(key))).getSingleOrNull())?.value;
    final prefix = await read(SyncKeys.receiptPrefix);
    if (prefix == null) return null;
    final key = SyncKeys.receiptCounter(prefix);
    final n = (int.tryParse(await read(key) ?? '') ?? 0) + 1;
    await _db.into(_db.syncState).insertOnConflictUpdate(SyncStateCompanion.insert(key: key, value: '$n'));
    return '$prefix-${n.toString().padLeft(4, '0')}';
  }

  /// Creates an unpaid sale (`awaitingPayment`) before sending an M-Pesa prompt.
  /// Stock is NOT deducted until [completeMpesaSale] confirms payment.
  Future<({int saleId, int shillings})> startMpesaSale(Session actor, Cart cart) async {
    _validateCart(actor, cart);

    return _db.transaction(() async {
      final (priced, total, vat) = await _priceCart(cart);
      if (total.cents <= 0) {
        throw const UserInputException('M-Pesa payment requires a total above KES 0.');
      }
      if (!total.isWholeShillings) {
        throw const UserInputException('M-Pesa only accepts whole shillings (no cents).');
      }
      final shillings = total.cents ~/ 100;
      if (shillings > maxMpesaShillings) {
        throw const UserInputException('M-Pesa amount cannot exceed KES 250,000.');
      }

      final saleId = await _db
          .into(_db.sales)
          .insert(
            SalesCompanion.insert(
              receiptNumber: Value(await _nextReceiptNumber()),
              status: SaleStatus.awaitingPayment,
              userId: actor.user.id,
              totalCents: total.cents,
              vatCents: vat.cents,
              createdAt: Value(_now()),
            ),
          );
      await _insertSaleLines(saleId, priced);
      return (saleId: saleId, shillings: shillings);
    });
  }

  /// Stores the Hub's STK request id on an awaiting-payment sale so status can
  /// be checked later even if the dialog closes.
  Future<void> setMpesaRequestId(int saleId, int requestId) async {
    await (_db.update(_db.sales)..where((s) => s.id.equals(saleId) & s.status.equalsValue(SaleStatus.awaitingPayment)))
        .write(SalesCompanion(mpesaRequestId: Value(requestId)));
  }

  /// Settles an awaiting-payment sale after M-Pesa confirms payment: marks paid,
  /// records the M-Pesa payment (with receipt code) and deducts stock.
  Future<void> completeMpesaSale(Session actor, int saleId, {String? receipt}) async {
    _require(actor, Permission.sell);
    final cleanReceipt = receipt?.trim();
    final ref = (cleanReceipt == null || cleanReceipt.isEmpty)
        ? null
        : (cleanReceipt.length > 40 ? cleanReceipt.substring(0, 40) : cleanReceipt);

    await _db.transaction(() async {
      final sale = await (_db.select(_db.sales)..where((s) => s.id.equals(saleId))).getSingleOrNull();
      if (sale == null) throw const UserInputException('That sale no longer exists.');
      if (!canSee(actor, sale)) throw const PermissionDenied(Permission.viewAllSales);
      if (sale.status == SaleStatus.paid) return;
      if (sale.status == SaleStatus.cancelled) {
        throw const UserInputException('This sale was already cancelled.');
      }

      await (_db.update(_db.sales)..where((s) => s.id.equals(saleId))).write(
        SalesCompanion(status: const Value(SaleStatus.paid), paidAt: Value(_now())),
      );
      final lines = await (_db.select(_db.saleLines)..where((l) => l.saleId.equals(saleId))).get();
      await _deductStock(saleId, actor.user.id, [for (final l in lines) (l.productId, l.qtyMilli)]);
      if (sale.totalCents > 0) {
        await _db
            .into(_db.payments)
            .insert(
              PaymentsCompanion.insert(
                saleId: saleId,
                method: PaymentMethod.mpesa,
                amountCents: sale.totalCents,
                reference: Value(ref),
              ),
            );
      }
    });
  }

  /// Voids an unpaid `awaitingPayment` sale (e.g. customer cancelled M-Pesa prompt).
  /// Does not touch stock because stock was never deducted, and only needs [Permission.sell].
  Future<void> abandonAwaitingSale(Session actor, int saleId, {required String reason}) async {
    _require(actor, Permission.sell);
    final why = _cleanCancelReason(reason);
    await _db.transaction(() async {
      final sale = await (_db.select(_db.sales)..where((s) => s.id.equals(saleId))).getSingleOrNull();
      if (sale == null || !canSee(actor, sale)) return;
      if (sale.status != SaleStatus.awaitingPayment) return;
      await (_db.update(_db.sales)..where((s) => s.id.equals(saleId))).write(
        SalesCompanion(
          status: const Value(SaleStatus.cancelled),
          cancelledAt: Value(_now()),
          cancelledBy: Value(actor.user.id),
          cancelReason: Value(why),
        ),
      );
    });
  }

  static String _cleanCancelReason(String reason) {
    final why = reason.trim();
    if (why.isEmpty) throw const UserInputException('Say why the sale is being cancelled.');
    if (why.length > 200) throw const UserInputException('Reason is too long (max 200 characters).');
    return why;
  }

  /// Cancels a sale: marks it cancelled and puts the goods back into stock if it was paid.
  /// The original lines and payment stay untouched, so history shows both.
  Future<void> cancelSale(Session actor, int saleId, {required String reason}) async {
    _require(actor, Permission.cancelSales);
    final why = _cleanCancelReason(reason);

    await _db.transaction(() async {
      final sale = await (_db.select(_db.sales)..where((s) => s.id.equals(saleId))).getSingleOrNull();
      if (sale == null) throw const UserInputException('That sale no longer exists.');
      if (!canSee(actor, sale)) throw const PermissionDenied(Permission.viewAllSales);
      if (sale.status == SaleStatus.cancelled) throw const UserInputException('This sale is already cancelled.');
      final wasPaid = sale.status == SaleStatus.paid;

      await (_db.update(_db.sales)..where((s) => s.id.equals(saleId))).write(
        SalesCompanion(
          status: const Value(SaleStatus.cancelled),
          cancelledAt: Value(_now()),
          cancelledBy: Value(actor.user.id),
          cancelReason: Value(why),
        ),
      );
      if (wasPaid) {
        final lines = await (_db.select(_db.saleLines)..where((l) => l.saleId.equals(saleId))).get();
        for (final line in lines) {
          await _db
              .into(_db.stockLedger)
              .insert(
                StockLedgerCompanion.insert(
                  productId: line.productId,
                  qtyDeltaMilli: line.qtyMilli,
                  reason: LedgerReason.saleCancelled,
                  reference: Value(saleReference(saleId)),
                  note: Value(why),
                  userId: Value(actor.user.id),
                ),
              );
        }
      }
    });
  }

  /// Cashiers see only their own sales; [Permission.viewAllSales] (and the owner) see everyone's.
  static bool canSee(Session actor, Sale sale) => actor.can(Permission.viewAllSales) || sale.userId == actor.user.id;

  /// Sales made between [from] (inclusive) and [to] (exclusive), newest first,
  /// limited to the ones [actor] may see. Optionally filter by [userId] and [limit].
  Stream<List<SaleSummary>> watchSales(
    Session actor, {
    required DateTime from,
    required DateTime to,
    int? userId,
    int? limit,
  }) {
    final s = _db.sales;
    final lineCount = _db.saleLines.id.count();
    final ownOnly = actor.can(Permission.viewAllSales) ? const Constant(true) : s.userId.equals(actor.user.id);
    final byUser = userId == null ? const Constant(true) : s.userId.equals(userId);
    final query =
        _db.select(s).join([
            innerJoin(_db.users, _db.users.id.equalsExp(s.userId)),
            leftOuterJoin(_db.saleLines, _db.saleLines.saleId.equalsExp(s.id), useColumns: false),
          ])
          ..addColumns([lineCount])
          ..where(s.createdAt.isBiggerOrEqualValue(from) & s.createdAt.isSmallerThanValue(to) & ownOnly & byUser)
          ..groupBy([s.id])
          ..orderBy([OrderingTerm.desc(s.id)]);
    if (limit != null) query.limit(limit);
    return query.watch().map(
      (rows) => [
        for (final r in rows)
          (sale: r.readTable(s), cashierName: r.readTable(_db.users).name, lineCount: r.read(lineCount) ?? 0),
      ],
    );
  }

  /// One sale with its lines and payments, kept up to date (e.g. after cancelling).
  /// Null if it doesn't exist or [actor] may not see it.
  Stream<SaleView?> watchSale(Session actor, int saleId) {
    final query = _db.select(_db.sales)..where((s) => s.id.equals(saleId));
    return query.watchSingleOrNull().asyncMap((sale) async {
      if (sale == null || !canSee(actor, sale)) return null;
      final lines =
          await (_db.select(_db.saleLines)
                ..where((l) => l.saleId.equals(saleId))
                ..orderBy([(l) => OrderingTerm.asc(l.id)]))
              .get();
      final payments = await (_db.select(_db.payments)..where((p) => p.saleId.equals(saleId))).get();
      return SaleView(
        sale: sale,
        cashierName: await _userName(sale.userId) ?? '?',
        cancelledByName: sale.cancelledBy == null ? null : await _userName(sale.cancelledBy!),
        lines: lines,
        payments: payments,
      );
    });
  }

  Future<SaleView?> getSale(Session actor, int saleId) => watchSale(actor, saleId).first;

  /// Text written on stock-ledger lines so stock history links back to the sale.
  static String saleReference(int saleId) => 'sale:$saleId';

  Future<String?> _userName(int id) async =>
      (await (_db.select(_db.users)..where((u) => u.id.equals(id))).getSingleOrNull())?.name;

  Future<(Product, TaxClass)> _sellable(int productId) async {
    final row = await (_db.select(_db.products).join([
      innerJoin(_db.taxClasses, _db.taxClasses.id.equalsExp(_db.products.taxClassId)),
    ])..where(_db.products.id.equals(productId))).getSingleOrNull();
    if (row == null) throw const UserInputException('A product in the cart no longer exists.');
    final product = row.readTable(_db.products);
    if (!product.active) throw UserInputException('${product.name} is deactivated and cannot be sold.');
    return (product, row.readTable(_db.taxClasses));
  }
}
