import 'package:flutter/widgets.dart';

import '../../l10n/app_localizations.dart';
import '../auth/permission.dart';
import '../data/database.dart';

/// Short way to get the translations: `context.l10n.tileSell`.
///
/// Dart idea: an *extension* adds methods to an existing type without subclassing,
/// like Kotlin extension functions. `BuildContext` isn't ours, but we can extend it.
extension L10nContext on BuildContext {
  AppLocalizations get l10n => AppLocalizations.of(this);
}

/// Translated names for values stored in the database (enums, colours).
/// The DB keeps the stable English *name*; only the screen text is translated.
extension Labels on AppLocalizations {
  /// "Sale TILL1-0042" once the sale has a device receipt number (linked devices),
  /// else "Sale #42" (the local id, as before syncing).
  String saleTitle(Sale s) => s.receiptNumber != null ? saleReceipt(s.receiptNumber!) : saleNumber(s.id);

  String permission(Permission p) => switch (p) {
    Permission.sell => permSell,
    Permission.cancelSales => permCancelSales,
    Permission.viewAllSales => permViewAllSales,
    Permission.manageProducts => permManageProducts,
    Permission.stockIn => permStockIn,
    Permission.adjustStock => permAdjustStock,
    Permission.viewStockLevels => permViewStockLevels,
    Permission.viewReports => permViewReports,
    Permission.manageUsers => permManageUsers,
    Permission.backupRestore => permBackupRestore,
  };

  String role(RolePreset r) => switch (r) {
    RolePreset.cashier => roleCashier,
    RolePreset.storekeeper => roleStorekeeper,
    RolePreset.manager => roleManager,
  };

  String ledgerReason(LedgerReason r) => switch (r) {
    LedgerReason.stockIn => ledgerStockIn,
    LedgerReason.sale => ledgerSale,
    LedgerReason.saleCancelled => ledgerSaleCancelled,
    LedgerReason.adjustment => ledgerAdjustment,
    LedgerReason.returnIn => ledgerReturnIn,
    LedgerReason.stocktake => ledgerStocktake,
  };

  /// Name of a palette colour (see kThemeColours); falls back to the hex code.
  String themeColour(int argb) => switch (argb) {
    0xFF1F6F43 => colourDukaGreen,
    0xFF1565C0 => colourOceanBlue,
    0xFF5E35B1 => colourRoyalPurple,
    0xFFE65100 => colourSunsetOrange,
    0xFFC62828 => colourRubyRed,
    0xFF00796B => colourTeal,
    0xFF37474F => colourCharcoal,
    0xFFF9A825 => colourGold,
    0xFF2E7D32 => colourForest,
    0xFF283593 => colourNavy,
    0xFFAD1457 => colourMagenta,
    0xFF6D4C41 => colourCoffee,
    _ => '#${argb.toRadixString(16)}',
  };

  /// "30 s" / "2 min", rounded up so we never promise less wait than there is.
  String waitTime(Duration d) {
    final s = d.inSeconds + (d.inMilliseconds % 1000 > 0 ? 1 : 0);
    return s >= 60 ? durationMinutes((s / 60).ceil()) : durationSeconds(s);
  }
}
