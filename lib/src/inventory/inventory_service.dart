import 'package:drift/drift.dart';

import '../auth/permission.dart';
import '../auth/session.dart';
import '../core/errors.dart';
import '../core/money.dart';
import '../core/quantity.dart';
import '../data/database.dart';

/// Units offered in the product editor. Stored as text, so more can be added later.
const List<String> kUnits = ['pc', 'pair', 'set', 'pack', 'box', 'roll', 'm', 'kg', 'g', 'l', 'ml'];

/// Everything the product editor sends to the service.
///
/// Dart idea: a class with only `final` fields and a `const` constructor is the
/// Dart version of a Java record / Python frozen dataclass.
class ProductInput {
  const ProductInput({
    required this.name,
    required this.taxClassId,
    required this.sellPrice,
    this.sku,
    this.costPrice,
    this.unit = 'pc',
    this.reorderLevel = Quantity.zero,
    this.barcodes = const [],
    this.active = true,
    this.category,
  });

  /// Optional group name, e.g. "Lighting".
  final String? category;
  final String name;
  final String? sku;
  final int taxClassId;
  final Money sellPrice;
  final Money? costPrice;
  final String unit;
  final Quantity reorderLevel;
  final List<String> barcodes;
  final bool active;
}

/// A product as the screens show it: row + tax class + barcodes + stock on hand.
class ProductView {
  const ProductView({required this.product, required this.taxClass, required this.barcodes, required this.onHand});

  final Product product;
  final TaxClass taxClass;
  final List<String> barcodes;

  /// SUM of the stock ledger for this product.
  final Quantity onHand;

  Money get sellPrice => Money.cents(product.sellPriceCents);
  Money? get costPrice => product.costPriceCents == null ? null : Money.cents(product.costPriceCents!);
  Quantity get reorderLevel => Quantity.milli(product.reorderLevelMilli);

  /// Low stock = a reorder level is set and stock has fallen to it (or below).
  bool get isLow => reorderLevel.isPositive && onHand <= reorderLevel;

  /// Below zero: more was sold than recorded, e.g. two linked devices sold the last
  /// one before syncing. Someone should count it and adjust.
  bool get isNegative => onHand.isNegative;

  /// Shown in the low-stock lists and counts: low, or below zero.
  bool get needsAttention => isLow || isNegative;
}

/// Products, barcodes and the stock ledger.
///
/// Every write checks the actor's permission here, not only in the UI.
class InventoryService {
  InventoryService(this._db, {int? Function()? productLimit}) : _productLimit = productLimit ?? _noLimit;
  final AppDatabase _db;

  /// Active products the subscription allows (the trial's limit), or null for no limit.
  final int? Function() _productLimit;
  static int? _noLimit() => null;

  /// Throws [ProductLimitReached] when one more active product would go over the limit.
  Future<void> _checkProductRoom() async {
    final limit = _productLimit();
    if (limit == null) return;
    final count = _db.products.id.count();
    final active =
        await (_db.selectOnly(_db.products)
              ..addColumns([count])
              ..where(_db.products.active.equals(true)))
            .map((r) => r.read(count) ?? 0)
            .getSingle();
    if (active >= limit) throw ProductLimitReached(limit);
  }

  void _require(Session actor, Permission p) {
    if (!actor.can(p)) throw PermissionDenied(p);
  }

  // ---------------------------------------------------------------- reading

  Stream<List<TaxClass>> watchTaxClasses() =>
      (_db.select(_db.taxClasses)
            ..where((t) => t.active.equals(true))
            ..orderBy([(t) => OrderingTerm.asc(t.code)]))
          .watch();

  Future<TaxClass> defaultTaxClass() =>
      (_db.select(_db.taxClasses)..where((t) => t.code.equals(AppDatabase.defaultTaxCode))).getSingle();

  /// Every VAT rate, switched-off ones too (Shop settings list).
  Stream<List<TaxClass>> watchAllTaxClasses() =>
      (_db.select(_db.taxClasses)..orderBy([(t) => OrderingTerm.asc(t.code)])).watch();

  /// Adds a VAT rate ([id] null) or changes one. Past sales keep the rate they
  /// were sold at (sale lines store their own copy), so editing is safe.
  /// The default rate cannot be switched off.
  Future<void> saveTaxClass(
    Session actor, {
    int? id,
    required String code,
    required String name,
    required int rateBp,
    bool active = true,
  }) async {
    _require(actor, Permission.manageUsers);
    final c = code.trim().toUpperCase();
    final n = name.trim();
    if (c.isEmpty || c.length > 4) throw const UserInputException('The VAT code must be 1 to 4 letters or digits.');
    if (n.isEmpty || n.length > 60) throw const UserInputException('Give the VAT rate a name (up to 60 letters).');
    if (rateBp < 0 || rateBp > 10000) throw const UserInputException('The rate must be between 0% and 100%.');
    final clash = await (_db.select(_db.taxClasses)..where((t) => t.code.equals(c))).getSingleOrNull();
    if (clash != null && clash.id != id) throw UserInputException('VAT code "$c" is already used by ${clash.name}.');
    if (id == null) {
      await _db.into(_db.taxClasses).insert(TaxClassesCompanion.insert(code: c, name: n, rateBp: rateBp));
      return;
    }
    final old = await (_db.select(_db.taxClasses)..where((t) => t.id.equals(id))).getSingle();
    if (old.code == AppDatabase.defaultTaxCode && (!active || c != old.code)) {
      throw const UserInputException('The default VAT rate cannot be switched off or recoded.');
    }
    await (_db.update(_db.taxClasses)..where((t) => t.id.equals(id))).write(
      TaxClassesCompanion(code: Value(c), name: Value(n), rateBp: Value(rateBp), active: Value(active)),
    );
  }

  /// Products with stock on hand, sorted by name.
  ///
  /// [search] matches part of the name or SKU, or a whole barcode. It is passed to
  /// SQLite as a bound parameter (never pasted into the SQL text).
  Stream<List<ProductView>> watchProducts({String search = '', bool includeInactive = false, bool lowOnly = false}) {
    final (query, onHand) = _productQuery();
    final p = _db.products;
    if (!includeInactive) query.where(p.active.equals(true));
    final text = search.trim();
    if (text.isNotEmpty) {
      final barcodeMatch = _db.selectOnly(_db.productBarcodes)
        ..addColumns([_db.productBarcodes.id])
        ..where(_db.productBarcodes.productId.equalsExp(p.id) & _db.productBarcodes.barcode.equals(text));
      query.where(p.name.like('%$text%') | p.sku.like('%$text%') | existsQuery(barcodeMatch));
    }
    // Products and ledger are watched (any sale/stock-in re-emits); barcodes are
    // re-read on each emission. Barcode edits always also update the product row.
    return query.watch().asyncMap((rows) async {
      final list = await _toViews(rows, onHand);
      return lowOnly ? list.where((v) => v.needsAttention).toList() : list;
    });
  }

  /// One product (any status), kept up to date; null if it doesn't exist.
  Stream<ProductView?> watchProduct(int id) {
    final (query, onHand) = _productQuery();
    query.where(_db.products.id.equals(id));
    return query.watch().asyncMap((rows) async => (await _toViews(rows, onHand)).firstOrNull);
  }

  /// One product (any status), or null.
  Future<ProductView?> getProduct(int id) async {
    final (query, onHand) = _productQuery();
    query.where(_db.products.id.equals(id));
    final views = await _toViews(await query.get(), onHand);
    return views.firstOrNull;
  }

  /// products + tax class + SUM(ledger) per product. Shared by list and single reads.
  ///
  /// Dart idea: returning a *record* `(query, onHand)` is like returning a Python tuple;
  /// the caller unpacks it with `final (query, onHand) = ...`.
  (JoinedSelectStatement<HasResultSet, dynamic>, Expression<int>) _productQuery() {
    final p = _db.products;
    final onHand = _db.stockLedger.qtyDeltaMilli.sum();
    final query =
        _db.select(p).join([
            innerJoin(_db.taxClasses, _db.taxClasses.id.equalsExp(p.taxClassId)),
            // useColumns: false = join only to add up the ledger, don't return its rows.
            leftOuterJoin(_db.stockLedger, _db.stockLedger.productId.equalsExp(p.id), useColumns: false),
          ])
          ..addColumns([onHand])
          ..groupBy([p.id])
          ..orderBy([OrderingTerm.asc(p.name)]);
    return (query, onHand);
  }

  Future<List<ProductView>> _toViews(List<TypedResult> rows, Expression<int> onHand) async {
    final p = _db.products;
    final ids = [for (final r in rows) r.readTable(p).id];
    final codes =
        await (_db.select(_db.productBarcodes)
              ..where((b) => b.productId.isIn(ids))
              ..orderBy([(b) => OrderingTerm.asc(b.id)]))
            .get();
    return [
      for (final r in rows)
        ProductView(
          product: r.readTable(p),
          taxClass: r.readTable(_db.taxClasses),
          barcodes: [
            for (final c in codes)
              if (c.productId == r.readTable(p).id) c.barcode,
          ],
          onHand: Quantity.milli(r.read(onHand) ?? 0),
        ),
    ];
  }

  /// The active products sold most often in the last [days] days (by number of
  /// sales, not quantity), most popular first. Feeds the Sell screen's quick-pick
  /// tiles; re-emits as sales happen.
  Stream<List<ProductView>> watchBestSellers({int limit = 12, int days = 30, DateTime? now}) {
    final l = _db.stockLedger;
    final since = (now ?? DateTime.now()).subtract(Duration(days: days));
    final times = l.id.count();
    final ranked = _db.selectOnly(l)
      ..addColumns([l.productId, times])
      ..where(l.reason.equalsValue(LedgerReason.sale) & l.createdAt.isBiggerOrEqualValue(since))
      ..groupBy([l.productId])
      ..orderBy([OrderingTerm.desc(times), OrderingTerm.asc(l.productId)])
      // Extra rows in case some of the top sellers have since been deactivated.
      ..limit(limit * 2);
    return ranked.watch().asyncMap((rows) async {
      final ids = [for (final r in rows) r.read(l.productId)!];
      if (ids.isEmpty) return const <ProductView>[];
      final (query, onHand) = _productQuery();
      query.where(_db.products.id.isIn(ids) & _db.products.active.equals(true));
      final views = await _toViews(await query.get(), onHand);
      views.sort((a, b) => ids.indexOf(a.product.id).compareTo(ids.indexOf(b.product.id)));
      return views.take(limit).toList();
    });
  }

  /// The product a scanned barcode belongs to, or null if nobody has it.
  Future<ProductView?> findByBarcode(String barcode) async {
    final code = barcode.trim();
    if (code.isEmpty) return null;
    final row = await (_db.select(_db.productBarcodes)..where((b) => b.barcode.equals(code))).getSingleOrNull();
    return row == null ? null : getProduct(row.productId);
  }

  /// Ledger lines for one product, newest first, with the name of who did it.
  Stream<List<(LedgerEntry, String?)>> watchHistory(int productId, {int limit = 100}) {
    final query =
        _db.select(_db.stockLedger).join([leftOuterJoin(_db.users, _db.users.id.equalsExp(_db.stockLedger.userId))])
          ..where(_db.stockLedger.productId.equals(productId))
          ..orderBy([OrderingTerm.desc(_db.stockLedger.id)])
          ..limit(limit);
    return query.watch().map(
      (rows) => [for (final r in rows) (r.readTable(_db.stockLedger), r.readTableOrNull(_db.users)?.name)],
    );
  }

  /// The latest stock movements across all products, newest first (dashboard
  /// "stock in and out" card).
  Stream<List<(LedgerEntry, Product)>> watchRecentMovements({int limit = 6}) {
    final query =
        _db.select(_db.stockLedger).join([
            innerJoin(_db.products, _db.products.id.equalsExp(_db.stockLedger.productId)),
          ])
          ..orderBy([OrderingTerm.desc(_db.stockLedger.id)])
          ..limit(limit);
    return query.watch().map(
      (rows) => [for (final r in rows) (r.readTable(_db.stockLedger), r.readTable(_db.products))],
    );
  }

  // ---------------------------------------------------------------- products

  Future<int> createProduct(Session actor, ProductInput input) async {
    _require(actor, Permission.manageProducts);
    final clean = await _validate(input, productId: null);
    if (clean.active) await _checkProductRoom();
    return _db.transaction(() async {
      final id = await _db
          .into(_db.products)
          .insert(
            ProductsCompanion.insert(
              name: clean.name,
              sku: Value(clean.sku),
              taxClassId: clean.taxClassId,
              sellPriceCents: clean.sellPrice.cents,
              costPriceCents: Value(clean.costPrice?.cents),
              unit: Value(clean.unit),
              reorderLevelMilli: Value(clean.reorderLevel.milli),
              active: Value(clean.active),
              category: Value(clean.category),
            ),
          );
      await _writeBarcodes(id, clean.barcodes);
      return id;
    });
  }

  Future<void> updateProduct(Session actor, int productId, ProductInput input) async {
    _require(actor, Permission.manageProducts);
    final clean = await _validate(input, productId: productId);
    if (clean.active) {
      final was = await (_db.select(_db.products)..where((p) => p.id.equals(productId))).getSingleOrNull();
      if (was != null && !was.active) await _checkProductRoom(); // switching one back on
    }
    await _db.transaction(() async {
      await (_db.update(_db.products)..where((p) => p.id.equals(productId))).write(
        ProductsCompanion(
          name: Value(clean.name),
          sku: Value(clean.sku),
          taxClassId: Value(clean.taxClassId),
          sellPriceCents: Value(clean.sellPrice.cents),
          costPriceCents: Value(clean.costPrice?.cents),
          unit: Value(clean.unit),
          reorderLevelMilli: Value(clean.reorderLevel.milli),
          active: Value(clean.active),
          category: Value(clean.category),
          updatedAt: Value(DateTime.now()),
        ),
      );
      await (_db.delete(_db.productBarcodes)..where((b) => b.productId.equals(productId))).go();
      await _writeBarcodes(productId, clean.barcodes);
    });
  }

  /// Largest photo accepted (after the screen has shrunk it).
  static const maxPhotoBytes = 400 * 1024;

  /// Sets ([image] non-null) or removes a product's photo.
  Future<void> setPhoto(Session actor, int productId, Uint8List? image) async {
    _require(actor, Permission.manageProducts);
    if (image == null) {
      await (_db.delete(_db.productPhotos)..where((p) => p.productId.equals(productId))).go();
      return;
    }
    if (image.isEmpty || image.length > maxPhotoBytes) {
      throw const UserInputException('That photo is too large. Choose a smaller picture.');
    }
    await _db
        .into(_db.productPhotos)
        .insertOnConflictUpdate(
          ProductPhotosCompanion.insert(productId: Value(productId), image: image, updatedAt: Value(DateTime.now())),
        );
  }

  /// A product's photo, or null; re-emits when it changes.
  Stream<Uint8List?> watchPhoto(int productId) => (_db.select(
    _db.productPhotos,
  )..where((p) => p.productId.equals(productId))).watchSingleOrNull().map((row) => row?.image);

  /// Category names in use (active products), A-Z, for the filter chips and the editor.
  Stream<List<String>> watchCategories() {
    final p = _db.products;
    final query = _db.selectOnly(p, distinct: true)
      ..addColumns([p.category])
      ..where(p.category.isNotNull() & p.active.equals(true))
      ..orderBy([OrderingTerm.asc(p.category)]);
    return query.watch().map((rows) => [for (final r in rows) r.read(p.category)!]);
  }

  Future<void> _writeBarcodes(int productId, List<String> codes) => _db.batch((b) {
    b.insertAll(_db.productBarcodes, [
      for (final c in codes) ProductBarcodesCompanion.insert(productId: productId, barcode: c),
    ]);
  });

  /// Trims everything and turns database rules into friendly messages BEFORE writing,
  /// so the user sees "Barcode 123 is already on Cable 2.5mm" instead of a SQL error.
  Future<ProductInput> _validate(ProductInput input, {required int? productId}) async {
    final name = input.name.trim();
    if (name.isEmpty) throw const UserInputException('Enter the product name.');
    if (name.length > 120) throw const UserInputException('The name is too long (max 120 characters).');

    final sku = input.sku?.trim();
    final cleanSku = (sku == null || sku.isEmpty) ? null : sku;
    if (cleanSku != null) {
      if (cleanSku.length > 40) throw const UserInputException('The code is too long (max 40 characters).');
      final clash =
          await (_db.select(_db.products)..where(
                (p) =>
                    p.sku.equals(cleanSku) & (productId == null ? const Constant(true) : p.id.equals(productId).not()),
              ))
              .getSingleOrNull();
      if (clash != null) throw UserInputException('Code "$cleanSku" is already used by ${clash.name}.');
    }

    if (input.sellPrice.isNegative) throw const UserInputException('The selling price cannot be negative.');
    if (input.costPrice?.isNegative ?? false) throw const UserInputException('The buying price cannot be negative.');
    if (input.reorderLevel.isNegative) throw const UserInputException('The low-stock level cannot be negative.');

    final unit = input.unit.trim();
    if (unit.isEmpty || unit.length > 12) throw const UserInputException('Choose a unit.');

    final tax = await (_db.select(_db.taxClasses)..where((t) => t.id.equals(input.taxClassId))).getSingleOrNull();
    if (tax == null || !tax.active) throw const UserInputException('Choose a tax class.');

    final codes = <String>[];
    for (final raw in input.barcodes) {
      final c = raw.trim();
      if (c.isEmpty || codes.contains(c)) continue;
      if (c.length > 64) throw UserInputException('Barcode "$c" is too long.');
      codes.add(c);
    }
    if (codes.isNotEmpty) {
      final clashes =
          await (_db.select(_db.productBarcodes).join([
                innerJoin(_db.products, _db.products.id.equalsExp(_db.productBarcodes.productId)),
              ])..where(
                _db.productBarcodes.barcode.isIn(codes) &
                    (productId == null ? const Constant(true) : _db.productBarcodes.productId.equals(productId).not()),
              ))
              .get();
      if (clashes.isNotEmpty) {
        final r = clashes.first;
        throw UserInputException(
          'Barcode ${r.readTable(_db.productBarcodes).barcode} is already on ${r.readTable(_db.products).name}.',
        );
      }
    }

    final category = input.category?.trim();
    final cleanCategory = (category == null || category.isEmpty) ? null : category;
    if (cleanCategory != null && cleanCategory.length > 40) {
      throw const UserInputException('The category is too long (max 40 characters).');
    }

    return ProductInput(
      category: cleanCategory,
      name: name,
      sku: cleanSku,
      taxClassId: input.taxClassId,
      sellPrice: input.sellPrice,
      costPrice: input.costPrice,
      unit: unit,
      reorderLevel: input.reorderLevel,
      barcodes: codes,
      active: input.active,
    );
  }

  // ---------------------------------------------------------------- stock

  /// Goods received from a supplier: adds a positive ledger line.
  Future<void> stockIn(
    Session actor,
    int productId,
    Quantity quantity, {
    Money? unitCost,
    String? reference,
    String? note,
  }) async {
    _require(actor, Permission.stockIn);
    if (!quantity.isPositive) throw const UserInputException('Enter how many came in (more than 0).');
    _checkSane(quantity);
    if (unitCost?.isNegative ?? false) throw const UserInputException('The buying price cannot be negative.');
    await _activeProduct(productId);
    await _db
        .into(_db.stockLedger)
        .insert(
          StockLedgerCompanion.insert(
            productId: productId,
            qtyDeltaMilli: quantity.milli,
            reason: LedgerReason.stockIn,
            unitCostCents: Value(unitCost?.cents),
            reference: Value(_optional(reference, 80, 'Delivery note')),
            note: Value(_optional(note, 200, 'Note')),
            userId: Value(actor.user.id),
          ),
        );
  }

  /// Correction for damage, loss, theft or a miscount. [delta] is + or -.
  /// A reason is required so the owner can see why stock changed.
  Future<void> adjust(Session actor, int productId, Quantity delta, {required String reason}) async {
    _require(actor, Permission.adjustStock);
    if (delta.isZero) throw const UserInputException('Enter a quantity other than 0.');
    _checkSane(delta.isNegative ? -delta : delta);
    final why = _optional(reason, 200, 'Reason');
    if (why == null) throw const UserInputException('Say why the stock is being adjusted.');
    await _activeProduct(productId);
    await _db
        .into(_db.stockLedger)
        .insert(
          StockLedgerCompanion.insert(
            productId: productId,
            qtyDeltaMilli: delta.milli,
            reason: LedgerReason.adjustment,
            note: Value(why),
            userId: Value(actor.user.id),
          ),
        );
  }

  /// Largest single stock movement accepted. Mainly catches a barcode accidentally
  /// scanned into a quantity box ("6001234567890 pc").
  static const Quantity maxMovement = Quantity.units(100000);

  static void _checkSane(Quantity q) {
    if (q > maxMovement) {
      throw UserInputException('${q.format()} looks wrong. One entry can be at most ${maxMovement.format()}.');
    }
  }

  Future<Product> _activeProduct(int productId) async {
    final product = await (_db.select(_db.products)..where((p) => p.id.equals(productId))).getSingleOrNull();
    if (product == null) throw const UserInputException('That product no longer exists.');
    if (!product.active) throw UserInputException('${product.name} is deactivated. Reactivate it first.');
    return product;
  }

  static String? _optional(String? text, int max, String label) {
    final t = text?.trim();
    if (t == null || t.isEmpty) return null;
    if (t.length > max) throw UserInputException('$label is too long (max $max characters).');
    return t;
  }
}
