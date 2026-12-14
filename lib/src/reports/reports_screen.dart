import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../auth/session.dart';
import '../data/database.dart';
import '../data/database_provider.dart';
import '../ui/common.dart';
import '../ui/labels.dart';
import 'report_service.dart';

final reportServiceProvider = Provider<ReportService>((ref) => ReportService(ref.watch(appDatabaseProvider)));

/// The live sales report for one period. `family` = one provider per period
/// (like a cache keyed by the argument); `autoDispose` drops it when no screen
/// shows it any more.
final salesReportProvider = StreamProvider.autoDispose.family<SalesReport, ReportPeriod>((ref, period) {
  final session = ref.watch(sessionProvider);
  if (session == null) return const Stream.empty();
  return ref.watch(reportServiceProvider).watchSalesReport(session, period);
});

/// Takings for a day, week or month: totals, payment methods, cashiers, best sellers.
class ReportsScreen extends ConsumerStatefulWidget {
  const ReportsScreen({super.key});

  @override
  ConsumerState<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends ConsumerState<ReportsScreen> {
  ReportPeriod _period = ReportPeriod.containing(ReportRange.day, DateTime.now());

  void _setRange(ReportRange range) => setState(() => _period = ReportPeriod.containing(range, _period.from));

  void _move(int steps) => setState(() => _period = _period.shift(steps));

  String _label(MaterialLocalizations m) => switch (_period.range) {
        ReportRange.day => m.formatFullDate(_period.from),
        ReportRange.week => '${m.formatMediumDate(_period.from)} – ${m.formatMediumDate(_period.lastDay)}',
        ReportRange.month => m.formatMonthYear(_period.from),
      };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final material = MaterialLocalizations.of(context);
    final isCurrent = _period.contains(DateTime.now());
    final report = ref.watch(salesReportProvider(_period));

    return Scaffold(
      appBar: AppBar(title: Text(l10n.tileReports)),
      body: FormWidth(
        maxWidth: 720,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: SegmentedButton<ReportRange>(
                segments: [
                  for (final (range, label) in [
                    (ReportRange.day, l10n.reportRangeDay),
                    (ReportRange.week, l10n.reportRangeWeek),
                    (ReportRange.month, l10n.reportRangeMonth),
                  ])
                    ButtonSegment(value: range, label: Text(label, key: Key('report-range-${range.name}'))),
                ],
                selected: {_period.range},
                showSelectedIcon: false,
                onSelectionChanged: (s) => _setRange(s.single),
              ),
            ),
            Row(
              children: [
                IconButton(
                  key: const Key('report-prev'),
                  tooltip: l10n.reportPrevious,
                  icon: const Icon(Icons.chevron_left),
                  onPressed: () => _move(-1),
                ),
                Expanded(
                  child: Text(
                    _label(material),
                    key: const Key('report-period'),
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                IconButton(
                  key: const Key('report-next'),
                  tooltip: l10n.reportNext,
                  icon: const Icon(Icons.chevron_right),
                  // No reports for the future.
                  onPressed: isCurrent ? null : () => _move(1),
                ),
              ],
            ),
            Expanded(
              child: report.when(
                skipLoadingOnReload: true,
                loading: () => const Align(alignment: Alignment.topCenter, child: LinearProgressIndicator()),
                error: (e, _) => Text(e is PermissionDenied ? l10n.reportNoPermission : l10n.loadFailed('$e')),
                data: (r) => r.isEmpty ? Center(child: Text(l10n.reportNoSales)) : _ReportBody(report: r),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ReportBody extends StatelessWidget {
  const _ReportBody({required this.report});
  final SalesReport report;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final r = report;
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        _Section(
          title: l10n.reportSummary,
          rows: [
            _Row('report-total', l10n.reportTotalSales, r.total.format(), bold: true),
            _Row('report-count', l10n.reportSaleCount, '${r.saleCount}'),
            _Row('report-average', l10n.reportAverageSale, r.averageSale.format()),
            _Row('report-vat', l10n.reportVat, r.vat.format()),
            _Row('report-net', l10n.reportNetOfVat, r.netOfVat.format()),
            if (r.cancelledCount > 0)
              _Row(
                'report-cancelled',
                l10n.reportCancelled(r.cancelledCount),
                r.cancelledTotal.format(),
              ),
            if (r.awaitingCount > 0) _Row('report-awaiting', l10n.reportAwaiting, '${r.awaitingCount}'),
          ],
        ),
        if (r.byMethod.isNotEmpty)
          _Section(
            title: l10n.reportByMethod,
            rows: [
              for (final m in PaymentMethod.values)
                if (r.byMethod[m] case final amount?)
                  _Row('report-method-${m.name}', _methodName(l10n, m), amount.format()),
            ],
          ),
        if (r.byCashier.isNotEmpty)
          _Section(
            title: l10n.reportByCashier,
            rows: [
              for (final c in r.byCashier)
                _Row('report-cashier-${c.userId}', c.name, c.total.format(), detail: l10n.reportSalesCount(c.saleCount)),
            ],
          ),
        if (r.topProducts.isNotEmpty)
          _Section(
            title: l10n.reportBestSellers,
            rows: [
              for (final (i, p) in r.topProducts.indexed)
                _Row(
                  'report-product-${p.productId}',
                  '${i + 1}. ${p.name}',
                  p.total.format(),
                  detail: '${p.quantity.format()} ${p.unit}',
                ),
            ],
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
          child: Text(l10n.reportFootnote, style: Theme.of(context).textTheme.bodySmall),
        ),
      ],
    );
  }

  static String _methodName(AppLocalizations l10n, PaymentMethod m) => switch (m) {
        PaymentMethod.cash => l10n.sellPayCash,
        PaymentMethod.mpesa => l10n.sellPayMpesa,
      };
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.rows});
  final String title;
  final List<_Row> rows;

  @override
  Widget build(BuildContext context) => Card(
        margin: const EdgeInsets.fromLTRB(12, 12, 12, 0),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                child: Text(title, style: Theme.of(context).textTheme.titleSmall),
              ),
              ...rows,
            ],
          ),
        ),
      );
}

/// One "label .......... value" line. The value has its own key so tests can read it.
class _Row extends StatelessWidget {
  const _Row(this.id, this.label, this.value, {this.detail, this.bold = false});
  final String id;
  final String label;
  final String value;
  final String? detail;
  final bool bold;

  @override
  Widget build(BuildContext context) {
    final style = bold ? const TextStyle(fontWeight: FontWeight.bold) : null;
    return ListTile(
      key: Key(id),
      dense: true,
      title: Text(label, style: style),
      subtitle: detail == null ? null : Text(detail!),
      trailing: Text(value, key: Key('$id-value'), style: style),
    );
  }
}
