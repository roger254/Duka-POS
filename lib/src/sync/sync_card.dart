import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../hub/device_link.dart';
import '../hub/hub_client.dart';
import '../hub/hub_config.dart';
import '../ui/common.dart';
import '../ui/labels.dart';
import 'sync_engine.dart';

/// Shop settings card: switch on sending this till's records to the Hub, see how many
/// changes wait, and send them now. Hidden until the Hub is set up or this device joined a
/// shop (a phone has a device link but no Hub API key).
class SyncCard extends ConsumerStatefulWidget {
  const SyncCard({super.key});

  @override
  ConsumerState<SyncCard> createState() => _SyncCardState();
}

class _SyncCardState extends ConsumerState<SyncCard> {
  bool _busy = false;

  Future<void> _run(Future<void> Function() work) async {
    setState(() => _busy = true);
    try {
      await runGuarded(context, work);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// First time: this till registers itself with the Hub (API key), keeps the device
  /// token, and sends everything it has.
  Future<void> _turnOn(HubConfig? config) => _run(() async {
    final engine = ref.read(syncEngineProvider);
    final saved = ref.read(deviceLinkProvider).value;
    final link =
        saved ?? await ref.read(hubClientProvider).registerSelf(config!, deviceName: context.l10n.syncTillName);
    await engine.enable(receiptPrefix: link.receiptPrefix);
    // Saving the link starts the background sync too; runs never overlap.
    if (saved == null) await ref.read(deviceLinkProvider.notifier).link(link);
    await engine.syncNow(link);
  });

  Future<void> _syncNow() => _run(() async {
    final link = ref.read(deviceLinkProvider).value;
    if (link == null) return;
    await ref.read(syncEngineProvider).syncNow(link);
  });

  @override
  Widget build(BuildContext context) {
    final config = ref.watch(hubConfigProvider).value;
    if (config == null && ref.watch(deviceLinkProvider).value == null) return const SizedBox.shrink();
    final status = ref.watch(syncStatusProvider).value;
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final m = MaterialLocalizations.of(context);
    final last = status?.lastSyncAt;

    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: SectionCard(
        key: const Key('sync-card'),
        icon: Icons.sync,
        title: l10n.syncTitle,
        hint: l10n.syncHint,
        children: [
          if (status == null)
            const LinearProgressIndicator()
          else if (!status.enabled)
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                key: const Key('sync-turn-on'),
                onPressed: _busy ? null : () => _turnOn(config),
                icon: const Icon(Icons.cloud_upload_outlined),
                label: Text(l10n.syncTurnOn),
              ),
            )
          else ...[
            Text(
              key: const Key('sync-status'),
              [
                status.pending == 0 ? l10n.syncUpToDate : l10n.syncPending(status.pending),
                if (last != null)
                  l10n.syncLastAt('${m.formatShortDate(last)} ${m.formatTimeOfDay(TimeOfDay.fromDateTime(last))}'),
              ].join(' · '),
            ),
            if (status.lastError != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  status.lastError!,
                  key: const Key('sync-error'),
                  style: TextStyle(color: scheme.error),
                ),
              ),
            for (final (key, text) in [
              if (status.refusedProducts > 0)
                ('sync-refused-products', l10n.syncRefusedProducts(status.refusedProducts)),
              if (status.refusedSales > 0) ('sync-refused-sales', l10n.syncRefusedSales(status.refusedSales)),
            ])
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  text,
                  key: Key(key),
                  style: TextStyle(color: scheme.error),
                ),
              ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                key: const Key('sync-now'),
                onPressed: _busy ? null : _syncNow,
                icon: _busy
                    ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.sync),
                label: Text(l10n.syncNow),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
