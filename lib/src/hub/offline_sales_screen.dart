import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../auth/session.dart';
import '../core/money.dart';
import '../ui/common.dart';
import '../ui/labels.dart';
import 'hub_client.dart';
import 'hub_config.dart';

/// Sales tills made offline that the owner hasn't checked yet (docs/Hub_Required_Plan.md,
/// phase C). Null when this device can't ask: not the owner, or no Hub key, or offline.
final offlineSalesProvider = FutureProvider.autoDispose<OfflineSales?>((ref) async {
  final owner = ref.watch(sessionProvider.select((s) => s?.user.isOwner ?? false));
  final config = await ref.watch(hubConfigProvider.future);
  if (!owner || config == null) return null;
  try {
    return await ref.read(hubClientProvider).getOfflineSales(config);
  } on Object {
    return null; // offline or an older Hub: just don't show the notice
  }
});

/// The owner checks offline sales and accepts them, one by one or all at once.
class OfflineSalesScreen extends ConsumerStatefulWidget {
  const OfflineSalesScreen({super.key});

  @override
  ConsumerState<OfflineSalesScreen> createState() => _OfflineSalesScreenState();
}

class _OfflineSalesScreenState extends ConsumerState<OfflineSalesScreen> {
  bool _busy = false;

  Future<void> _accept(List<String>? uuids) async {
    final config = ref.read(hubConfigProvider).value;
    if (config == null) return;
    setState(() => _busy = true);
    await runGuarded(context, () async {
      await ref.read(hubClientProvider).acceptOfflineSales(config, saleUuids: uuids);
      ref.invalidate(offlineSalesProvider);
    });
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _acceptAll(int count) async {
    final l10n = context.l10n;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        content: Text(l10n.offlineSalesAcceptAllConfirm(count)),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: Text(l10n.commonCancel)),
          FilledButton(
            key: const Key('offline-accept-all-confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.offlineSalesAcceptAll),
          ),
        ],
      ),
    );
    if (ok == true) await _accept(null);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final data = ref.watch(offlineSalesProvider);
    final count = data.value?.count ?? 0;
    final when = DateFormat('d MMM, HH:mm', Localizations.localeOf(context).toString());
    final muted = TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant);
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.offlineSalesTitle),
        actions: [
          if (count > 0)
            TextButton(
              key: const Key('offline-accept-all'),
              onPressed: _busy ? null : () => _acceptAll(count),
              child: Text(l10n.offlineSalesAcceptAll),
            ),
        ],
      ),
      body: data.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('$e')),
        data: (offline) {
          final sales = offline?.sales ?? const <OfflineSale>[];
          if (sales.isEmpty) return EmptyState(icon: Icons.task_alt, text: l10n.offlineSalesEmpty);
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text(l10n.offlineSalesHint, style: muted),
              const SizedBox(height: 12),
              for (final s in sales)
                Card(
                  key: Key('offline-sale-${s.saleUuid}'),
                  child: ListTile(
                    title: Text(
                      [
                        if (s.receiptNumber != null) s.receiptNumber!,
                        if (s.totalCents != null) Money.cents(s.totalCents!).format(),
                        if (s.status == 'cancelled') l10n.saleCancelledBadge,
                      ].join(' · '),
                    ),
                    subtitle: Text(
                      l10n.offlineSalesMade(
                        when.format(s.madeAt.toLocal()),
                        s.device ?? l10n.offlineSalesUnknown,
                        s.cashier ?? l10n.offlineSalesUnknown,
                        when.format(s.syncedAt.toLocal()),
                      ),
                    ),
                    trailing: OutlinedButton(
                      key: Key('offline-accept-${s.saleUuid}'),
                      onPressed: _busy ? null : () => _accept([s.saleUuid]),
                      child: Text(l10n.offlineSalesAccept),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
