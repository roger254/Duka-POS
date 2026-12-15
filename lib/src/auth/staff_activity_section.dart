import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/money.dart';
import '../data/database.dart';
import '../sales/sales_providers.dart';
import '../sales/sales_screen.dart';
import '../sales/sales_service.dart';
import '../ui/common.dart';
import '../ui/labels.dart';
import 'permission.dart';
import 'session.dart';
import 'shift_log_repository.dart';

// Providers, not streams made in build(): the Staff editor rebuilds on every keystroke
// and toggle, and a new stream each time would re-run the queries and flash the cards.
final _recentShiftLogsProvider = StreamProvider.autoDispose.family<List<ShiftLogEntry>, int>(
  (ref, userId) => ref.watch(shiftLogRepositoryProvider).watchRecent(userId: userId, limit: 10),
);

final _recentSalesProvider = StreamProvider.autoDispose.family<List<SaleSummary>, int>((ref, userId) {
  final session = ref.watch(sessionProvider);
  if (session == null) return Stream.value(const []);
  return ref
      .watch(salesServiceProvider)
      .watchSales(session, from: DateTime(2020), to: DateTime(2100), userId: userId, limit: 10);
});

/// Shows a staff member's recent sales and login/logout activity inside the Staff editor.
class StaffActivitySection extends ConsumerWidget {
  const StaffActivitySection({super.key, required this.userId});
  final int userId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final m = MaterialLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final session = ref.watch(sessionProvider);
    final green = scheme.brightness == Brightness.dark ? const Color(0xFF4ADE80) : const Color(0xFF15803D);
    final logsAsync = ref.watch(_recentShiftLogsProvider(userId));
    final canSeeSales = session != null && (session.can(Permission.viewAllSales) || session.user.id == userId);
    final salesAsync = canSeeSales ? ref.watch(_recentSalesProvider(userId)) : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (salesAsync != null) ...[
          const Divider(height: 32),
          Text(l10n.staffRecentSales, style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 8),
          Builder(
            builder: (context) {
              final sales = salesAsync.value;
              if (sales == null) return const LinearProgressIndicator();
              if (sales.isEmpty) {
                return Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(l10n.staffNoSalesYet, style: TextStyle(color: scheme.onSurfaceVariant)),
                  ),
                );
              }
              final paid = sales.where((s) => s.sale.status == SaleStatus.paid).toList();
              final total = Money.cents(paid.fold(0, (sum, s) => sum + s.sale.totalCents));
              return Card(
                key: const Key('staff-sales-card'),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                      child: Text(
                        l10n.staffSalesSummary(paid.length, total.format()),
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                      ),
                    ),
                    const Divider(height: 1),
                    for (final s in sales)
                      ListTile(
                        key: Key('staff-sale-${s.sale.id}'),
                        dense: true,
                        title: Text(l10n.saleNumber(s.sale.id)),
                        subtitle: Text(
                          '${m.formatShortDate(s.sale.createdAt)} · '
                          '${m.formatTimeOfDay(TimeOfDay.fromDateTime(s.sale.createdAt))}',
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              Money.cents(s.sale.totalCents).format(),
                              style: const TextStyle(fontWeight: FontWeight.w600),
                            ),
                            const SizedBox(width: 8),
                            StatusChip(
                              text: switch (s.sale.status) {
                                SaleStatus.paid => l10n.salePaidBadge,
                                SaleStatus.cancelled => l10n.saleCancelledBadge,
                                SaleStatus.awaitingPayment => l10n.saleAwaitingPaymentBadge,
                              },
                              color: switch (s.sale.status) {
                                SaleStatus.paid => green,
                                SaleStatus.cancelled => scheme.error,
                                SaleStatus.awaitingPayment => scheme.onSurfaceVariant,
                              },
                            ),
                          ],
                        ),
                        onTap: () =>
                            Navigator.of(context)
                                .push(MaterialPageRoute<void>(builder: (_) => SaleDetailScreen(saleId: s.sale.id))),
                      ),
                  ],
                ),
              );
            },
          ),
        ],
        const Divider(height: 32),
        Text(l10n.staffRecentActivity, style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 8),
        Builder(
          builder: (context) {
            final entries = logsAsync.value;
            if (entries == null) return const LinearProgressIndicator();
            if (entries.isEmpty) {
              return Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(l10n.shiftLogsEmpty, style: TextStyle(color: scheme.onSurfaceVariant)),
                ),
              );
            }
            return Card(
              key: const Key('staff-activity-card'),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  for (final e in entries)
                    ListTile(
                      key: Key('staff-activity-${e.log.id}'),
                      dense: true,
                      title: Text(
                        '${m.formatShortDate(e.log.occurredAt)} · '
                        '${m.formatTimeOfDay(TimeOfDay.fromDateTime(e.log.occurredAt))}',
                      ),
                      subtitle: e.log.deviceLabel == null ? null : Text(e.log.deviceLabel!),
                      trailing: StatusChip(
                        text: e.log.event == ShiftEvent.login ? l10n.shiftLoggedIn : l10n.shiftLoggedOut,
                        color: e.log.event == ShiftEvent.login ? green : scheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }
}
