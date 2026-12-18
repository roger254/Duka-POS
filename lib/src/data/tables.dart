// Drift's documented way to write a CHECK constraint refers to the column's own
// getter (e.g. `integer().check(rateBp.isBiggerOrEqualValue(0))`). The analyzer sees
// that as recursion, but drift's generator only *reads* these getters; they are never
// called at runtime. So this one lint is switched off for this file only.
// ignore_for_file: recursive_getters

import 'package:drift/drift.dart';

import '../auth/permission.dart';
import '../core/uuid.dart';

// Drift tables. Each class describes one SQLite table; `dart run build_runner build`
// generates typed row classes (Product, TaxClass, ...) and query helpers into
// database.g.dart. Think of it as JPA entities, but checked at compile time.
//
// Column naming: Dart camelCase -> SQL snake_case (sellPriceCents -> sell_price_cents).
// Money columns end in `Cents`, quantity columns end in `Milli` (see core/money.dart,
// core/quantity.dart). Every check() becomes a SQL CHECK constraint, so bad data is
// refused by the database itself, not just by the UI.
//
// v11 (multi-device sync): synced tables have a `uuid` column, the row's identity on every
// device. New rows get one automatically (clientDefault). Rows from before v11 were
// filled in by the migration. Unique indexes are created in database.dart.

/// The shop's own details and branding. Exactly one row (id = 1) once setup is done;
/// no row at all means "first start: show the setup wizard".
@DataClassName('ShopSettings')
class ShopSettingsTable extends Table {
  @override
  String get tableName => 'shop_settings';

  IntColumn get id => integer().check(id.equals(1))();
  TextColumn get shopName => text().withLength(min: 1, max: 80)();

  /// Theme colour as 0xAARRGGBB; the whole app's colour scheme is generated from it.
  IntColumn get themeSeedArgb => integer().withDefault(const Constant(0xFF1F6F43))();

  /// Logo image bytes (PNG/JPG), shown on login, home and (later) receipts.
  BlobColumn get logo => blob().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();

  // v4: printed on receipts (all optional).
  TextColumn get phone => text().withLength(max: 20).nullable()();
  TextColumn get location => text().withLength(max: 80).nullable()();

  /// KRA PIN, e.g. P051234567X (format VERIFY AGAINST OFFICIAL DOCS: KRA iTax PIN format).
  TextColumn get kraPin => text().withLength(max: 11).nullable()();

  /// Last line on every receipt, e.g. "Goods once sold are not returnable".
  TextColumn get receiptFooter => text().withLength(max: 120).nullable()();

  // v9: look of the login screen and the owner's dashboard.
  /// Picture behind the welcome panel on the login screen (shrunk before saving).
  BlobColumn get brandBackground => blob().nullable()();

  /// Show the animated feature tour when the app starts.
  BoolColumn get showIntro => boolean().withDefault(const Constant(true))();

  /// Dashboard cards in order, comma-separated ids ("kpis,shortcuts,..."); null = default.
  TextColumn get dashboardLayout => text().withLength(max: 200).nullable()();

  // v12: opening hours, "HH:mm" in Kenya time; null = not set. Phone shifts approved on
  // the Hub end at closing time (multi-device Phase 4).
  TextColumn get openTime => text().withLength(min: 5, max: 5).nullable()();
  TextColumn get closeTime => text().withLength(min: 5, max: 5).nullable()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// KRA tax classes. Rates are in basis points: 1600 = 16.00 %.
@DataClassName('TaxClass')
class TaxClasses extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get code => text().withLength(min: 1, max: 4).unique()();
  TextColumn get name => text().withLength(min: 1, max: 60)();
  IntColumn get rateBp => integer().check(rateBp.isBiggerOrEqualValue(0) & rateBp.isSmallerOrEqualValue(10000))();
  BoolColumn get active => boolean().withDefault(const Constant(true))();
  TextColumn get uuid => text().nullable().clientDefault(newUuid)();
}

@DataClassName('Product')
class Products extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text().withLength(min: 1, max: 120)();

  /// Optional shop code, e.g. "CBL-2.5-RED".
  TextColumn get sku => text().withLength(min: 1, max: 40).nullable().unique()();
  IntColumn get taxClassId => integer().references(TaxClasses, #id)();

  /// Selling price per unit, VAT-inclusive, in cents.
  IntColumn get sellPriceCents => integer().check(sellPriceCents.isBiggerOrEqualValue(0))();

  /// Buying price per unit in cents (for profit reports later). Optional.
  IntColumn get costPriceCents => integer().nullable().check(costPriceCents.isBiggerOrEqualValue(0))();

  /// Unit label: "pc", "m", "roll", "pack"...
  TextColumn get unit => text().withLength(min: 1, max: 12).withDefault(const Constant('pc'))();

  /// Show in "low stock" when stock <= this level (milli-units). 0 = never warn.
  IntColumn get reorderLevelMilli =>
      integer().check(reorderLevelMilli.isBiggerOrEqualValue(0)).withDefault(const Constant(0))();

  /// Products are never deleted (the ledger points at them); they are deactivated.
  BoolColumn get active => boolean().withDefault(const Constant(true))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();

  /// v8: free-text group, e.g. "Lighting", "Cables". Optional; its colour comes from the name.
  TextColumn get category => text().withLength(min: 1, max: 40).nullable()();
  TextColumn get uuid => text().nullable().clientDefault(newUuid)();
}

/// v8: one small photo per product (resized before saving). Kept out of the
/// products table so product lists don't load every picture each time.
@DataClassName('ProductPhoto')
class ProductPhotos extends Table {
  IntColumn get productId => integer().references(Products, #id)();
  BlobColumn get image => blob()();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column> get primaryKey => {productId};
}

/// One product can have several barcodes (e.g. maker's EAN + our own label).
/// A barcode belongs to at most one product (UNIQUE).
@DataClassName('ProductBarcode')
class ProductBarcodes extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get productId => integer().references(Products, #id)();
  TextColumn get barcode => text().withLength(min: 1, max: 64).unique()();
}

/// Why stock moved. Stored by name; never rename values after release.
enum LedgerReason { stockIn, sale, saleCancelled, adjustment, returnIn, stocktake }

/// Append-only stock ledger. Stock on hand = SUM(qty_delta_milli) per product.
/// Database triggers (see database.dart) refuse every UPDATE and DELETE: a mistake
/// is corrected by adding a new opposite entry, so history can never be rewritten.
@DataClassName('LedgerEntry')
class StockLedger extends Table {
  @override
  String get tableName => 'stock_ledger';

  IntColumn get id => integer().autoIncrement()();
  IntColumn get productId => integer().references(Products, #id)();

  /// + for stock coming in, - for stock going out. Never 0.
  IntColumn get qtyDeltaMilli => integer().check(qtyDeltaMilli.isNotValue(0))();
  TextColumn get reason => textEnum<LedgerReason>()();

  /// Links the movement to a document: sale id, delivery note, stocktake id...
  TextColumn get reference => text().withLength(max: 80).nullable()();

  /// Unit cost for stock-in lines (cents), used later for valuation reports.
  IntColumn get unitCostCents => integer().nullable().check(unitCostCents.isBiggerOrEqualValue(0))();
  IntColumn get userId => integer().nullable().references(Users, #id)();
  TextColumn get note => text().withLength(max: 200).nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  TextColumn get uuid => text().nullable().clientDefault(newUuid)();
}

/// Screen colours a person can pick. Stored by name; never rename after release.
enum ThemeChoice { light, dark }

@DataClassName('User')
class Users extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text().withLength(min: 1, max: 40).unique()();

  /// bcrypt hash of the PIN. The PIN itself is never stored.
  TextColumn get pinHash => text()();

  /// The owner has every permission and cannot be locked out by others.
  BoolColumn get isOwner => boolean().withDefault(const Constant(false))();
  BoolColumn get active => boolean().withDefault(const Constant(true))();

  /// Screen language chosen by this person ("en", "sw"). Null = the device language.
  TextColumn get languageCode => text().withLength(min: 2, max: 8).nullable()();

  /// Light or dark screens, chosen by this person (schema v6). Null = the default (dark).
  TextColumn get themeChoice => textEnum<ThemeChoice>().nullable()();

  /// v8: stronger text and borders on this person's screens.
  BoolColumn get highContrast => boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  TextColumn get uuid => text().nullable().clientDefault(newUuid)();
}

/// Which permissions each (non-owner) user has. Composite primary key = no duplicates.
@DataClassName('UserPermission')
class UserPermissions extends Table {
  IntColumn get userId => integer().references(Users, #id, onDelete: KeyAction.cascade)();
  TextColumn get permission => textEnum<Permission>()();

  @override
  Set<Column<Object>> get primaryKey => {userId, permission};
}

// ---------------------------------------------------------------- sales (schema v3)

/// Lifecycle of a sale. Stored by name; never rename after release.
///  - awaitingPayment: created, waiting for M-Pesa confirmation (Phase 2b)
///  - paid:            money received, stock deducted
///  - cancelled:       voided; stock returned with saleCancelled ledger lines
enum SaleStatus { awaitingPayment, paid, cancelled }

enum PaymentMethod { cash, mpesa }

/// One customer transaction (one receipt).
@DataClassName('Sale')
class Sales extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get status => textEnum<SaleStatus>()();

  /// Cashier who made the sale.
  @ReferenceName('salesMade')
  IntColumn get userId => integer().references(Users, #id)();

  /// VAT-inclusive total = SUM(line totals). Stored so receipts never change
  /// even if a product's price changes later.
  IntColumn get totalCents => integer().check(totalCents.isBiggerOrEqualValue(0))();

  /// VAT contained in [totalCents] = SUM(line VAT).
  IntColumn get vatCents => integer().check(vatCents.isBiggerOrEqualValue(0))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get paidAt => dateTime().nullable()();

  /// Hub STK request id while awaiting M-Pesa confirmation (schema v5).
  IntColumn get mpesaRequestId => integer().nullable()();
  DateTimeColumn get cancelledAt => dateTime().nullable()();
  @ReferenceName('salesCancelled')
  IntColumn get cancelledBy => integer().nullable().references(Users, #id)();
  TextColumn get cancelReason => text().withLength(max: 200).nullable()();
  TextColumn get uuid => text().nullable().clientDefault(newUuid)();

  /// v11: receipt number with this device's prefix, e.g. "PH1-0042", once the device
  /// syncs. Null = a sale from before linking (its number is its id).
  TextColumn get receiptNumber => text().withLength(max: 24).nullable()();
}

/// The items on a sale. Name, price and tax are COPIED from the product at the
/// moment of sale (a "snapshot"), so old receipts stay correct forever.
/// Lines are never edited or deleted (database triggers refuse it).
@DataClassName('SaleLine')
class SaleLines extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get saleId => integer().references(Sales, #id)();
  IntColumn get productId => integer().references(Products, #id)();
  TextColumn get productName => text().withLength(min: 1, max: 120)();
  TextColumn get unit => text().withLength(min: 1, max: 12)();
  IntColumn get qtyMilli => integer().check(qtyMilli.isBiggerThanValue(0))();
  IntColumn get unitPriceCents => integer().check(unitPriceCents.isBiggerOrEqualValue(0))();
  TextColumn get taxCode => text().withLength(min: 1, max: 4)();
  IntColumn get taxRateBp => integer()();

  /// unit price x quantity, rounded to the cent (VAT-inclusive).
  IntColumn get lineTotalCents => integer().check(lineTotalCents.isBiggerOrEqualValue(0))();
  IntColumn get vatCents => integer().check(vatCents.isBiggerOrEqualValue(0))();

  /// The product's cost price per unit at the moment of sale, so profit stays right
  /// even when the cost changes later (schema v7). Null = no cost price was set,
  /// or the sale was made before v7; such lines are left out of profit.
  IntColumn get unitCostCents => integer().nullable().check(unitCostCents.isBiggerOrEqualValue(0))();
  TextColumn get uuid => text().nullable().clientDefault(newUuid)();
}

/// Money received for a sale. Never edited or deleted (database triggers refuse it).
@DataClassName('Payment')
class Payments extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get saleId => integer().references(Sales, #id)();
  TextColumn get method => textEnum<PaymentMethod>()();

  /// Amount applied to the sale (for cash: total, not what the customer handed over).
  IntColumn get amountCents => integer().check(amountCents.isBiggerThanValue(0))();

  /// Cash only: what the customer handed over, and the change given back.
  IntColumn get tenderedCents => integer().nullable()();
  IntColumn get changeCents => integer().nullable().check(changeCents.isBiggerOrEqualValue(0))();

  /// M-Pesa receipt code etc. (Phase 2b).
  TextColumn get reference => text().withLength(max: 40).nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  TextColumn get uuid => text().nullable().clientDefault(newUuid)();
}

// ------------------------------------------------------------ shift logs (schema v10)

/// Login / logout events for staff attendance. Stored by name; never rename after release.
enum ShiftEvent { login, logout }

/// One staff login or logout event on this device.
@DataClassName('ShiftLog')
class ShiftLogs extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get userId => integer().references(Users, #id)();
  TextColumn get event => textEnum<ShiftEvent>()();
  DateTimeColumn get occurredAt => dateTime().withDefault(currentDateAndTime)();

  /// Device label once multi-device sync is connected (null = this device).
  TextColumn get deviceLabel => text().withLength(max: 60).nullable()();
  TextColumn get note => text().withLength(max: 120).nullable()();
  TextColumn get uuid => text().nullable().clientDefault(newUuid)();
}

// ------------------------------------------------------------ sync (schema v11)

/// Small key/value store for sync: `enabled` (this device syncs), `applying` (pulled
/// rows are being written, so the triggers don't send them back), the pull cursor,
/// this device's receipt prefix and next receipt number.
@DataClassName('SyncStateEntry')
class SyncState extends Table {
  @override
  String get tableName => 'sync_state';

  TextColumn get key => text().withLength(min: 1, max: 40)();
  TextColumn get value => text()();

  @override
  Set<Column<Object>> get primaryKey => {key};
}

/// Rows changed on this device and not yet pushed to the Hub. Filled by database
/// triggers (database.dart) only while sync is enabled; emptied by the sync engine.
/// [entity] is the Hub's name for the table, [rowId] the local id.
@DataClassName('SyncOutboxEntry')
class SyncOutbox extends Table {
  @override
  String get tableName => 'sync_outbox';

  IntColumn get id => integer().autoIncrement()();
  TextColumn get entity => text().withLength(min: 1, max: 40)();
  IntColumn get rowId => integer()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}

// ------------------------------------------------------------ app log (schema v13)

/// Failures the app handled quietly and did not show to anyone: a background sync
/// that failed, an automatic backup that never ran, a push registration that was
/// refused. Nothing here is synced to the Hub and nothing is ever deleted by the
/// app itself, so the Diagnostics screen can show what really happened.
@DataClassName('AppLogRow')
class AppLog extends Table {
  @override
  String get tableName => 'app_log';

  IntColumn get id => integer().autoIncrement()();

  /// Where it happened: 'sync', 'backup', 'push', 'hub', 'image', 'ui'.
  TextColumn get source => text().withLength(min: 1, max: 30)();

  /// One line, plain words, safe to show and to share.
  TextColumn get message => text().withLength(min: 1, max: 400)();

  /// Stack trace or raw error text. Null when the message says it all.
  TextColumn get detail => text().nullable()();
  DateTimeColumn get at => dateTime().withDefault(currentDateAndTime)();
}
