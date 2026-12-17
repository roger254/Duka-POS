import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/session.dart';
import '../backup/backup_screen.dart';
import '../data/database_provider.dart';
import '../hub/device_link.dart';
import '../hub/hub_config.dart';
import '../licence/licence.dart';
import '../shifts/shift_pass.dart';
import '../ui/common.dart';
import '../ui/labels.dart';

/// TEMPORARY (testing only): shows "Delete all data" in Shop settings, also in the Play
/// test build. Turn off with `--dart-define=DUKA_TEST_TOOLS=false`; remove before launch.
final resetDataEnabledProvider = Provider<bool>(
  (ref) => const bool.fromEnvironment('DUKA_TEST_TOOLS', defaultValue: true),
);

/// TEMPORARY: "Delete all data", so a tester can start again without uninstalling.
class ResetDataButton extends ConsumerStatefulWidget {
  const ResetDataButton({super.key});

  @override
  ConsumerState<ResetDataButton> createState() => _ResetDataButtonState();
}

class _ResetDataButtonState extends ConsumerState<ResetDataButton> {
  bool _busy = false;

  Future<void> _reset() async {
    final l10n = context.l10n;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.resetConfirmTitle),
        content: Text(l10n.resetConfirmBody),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: Text(l10n.commonCancel)),
          FilledButton(
            key: const Key('reset-confirm'),
            style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.resetDelete),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    final done = await runGuarded(context, () => wipeThisDevice(ref));
    if (mounted && !done) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    key: const Key('settings-reset-data'),
    style: OutlinedButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
    onPressed: _busy ? null : _reset,
    icon: const Icon(Icons.delete_forever_outlined),
    label: Text(context.l10n.resetDelete),
  );
}

/// Forgets the Hub, the device link and any shift pass, deletes the database file and
/// opens a fresh, empty one, so the app starts at the setup wizard. Backups are kept.
Future<void> wipeThisDevice(WidgetRef ref) async {
  await ref.read(hubConfigProvider.notifier).clear();
  await ref.read(deviceLinkProvider.notifier).unlink();
  await ref.read(shiftPassStoreProvider).clear();
  await ref.read(licenceProvider.notifier).clear();
  final where = await ref.read(backupLocationProvider.future);
  await ref.read(appDatabaseProvider).close();
  for (final suffix in ['', '-wal', '-shm', '-journal']) {
    final f = File('${where.database.path}$suffix');
    if (f.existsSync()) await f.delete();
  }
  ref.invalidate(appDatabaseProvider);
  ref.read(sessionProvider.notifier).signOut();
}
