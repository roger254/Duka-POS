import 'dart:typed_data';

import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/permission.dart';
import '../auth/session.dart';
import '../data/database.dart';
import '../data/database_provider.dart';

/// Reads and updates the shop's name, theme colour and logo.
class ShopSettingsRepository {
  ShopSettingsRepository(this._db);
  final AppDatabase _db;

  /// Null until the setup wizard has run.
  Stream<ShopSettings?> watch() => _db.select(_db.shopSettingsTable).watchSingleOrNull();

  /// Only users allowed to manage staff (owner/managers) may change branding.
  Future<void> update(
    Session actor, {
    String? shopName,
    int? themeSeedArgb,
    Uint8List? logo,
    bool removeLogo = false,
  }) async {
    if (!actor.can(Permission.manageUsers)) throw const PermissionDenied(Permission.manageUsers);
    final name = shopName?.trim();
    if (name != null && name.isEmpty) throw ArgumentError('Shop name cannot be empty');
    await (_db.update(_db.shopSettingsTable)..where((s) => s.id.equals(1))).write(
      ShopSettingsTableCompanion(
        shopName: name == null ? const Value.absent() : Value(name),
        themeSeedArgb: themeSeedArgb == null ? const Value.absent() : Value(themeSeedArgb),
        logo: removeLogo ? const Value(null) : (logo == null ? const Value.absent() : Value(logo)),
      ),
    );
  }
}

final shopSettingsRepositoryProvider = Provider<ShopSettingsRepository>(
  (ref) => ShopSettingsRepository(ref.watch(appDatabaseProvider)),
);

final shopSettingsProvider = StreamProvider<ShopSettings?>(
  (ref) => ref.watch(shopSettingsRepositoryProvider).watch(),
);

/// Theme colours the owner can pick from (0xAARRGGBB). A fixed palette keeps
/// text readable on every choice.
const List<(String name, int argb)> kThemeColours = [
  ('Duka green', 0xFF1F6F43),
  ('Ocean blue', 0xFF1565C0),
  ('Royal purple', 0xFF5E35B1),
  ('Sunset orange', 0xFFE65100),
  ('Ruby red', 0xFFC62828),
  ('Teal', 0xFF00796B),
  ('Charcoal', 0xFF37474F),
  ('Gold', 0xFFF9A825),
];
