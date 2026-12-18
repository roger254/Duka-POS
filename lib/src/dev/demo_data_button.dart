import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/auth_providers.dart';
import '../auth/session.dart';
import '../data/database_provider.dart';
import '../ui/common.dart';
import '../ui/labels.dart';
import 'demo_data.dart';

/// "Load demo data" in Shop settings. The screen only shows it in debug builds
/// (`kDebugMode`), so a shop's real till never has it.
///
/// Two buttons: products and stock only (quick, for the products screens), and the
/// full load (products, stock, two cashiers and about six weeks of sales) for the
/// reports and anything else that needs history.
class DemoDataButton extends ConsumerStatefulWidget {
  const DemoDataButton({super.key});

  @override
  ConsumerState<DemoDataButton> createState() => _DemoDataButtonState();
}

class _DemoDataButtonState extends ConsumerState<DemoDataButton> {
  bool _loading = false;

  /// [full] = the full load (history + staff); otherwise products and stock only.
  Future<void> _load({required bool full}) async {
    final l10n = context.l10n;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(full ? l10n.demoConfirmTitle : l10n.demoProductsConfirmTitle),
        content: Text(full ? l10n.demoConfirmBody : l10n.demoProductsConfirmBody),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: Text(l10n.commonCancel)),
          FilledButton(
            key: const Key('demo-confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(full ? l10n.demoLoad : l10n.demoLoadProducts),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final session = ref.read(sessionProvider);
    if (session == null) return;

    setState(() => _loading = true);
    var count = 0;
    final done = await runGuarded(context, () async {
      final demo = DemoData(ref.read(appDatabaseProvider), ref.read(staffServiceProvider));
      count = full ? await demo.load(session) : await demo.loadProducts(session);
    });
    if (!mounted) return;
    setState(() => _loading = false);
    if (done) showMessage(context, full ? l10n.demoLoaded(count) : l10n.demoProductsLoaded(count));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    Widget spinner() => _loading
        ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
        : const Icon(Icons.science_outlined);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        OutlinedButton.icon(
          key: const Key('settings-demo-products'),
          onPressed: _loading ? null : () => _load(full: false),
          icon: spinner(),
          label: Text(l10n.demoLoadProducts),
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          key: const Key('settings-demo-data'),
          onPressed: _loading ? null : () => _load(full: true),
          icon: spinner(),
          label: Text(l10n.demoLoad),
        ),
      ],
    );
  }
}
