import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';

import '../core/app_log.dart';
import '../core/app_log_service.dart';
import '../ui/common.dart';
import '../ui/labels.dart';
import '../ui/shell_scope.dart';

/// The app's own error trail: failures it handled quietly and never showed anyone.
///
/// An owner here sees what actually went wrong on this device (a till that never
/// syncs, a backup that keeps failing) instead of "it just stopped working", and can
/// share the list with whoever supports them.
final diagnosticsLogProvider = FutureProvider.autoDispose<List<AppLogEntry>>(
  (ref) async => ref.watch(appLogProvider).recent(),
);

class DiagnosticsScreen extends ConsumerWidget {
  const DiagnosticsScreen({super.key});

  /// Plain text of the whole list, for sharing.
  static String asText(List<AppLogEntry> entries) {
    final b = StringBuffer('Duka POS diagnostics\n\n');
    for (final e in entries) {
      b.writeln('[${e.at.toIso8601String()}] ${e.source}: ${e.message}');
      if (e.detail != null) b.writeln(e.detail);
      b.writeln();
    }
    return b.toString();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final log = ref.watch(diagnosticsLogProvider);
    final l10n = context.l10n;
    final m = MaterialLocalizations.of(context);

    return Scaffold(
      appBar: DukaAppBar(
        title: l10n.diagnosticsTitle,
        actions: [
          IconButton(
            key: const Key('diagnostics-clear'),
            tooltip: l10n.diagnosticsClear,
            icon: const Icon(Icons.delete_sweep_outlined),
            onPressed: () async {
              await ref.read(appLogProvider).clear();
              ref.invalidate(diagnosticsLogProvider);
            },
          ),
        ],
      ),
      body: log.when(
        loading: () => const SkeletonList(),
        error: (e, _) => EmptyState(icon: Icons.error_outline, text: '$e'),
        data: (entries) {
          if (entries.isEmpty) {
            return Center(
              child: EmptyState(icon: Icons.check_circle_outline, text: l10n.diagnosticsEmpty),
            );
          }
          return ListPanel(
            header: Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(l10n.diagnosticsCount(entries.length), style: Theme.of(context).textTheme.bodySmall),
                  ),
                  TextButton.icon(
                    key: const Key('diagnostics-share'),
                    onPressed: () => unawaited(
                      SharePlus.instance.share(ShareParams(text: asText(entries), subject: l10n.diagnosticsTitle)),
                    ),
                    icon: const Icon(Icons.ios_share, size: 18),
                    label: Text(l10n.commonShare),
                  ),
                ],
              ),
            ),
            itemCount: entries.length,
            itemBuilder: (context, i) {
              final e = entries[i];
              return ListTile(
                key: Key('diagnostics-row-$i'),
                contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                leading: InitialsBadge(icon: _iconFor(e.source), muted: true),
                title: Text(e.message, maxLines: 3, overflow: TextOverflow.ellipsis),
                subtitle: Text(
                  '${e.source} · ${m.formatShortDate(e.at)} ${m.formatTimeOfDay(TimeOfDay.fromDateTime(e.at))}',
                ),
                onTap: e.detail == null
                    ? null
                    : () => showDialog<void>(
                        context: context,
                        builder: (context) => AlertDialog(
                          title: Text(l10n.diagnosticsDetailTitle),
                          content: SingleChildScrollView(child: SelectableText(e.detail!)),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.of(context).pop(),
                              child: Text(MaterialLocalizations.of(context).okButtonLabel),
                            ),
                          ],
                        ),
                      ),
              );
            },
          );
        },
      ),
    );
  }

  static IconData _iconFor(String source) => switch (source) {
    'sync' => Icons.sync_problem,
    'backup' => Icons.backup_outlined,
    'push' => Icons.notifications_off_outlined,
    'hub' => Icons.cloud_off_outlined,
    'image' => Icons.image_outlined,
    'ui' => Icons.warning_amber_rounded,
    _ => Icons.bug_report_outlined,
  };
}
