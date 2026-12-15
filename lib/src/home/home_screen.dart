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
import '../ui/theme_sweep.dart';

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

/// Wide windows (the till PC, tablets) get a side rail with the current screen
/// beside it; narrower ones (phones) get the tile grid, and screens open on top.
/// 840 dp is Material's "expanded" window size class.
const double kRailBreakpoint = 840;

/// Logged-in start: chooses the side-rail shell or the tile grid by window width.
class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key, required this.settings});
  final ShopSettings settings;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(sessionProvider)!;
    final visible = _tiles.where((t) => t.permission == null || session.can(t.permission!)).toList();
    return LayoutBuilder(
      builder: (context, constraints) => constraints.maxWidth >= kRailBreakpoint && visible.isNotEmpty
          ? _RailShell(settings: settings, tiles: visible)
          : _GridHome(settings: settings, tiles: visible),
    );
  }
}

/// "Coming in Phase N" for tiles that have no screen yet.
void _showComingSoon(BuildContext context, _Tile t) =>
    showMessage(context, context.l10n.comingIn(t.title(context.l10n), t.comingInPhase ?? 0));

// ---------------------------------------------------------------- phones: tile grid

class _GridHome extends StatelessWidget {
  const _GridHome({required this.settings, required this.tiles});
  final ShopSettings settings;
  final List<_Tile> tiles;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(
        leading: Padding(padding: const EdgeInsets.all(8), child: ShopLogo(bytes: settings.logo, size: 40)),
        title: Text(settings.shopName),
        actions: const [_ThemeToggle(compact: true), _UserMenu(), _LockButton()],
      ),
      body: tiles.isEmpty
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
              children: [for (final t in tiles) _tileCard(context, t)],
            ),
    );
  }

  Widget _tileCard(BuildContext context, _Tile t) {
    final scheme = Theme.of(context).colorScheme;
    final title = t.title(context.l10n);
    return Card(
      child: InkWell(
        key: Key('tile-${t.id}'),
        borderRadius: BorderRadius.circular(24),
        onTap: () {
          final open = t.open;
          if (open != null) {
            Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => open()));
          } else {
            _showComingSoon(context, t);
          }
        },
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            CircleAvatar(
              radius: 30,
              backgroundColor: scheme.primary.withValues(alpha: 0.15),
              child: Icon(t.icon, size: 30, color: scheme.primary),
            ),
            const SizedBox(height: 12),
            Text(title, textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w600)),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- wide: side rail

/// Side rail on the left, the chosen screen on the right. Owners and managers
/// start on Reports (the dashboard); everyone else on their first screen, e.g. Sell.
class _RailShell extends StatefulWidget {
  const _RailShell({required this.settings, required this.tiles});
  final ShopSettings settings;
  final List<_Tile> tiles;

  @override
  State<_RailShell> createState() => _RailShellState();
}

class _RailShellState extends State<_RailShell> {
  String? _selectedId;
  bool _collapsed = false;

  _Tile get _selected {
    final openable = widget.tiles.where((t) => t.open != null);
    return openable.where((t) => t.id == _selectedId).firstOrNull ??
        openable.where((t) => t.id == 'reports').firstOrNull ??
        openable.first;
  }

  void _select(_Tile t) {
    if (t.open == null) {
      _showComingSoon(context, t);
    } else {
      setState(() => _selectedId = t.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final selected = _selected;
    return Scaffold(
      body: Row(
        children: [
          _Sidebar(
            settings: widget.settings,
            tiles: widget.tiles,
            selectedId: selected.id,
            collapsed: _collapsed,
            onSelect: _select,
            onToggleCollapsed: () => setState(() => _collapsed = !_collapsed),
          ),
          // Switching screens: the new one fades in while sliding up a little.
          Expanded(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 280),
              switchInCurve: Curves.easeOutCubic,
              transitionBuilder: (child, animation) => FadeTransition(
                opacity: animation,
                child: SlideTransition(
                  position: Tween(begin: const Offset(0, 0.015), end: Offset.zero).animate(animation),
                  child: child,
                ),
              ),
              // A new key per screen so switching screens starts that screen fresh.
              child: KeyedSubtree(key: ValueKey('screen-${selected.id}'), child: selected.open!()),
            ),
          ),
        ],
      ),
    );
  }
}

/// Tiles shown under "Account" in the sidebar; the rest go under "Menu".
const _accountTileIds = {'staff', 'shop', 'backup'};

/// Labelled sidebar: logo and shop name, "Menu" and "Account" groups, then the
/// person, lock and the Light/Dark switch. Collapses to icons only.
class _Sidebar extends StatelessWidget {
  const _Sidebar({
    required this.settings,
    required this.tiles,
    required this.selectedId,
    required this.collapsed,
    required this.onSelect,
    required this.onToggleCollapsed,
  });
  final ShopSettings settings;
  final List<_Tile> tiles;
  final String selectedId;
  final bool collapsed;
  final ValueChanged<_Tile> onSelect;
  final VoidCallback onToggleCollapsed;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
        tween: Tween(end: collapsed ? 84 : 248),
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        // Labels only once there is room for them, so nothing overflows mid-animation.
        builder: (context, width, _) => _body(context, width, narrow: width < 200),
      );

  Widget _body(BuildContext context, double width, {required bool narrow}) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final menu = tiles.where((t) => !_accountTileIds.contains(t.id)).toList();
    final account = tiles.where((t) => _accountTileIds.contains(t.id)).toList();

    Widget group(String title, List<_Tile> items) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!narrow)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 16, 12, 6),
                child: Text(title, style: Theme.of(context).textTheme.labelMedium?.copyWith(color: scheme.outline)),
              )
            else
              const SizedBox(height: 12),
            for (final t in items)
              _NavItem(tile: t, selected: t.id == selectedId, collapsed: narrow, onTap: () => onSelect(t)),
          ],
        );

    return Container(
      width: width,
      clipBehavior: Clip.antiAlias,
      margin: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 16, 8, 4),
              child: Row(
                children: [
                  ShopLogo(bytes: settings.logo, size: 36),
                  if (!narrow) ...[
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        settings.shopName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            IconButton(
              key: const Key('nav-collapse'),
              tooltip: collapsed ? l10n.navExpand : l10n.navCollapse,
              icon: Icon(collapsed ? Icons.chevron_right : Icons.chevron_left),
              onPressed: onToggleCollapsed,
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                children: [
                  if (menu.isNotEmpty) group(l10n.navMenu, menu),
                  if (account.isNotEmpty) group(l10n.navAccount, account),
                ],
              ),
            ),
            const Divider(),
            Wrap(alignment: WrapAlignment.center, children: const [_UserMenu(), _LockButton()]),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 4, 10, 12),
              child: _ThemeToggle(compact: narrow),
            ),
          ],
        ),
      ),
    );
  }
}

/// One sidebar entry: icon and label; the selected one is a filled pill in the shop colour.
class _NavItem extends StatelessWidget {
  const _NavItem({required this.tile, required this.selected, required this.collapsed, required this.onTap});
  final _Tile tile;
  final bool selected;
  final bool collapsed;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final label = tile.title(context.l10n);
    final colour = selected ? scheme.onPrimary : scheme.onSurfaceVariant;
    final item = Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: Key('tile-${tile.id}'),
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            padding: EdgeInsets.symmetric(horizontal: collapsed ? 0 : 12, vertical: 10),
            decoration: BoxDecoration(
              color: selected ? scheme.primary : Colors.transparent,
              borderRadius: BorderRadius.circular(14),
              boxShadow: selected ? [BoxShadow(color: scheme.primary.withValues(alpha: 0.35), blurRadius: 16)] : null,
            ),
            child: Row(
              mainAxisAlignment: collapsed ? MainAxisAlignment.center : MainAxisAlignment.start,
              children: [
                Icon(tile.icon, size: 22, color: colour),
                if (!collapsed) ...[
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: colour, fontWeight: selected ? FontWeight.w700 : FontWeight.w500),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
    return Semantics(
      selected: selected,
      button: true,
      label: collapsed ? label : null,
      child: collapsed ? Tooltip(message: label, child: item) : item,
    );
  }
}

/// Light | Dark switch. The choice is saved for the logged-in person, and the
/// new look sweeps out from where they tapped (see ui/theme_sweep.dart).
class _ThemeToggle extends ConsumerWidget {
  const _ThemeToggle({this.compact = false});
  final bool compact;

  Future<void> _set(BuildContext context, WidgetRef ref, ThemeChoice choice, Offset at) async {
    final session = ref.read(sessionProvider);
    if (session == null || (session.user.themeChoice ?? ThemeChoice.dark) == choice) return;
    await ThemeSweep.run(context, at, () async {
      final user = await ref.read(staffServiceProvider).setOwnTheme(session, choice);
      ref.read(sessionProvider.notifier).updateUser(user);
    });
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final current = ref.watch(sessionProvider.select((s) => s?.user.themeChoice)) ?? ThemeChoice.dark;

    if (compact) {
      final next = current == ThemeChoice.dark ? ThemeChoice.light : ThemeChoice.dark;
      // The sweep starts from the middle of the button.
      return Builder(
        builder: (button) => IconButton(
          key: const Key('theme-toggle'),
          tooltip: next == ThemeChoice.light ? l10n.themeLight : l10n.themeDark,
          icon: Icon(current == ThemeChoice.dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined),
          onPressed: () {
            final box = button.findRenderObject()! as RenderBox;
            _set(context, ref, next, box.localToGlobal(box.size.center(Offset.zero)));
          },
        ),
      );
    }

    Widget option(ThemeChoice choice, IconData icon, String label) {
      final on = choice == current;
      return Expanded(
        child: GestureDetector(
          key: Key('theme-${choice.name}'),
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) => _set(context, ref, choice, d.globalPosition),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            padding: const EdgeInsets.symmetric(vertical: 8),
            decoration: BoxDecoration(
              color: on ? scheme.surfaceContainerHighest : Colors.transparent,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 16, color: on ? scheme.onSurface : scheme.outline),
                const SizedBox(width: 6),
                Text(label, style: TextStyle(color: on ? scheme.onSurface : scheme.outline)),
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Row(
        children: [
          option(ThemeChoice.light, Icons.light_mode_outlined, l10n.themeLight),
          option(ThemeChoice.dark, Icons.dark_mode_outlined, l10n.themeDark),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- shared

/// Account menu: who is logged in, change PIN, language.
class _UserMenu extends ConsumerWidget {
  const _UserMenu();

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
    final session = ref.watch(sessionProvider);
    if (session == null) return const SizedBox.shrink();
    return PopupMenuButton<String>(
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
    );
  }
}

class _LockButton extends ConsumerWidget {
  const _LockButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) => IconButton(
        key: const Key('home-lock'),
        tooltip: context.l10n.homeLock,
        icon: const Icon(Icons.lock_outline),
        onPressed: () => ref.read(sessionProvider.notifier).signOut(),
      );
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
