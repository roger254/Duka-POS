import 'package:drift/drift.dart';

import '../auth/permission.dart';
import '../core/uuid.dart';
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
    SyncState,
    SyncOutbox,
    AppLog,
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
  ///  11  uuid on synced tables, sales.receipt_number, sync_state + sync_outbox, sync triggers
  ///  12  shop_settings.open_time, close_time (phone shifts end at closing time)
  ///  13  app_log table (failures the app handled quietly)
  @override
  int get schemaVersion => 13;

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
      await _createSyncExtras();
      await customStatement('CREATE INDEX app_log_at_idx ON app_log (at)');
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
      if (from < 1 || to > 13) {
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
      if (from < 11) {
        // Tables made by createTable above already have the v11 columns.
        await m.addColumn(taxClasses, taxClasses.uuid);
        await m.addColumn(products, products.uuid);
        await m.addColumn(stockLedger, stockLedger.uuid);
        await m.addColumn(users, users.uuid);
        if (from >= 3) {
          await m.addColumn(sales, sales.uuid);
          await m.addColumn(sales, sales.receiptNumber);
          await m.addColumn(saleLines, saleLines.uuid);
          await m.addColumn(payments, payments.uuid);
        }
        if (from >= 10) await m.addColumn(shiftLogs, shiftLogs.uuid);
        await m.createTable(syncState);
        await m.createTable(syncOutbox);

        // Give every existing row its uuid. The append-only tables refuse UPDATE, so
        // their guard is lifted for this one statement and put straight back. Nothing
        // else writes meanwhile: the app's only connection is still opening.
        for (final table in _syncedTables) {
          final guarded = _appendOnlyTables.contains(table);
          if (guarded) await customStatement('DROP TRIGGER ${table}_no_update');
          await customStatement('UPDATE $table SET uuid = $sqlNewUuid WHERE uuid IS NULL');
          if (guarded) await _createNoUpdateGuard(table);
        }
        await _createSyncExtras();
      }
      if (from < 12) {
        // The sync triggers on shop_settings name no columns, so they need no change.
        final s = shopSettingsTable;
        await m.addColumn(s, s.openTime);
        await m.addColumn(s, s.closeTime);
      }
      if (from < 13) {
        // Read-only debug history: no uuid, so it is not in _syncedTables and the
        // outbox triggers never queue it.
        await m.createTable(appLog);
        await customStatement('CREATE INDEX app_log_at_idx ON app_log (at)');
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
      await _createNoUpdateGuard(table);
      await customStatement(
        'CREATE TRIGGER ${table}_no_delete '
        'BEFORE DELETE ON $table '
        "BEGIN SELECT RAISE(ABORT, '$table is append-only'); END",
      );
    }
    await customStatement('CREATE INDEX sales_created_idx ON sales (created_at)');
    await customStatement('CREATE INDEX sale_lines_sale_idx ON sale_lines (sale_id)');
    await customStatement('CREATE INDEX payments_sale_idx ON payments (sale_id)');
  }

  /// Triggers that make stock_ledger append-only at the database level.
  Future<void> _createLedgerGuards() async {
    await _createNoUpdateGuard('stock_ledger');
    await customStatement(
      'CREATE TRIGGER stock_ledger_no_delete '
      'BEFORE DELETE ON stock_ledger '
      "BEGIN SELECT RAISE(ABORT, 'stock_ledger is append-only'); END",
    );
  }

  Future<void> _createNoUpdateGuard(String table) => customStatement(
    'CREATE TRIGGER ${table}_no_update '
    'BEFORE UPDATE ON $table '
    "BEGIN SELECT RAISE(ABORT, '$table is append-only'); END",
  );

  static const _appendOnlyTables = {'stock_ledger', 'sale_lines', 'payments'};

  /// Tables with a `uuid` column (schema v11).
  static const _syncedTables = [
    'tax_classes',
    'products',
    'stock_ledger',
    'users',
    'sales',
    'sale_lines',
    'payments',
    'shift_logs',
  ];

  /// Which local change goes into the outbox as which Hub entity:
  /// (table, operation, Hub entity, local row id). Barcodes and permissions travel
  /// inside their product's / person's record, so their changes queue the parent.
  static const _outboxTriggers = [
    ('tax_classes', 'INSERT', 'tax_classes', 'NEW.id'),
    ('tax_classes', 'UPDATE', 'tax_classes', 'NEW.id'),
    ('products', 'INSERT', 'products', 'NEW.id'),
    ('products', 'UPDATE', 'products', 'NEW.id'),
    ('product_barcodes', 'INSERT', 'products', 'NEW.product_id'),
    ('product_barcodes', 'UPDATE', 'products', 'NEW.product_id'),
    ('product_barcodes', 'DELETE', 'products', 'OLD.product_id'),
    ('users', 'INSERT', 'users', 'NEW.id'),
    ('users', 'UPDATE', 'users', 'NEW.id'),
    ('user_permissions', 'INSERT', 'users', 'NEW.user_id'),
    ('user_permissions', 'DELETE', 'users', 'OLD.user_id'),
    ('stock_ledger', 'INSERT', 'stock_ledger', 'NEW.id'),
    ('sales', 'INSERT', 'sales', 'NEW.id'),
    ('sales', 'UPDATE', 'sales', 'NEW.id'),
    ('sale_lines', 'INSERT', 'sale_lines', 'NEW.id'),
    ('payments', 'INSERT', 'payments', 'NEW.id'),
    ('shift_logs', 'INSERT', 'shift_logs', 'NEW.id'),
    ('shop_settings', 'INSERT', 'shop_settings', '1'),
    ('shop_settings', 'UPDATE', 'shop_settings', '1'),
  ];

  /// v11: unique uuid indexes, and triggers that queue local changes for the Hub.
  /// The triggers only queue while sync is `enabled` (a till that never links keeps
  /// no outbox) and not while pulled rows are being `applying` (no echo back).
  Future<void> _createSyncExtras() async {
    for (final table in _syncedTables) {
      await customStatement('CREATE UNIQUE INDEX ${table}_uuid_idx ON $table (uuid)');
    }
    for (final (table, op, entity, rowId) in _outboxTriggers) {
      await customStatement(
        'CREATE TRIGGER sync_${table}_${op.toLowerCase()} '
        'AFTER $op ON $table '
        "WHEN EXISTS (SELECT 1 FROM sync_state WHERE key = 'enabled') "
        "AND NOT EXISTS (SELECT 1 FROM sync_state WHERE key = 'applying') "
        "BEGIN INSERT INTO sync_outbox (entity, row_id) VALUES ('$entity', $rowId); END",
      );
    }
  }
}
