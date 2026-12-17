import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../auth/auth_providers.dart';
import '../auth/auth_service.dart';
import '../auth/permission.dart';
import '../auth/session.dart';
import '../auth/staff_screen.dart';
import '../backup/backup_screen.dart';
import '../core/money.dart';
import '../dashboard/dashboard_screen.dart';
import '../data/database.dart';
import '../hub/hub_status.dart';
import '../hub/offline_sales_screen.dart';
import '../inventory/inventory_widgets.dart';
import '../inventory/products_screen.dart';
import '../inventory/stock_in_screen.dart';
import '../inventory/stock_levels_screen.dart';
import '../licence/licence.dart';
import '../licence/licence_widgets.dart';
import '../reports/reports_screen.dart';
import '../sales/sales_providers.dart';
import '../sales/sales_screen.dart';
import '../sales/sell_screen.dart';
import '../shop/branding_widgets.dart';
import '../shop/shop_settings_screen.dart';
import '../ui/common.dart';
import '../ui/labels.dart';
import '../ui/shell_scope.dart';
import '../ui/theme.dart';
import '../ui/theme_sweep.dart';

/// One tile on the home screen. A tile is shown only if the logged-in person
/// has [permission] (null = everyone); [open] builds its screen.
class _Tile {
  const _Tile(this.id, this.title, this.icon, this.permission, {required this.open});
  final String id;
  final String Function(AppLocalizations) title;
  final IconData icon;
  final Permission? permission;
  final Widget Function() open;
}

// `(l) => l.tileSell` is a small function (a lambda), so the title is looked up
// in the current language each time the screen is drawn.
final List<_Tile> _tiles = [
  _Tile(
    'dashboard',
    (l) => l.tileDashboard,
    Icons.space_dashboard_outlined,
    Permission.viewReports,
    open: DashboardScreen.new,
  ),
  _Tile('sell', (l) => l.tileSell, Icons.point_of_sale, Permission.sell, open: SellScreen.new),
  _Tile('sales', (l) => l.tileSales, Icons.receipt_long_outlined, Permission.sell, open: SalesScreen.new),
  _Tile(
    'products',
    (l) => l.tileProducts,
    Icons.inventory_2_outlined,
    Permission.manageProducts,
    open: ProductsScreen.new,
  ),
  _Tile('stock-in', (l) => l.tileStockIn, Icons.local_shipping_outlined, Permission.stockIn, open: StockInScreen.new),
  _Tile(
    'stock-levels',
    (l) => l.tileStockLevels,
    Icons.bar_chart,
    Permission.viewStockLevels,
    open: StockLevelsScreen.new,
  ),
  _Tile('reports', (l) => l.tileReports, Icons.insights_outlined, Permission.viewReports, open: ReportsScreen.new),
  _Tile('staff', (l) => l.tileStaff, Icons.people_outline, Permission.manageUsers, open: StaffScreen.new),
  _Tile(
    'shop',
    (l) => l.tileShopSettings,
    Icons.storefront_outlined,
    Permission.manageUsers,
    open: ShopSettingsScreen.new,
  ),
  _Tile('backup', (l) => l.tileBackup, Icons.backup_outlined, Permission.backupRestore, open: BackupScreen.new),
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

// ---------------------------------------------------------------- today strip

/// "Today: 12 sales · KES 4,300 | Low stock (3)". Each part opens its screen.
/// Cashiers see their own sales only (the sales provider applies that rule).
class _TodayStrip extends ConsumerWidget {
  const _TodayStrip({required this.onSales, required this.onLowStock, this.vertical = false});
  final VoidCallback onSales;
  final VoidCallback onLowStock;

  /// Stacked (sidebar) instead of side by side (phone home).
  final bool vertical;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final session = ref.watch(sessionProvider)!;
    final scheme = Theme.of(context).colorScheme;
    final now = DateTime.now();
    final sales = session.can(Permission.sell)
        ? ref.watch(salesOfDayProvider(DateTime(now.year, now.month, now.day))).value
        : null;
    final low = session.can(Permission.viewStockLevels)
        ? ref.watch(productListProvider((search: '', includeInactive: false, lowOnly: true))).value?.length
        : null;
    final licence = licenceNotice(l10n, ref.watch(licenceViewProvider));
    // Owner only: sales tills made offline, waiting to be checked.
    final offline = ref.watch(offlineSalesProvider).value?.count ?? 0;
    if (sales == null && low == null && licence == null && offline == 0) return const SizedBox.shrink();

    final parts = <Widget>[
      if (licence != null)
        _StripChip(
          key: const Key('licence-notice'),
          icon: Icons.workspace_premium_outlined,
          text: licence,
          colour: ref.watch(readOnlyProvider) ? scheme.error : scheme.tertiary,
          onTap: () => showMessage(context, l10n.licenceReadOnlyBody),
        ),
      if (offline > 0)
        _StripChip(
          key: const Key('offline-sales-notice'),
          icon: Icons.cloud_sync_outlined,
          text: l10n.offlineSalesNotice(offline),
          colour: scheme.tertiary,
          onTap: () async {
            await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const OfflineSalesScreen()));
            ref.invalidate(offlineSalesProvider);
          },
        ),
      if (sales != null)
        _StripChip(
          key: const Key('today-sales'),
          icon: Icons.payments_outlined,
          text: () {
            final paid = sales.where((s) => s.sale.status == SaleStatus.paid);
            final total = paid.fold(Money.zero, (sum, s) => sum + Money.cents(s.sale.totalCents));
            return '${l10n.homeToday}: ${l10n.salesDaySummary(paid.length, total.format())}';
          }(),
          colour: scheme.primary,
          onTap: onSales,
        ),
      if (low != null && low > 0)
        _StripChip(
          key: const Key('today-low-stock'),
          icon: Icons.warning_amber_rounded,
          text: l10n.stockLowStockCount(low),
          colour: scheme.error,
          onTap: onLowStock,
        ),
    ];
    return vertical
        ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: parts)
        : Wrap(spacing: 8, runSpacing: 8, children: parts);
  }
}

class _StripChip extends StatelessWidget {
  const _StripChip({super.key, required this.icon, required this.text, required this.colour, required this.onTap});
  final IconData icon;
  final String text;
  final Color colour;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Material(
      color: colour.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18, color: colour),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  text,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: colour, fontWeight: FontWeight.w600, fontSize: 13),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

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
        leading: Padding(
          padding: const EdgeInsets.all(8),
          child: ShopLogo(bytes: settings.logo, size: 40),
        ),
        title: Row(
          children: [
            Flexible(child: Text(settings.shopName, overflow: TextOverflow.ellipsis)),
            const SizedBox(width: 8),
            const HubStatusDot(),
          ],
        ),
        actions: const [_ThemeToggle(compact: true), _UserMenu(), _LockButton()],
      ),
      body: tiles.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(l10n.homeNoPermissions, textAlign: TextAlign.center),
              ),
            )
          : CustomScrollView(
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  sliver: SliverToBoxAdapter(
                    child: _TodayStrip(
                      onSales: () => _push(context, const SalesScreen()),
                      onLowStock: () => _push(context, const StockLevelsScreen(lowOnly: true)),
                    ),
                  ),
                ),
                SliverPadding(
                  padding: const EdgeInsets.all(16),
                  sliver: SliverGrid.extent(
                    maxCrossAxisExtent: 220,
                    mainAxisSpacing: 12,
                    crossAxisSpacing: 12,
                    children: [for (final t in tiles) HoverLift(child: _tileCard(context, t))],
                  ),
                ),
              ],
            ),
    );
  }

  static void _push(BuildContext context, Widget screen) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen));

  /// Opens [t] on top of home. Shortcuts inside it (e.g. on the Dashboard) can
  /// open other allowed screens the same way.
  void _openTile(BuildContext context, _Tile t) {
    void open(String id) {
      final next = tiles.where((x) => x.id == id).firstOrNull;
      if (next != null && context.mounted) _openTile(context, next);
    }

    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ShellScope(open: open, child: t.open()),
      ),
    );
  }

  Widget _tileCard(BuildContext context, _Tile t) {
    final scheme = Theme.of(context).colorScheme;
    final title = t.title(context.l10n);
    return Card(
      child: InkWell(
        key: Key('tile-${t.id}'),
        borderRadius: BorderRadius.circular(kCardRadius),
        onTap: () => _openTile(context, t),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: scheme.primary.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Icon(t.icon, size: 28, color: scheme.primary),
            ),
            const SizedBox(height: 12),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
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
    final tiles = widget.tiles;
    return tiles.where((t) => t.id == _selectedId).firstOrNull ??
        tiles.where((t) => t.id == 'dashboard').firstOrNull ??
        tiles.first;
  }

  void _select(_Tile t) => setState(() => _selectedId = t.id);

  void _openId(String id) {
    if (widget.tiles.any((t) => t.id == id)) setState(() => _selectedId = id);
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
              child: KeyedSubtree(
                key: ValueKey('screen-${selected.id}'),
                child: ShellScope(trailing: const _HeaderTrailing(), open: _openId, child: selected.open()),
              ),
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
    tween: Tween(end: collapsed ? 84 : 264),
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
    _Tile? byId(String id) => tiles.where((t) => t.id == id).firstOrNull;

    // Flat white panel joined to the window's left edge, with a hairline on its right.
    return Container(
      width: width,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: scheme.surfaceContainer,
        border: Border(right: BorderSide(color: scheme.outlineVariant)),
      ),
      child: SafeArea(
        child: Column(
          children: [
            // Same height as the top bar so the two line up.
            Container(
              height: DukaAppBar.height,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: scheme.outlineVariant)),
              ),
              child: Row(
                mainAxisAlignment: narrow ? MainAxisAlignment.center : MainAxisAlignment.start,
                children: [
                  ShopLogo(bytes: settings.logo, size: 42),
                  if (!narrow) ...[
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            settings.shopName.toUpperCase(),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14, height: 1.2),
                          ),
                          Text(l10n.appTitle, style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (!narrow)
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 0),
                child: _TodayStrip(
                  vertical: true,
                  onSales: () {
                    if (byId('sales') case final t?) onSelect(t);
                  },
                  onLowStock: () {
                    if (byId('stock-levels') case final t?) onSelect(t);
                  },
                ),
              ),
            IconButton(
              key: const Key('nav-collapse'),
              tooltip: collapsed ? l10n.navExpand : l10n.navCollapse,
              icon: Icon(collapsed ? Icons.chevron_right : Icons.chevron_left),
              onPressed: onToggleCollapsed,
            ),
            Expanded(
              child: _NavList(
                groups: [if (menu.isNotEmpty) (l10n.navMenu, menu), if (account.isNotEmpty) (l10n.navAccount, account)],
                selectedId: selectedId,
                narrow: narrow,
                onSelect: onSelect,
              ),
            ),
            const Divider(),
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

/// The sidebar's groups of entries. One filled pill in the shop colour sits
/// behind the selected entry and slides to the next one when the selection changes.
class _NavList extends StatefulWidget {
  const _NavList({required this.groups, required this.selectedId, required this.narrow, required this.onSelect});
  final List<(String, List<_Tile>)> groups;
  final String selectedId;
  final bool narrow;
  final ValueChanged<_Tile> onSelect;

  @override
  State<_NavList> createState() => _NavListState();
}

class _NavListState extends State<_NavList> {
  final _stack = GlobalKey();
  final _items = <String, GlobalKey>{};
  ({double top, double height})? _pill;

  GlobalKey _keyFor(String id) => _items.putIfAbsent(id, GlobalKey.new);

  /// After layout: where is the selected entry? Move the pill there.
  void _measure() {
    if (!mounted) return;
    final stack = _stack.currentContext?.findRenderObject() as RenderBox?;
    final item = _items[widget.selectedId]?.currentContext?.findRenderObject() as RenderBox?;
    if (stack == null || item == null || !stack.hasSize || !item.hasSize) return;
    final top = item.localToGlobal(Offset.zero, ancestor: stack).dy;
    final pill = (top: top, height: item.size.height);
    if (pill != _pill) setState(() => _pill = pill);
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
    final scheme = Theme.of(context).colorScheme;
    final pill = _pill;
    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: Stack(
        key: _stack,
        children: [
          if (pill != null)
            AnimatedPositioned(
              duration: const Duration(milliseconds: 260),
              curve: Curves.easeOutCubic,
              left: 0,
              right: 0,
              top: pill.top,
              height: pill.height,
              // Soft tint of the shop colour with a solid bar on its right edge.
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Container(
                    width: 3,
                    decoration: BoxDecoration(
                      color: scheme.primary,
                      borderRadius: const BorderRadius.horizontal(left: Radius.circular(3)),
                    ),
                  ),
                ),
              ),
            ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (title, items) in widget.groups) ...[
                if (!widget.narrow)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 16, 12, 6),
                    child: Text(
                      title.toUpperCase(),
                      style: Theme.of(context).textTheme.labelSmall
                          ?.copyWith(color: scheme.onSurfaceVariant, letterSpacing: 0.8, fontWeight: FontWeight.w600),
                    ),
                  )
                else
                  const SizedBox(height: 12),
                for (final t in items)
                  _NavItem(
                    tile: t,
                    boxKey: _keyFor(t.id),
                    selected: t.id == widget.selectedId,
                    collapsed: widget.narrow,
                    onTap: () => widget.onSelect(t),
                  ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

/// One sidebar entry: icon and label. The selected one has light text on the
/// sliding pill drawn by [_NavList]; others get a faint highlight under the mouse.
class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.tile,
    required this.boxKey,
    required this.selected,
    required this.collapsed,
    required this.onTap,
  });
  final _Tile tile;
  final GlobalKey boxKey;
  final bool selected;
  final bool collapsed;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final label = tile.title(context.l10n);
    final colour = selected ? scheme.primary : scheme.onSurfaceVariant;
    final item = Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: Key('tile-${tile.id}'),
          borderRadius: BorderRadius.circular(10),
          hoverColor: scheme.primary.withValues(alpha: 0.06),
          onTap: onTap,
          child: Container(
            key: boxKey,
            padding: EdgeInsets.symmetric(horizontal: collapsed ? 0 : 12, vertical: 10),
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
                      style: TextStyle(color: colour, fontWeight: selected ? FontWeight.w600 : FontWeight.w500),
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

/// Right side of the wide-layout header: Hub dot, account block, lock.
class _HeaderTrailing extends StatelessWidget {
  const _HeaderTrailing();

  @override
  Widget build(BuildContext context) {
    return const Row(
      mainAxisSize: MainAxisSize.min,
      children: [HubStatusDot(), SizedBox(width: 12), _UserMenu(rich: true), SizedBox(width: 4), _LockButton()],
    );
  }
}

class _UserBlock extends StatelessWidget {
  const _UserBlock({required this.name, required this.role});
  final String name;
  final String role;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(name, style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
              if (role.isNotEmpty) Text(role, style: text.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
            ],
          ),
          const SizedBox(width: 10),
          InitialsBadge(name: name),
        ],
      ),
    );
  }
}

/// Account menu: who is logged in, change PIN, language.
class _UserMenu extends ConsumerWidget {
  const _UserMenu({this.rich = false});

  /// Wide header style: name, role and initials avatar instead of an icon.
  final bool rich;

  static String roleOf(AppLocalizations l10n, Session session) {
    if (session.user.isOwner) return l10n.roleOwner;
    final p = session.permissions;
    final preset = RolePreset.values
        .where((r) => r.permissions.length == p.length && r.permissions.containsAll(p))
        .firstOrNull;
    return preset == null ? '' : l10n.role(preset);
  }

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
      icon: rich ? null : const Icon(Icons.account_circle_outlined),
      position: PopupMenuPosition.under,
      child: rich ? _UserBlock(name: session.user.name, role: roleOf(l10n, session)) : null,
      onSelected: (v) {
        switch (v) {
          case 'pin':
            showDialog<void>(context: context, builder: (_) => const ChangeOwnPinDialog());
          case 'en' || 'sw':
            _setLanguage(context, ref, v);
          case 'contrast':
            runGuarded(context, () async {
              final user = await ref.read(staffServiceProvider).setOwnHighContrast(session, !session.user.highContrast);
              ref.read(sessionProvider.notifier).updateUser(user);
            });
        }
      },
      itemBuilder: (_) => [
        PopupMenuItem(enabled: false, child: Text(l10n.homeLoggedInAs(session.user.name))),
        PopupMenuItem(value: 'pin', child: Text(l10n.homeChangePin)),
        CheckedPopupMenuItem(
          key: const Key('high-contrast'),
          value: 'contrast',
          checked: session.user.highContrast,
          child: Tooltip(message: l10n.themeHighContrastHint, child: Text(l10n.themeHighContrast)),
        ),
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
