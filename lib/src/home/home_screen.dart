import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/auth_providers.dart';
import '../auth/auth_service.dart';
import '../auth/permission.dart';
import '../auth/session.dart';
import '../auth/staff_screen.dart';
import '../data/database.dart';
import '../inventory/products_screen.dart';
import '../inventory/stock_in_screen.dart';
import '../inventory/stock_levels_screen.dart';
import '../shop/branding_widgets.dart';
import '../shop/shop_settings_screen.dart';
import '../ui/common.dart';

/// One tile on the home screen. A tile is shown only if the logged-in person
/// has [permission] (null = everyone).
class _Tile {
  const _Tile(this.id, this.title, this.icon, this.permission, {this.open, this.comingIn});
  final String id;
  final String title;
  final IconData icon;
  final Permission? permission;
  final Widget Function()? open;
  final String? comingIn;
}

final List<_Tile> _tiles = [
  const _Tile('sell', 'Sell', Icons.point_of_sale, Permission.sell, comingIn: 'Phase 2'),
  _Tile('products', 'Products', Icons.inventory_2_outlined, Permission.manageProducts, open: ProductsScreen.new),
  _Tile('stock-in', 'Receive stock', Icons.local_shipping_outlined, Permission.stockIn, open: StockInScreen.new),
  _Tile('stock-levels', 'Stock levels', Icons.bar_chart, Permission.viewStockLevels, open: StockLevelsScreen.new),
  const _Tile('reports', 'Reports', Icons.insights_outlined, Permission.viewReports, comingIn: 'Phase 4'),
  _Tile('staff', 'Staff', Icons.people_outline, Permission.manageUsers, open: StaffScreen.new),
  _Tile('shop', 'Shop settings', Icons.storefront_outlined, Permission.manageUsers, open: ShopSettingsScreen.new),
  const _Tile('backup', 'Backup', Icons.backup_outlined, Permission.backupRestore, comingIn: 'Phase 6'),
];

class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key, required this.settings});
  final ShopSettings settings;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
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
              if (v == 'pin') showDialog<void>(context: context, builder: (_) => const ChangeOwnPinDialog());
            },
            itemBuilder: (_) => [
              PopupMenuItem(enabled: false, child: Text('Logged in as ${session.user.name}')),
              const PopupMenuItem(value: 'pin', child: Text('Change my PIN')),
            ],
          ),
          IconButton(
            key: const Key('home-lock'),
            tooltip: 'Lock (log out)',
            icon: const Icon(Icons.lock_outline),
            onPressed: () => ref.read(sessionProvider.notifier).signOut(),
          ),
        ],
      ),
      body: visible.isEmpty
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text('You have no permissions yet. Ask the owner to give you access.', textAlign: TextAlign.center),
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
    final scheme = Theme.of(context).colorScheme;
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
            showMessage(context, '${t.title} is coming in ${t.comingIn}.');
          }
        },
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(t.icon, size: 48, color: scheme.onPrimaryContainer),
            const SizedBox(height: 12),
            Text(t.title, style: TextStyle(color: scheme.onPrimaryContainer, fontWeight: FontWeight.w600)),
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
    final session = ref.read(sessionProvider);
    if (session == null) return;
    if (_next.text != _again.text) {
      showMessage(context, 'The new PINs do not match.');
      return;
    }
    setState(() => _saving = true);
    // Checking the current PIN goes through login(), so wrong guesses count
    // towards the same lockout as the login screen.
    final check = await ref.read(authServiceProvider).login(session.user.id, _current.text);
    if (!mounted) return;
    if (check is! LoginOk) {
      setState(() => _saving = false);
      showMessage(context, check is LoginLockedOut ? 'Too many wrong PINs. Try again later.' : 'Current PIN is wrong.');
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
      messenger.showSnackBar(const SnackBar(content: Text('PIN changed.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Change my PIN'),
      content: SizedBox(
        width: 320,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            PinField(key: const Key('pin-current'), controller: _current, label: 'Current PIN'),
            PinField(key: const Key('pin-new'), controller: _next, label: 'New PIN'),
            PinField(key: const Key('pin-new-again'), controller: _again, label: 'New PIN again'),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(key: const Key('pin-save'), onPressed: _saving ? null : _save, child: const Text('Save')),
      ],
    );
  }
}
