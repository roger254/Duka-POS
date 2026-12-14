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
class DemoDataButton extends ConsumerStatefulWidget {
  const DemoDataButton({super.key});

  @override
  ConsumerState<DemoDataButton> createState() => _DemoDataButtonState();
}

class _DemoDataButtonState extends ConsumerState<DemoDataButton> {
  bool _loading = false;

  Future<void> _load() async {
    final l10n = context.l10n;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.demoConfirmTitle),
        content: Text(l10n.demoConfirmBody),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: Text(l10n.commonCancel)),
          FilledButton(
            key: const Key('demo-confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.demoLoad),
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
      count = await DemoData(ref.read(appDatabaseProvider), ref.read(staffServiceProvider)).load(session);
    });
    if (!mounted) return;
    setState(() => _loading = false);
    if (done) showMessage(context, l10n.demoLoaded(count));
  }

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
        key: const Key('settings-demo-data'),
        onPressed: _loading ? null : _load,
        icon: _loading
            ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.science_outlined),
        label: Text(context.l10n.demoLoad),
      );
}
