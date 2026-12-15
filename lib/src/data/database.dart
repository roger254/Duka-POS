import 'package:drift/drift.dart';

import '../auth/permission.dart';
import 'tables.dart';

export 'tables.dart';

part 'database.g.dart';

/// KRA eTIMS tax types seeded on first start.
/// VERIFY AGAINST OFFICIAL DOCS: KRA eTIMS VSCU specification (tax type codes A-E and rates).
const List<(String code, String name, int rateBp)> kSeedTaxClasses = [
  ('A', 'Exempt', 0),
  ('B', 'VAT 16%', 1600),
  ('C', 'Zero-rated', 0),
  ('D', 'Non-VAT', 0),
  ('E', 'VAT 8%', 800),
];

/// The app's single SQLite database.
///
/// `part 'database.g.dart'` pulls in the code build_runner generates
/// (the `_$AppDatabase` base class with typed table accessors).
@DriftDatabase(
  tables: [
    ShopSettingsTable,
    TaxClasses,
    Products,
    ProductBarcodes,
    StockLedger,
    Users,
    UserPermissions,
    Sales,
    SaleLines,
    Payments,
    ProductPhotos,
    ShiftLogs,
  ],
)
class AppDatabase extends _$AppDatabase {
  /// Takes the connection from outside: the app passes a file on disk
  /// (connection.dart), tests pass an in-memory database.
  AppDatabase(super.e);

  /// Bump this on EVERY schema change and add a step in [migration].onUpgrade.
  /// No exceptions: even before a release, test databases exist on real machines
  /// (editing v1 in place broke the owner's local test DB, Dec 2026).
  ///
  /// History:
  ///   1  first schema (Phase 1)
  ///   2  users.language_code (per-person screen language)
  ///   3  sales, sale_lines, payments (Phase 2 checkout)
  ///   4  shop_settings.phone, location, kra_pin, receipt_footer (receipts)
  ///   5  sales.mpesa_request_id (Phase 2b M-Pesa)
  ///   6  users.theme_choice (per-person light/dark screens)
  ///   7  sale_lines.unit_cost_cents (cost snapshot for profit)
  ///   8  products.category, product_photos table, users.high_contrast (look and feel)
  ///   9  shop_settings.brand_background, show_intro, dashboard_layout (login look, dashboard)
  ///  10  shift_logs table (staff login/logout tracking)
  @override
  int get schemaVersion => 10;

  /// Default tax class for new products. Shops are VAT-registered by default (16%).
  static const String defaultTaxCode = 'B';

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      await _createLedgerGuards();
      await customStatement('CREATE INDEX stock_ledger_product_idx ON stock_ledger (product_id)');
      await _createSalesExtras();
      await customStatement('CREATE INDEX shift_logs_occurred_idx ON shift_logs (occurred_at)');
      await batch((b) {
        b.insertAll(taxClasses, [
          for (final (code, name, rateBp) in kSeedTaxClasses)
            TaxClassesCompanion.insert(code: code, name: name, rateBp: rateBp),
        ]);
      });
    },
    // Runs once when an older database file is opened by a newer app.
    // Steps run in order, so a v1 file upgrading straight to v10 gets 2, 3, ... 10.
    onUpgrade: (m, from, to) async {
      if (from < 1 || to > 10) {
        throw UnsupportedError('No migration path from schema $from to $to');
      }
      if (from < 2) {
        await m.addColumn(users, users.languageCode);
      }
      if (from < 3) {
        await m.createTable(sales);
        await m.createTable(saleLines);
        await m.createTable(payments);
        await _createSalesExtras();
      }
      if (from < 4) {
        final s = shopSettingsTable;
        for (final column in [s.phone, s.location, s.kraPin, s.receiptFooter]) {
          await m.addColumn(s, column);
        }
      }
      if (from >= 3 && from < 5) {
        // v1/v2 databases run `createTable(sales)` above, which already includes v5 columns.
        await m.addColumn(sales, sales.mpesaRequestId);
      }
      if (from < 6) {
        await m.addColumn(users, users.themeChoice);
      }
      if (from >= 3 && from < 7) {
        // (v1/v2 get this column from `createTable(saleLines)` above.)
        // Older sale lines keep NULL: their cost at the time is unknown, so they
        // are left out of profit rather than guessed from today's cost price.
        await m.addColumn(saleLines, saleLines.unitCostCents);
      }
      if (from < 8) {
        // products and users exist since v1, so every older file takes these steps.
        await m.addColumn(products, products.category);
        await m.addColumn(users, users.highContrast);
        await m.createTable(productPhotos);
      }
      if (from < 9) {
        final s = shopSettingsTable;
        for (final column in [s.brandBackground, s.showIntro, s.dashboardLayout]) {
          await m.addColumn(s, column);
        }
      }
      if (from < 10) {
        await m.createTable(shiftLogs);
        await customStatement('CREATE INDEX shift_logs_occurred_idx ON shift_logs (occurred_at)');
      }
    },
    beforeOpen: (details) async {
      // SQLite ignores FOREIGN KEY constraints unless this is switched on per connection.
      await customStatement('PRAGMA foreign_keys = ON');
    },
  );

  /// v3: sale lines and payments can never be changed or removed (a mistake is
  /// fixed by cancelling the sale), plus indexes for "today's sales" lookups.
  Future<void> _createSalesExtras() async {
    for (final table in ['sale_lines', 'payments']) {
      for (final op in ['UPDATE', 'DELETE']) {
        await customStatement(
          'CREATE TRIGGER ${table}_no_${op.toLowerCase()} '
          'BEFORE $op ON $table '
          "BEGIN SELECT RAISE(ABORT, '$table is append-only'); END",
        );
      }
    }
    await customStatement('CREATE INDEX sales_created_idx ON sales (created_at)');
    await customStatement('CREATE INDEX sale_lines_sale_idx ON sale_lines (sale_id)');
    await customStatement('CREATE INDEX payments_sale_idx ON payments (sale_id)');
  }

  /// Triggers that make stock_ledger append-only at the database level.
  Future<void> _createLedgerGuards() async {
    for (final op in ['UPDATE', 'DELETE']) {
      await customStatement(
        'CREATE TRIGGER stock_ledger_no_${op.toLowerCase()} '
        'BEFORE $op ON stock_ledger '
        "BEGIN SELECT RAISE(ABORT, 'stock_ledger is append-only'); END",
      );
    }
  }
}
