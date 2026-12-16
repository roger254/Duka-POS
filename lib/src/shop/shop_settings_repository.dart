import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/permission.dart';
import '../auth/session.dart';
import '../core/errors.dart';
import '../data/database.dart';
import '../data/database_provider.dart';

/// Reads and updates the shop's name, theme colour and logo.
class ShopSettingsRepository {
  ShopSettingsRepository(this._db);
  final AppDatabase _db;

  /// Null until the setup wizard has run.
  Stream<ShopSettings?> watch() => _db.select(_db.shopSettingsTable).watchSingleOrNull();

  /// Only users allowed to manage staff (owner/managers) may change branding.
  ///
  /// Receipt details ([phone], [location], [kraPin], [receiptFooter]): null = leave
  /// as is, empty text = remove from receipts.
  Future<void> update(
    Session actor, {
    String? shopName,
    int? themeSeedArgb,
    Uint8List? logo,
    bool removeLogo = false,
    String? phone,
    String? location,
    String? kraPin,
    String? receiptFooter,
    Uint8List? brandBackground,
    bool removeBrandBackground = false,
    bool? showIntro,
    String? dashboardLayout,
    String? openTime,
    String? closeTime,
  }) async {
    if (!actor.can(Permission.manageUsers)) throw const PermissionDenied(Permission.manageUsers);
    final name = shopName?.trim();
    if (name != null && name.isEmpty) throw ArgumentError('Shop name cannot be empty');

    final pin = kraPin?.trim().toUpperCase();
    if (pin != null && pin.isNotEmpty && !kraPinPattern.hasMatch(pin)) {
      throw const UserInputException('The KRA PIN should look like P051234567X (letter, 9 digits, letter).');
    }
    final cleanPhone = phone?.trim();
    if (cleanPhone != null && !RegExp(r'^[0-9+ ]{0,20}$').hasMatch(cleanPhone)) {
      throw const UserInputException('The phone number can only contain digits, spaces and +.');
    }

    final open = _time(openTime, 'Opening time');
    final close = _time(closeTime, 'Closing time');

    await (_db.update(_db.shopSettingsTable)..where((s) => s.id.equals(1))).write(
      ShopSettingsTableCompanion(
        shopName: name == null ? const Value.absent() : Value(name),
        themeSeedArgb: themeSeedArgb == null ? const Value.absent() : Value(themeSeedArgb),
        logo: removeLogo ? const Value(null) : (logo == null ? const Value.absent() : Value(logo)),
        phone: _optional(cleanPhone, 20, 'Phone'),
        location: _optional(location, 80, 'Location'),
        kraPin: _optional(pin, 11, 'KRA PIN'),
        receiptFooter: _optional(receiptFooter, 120, 'Receipt message'),
        brandBackground: removeBrandBackground
            ? const Value(null)
            : (brandBackground == null ? const Value.absent() : Value(brandBackground)),
        showIntro: showIntro == null ? const Value.absent() : Value(showIntro),
        dashboardLayout: _optional(dashboardLayout, 200, 'Dashboard layout'),
        openTime: open,
        closeTime: close,
      ),
    );
  }

  /// KRA PIN shape: letter, 9 digits, letter (e.g. P051234567X).
  /// VERIFY AGAINST OFFICIAL DOCS: KRA iTax PIN format.
  static final kraPinPattern = RegExp(r'^[A-Z][0-9]{9}[A-Z]$');

  /// Opening/closing time: null -> unchanged; blank -> cleared; "8:00" or "08:00" -> "08:00".
  static Value<String?> _time(String? text, String label) {
    if (text == null) return const Value.absent();
    final t = text.trim();
    if (t.isEmpty) return const Value(null);
    final m = RegExp(r'^(\d{1,2})[:.](\d{2})$').firstMatch(t);
    final h = int.tryParse(m?[1] ?? '');
    final min = int.tryParse(m?[2] ?? '');
    if (h == null || min == null || h > 23 || min > 59) {
      throw UserInputException('$label should be a 24-hour time like 08:00 or 19:30.');
    }
    return Value('${h.toString().padLeft(2, '0')}:${min.toString().padLeft(2, '0')}');
  }

  /// null -> unchanged; blank -> cleared; otherwise trimmed and length-checked.
  static Value<String?> _optional(String? text, int max, String label) {
    if (text == null) return const Value.absent();
    final t = text.trim();
    if (t.isEmpty) return const Value(null);
    if (t.length > max) throw UserInputException('$label is too long (max $max characters).');
    return Value(t);
  }
}

final shopSettingsRepositoryProvider = Provider<ShopSettingsRepository>(
  (ref) => ShopSettingsRepository(ref.watch(appDatabaseProvider)),
);

final shopSettingsProvider = StreamProvider<ShopSettings?>((ref) => ref.watch(shopSettingsRepositoryProvider).watch());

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
  ('Forest green', 0xFF2E7D32),
  ('Navy', 0xFF283593),
  ('Magenta', 0xFFAD1457),
  ('Coffee brown', 0xFF6D4C41),
];
