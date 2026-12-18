import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../auth/session.dart';
import '../core/app_log_service.dart';
import '../core/errors.dart';
import '../data/database_provider.dart';
import '../ui/common.dart';
import '../ui/labels.dart';
import '../ui/shell_scope.dart';
import 'backup_service.dart';

/// Where the database file and the backups folder are (application support dir,
/// see data/connection.dart). Tests override this with a temporary folder.
final backupLocationProvider = FutureProvider<({File database, Directory folder})>((ref) async {
  final dir = await getApplicationSupportDirectory();
  final sep = Platform.pathSeparator;
  return (database: File('${dir.path}${sep}duka_pos.sqlite'), folder: Directory('${dir.path}${sep}backups'));
});

final backupServiceProvider = FutureProvider<BackupService>((ref) async {
  final where = await ref.watch(backupLocationProvider.future);
  return BackupService(ref.watch(appDatabaseProvider), databaseFile: where.database, backupDir: where.folder);
});

final backupListProvider = FutureProvider.autoDispose<List<BackupInfo>>(
  (ref) async => (await ref.watch(backupServiceProvider.future)).list(),
);

/// The daily automatic backup, started when someone logs in. Never stops the
/// login: if it fails (full disk, no folder) it is only logged.
Future<void> runDailyBackup(WidgetRef ref) async {
  try {
    final service = await ref.read(backupServiceProvider.future);
    await service.dailyBackupIfDue();
    ref.invalidate(backupListProvider);
  } catch (e, s) {
    debugPrint('Automatic backup failed: $e');
    // A backup that never runs is only noticed when it is needed. Keep the reason.
    logQuietly(ref.read(appLogProvider), 'backup', e, s);
  }
}

/// Checks [file] and returns what it holds, or shows why it can't be restored and returns null.
BackupCheck? checkBackupOrSay(BuildContext context, WidgetRef ref, File file) {
  try {
    return BackupService.check(file, newestSchema: ref.read(appDatabaseProvider).schemaVersion);
  } on UserInputException catch (e) {
    showMessage(context, e.message);
    return null;
  }
}

/// "Restore this backup?" with what is in it, and [warning] about what is replaced.
Future<bool> confirmRestore(BuildContext context, BackupCheck check, {required String warning}) async {
  final l10n = context.l10n;
  final material = MaterialLocalizations.of(context);
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      icon: Icon(Icons.warning_amber_rounded, color: Theme.of(context).colorScheme.error),
      title: Text(l10n.backupRestoreTitle),
      content: Text(
        [
          l10n.backupRestoreShop(check.shopName),
          l10n.backupRestoreSales(check.saleCount),
          if (check.lastSaleAt case final t?)
            l10n.backupRestoreLastSale(
              '${material.formatMediumDate(t)} ${material.formatTimeOfDay(TimeOfDay.fromDateTime(t))}',
            ),
          '',
          warning,
        ].join('\n'),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(false), child: Text(l10n.commonCancel)),
        FilledButton(
          key: const Key('backup-restore-confirm'),
          style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(l10n.backupRestore),
        ),
      ],
    ),
  );
  return ok == true;
}

/// Puts [file] in place of the database and opens a fresh connection on it.
/// Everyone logs in again (the staff in the backup may differ).
Future<void> swapInBackup(WidgetRef ref, File file) async {
  final db = ref.read(appDatabaseProvider);
  final where = await ref.read(backupLocationProvider.future);
  await BackupService.replaceDatabaseFile(file, where.database, closeDatabase: db.close);
  ref.invalidate(appDatabaseProvider);
  ref.read(sessionProvider.notifier).signOut();
}

class BackupScreen extends ConsumerStatefulWidget {
  const BackupScreen({super.key});

  @override
  ConsumerState<BackupScreen> createState() => _BackupScreenState();
}

class _BackupScreenState extends ConsumerState<BackupScreen> {
  bool _busy = false;

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _busy = true);
    try {
      await runGuarded(context, action);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _backupNow() => _run(() async {
    final session = ref.read(sessionProvider)!;
    final info = await (await ref.read(backupServiceProvider.future)).backupNow(session);
    ref.invalidate(backupListProvider);
    if (mounted) showMessage(context, context.l10n.backupDone(info.name));
  });

  Future<void> _saveCopy(BackupInfo b) => _run(() async {
    final title = context.l10n.backupSaveCopy;
    final saved = await FilePicker.saveFile(fileName: b.name, bytes: await b.file.readAsBytes(), dialogTitle: title);
    if (saved != null && mounted) showMessage(context, context.l10n.backupSaved);
  });

  Future<void> _share(BackupInfo b) => _run(() async {
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(b.file.path, mimeType: 'application/octet-stream')],
        subject: b.name,
      ),
    );
  });

  Future<void> _restoreFromFile() async {
    final picked = await FilePicker.pickFile(dialogTitle: context.l10n.backupRestoreFile);
    final path = picked?.path;
    if (path != null && mounted) await _restore(File(path));
  }

  Future<void> _restore(File file) async {
    final check = checkBackupOrSay(context, ref, file);
    if (check == null || !await confirmRestore(context, check, warning: context.l10n.backupRestoreWarning)) return;
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final done = context.l10n.backupRestored;
    await _run(() async {
      final session = ref.read(sessionProvider)!;
      await (await ref.read(backupServiceProvider.future)).safetyCopyBeforeRestore(session);
      await swapInBackup(ref, file);
      messenger.showSnackBar(SnackBar(content: Text(done)));
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final list = ref.watch(backupListProvider);
    final material = MaterialLocalizations.of(context);
    String when(DateTime t) =>
        '${material.formatMediumDate(t)}, ${material.formatTimeOfDay(TimeOfDay.fromDateTime(t))}';

    final latest = list.value?.firstOrNull;
    final fresh = latest != null && DateTime.now().difference(latest.takenAt) < const Duration(days: 1);

    return Scaffold(
      appBar: DukaAppBar(title: l10n.tileBackup),
      body: FormWidth(
        maxWidth: 760,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Card(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          fresh ? Icons.verified_outlined : Icons.warning_amber_rounded,
                          color: fresh ? scheme.primary : scheme.error,
                          size: 28,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            latest == null ? l10n.backupNone : l10n.backupLast(when(latest.takenAt)),
                            key: const Key('backup-status'),
                            style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Text(l10n.backupExplain, style: theme.textTheme.bodyMedium),
                    const SizedBox(height: 16),
                    Wrap(
                      spacing: 12,
                      runSpacing: 8,
                      children: [
                        FilledButton.icon(
                          key: const Key('backup-now'),
                          onPressed: _busy ? null : _backupNow,
                          icon: _busy
                              ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                              : const Icon(Icons.backup_outlined),
                          label: Text(l10n.backupNow),
                        ),
                        OutlinedButton.icon(
                          key: const Key('backup-restore-file'),
                          onPressed: _busy ? null : _restoreFromFile,
                          icon: const Icon(Icons.settings_backup_restore),
                          label: Text(l10n.backupRestoreFile),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 20),
            Text(l10n.backupListTitle, style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            list.when(
              loading: () => const LinearProgressIndicator(),
              error: (e, _) => Text(l10n.loadFailed('$e')),
              data: (items) => items.isEmpty
                  ? Text(l10n.backupNone)
                  : Card(
                      margin: EdgeInsets.zero,
                      child: Column(
                        children: [
                          for (final (i, b) in items.indexed)
                            ListTile(
                              key: Key('backup-item-$i'),
                              leading: Icon(b.automatic ? Icons.schedule : Icons.save_outlined),
                              title: Text(when(b.takenAt)),
                              subtitle: Text(
                                '${b.automatic ? l10n.backupAutomatic : l10n.backupManual} · ${_size(b.bytes)}',
                              ),
                              trailing: PopupMenuButton<String>(
                                key: Key('backup-menu-$i'),
                                enabled: !_busy,
                                onSelected: (v) => switch (v) {
                                  'save' => _saveCopy(b),
                                  'share' => _share(b),
                                  _ => _restore(b.file),
                                },
                                itemBuilder: (context) => [
                                  PopupMenuItem(value: 'save', child: Text(l10n.backupSaveCopy)),
                                  PopupMenuItem(value: 'share', child: Text(l10n.backupShare)),
                                  PopupMenuItem(
                                    key: Key('backup-restore-$i'),
                                    value: 'restore',
                                    child: Text(l10n.backupRestore),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
            ),
            const SizedBox(height: 16),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.lock_outline, size: 18, color: scheme.onSurfaceVariant),
                const SizedBox(width: 8),
                Expanded(child: Text(l10n.backupPrivacy, style: theme.textTheme.bodySmall)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  static String _size(int bytes) =>
      bytes >= 1024 * 1024 ? '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB' : '${(bytes / 1024).ceil()} KB';
}
