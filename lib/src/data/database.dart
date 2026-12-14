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
  ],
)
class AppDatabase extends _$AppDatabase {
  /// Takes the connection from outside: the app passes a file on disk
  /// (connection.dart), tests pass an in-memory database.
  AppDatabase(super.e);

  /// Bump this on EVERY schema change and add a step in [migration].onUpgrade.
  /// Exception: until a schema version reaches `main` (the tested branch that
  /// testers install from), nobody has it on a device, so it may still be edited.
  @override
  int get schemaVersion => 1;

  /// Default tax class for new products. Shops are VAT-registered by default (16%).
  static const String defaultTaxCode = 'B';

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      await _createLedgerGuards();
      await customStatement(
        'CREATE INDEX stock_ledger_product_idx ON stock_ledger (product_id)',
      );
      await batch((b) {
        b.insertAll(taxClasses, [
          for (final (code, name, rateBp) in kSeedTaxClasses)
            TaxClassesCompanion.insert(code: code, name: name, rateBp: rateBp),
        ]);
      });
    },
    onUpgrade: (m, from, to) async {
      // Future versions: `if (from < 2) { ... }` steps go here, in order.
      throw UnsupportedError('No migration path from schema $from to $to');
    },
    beforeOpen: (details) async {
      // SQLite ignores FOREIGN KEY constraints unless this is switched on per connection.
      await customStatement('PRAGMA foreign_keys = ON');
    },
  );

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
