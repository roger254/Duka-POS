import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../auth/auth_providers.dart';
import '../auth/auth_service.dart';
import '../auth/permission.dart';
import '../auth/session.dart';
import '../auth/staff_screen.dart';
import '../data/database.dart';
import '../inventory/products_screen.dart';
import '../inventory/stock_in_screen.dart';
import '../inventory/stock_levels_screen.dart';
import '../reports/reports_screen.dart';
import '../sales/sales_screen.dart';
import '../sales/sell_screen.dart';
import '../shop/branding_widgets.dart';
import '../shop/shop_settings_screen.dart';
import '../ui/common.dart';
import '../ui/labels.dart';

/// One tile on the home screen. A tile is shown only if the logged-in person
/// has [permission] (null = everyone). Either [open] builds its screen, or
/// [comingInPhase] says when it will arrive.
class _Tile {
  const _Tile(this.id, this.title, this.icon, this.permission, {this.open, this.comingInPhase});
  final String id;
  final String Function(AppLocalizations) title;
  final IconData icon;
  final Permission? permission;
  final Widget Function()? open;
  final int? comingInPhase;
}

// `(l) => l.tileSell` is a small function (a lambda), so the title is looked up
// in the current language each time the screen is drawn.
final List<_Tile> _tiles = [
  _Tile('sell', (l) => l.tileSell, Icons.point_of_sale, Permission.sell, open: SellScreen.new),
  _Tile('sales', (l) => l.tileSales, Icons.receipt_long_outlined, Permission.sell, open: SalesScreen.new),
  _Tile('products', (l) => l.tileProducts, Icons.inventory_2_outlined, Permission.manageProducts, open: ProductsScreen.new),
  _Tile('stock-in', (l) => l.tileStockIn, Icons.local_shipping_outlined, Permission.stockIn, open: StockInScreen.new),
  _Tile('stock-levels', (l) => l.tileStockLevels, Icons.bar_chart, Permission.viewStockLevels, open: StockLevelsScreen.new),
  _Tile('reports', (l) => l.tileReports, Icons.insights_outlined, Permission.viewReports, open: ReportsScreen.new),
  _Tile('staff', (l) => l.tileStaff, Icons.people_outline, Permission.manageUsers, open: StaffScreen.new),
  _Tile('shop', (l) => l.tileShopSettings, Icons.storefront_outlined, Permission.manageUsers, open: ShopSettingsScreen.new),
  _Tile('backup', (l) => l.tileBackup, Icons.backup_outlined, Permission.backupRestore, comingInPhase: 6),
];

class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key, required this.settings});
  final ShopSettings settings;

  Future<void> _setLanguage(BuildContext context, WidgetRef ref, String code) async {
    final session = ref.read(sessionProvider);
    if (session == null) return;
    await runGuarded(context, () async {
      final user = await ref.read(staffServiceProvider).setOwnLanguage(session, code);
      ref.read(sessionProvider.notifier).updateUser(user);
    });
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final session = ref.watch(sessionProvider)!;
    final visible = _tiles.where((t) => t.permission == null || session.can(t.permission!)).toList();

    return Scaffold(
      appBar: AppBar(
        leading: Padding(padding: const EdgeInsets.all(8), child: ShopLogo(bytes: settings.logo, size: 40)),
        title: Text(settings.shopName),
        actions: [
          PopupMenuButton<String>(
            key: const Key('home-user-menu'),
            tooltip: session.user.name,
            icon: const Icon(Icons.account_circle_outlined),
            onSelected: (v) {
              switch (v) {
                case 'pin':
                  showDialog<void>(context: context, builder: (_) => const ChangeOwnPinDialog());
                case 'en' || 'sw':
                  _setLanguage(context, ref, v);
              }
            },
            itemBuilder: (_) => [
              PopupMenuItem(enabled: false, child: Text(l10n.homeLoggedInAs(session.user.name))),
              PopupMenuItem(value: 'pin', child: Text(l10n.homeChangePin)),
              const PopupMenuDivider(),
              PopupMenuItem(enabled: false, child: Text(l10n.languageMenu)),
              for (final (code, label) in [('en', l10n.languageEnglish), ('sw', l10n.languageSwahili)])
                CheckedPopupMenuItem(
                  key: Key('lang-$code'),
                  value: code,
                  checked: Localizations.localeOf(context).languageCode == code,
                  child: Text(label),
                ),
            ],
          ),
          IconButton(
            key: const Key('home-lock'),
            tooltip: l10n.homeLock,
            icon: const Icon(Icons.lock_outline),
            onPressed: () => ref.read(sessionProvider.notifier).signOut(),
          ),
        ],
      ),
      body: visible.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(l10n.homeNoPermissions, textAlign: TextAlign.center),
              ),
            )
          : GridView.extent(
              padding: const EdgeInsets.all(16),
              maxCrossAxisExtent: 220,
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              children: [for (final t in visible) _tileCard(context, t)],
            ),
    );
  }

  Widget _tileCard(BuildContext context, _Tile t) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final title = t.title(l10n);
    return Card(
      color: scheme.primaryContainer,
      child: InkWell(
        key: Key('tile-${t.id}'),
        borderRadius: BorderRadius.circular(12),
        onTap: () {
          final open = t.open;
          if (open != null) {
            Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => open()));
          } else {
            showMessage(context, l10n.comingIn(title, t.comingInPhase ?? 0));
          }
        },
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(t.icon, size: 48, color: scheme.onPrimaryContainer),
            const SizedBox(height: 12),
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(color: scheme.onPrimaryContainer, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      ),
    );
  }
}

/// Anyone can change their own PIN, after proving they know the current one.
class ChangeOwnPinDialog extends ConsumerStatefulWidget {
  const ChangeOwnPinDialog({super.key});

  @override
  ConsumerState<ChangeOwnPinDialog> createState() => _ChangeOwnPinDialogState();
}

class _ChangeOwnPinDialogState extends ConsumerState<ChangeOwnPinDialog> {
  final _current = TextEditingController();
  final _next = TextEditingController();
  final _again = TextEditingController();
  bool _saving = false;

  @override
  void dispose() {
    for (final c in [_current, _next, _again]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final l10n = context.l10n;
    final session = ref.read(sessionProvider);
    if (session == null) return;
    if (_next.text != _again.text) {
      showMessage(context, l10n.changePinMismatch);
      return;
    }
    setState(() => _saving = true);
    // Checking the current PIN goes through login(), so wrong guesses count
    // towards the same lockout as the login screen.
    final check = await ref.read(authServiceProvider).login(session.user.id, _current.text);
    if (!mounted) return;
    if (check is! LoginOk) {
      setState(() => _saving = false);
      showMessage(context, check is LoginLockedOut ? l10n.changePinLocked : l10n.changePinWrong);
      return;
    }
    final ok = await runGuarded(
      context,
      () => ref.read(staffServiceProvider).resetPin(session, session.user.id, _next.text),
    );
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) {
      // Grab the messenger before closing: after pop() this dialog's context is gone.
      final messenger = ScaffoldMessenger.of(context);
      Navigator.of(context).pop();
      messenger.showSnackBar(SnackBar(content: Text(l10n.changePinDone)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.homeChangePin),
      content: SizedBox(
        width: 320,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            PinField(key: const Key('pin-current'), controller: _current, label: l10n.changePinCurrent),
            PinField(key: const Key('pin-new'), controller: _next, label: l10n.changePinNew),
            PinField(key: const Key('pin-new-again'), controller: _again, label: l10n.changePinNewAgain),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(l10n.commonCancel)),
        FilledButton(key: const Key('pin-save'), onPressed: _saving ? null : _save, child: Text(l10n.commonSave)),
      ],
    );
  }
}
