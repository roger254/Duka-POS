import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../l10n/app_localizations.dart';
import '../auth/permission.dart';
import '../auth/session.dart';
import '../core/money.dart';
import '../core/quantity.dart';
import '../data/database.dart';
import '../data/database_provider.dart';
import '../inventory/inventory_providers.dart';
import '../inventory/inventory_service.dart';
import '../inventory/inventory_widgets.dart';
import '../sales/sales_providers.dart';
import '../sales/sales_service.dart';
import '../ui/common.dart';
import '../ui/labels.dart';
import '../ui/shell_scope.dart';
import '../ui/theme.dart';
import 'custom_report_screen.dart';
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

/// The period's newest sales (own only, unless the user may see everyone's).
final latestSalesProvider = StreamProvider.autoDispose.family<List<SaleSummary>, ReportPeriod>((ref, period) {
  final session = ref.watch(sessionProvider);
  if (session == null) return const Stream.empty();
  return ref.watch(salesServiceProvider).watchSales(session, from: period.from, to: period.to);
});

final recentMovesProvider = StreamProvider.autoDispose<List<(LedgerEntry, Product)>>(
  (ref) => ref.watch(inventoryServiceProvider).watchRecentMovements(),
);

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
      appBar: DukaAppBar(
        title: l10n.tileReports,
        actions: [
          TextButton.icon(
            key: const Key('report-custom'),
            icon: const Icon(Icons.tune),
            label: Text(l10n.customReportTitle),
            onPressed: () =>
                Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const CustomReportScreen())),
          ),
        ],
      ),
      body: FormWidth(
        maxWidth: 1180,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                runSpacing: 4,
                children: [
                  _RangeTabs(selected: _period.range, onSelect: _setRange),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        key: const Key('report-prev'),
                        tooltip: l10n.reportPrevious,
                        icon: const Icon(Icons.chevron_left),
                        onPressed: () => _move(-1),
                      ),
                      DatePill(
                        label: _label(material),
                        labelKey: const Key('report-period'),
                        initial: _period.from,
                        onPicked: (d) => setState(() => _period = ReportPeriod.containing(_period.range, d)),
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
                ],
              ),
            ),
            Expanded(
              child: report.when(
                skipLoadingOnReload: true,
                loading: () => const _Skeleton(),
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

/// The dashboard: headline figures, takings over time, payment methods, busy
/// hours, cashiers, best sellers and running-low stock. Cards slide in one after
/// another; charts grow from zero.
class _ReportBody extends ConsumerWidget {
  const _ReportBody({required this.report});
  final SalesReport report;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final r = report;
    final canSeeStock = ref.watch(sessionProvider.select((s) => s?.can(Permission.viewStockLevels) ?? false));
    final low = canSeeStock
        ? ref.watch(productListProvider((search: '', includeInactive: false, lowOnly: true))).value ?? const []
        : const <ProductView>[];

    final tiles = [
      StatTile(
        'report-total',
        l10n.reportTotalSales,
        r.total.format(),
        icon: Icons.payments_outlined,
        tint: scheme.primary,
        change: r.totalChange,
        spark: r.trend,
      ),
      StatTile(
        'report-count',
        l10n.reportSaleCount,
        '${r.saleCount}',
        icon: Icons.receipt_long_outlined,
        tint: const Color(0xFF6366F1),
        change: r.countChange,
      ),
      StatTile(
        'report-average',
        l10n.reportAverageSale,
        r.averageSale.format(),
        icon: Icons.shopping_basket_outlined,
        tint: const Color(0xFFF59E0B),
      ),
      StatTile(
        'report-vat',
        l10n.reportVat,
        r.vat.format(),
        icon: Icons.account_balance_outlined,
        tint: const Color(0xFF0EA5E9),
        detail: '${l10n.reportNetOfVat}: ${r.netOfVat.format()}',
      ),
      if (r.saleCount > 0)
        StatTile(
          'report-profit',
          l10n.reportProfit,
          r.grossProfit?.format() ?? '—',
          icon: Icons.trending_up,
          tint: const Color(0xFF10B981),
          detail: switch (r.profit) {
            null => l10n.reportProfitNoCost,
            final p => [
              l10n.reportMargin(((r.margin ?? 0) * 100).round()),
              if (p.coveredLines < p.allLines) l10n.reportProfitCoverage(p.coveredLines, p.allLines),
            ].join(' · '),
          },
        ),
    ];
    final cards = <Widget>[
      if (r.saleCount > 0)
        ReportPanel(
          title: l10n.reportTrend,
          child: TrendChart(report: r),
        ),
      if (r.byMethod.isNotEmpty)
        ReportPanel(
          title: l10n.reportByMethod,
          child: ReportBars([
            for (final m in PaymentMethod.values)
              if (r.byMethod[m] case final amount?)
                (id: 'report-method-${m.name}', label: _methodName(l10n, m), value: amount, detail: null),
          ]),
        ),
      if (r.range != ReportRange.day && r.saleCount > 0)
        ReportPanel(
          title: l10n.reportBusyHours,
          child: _BusyHours(counts: r.busyHours),
        ),
      if (r.byCashier.isNotEmpty)
        ReportPanel(
          title: l10n.reportByCashier,
          child: ReportBars([
            for (final c in r.byCashier)
              (
                id: 'report-cashier-${c.userId}',
                label: c.name,
                value: c.total,
                detail: [
                  l10n.reportSalesCount(c.saleCount),
                  if (c.refundCount > 0) l10n.reportRefunds(c.refundCount, c.refundTotal.format()),
                ].join(' · '),
              ),
          ]),
        ),
      if (low.isNotEmpty)
        ReportPanel(
          title: l10n.reportLowStock,
          child: Column(
            children: [
              for (final p in low.take(8))
                ReportRow(
                  'report-low-${p.product.id}',
                  p.product.name,
                  l10n.reportStockLeft('${p.onHand.format()} ${p.product.unit}'),
                  icon: Icons.warning_amber_rounded,
                ),
            ],
          ),
        ),
    ];

    return LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= 760;
        var n = 0;
        Widget stagger(Widget w) => _Stagger(index: n++, child: w);

        final tileRow = wide
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final (i, t) in tiles.indexed) ...[
                    if (i > 0) const SizedBox(width: 12),
                    Expanded(child: stagger(t)),
                  ],
                ],
              )
            : Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [for (final t in tiles) SizedBox(width: (box.maxWidth - 36) / 2, child: stagger(t))],
              );

        // Wide: two cards per row, the first one twice as wide.
        final rows = <Widget>[];
        for (var i = 0; i < cards.length; i += wide ? 2 : 1) {
          if (!wide || i + 1 >= cards.length) {
            rows.add(stagger(cards[i]));
          } else {
            rows.add(
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 3, child: stagger(cards[i])),
                  const SizedBox(width: 12),
                  Expanded(flex: 2, child: stagger(cards[i + 1])),
                ],
              ),
            );
          }
        }

        final tables = _tables(context, ref, canSeeStock);
        final tableRow = box.maxWidth >= 1000
            ? IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final (i, t) in tables.indexed) ...[
                      if (i > 0) const SizedBox(width: 12),
                      Expanded(child: stagger(t)),
                    ],
                  ],
                ),
              )
            : Column(
                children: [
                  for (final (i, t) in tables.indexed) ...[if (i > 0) const SizedBox(height: 12), stagger(t)],
                ],
              );

        return ListView(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
          children: [
            tileRow,
            if (r.cancelledCount > 0 || r.awaitingCount > 0)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Column(
                  children: [
                    if (r.cancelledCount > 0)
                      ReportRow('report-cancelled', l10n.reportCancelled(r.cancelledCount), r.cancelledTotal.format()),
                    if (r.awaitingCount > 0) ReportRow('report-awaiting', l10n.reportAwaiting, '${r.awaitingCount}'),
                  ],
                ),
              ),
            for (final row in rows) Padding(padding: const EdgeInsets.only(top: 12), child: row),
            if (tables.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 12), child: tableRow),
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 16, 4, 0),
              child: Text(l10n.reportFootnote, style: Theme.of(context).textTheme.bodySmall),
            ),
          ],
        );
      },
    );
  }

  /// Bottom row: latest sales, best sellers, stock in and out.
  List<Widget> _tables(BuildContext context, WidgetRef ref, bool canSeeStock) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final material = MaterialLocalizations.of(context);
    final r = report;
    final sales = ref.watch(latestSalesProvider(r.period)).value ?? const <SaleSummary>[];
    final moves = canSeeStock ? ref.watch(recentMovesProvider).value ?? const [] : const <(LedgerEntry, Product)>[];
    String time(DateTime t) => material.formatTimeOfDay(TimeOfDay.fromDateTime(t));

    return [
      if (sales.isNotEmpty)
        ReportPanel(
          key: const Key('report-latest-sales'),
          title: l10n.reportLatestSales,
          child: Column(
            children: [
              for (final s in sales.take(6))
                ReportRow(
                  'report-sale-${s.sale.id}',
                  l10n.saleNumber(s.sale.id),
                  Money.cents(s.sale.totalCents).format(),
                  detail: time(s.sale.createdAt.toLocal()),
                  chip: switch (s.sale.status) {
                    SaleStatus.paid => StatusChip(text: l10n.salePaidBadge, color: upColour(scheme)),
                    SaleStatus.cancelled => StatusChip(text: l10n.saleCancelledBadge, color: scheme.error),
                    _ => StatusChip(text: l10n.saleAwaitingPaymentBadge),
                  },
                ),
            ],
          ),
        ),
      if (r.topProducts.isNotEmpty)
        ReportPanel(
          title: l10n.reportBestSellers,
          child: Column(
            children: [
              for (final (i, p) in r.topProducts.indexed)
                ReportRow(
                  'report-product-${p.productId}',
                  '${i + 1}. ${p.name}',
                  p.total.format(),
                  detail: '${p.quantity.format()} ${p.unit}',
                  leading: SizedBox.square(dimension: 36, child: InitialsBadge(name: p.name)),
                ),
            ],
          ),
        ),
      if (moves.isNotEmpty)
        ReportPanel(
          key: const Key('report-stock-moves'),
          title: l10n.reportStockMoves,
          child: Column(
            children: [
              for (final (e, p) in moves)
                ReportRow(
                  'report-move-${e.id}',
                  p.name,
                  '${e.qtyDeltaMilli > 0 ? '+' : ''}${Quantity.milli(e.qtyDeltaMilli).format()} ${p.unit}',
                  detail: time(e.createdAt.toLocal()),
                  chip: StatusChip(
                    text: l10n.ledgerReason(e.reason),
                    color: e.qtyDeltaMilli > 0 ? upColour(scheme) : scheme.error,
                  ),
                ),
            ],
          ),
        ),
    ];
  }

  static String _methodName(AppLocalizations l10n, PaymentMethod m) => switch (m) {
    PaymentMethod.cash => l10n.sellPayCash,
    PaymentMethod.mpesa => l10n.sellPayMpesa,
  };
}

extension on SalesReport {
  ReportRange get range => period.range;
}

/// "Good morning, Amina" with today's date and, inside the sidebar layout,
/// shortcuts to the everyday jobs.
class WelcomeBanner extends ConsumerWidget {
  const WelcomeBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final session = ref.watch(sessionProvider);
    if (session == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final now = DateTime.now();
    final first = session.user.name.trim().split(RegExp(r'\s+')).first;
    final greeting = switch (now.hour) {
      < 12 => l10n.greetMorning(first),
      < 17 => l10n.greetAfternoon(first),
      _ => l10n.greetEvening(first),
    };
    final open = ShellScope.openOf(context);
    final actions = [
      if (session.can(Permission.sell)) ('sell', Icons.point_of_sale, l10n.tileSell),
      if (session.can(Permission.stockIn)) ('stock-in', Icons.local_shipping_outlined, l10n.tileStockIn),
      if (session.can(Permission.manageProducts)) ('products', Icons.inventory_2_outlined, l10n.tileProducts),
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      child: Container(
        key: const Key('welcome-banner'),
        width: double.infinity,
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(kCardRadius),
          gradient: LinearGradient(colors: [scheme.primary, Color.lerp(scheme.primary, scheme.tertiary, 0.55)!]),
        ),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 16,
          runSpacing: 12,
          children: [
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  greeting,
                  style: theme.textTheme.headlineSmall?.copyWith(color: scheme.onPrimary, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 4),
                Text(
                  '${MaterialLocalizations.of(context).formatFullDate(now)} · ${l10n.welcomeSubtitle}',
                  style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onPrimary.withValues(alpha: 0.85)),
                ),
              ],
            ),
            if (open != null && actions.isNotEmpty)
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final (id, icon, label) in actions)
                    FilledButton.tonalIcon(
                      key: Key('welcome-$id'),
                      style: FilledButton.styleFrom(
                        backgroundColor: scheme.onPrimary.withValues(alpha: 0.16),
                        foregroundColor: scheme.onPrimary,
                      ),
                      icon: Icon(icon, size: 18),
                      label: Text(label),
                      onPressed: () => open(id),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// Day / Week / Month as underlined text tabs.
class _RangeTabs extends StatelessWidget {
  const _RangeTabs({required this.selected, required this.onSelect});
  final ReportRange selected;
  final ValueChanged<ReportRange> onSelect;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (range, label) in [
          (ReportRange.day, l10n.reportRangeDay),
          (ReportRange.week, l10n.reportRangeWeek),
          (ReportRange.month, l10n.reportRangeMonth),
        ])
          Semantics(
            selected: range == selected,
            button: true,
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => onSelect(range),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  border: Border(
                    bottom: BorderSide(color: range == selected ? scheme.primary : Colors.transparent, width: 2),
                  ),
                ),
                child: Text(
                  label,
                  key: Key('report-range-${range.name}'),
                  style: TextStyle(
                    color: range == selected ? scheme.primary : scheme.onSurfaceVariant,
                    fontWeight: range == selected ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Grey placeholder cards shown while the first report loads.
class _Skeleton extends StatefulWidget {
  const _Skeleton();

  @override
  State<_Skeleton> createState() => _SkeletonState();
}

class _SkeletonState extends State<_Skeleton> with SingleTickerProviderStateMixin {
  late final _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 900))
    ..repeat(reverse: true);

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colour = Theme.of(context).colorScheme.surfaceContainerHighest;
    Widget block(double h) => Container(
      height: h,
      margin: const EdgeInsets.only(top: 12),
      decoration: BoxDecoration(color: colour, borderRadius: BorderRadius.circular(kCardRadius)),
    );
    return FadeTransition(
      opacity: Tween(begin: 0.45, end: 1.0).animate(_pulse),
      child: ListView(
        key: const Key('report-loading'),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        children: [block(110), block(260), block(180)],
      ),
    );
  }
}

/// Fades and slides a card in; card [index] starts a little after the one before.
class _Stagger extends StatefulWidget {
  const _Stagger({required this.index, required this.child});
  final int index;
  final Widget child;

  @override
  State<_Stagger> createState() => _StaggerState();
}

class _StaggerState extends State<_Stagger> with SingleTickerProviderStateMixin {
  static const _step = 60;
  static const _own = 380;
  late final AnimationController _c;
  late final Animation<double> _t;

  @override
  void initState() {
    super.initState();
    final delay = (widget.index * _step).clamp(0, 600);
    _c = AnimationController(
      vsync: this,
      duration: Duration(milliseconds: delay + _own),
    );
    _t = CurvedAnimation(
      parent: _c,
      curve: Interval(delay / (delay + _own), 1, curve: Curves.easeOutCubic),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _c.value = 1;
    } else if (_c.status == AnimationStatus.dismissed) {
      _c.forward();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: _t,
    child: SlideTransition(
      position: Tween(begin: const Offset(0, 0.06), end: Offset.zero).animate(_t),
      child: widget.child,
    ),
  );
}

/// A rounded card with a small title.
class ReportPanel extends StatelessWidget {
  const ReportPanel({super.key, required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => Card(
    margin: EdgeInsets.zero,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 12),
          child,
        ],
      ),
    ),
  );
}

/// One headline figure, with an optional change badge and sparkline.
class StatTile extends StatelessWidget {
  const StatTile(
    this.id,
    this.label,
    this.value, {
    super.key,
    required this.icon,
    required this.tint,
    this.change,
    this.spark,
    this.detail,
  });
  final String id;
  final IconData icon;
  final Color tint;
  final String label;
  final String value;
  final double? change;
  final List<Money>? spark;
  final String? detail;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      key: Key(id),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: tint.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(icon, color: tint, size: 22),
                ),
                const Spacer(),
                if (change case final c?) _ArrowBadge(up: c >= 0),
              ],
            ),
            const SizedBox(height: 14),
            Text(label, style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            const SizedBox(height: 4),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                value,
                key: Key('$id-value'),
                style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            const SizedBox(height: 6),
            if (change case final c?) _ChangeBadge(c),
            if (detail case final d?) Text(d, style: theme.textTheme.bodySmall),
            if (spark case final s? when s.length > 1) ...[
              const SizedBox(height: 8),
              SizedBox(height: 36, child: _Sparkline(s)),
            ],
          ],
        ),
      ),
    );
  }
}

Color upColour(ColorScheme s) => s.brightness == Brightness.dark ? const Color(0xFF4ADE80) : const Color(0xFF15803D);

/// Small round arrow in the stat card's corner.
class _ArrowBadge extends StatelessWidget {
  const _ArrowBadge({required this.up});
  final bool up;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final colour = up ? upColour(scheme) : scheme.error;
    return Container(
      width: 28,
      height: 28,
      decoration: BoxDecoration(color: colour.withValues(alpha: 0.12), shape: BoxShape.circle),
      child: Icon(up ? Icons.north_east : Icons.south_east, size: 16, color: colour),
    );
  }
}

/// "▲ 12%" against the period before. Arrow and sign carry the meaning, not just colour.
class _ChangeBadge extends StatelessWidget {
  const _ChangeBadge(this.change);
  final double change;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final up = change >= 0;
    final colour = up ? upColour(scheme) : scheme.error;
    final pct = '${up ? '+' : '−'}${(change.abs() * 100).round()}%';
    return Tooltip(
      message: context.l10n.reportVsBefore,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(up ? Icons.trending_up : Icons.trending_down, size: 16, color: colour),
          const SizedBox(width: 4),
          Text(
            pct,
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: colour),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              context.l10n.reportVsBefore,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }
}

/// Grows a 0→1 value when first shown (or instantly when animations are off).
class _Grow extends StatelessWidget {
  const _Grow({required this.builder});
  final Widget Function(double t) builder;

  @override
  Widget build(BuildContext context) => MediaQuery.disableAnimationsOf(context)
      ? builder(1)
      : TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: 1),
          duration: const Duration(milliseconds: 700),
          curve: Curves.easeOutCubic,
          builder: (context, t, _) => builder(t),
        );
}

/// Tiny takings line inside the Total card (no axes, no touch).
class _Sparkline extends StatelessWidget {
  const _Sparkline(this.values);
  final List<Money> values;

  @override
  Widget build(BuildContext context) {
    final colour = Theme.of(context).colorScheme.primary;
    return _Grow(
      builder: (t) => LineChart(
        LineChartData(
          minY: 0,
          gridData: const FlGridData(show: false),
          borderData: FlBorderData(show: false),
          titlesData: const FlTitlesData(show: false),
          lineTouchData: const LineTouchData(enabled: false),
          lineBarsData: [
            LineChartBarData(
              spots: [for (final (i, v) in values.indexed) FlSpot(i.toDouble(), v.cents * t)],
              isCurved: true,
              preventCurveOverShooting: true,
              color: colour,
              barWidth: 2,
              dotData: const FlDotData(show: false),
            ),
          ],
        ),
        duration: Duration.zero,
      ),
    );
  }
}

/// Takings per hour (a day) or per day (a week or month), with a hover/touch tooltip.
class TrendChart extends StatelessWidget {
  const TrendChart({super.key, required this.report});
  final SalesReport report;

  String _xLabel(BuildContext context, int i, {bool long = false}) {
    final p = report.period;
    final locale = Localizations.localeOf(context).toLanguageTag();
    return switch (p.range) {
      ReportRange.day => '${i.toString().padLeft(2, '0')}:00',
      ReportRange.week => DateFormat(
        long ? 'EEE d MMM' : 'EEE',
        locale,
      ).format(DateTime(p.from.year, p.from.month, p.from.day + i)),
      ReportRange.month =>
        long ? DateFormat('d MMM', locale).format(DateTime(p.from.year, p.from.month, i + 1)) : '${i + 1}',
    };
  }

  /// 1250000 cents → "12.5k"
  static String _compact(double cents) {
    final kes = cents / 100;
    if (kes >= 1000000) return '${(kes / 1000000).toStringAsFixed(kes >= 10000000 ? 0 : 1)}M';
    if (kes >= 1000) return '${(kes / 1000).toStringAsFixed(kes >= 10000 ? 0 : 1)}k';
    return kes.round().toString();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final small = Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    final values = report.trend;
    final maxY = values.fold<int>(0, (m, v) => v.cents > m ? v.cents : m).toDouble();
    final top = maxY <= 0 ? 100.0 : maxY * 1.15;
    final every = switch (report.period.range) {
      ReportRange.day => 6.0,
      ReportRange.week => 1.0,
      ReportRange.month => 5.0,
    };

    return SizedBox(
      height: 220,
      child: _Grow(
        builder: (t) => LineChart(
          key: const Key('report-trend'),
          LineChartData(
            minY: 0,
            maxY: top,
            minX: 0,
            maxX: (values.length - 1).toDouble(),
            borderData: FlBorderData(show: false),
            gridData: FlGridData(
              horizontalInterval: top / 4,
              verticalInterval: every,
              getDrawingHorizontalLine: (_) =>
                  FlLine(color: scheme.outlineVariant, strokeWidth: 1, dashArray: const [3, 4]),
              getDrawingVerticalLine: (_) =>
                  FlLine(color: scheme.outlineVariant, strokeWidth: 1, dashArray: const [3, 4]),
            ),
            titlesData: FlTitlesData(
              topTitles: const AxisTitles(),
              rightTitles: const AxisTitles(),
              leftTitles: AxisTitles(
                sideTitles: SideTitles(
                  showTitles: true,
                  reservedSize: 40,
                  interval: top / 4,
                  getTitlesWidget: (v, meta) => v >= top
                      ? const SizedBox.shrink()
                      : SideTitleWidget(
                          meta: meta,
                          child: Text(_compact(v), style: small),
                        ),
                ),
              ),
              bottomTitles: AxisTitles(
                sideTitles: SideTitles(
                  showTitles: true,
                  reservedSize: 24,
                  interval: every,
                  getTitlesWidget: (v, meta) => SideTitleWidget(
                    meta: meta,
                    child: Text(_xLabel(context, v.round()), style: small),
                  ),
                ),
              ),
            ),
            lineTouchData: LineTouchData(
              getTouchedSpotIndicator: (bar, spots) => [
                for (final _ in spots)
                  TouchedSpotIndicatorData(
                    FlLine(color: scheme.outline, strokeWidth: 1, dashArray: const [4, 4]),
                    FlDotData(
                      getDotPainter: (_, _, _, _) => FlDotCirclePainter(
                        radius: 5,
                        color: scheme.primary,
                        strokeWidth: 2,
                        strokeColor: scheme.surface,
                      ),
                    ),
                  ),
              ],
              touchTooltipData: LineTouchTooltipData(
                getTooltipColor: (_) => scheme.inverseSurface,
                tooltipBorderRadius: BorderRadius.circular(10),
                getTooltipItems: (spots) => [
                  for (final s in spots)
                    LineTooltipItem(
                      '${_xLabel(context, s.x.round(), long: true)}\n${values[s.x.round()].format()}',
                      TextStyle(color: scheme.onInverseSurface, fontWeight: FontWeight.w600),
                    ),
                ],
              ),
            ),
            lineBarsData: [
              LineChartBarData(
                spots: [for (final (i, v) in values.indexed) FlSpot(i.toDouble(), v.cents * t)],
                isCurved: true,
                preventCurveOverShooting: true,
                color: scheme.primary,
                barWidth: 2,
                isStrokeCapRound: true,
                dotData: FlDotData(
                  show: values.length <= 31,
                  getDotPainter: (_, _, _, _) => FlDotCirclePainter(
                    radius: 3.5,
                    color: scheme.primary,
                    strokeWidth: 2,
                    strokeColor: scheme.surfaceContainer,
                  ),
                ),
                belowBarData: BarAreaData(
                  show: true,
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [scheme.primary.withValues(alpha: 0.28), scheme.primary.withValues(alpha: 0)],
                  ),
                ),
              ),
            ],
          ),
          duration: Duration.zero,
        ),
      ),
    );
  }
}

/// Weekday × hour grid, darker = more sales. Only the hours the shop actually trades.
class _BusyHours extends StatelessWidget {
  const _BusyHours({required this.counts});
  final List<List<int>> counts;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final small = Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    final locale = Localizations.localeOf(context).toLanguageTag();
    var first = 23, last = 0, most = 0;
    for (final day in counts) {
      for (var h = 0; h < 24; h++) {
        if (day[h] == 0) continue;
        first = h < first ? h : first;
        last = h > last ? h : last;
        most = day[h] > most ? day[h] : most;
      }
    }
    if (most == 0) return const SizedBox.shrink();
    Color shade(int n) => n == 0
        ? scheme.surfaceContainerHighest
        : Color.lerp(scheme.primary.withValues(alpha: 0.18), scheme.primary, n / most)!;
    // 1 Jan 2024 was a Monday.
    String weekday(int d) => DateFormat('EEE', locale).format(DateTime(2024, 1, 1 + d));

    return _Grow(
      builder: (t) => Opacity(
        opacity: t,
        child: Column(
          key: const Key('report-busy-hours'),
          children: [
            for (var d = 0; d < 7; d++)
              Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: Row(
                  children: [
                    SizedBox(width: 40, child: Text(weekday(d), style: small)),
                    for (var h = first; h <= last; h++)
                      Expanded(
                        child: Tooltip(
                          message:
                              '${weekday(d)} ${h.toString().padLeft(2, '0')}:00 · ${l10n.reportSalesCount(counts[d][h])}',
                          child: Container(
                            height: 18,
                            margin: const EdgeInsets.symmetric(horizontal: 1.5),
                            decoration: BoxDecoration(
                              color: shade(counts[d][h]),
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            Row(
              children: [
                const SizedBox(width: 40),
                Text('${first.toString().padLeft(2, '0')}:00', style: small),
                const Spacer(),
                Text(l10n.reportFewer, style: small),
                for (final n in [0, most ~/ 3, 2 * most ~/ 3, most])
                  Container(
                    width: 12,
                    height: 12,
                    margin: const EdgeInsets.symmetric(horizontal: 2),
                    decoration: BoxDecoration(color: shade(n), borderRadius: BorderRadius.circular(3)),
                  ),
                Text(l10n.reportMore, style: small),
                const Spacer(),
                Text('${last.toString().padLeft(2, '0')}:00', style: small),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

typedef ReportBar = ({String id, String label, Money value, String? detail});

/// Horizontal bars, longest first, each labelled with its name and amount.
class ReportBars extends StatelessWidget {
  const ReportBars(this.bars, {super.key});
  final List<ReportBar> bars;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final most = bars.fold<int>(0, (m, b) => b.value.cents > m ? b.value.cents : m);
    return _Grow(
      builder: (t) => Column(
        children: [
          for (final b in bars)
            Padding(
              key: Key(b.id),
              padding: const EdgeInsets.only(bottom: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(b.label, maxLines: 1, overflow: TextOverflow.ellipsis),
                            if (b.detail case final d?) Text(d, style: theme.textTheme.bodySmall),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        b.value.format(),
                        key: Key('${b.id}-value'),
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: most == 0 ? 0 : b.value.cents / most * t,
                      minHeight: 8,
                      color: scheme.primary,
                      backgroundColor: scheme.surfaceContainerHighest,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// One "label .......... value" line. The value has its own key so tests can read it.
class ReportRow extends StatelessWidget {
  const ReportRow(this.id, this.label, this.value, {super.key, this.detail, this.icon, this.leading, this.chip});
  final String id;
  final String label;
  final String value;
  final String? detail;
  final IconData? icon;
  final Widget? leading;

  /// Shown before the value, e.g. a status chip.
  final Widget? chip;

  @override
  Widget build(BuildContext context) => ListTile(
    key: Key(id),
    dense: true,
    contentPadding: const EdgeInsets.symmetric(horizontal: 4),
    leading: leading ?? (icon == null ? null : Icon(icon, color: Theme.of(context).colorScheme.error, size: 20)),
    title: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
    subtitle: detail == null ? null : Text(detail!),
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (chip case final c?) ...[c, const SizedBox(width: 8)],
        Text(
          value,
          key: Key('$id-value'),
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
      ],
    ),
  );
}
