import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/permission.dart';
import '../auth/session.dart';
import '../core/money.dart';
import '../core/quantity.dart';
import '../data/database.dart';
import '../hub/hub_client.dart';
import '../hub/hub_config.dart';
import '../ui/common.dart';
import '../ui/labels.dart';
import '../ui/shell_scope.dart';
import 'receipt_actions.dart';
import 'sales_providers.dart';
import 'sales_service.dart';

/// One day's sales, newest first. Arrows move between days.
class SalesScreen extends ConsumerStatefulWidget {
  const SalesScreen({super.key});

  @override
  ConsumerState<SalesScreen> createState() => _SalesScreenState();
}

class _SalesScreenState extends ConsumerState<SalesScreen> {
  late DateTime _day = _dateOnly(DateTime.now());

  static DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

  // DateTime(y, m, d ± 1) rolls over months/years correctly and avoids the
  // daylight-saving trap of adding a 24-hour Duration.
  void _move(int days) => setState(() => _day = DateTime(_day.year, _day.month, _day.day + days));

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final material = MaterialLocalizations.of(context);
    final isToday = _day == _dateOnly(DateTime.now());
    final sales = ref.watch(salesOfDayProvider(_day));

    return Scaffold(
      appBar: DukaAppBar(title: l10n.tileSales),
      body: PageBody(
        maxWidth: 760,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  child: Row(
                    children: [
                      IconButton(
                        key: const Key('sales-prev-day'),
                        tooltip: l10n.salesPrevDay,
                        icon: const Icon(Icons.chevron_left),
                        onPressed: () => _move(-1),
                      ),
                      Expanded(
                        child: Center(
                          child: DatePill(
                            label: material.formatFullDate(_day),
                            labelKey: const Key('sales-day'),
                            initial: _day,
                            onPicked: (d) => setState(() => _day = _dateOnly(d)),
                          ),
                        ),
                      ),
                      IconButton(
                        key: const Key('sales-next-day'),
                        tooltip: l10n.salesNextDay,
                        icon: const Icon(Icons.chevron_right),
                        onPressed: isToday ? null : () => _move(1),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Expanded(
              child: sales.when(
                skipLoadingOnReload: true,
                loading: () => const SkeletonList(),
                error: (e, _) => Text(l10n.loadFailed('$e')),
                data: (list) => _list(context, list),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _list(BuildContext context, List<SaleSummary> list) {
    final l10n = context.l10n;
    final material = MaterialLocalizations.of(context);
    if (list.isEmpty) return EmptyState(icon: Icons.receipt_long_outlined, text: l10n.salesNone);

    // Only paid sales count toward the day's total; cancelled and awaiting-M-Pesa stay listed.
    final paid = list.where((s) => s.sale.status == SaleStatus.paid);
    final dayTotal = paid.fold(Money.zero, (sum, s) => sum + Money.cents(s.sale.totalCents));
    final scheme = Theme.of(context).colorScheme;

    return ListPanel(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      header: Card(
        color: scheme.primary.withValues(alpha: 0.10),
        child: ListTile(
          key: const Key('sales-summary'),
          leading: Icon(Icons.payments_outlined, color: scheme.primary),
          title: Text(
            l10n.salesDaySummary(paid.length, dayTotal.format()),
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
      ),
      itemCount: list.length,
      itemBuilder: (_, i) =>
          _SaleTile(summary: list[i], time: material.formatTimeOfDay(TimeOfDay.fromDateTime(list[i].sale.createdAt))),
    );
  }
}

class _SaleTile extends StatelessWidget {
  const _SaleTile({required this.summary, required this.time});
  final SaleSummary summary;
  final String time;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final sale = summary.sale;
    final cancelled = sale.status == SaleStatus.cancelled;
    final awaiting = sale.status == SaleStatus.awaitingPayment;
    final scheme = Theme.of(context).colorScheme;
    final strike = TextStyle(
      fontWeight: FontWeight.w600,
      decoration: cancelled ? TextDecoration.lineThrough : null,
      color: cancelled ? scheme.onSurfaceVariant : null,
    );
    return ListTile(
      key: Key('sale-${sale.id}'),
      leading: InitialsBadge(
        icon: cancelled
            ? Icons.block
            : awaiting
            ? Icons.hourglass_top
            : Icons.receipt_long_outlined,
        color: cancelled ? scheme.error : null,
        muted: cancelled,
      ),
      title: Text(l10n.saleTitle(sale)),
      subtitle: Text(l10n.saleListLine(time, summary.cashierName, summary.lineCount)),
      trailing: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.end,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(Money.cents(sale.totalCents).format(), style: strike),
          if (cancelled)
            StatusChip(text: l10n.saleCancelledBadge, color: scheme.error)
          else if (awaiting)
            StatusChip(text: l10n.saleAwaitingPaymentBadge),
        ],
      ),
      onTap: () =>
          Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => SaleDetailScreen(saleId: sale.id))),
    );
  }
}

/// Everything about one sale: lines, VAT, payment, who served, and Cancel.
class SaleDetailScreen extends ConsumerWidget {
  const SaleDetailScreen({super.key, required this.saleId});
  final int saleId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final session = ref.watch(sessionProvider)!;
    return Scaffold(
      appBar: AppBar(
        title: Text(switch (ref.watch(saleProvider(saleId)).value) {
          final view? => l10n.saleTitle(view.sale),
          null => l10n.saleNumber(saleId),
        }),
      ),
      body: ref
          .watch(saleProvider(saleId))
          .when(
            skipLoadingOnReload: true,
            loading: () => const LinearProgressIndicator(),
            error: (e, _) => Text(l10n.loadFailed('$e')),
            data: (view) => view == null
                ? Center(child: Text(l10n.salesNone))
                : _details(context, ref, view, canCancel: session.can(Permission.cancelSales)),
          ),
    );
  }

  Widget _details(BuildContext context, WidgetRef ref, SaleView view, {required bool canCancel}) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final material = MaterialLocalizations.of(context);
    final when = view.sale.createdAt;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: FormWidth(
        maxWidth: 640,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    InitialsBadge(name: view.cashierName),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(l10n.saleServedBy(view.cashierName), style: theme.textTheme.titleSmall),
                          Text(
                            '${material.formatFullDate(when)}  '
                            '${material.formatTimeOfDay(TimeOfDay.fromDateTime(when))}',
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (view.isCancelled)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  l10n.saleCancelledBy(view.cancelledByName ?? '?', view.sale.cancelReason ?? ''),
                  key: const Key('sale-cancelled-info'),
                  style: TextStyle(color: theme.colorScheme.error, fontWeight: FontWeight.w600),
                ),
              ),
            if (view.sale.status == SaleStatus.awaitingPayment)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  l10n.saleAwaitingMpesaInfo,
                  key: const Key('sale-awaiting-info'),
                  style: TextStyle(color: theme.colorScheme.primary, fontWeight: FontWeight.w600),
                ),
              ),
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final line in view.lines)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(line.productName),
                        subtitle: Text(
                          l10n.sellPriceEach(
                            '${Quantity.milli(line.qtyMilli).format()} ${line.unit}',
                            Money.cents(line.unitPriceCents).format(),
                          ),
                        ),
                        trailing: Text('${Money.cents(line.lineTotalCents).format()}  ${line.taxCode}'),
                      ),
                    const Divider(height: 24),
                    Row(
                      children: [
                        Expanded(child: Text(l10n.sellTotal, style: theme.textTheme.titleMedium)),
                        Text(
                          view.total.format(),
                          key: const Key('sale-total'),
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                            decoration: view.isCancelled ? TextDecoration.lineThrough : null,
                          ),
                        ),
                      ],
                    ),
                    Text(
                      l10n.sellVatIncluded(view.vat.format()),
                      textAlign: TextAlign.end,
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 8),
                    for (final p in view.payments)
                      if (p.method == PaymentMethod.cash)
                        Text(
                          l10n.salePaidCash(
                            Money.cents(p.tenderedCents ?? p.amountCents).format(),
                            Money.cents(p.changeCents ?? 0).format(),
                          ),
                          textAlign: TextAlign.end,
                        )
                      else if (p.method == PaymentMethod.mpesa)
                        Text(
                          (p.reference != null && p.reference!.isNotEmpty)
                              ? l10n.salePaidMpesa(p.reference!)
                              : l10n.salePaidMpesaNoRef,
                          textAlign: TextAlign.end,
                        ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 24),
            if (view.sale.status == SaleStatus.awaitingPayment) ...[
              if (view.sale.mpesaRequestId != null)
                FilledButton.icon(
                  key: const Key('sale-check-mpesa'),
                  icon: const Icon(Icons.sync),
                  label: Text(l10n.saleCheckMpesaStatus),
                  onPressed: () => _checkMpesa(context, ref, view),
                ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                key: const Key('sale-abandon-mpesa'),
                style: OutlinedButton.styleFrom(foregroundColor: theme.colorScheme.error),
                icon: const Icon(Icons.block),
                label: Text(l10n.saleCancel),
                onPressed: () => runGuarded(
                  context,
                  () => ref
                      .read(salesServiceProvider)
                      .abandonAwaitingSale(ref.read(sessionProvider)!, view.sale.id, reason: 'Cancelled by cashier'),
                ),
              ),
            ] else ...[
              ReceiptButtons(saleId: view.sale.id),
              if (canCancel && !view.isCancelled) ...[
                const SizedBox(height: 24),
                OutlinedButton.icon(
                  key: const Key('sale-cancel'),
                  style: OutlinedButton.styleFrom(foregroundColor: theme.colorScheme.error),
                  icon: const Icon(Icons.block),
                  label: Text(l10n.saleCancel),
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => CancelSaleDialog(sale: view),
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _checkMpesa(BuildContext context, WidgetRef ref, SaleView view) async {
    final l10n = context.l10n;
    final requestId = view.sale.mpesaRequestId;
    if (requestId == null) return;
    await runGuarded(context, () async {
      final config = ref.read(hubConfigProvider).value ?? await ref.read(hubConfigStoreProvider).load();
      if (config == null) {
        if (context.mounted) showMessage(context, l10n.mpesaNotConfigured);
        return;
      }
      final stk = await ref.read(hubClientProvider).getStkStatus(config, requestId);
      final session = ref.read(sessionProvider)!;
      final sales = ref.read(salesServiceProvider);
      switch (stk.status) {
        case StkPushStatus.paid:
          await sales.completeMpesaSale(session, view.sale.id, receipt: stk.mpesaReceipt);
          if (context.mounted) showMessage(context, l10n.saleDonePaidMpesa);
        case StkPushStatus.cancelled:
          await sales.abandonAwaitingSale(session, view.sale.id, reason: 'Cancelled on phone');
          if (context.mounted) showMessage(context, l10n.mpesaCancelled);
        case StkPushStatus.failed:
          await sales.abandonAwaitingSale(session, view.sale.id, reason: stk.resultDesc ?? 'M-Pesa failed');
          if (context.mounted) showMessage(context, l10n.mpesaFailed(stk.resultDesc ?? 'Failed'));
        case StkPushStatus.pending:
          if (context.mounted) showMessage(context, l10n.mpesaTimedOut);
      }
    });
  }
}

/// Asks why, then cancels the sale (stock goes back in).
class CancelSaleDialog extends ConsumerStatefulWidget {
  const CancelSaleDialog({super.key, required this.sale});
  final SaleView sale;

  @override
  ConsumerState<CancelSaleDialog> createState() => _CancelSaleDialogState();
}

class _CancelSaleDialogState extends ConsumerState<CancelSaleDialog> {
  final _reason = TextEditingController();
  bool _saving = false;

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  Future<void> _cancel() async {
    final l10n = context.l10n;
    setState(() => _saving = true);
    final ok = await runGuarded(
      context,
      () => ref
          .read(salesServiceProvider)
          .cancelSale(ref.read(sessionProvider)!, widget.sale.sale.id, reason: _reason.text),
    );
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) {
      final messenger = ScaffoldMessenger.of(context);
      Navigator.of(context).pop();
      messenger.showSnackBar(SnackBar(content: Text(l10n.saleCancelDone)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.saleCancel),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(l10n.saleCancelConfirm(widget.sale.total.format())),
            TextField(
              key: const Key('sale-cancel-reason'),
              controller: _reason,
              autofocus: true,
              maxLength: 200,
              decoration: InputDecoration(labelText: l10n.saleCancelReason),
              onSubmitted: (_) => _cancel(),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(l10n.commonCancel)),
        FilledButton(
          key: const Key('sale-cancel-confirm'),
          style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
          onPressed: _saving ? null : _cancel,
          child: Text(l10n.saleCancel),
        ),
      ],
    );
  }
}
