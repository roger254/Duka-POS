import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/permission.dart';
import '../auth/session.dart';
import '../core/money.dart';
import '../core/quantity.dart';
import '../data/database.dart';
import '../inventory/inventory_service.dart';
import '../inventory/inventory_widgets.dart';
import '../reports/report_service.dart';
import '../reports/reports_screen.dart';
import '../sales/sales_service.dart';
import '../shifts/phone_shifts_card.dart';
import '../shop/dashboard_layout_card.dart';
import '../shop/shop_settings_repository.dart';
import '../ui/common.dart';
import '../ui/labels.dart';
import '../ui/shell_scope.dart';
import 'dashboard_cards.dart';

/// Owners' and managers' start page: today's key figures, shortcuts and the
/// cards chosen in Shop settings → Dashboard (or with the Customise button).
class DashboardScreen extends ConsumerWidget {
  const DashboardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final session = ref.watch(sessionProvider);
    final canCustomise = session?.can(Permission.manageUsers) ?? false;
    final layout = parseDashLayout(ref.watch(shopSettingsProvider).value?.dashboardLayout);
    final today = ReportPeriod.containing(ReportRange.day, DateTime.now());
    final report = ref.watch(salesReportProvider(today)).value;

    return Scaffold(
      appBar: DukaAppBar(
        title: l10n.tileDashboard,
        actions: [
          if (canCustomise)
            IconButton(
              key: const Key('dash-customise'),
              tooltip: l10n.dashCustomise,
              icon: const Icon(Icons.dashboard_customize_outlined),
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => Dialog(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 520),
                    child: const SingleChildScrollView(child: DashboardLayoutCard()),
                  ),
                ),
              ),
            ),
        ],
      ),
      body: PageBody(
        maxWidth: 1180,
        child: LayoutBuilder(
          builder: (context, box) {
            final columns = box.maxWidth >= 900 ? 2 : 1;
            final half = (box.maxWidth - 24 - 12 * (columns - 1)) / columns;
            final shown = [
              for (final e in layout)
                if (e.shown) e.card,
            ];
            return ListView(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
              children: [
                const WelcomeBanner(),
                const SizedBox(height: 12),
                const PhoneShiftsCard(hideWhenEmpty: true),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    for (final c in shown)
                      SizedBox(
                        width: c == DashCard.kpis || c == DashCard.shortcuts ? box.maxWidth - 24 : half,
                        child: _card(context, ref, c, report, today),
                      ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _card(BuildContext context, WidgetRef ref, DashCard c, SalesReport? r, ReportPeriod today) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final title = dashCardTitle(l10n, c);
    Widget empty(String text) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Text(text, style: TextStyle(color: scheme.onSurfaceVariant)),
    );
    return KeyedSubtree(
      key: Key('dash-${c.name}'),
      child: switch (c) {
        DashCard.kpis => _Kpis(report: r),
        DashCard.shortcuts => ReportPanel(title: title, child: const _Shortcuts()),
        DashCard.trend => ReportPanel(
          title: title,
          child: r == null || r.saleCount == 0 ? empty(l10n.reportNoSales) : TrendChart(report: r),
        ),
        DashCard.latestSales => ReportPanel(
          title: title,
          child: switch (ref.watch(latestSalesProvider(today)).value ?? const <SaleSummary>[]) {
            [] => empty(l10n.reportNoSales),
            final sales => Column(
              children: [
                for (final s in sales.take(6))
                  ReportRow(
                    'dash-sale-${s.sale.id}',
                    l10n.saleTitle(s.sale),
                    Money.cents(s.sale.totalCents).format(),
                    detail: s.cashierName,
                    chip: switch (s.sale.status) {
                      SaleStatus.paid => StatusChip(text: l10n.salePaidBadge, color: upColour(scheme)),
                      SaleStatus.cancelled => StatusChip(text: l10n.saleCancelledBadge, color: scheme.error),
                      _ => StatusChip(text: l10n.saleAwaitingPaymentBadge),
                    },
                  ),
              ],
            ),
          },
        ),
        DashCard.lowStock => ReportPanel(
          title: title,
          child: switch (ref.watch(productListProvider((search: '', includeInactive: false, lowOnly: true))).value ??
              const <ProductView>[]) {
            [] => empty(l10n.stockNothingLow),
            final low => Column(
              children: [
                // Below zero first: those need a count, not just a reorder.
                for (final p in [...low.where((v) => v.isNegative), ...low.where((v) => !v.isNegative)].take(6))
                  ReportRow(
                    'dash-low-${p.product.id}',
                    p.product.name,
                    p.isNegative ? l10n.stockNegativeReconcile(stockText(p)) : l10n.reportStockLeft(stockText(p)),
                    icon: p.isNegative ? Icons.report_problem_outlined : Icons.warning_amber_rounded,
                  ),
              ],
            ),
          },
        ),
        DashCard.bestSellers => ReportPanel(
          title: title,
          child: r == null || r.topProducts.isEmpty
              ? empty(l10n.reportNoSales)
              : Column(
                  children: [
                    for (final (i, p) in r.topProducts.take(5).indexed)
                      ReportRow(
                        'dash-product-${p.productId}',
                        '${i + 1}. ${p.name}',
                        p.total.format(),
                        detail: '${p.quantity.format()} ${p.unit}',
                      ),
                  ],
                ),
        ),
        DashCard.stockMoves => ReportPanel(
          title: title,
          child: switch (ref.watch(recentMovesProvider).value ?? const <(LedgerEntry, Product)>[]) {
            [] => empty(l10n.stockNoProducts),
            final moves => Column(
              children: [
                for (final (e, p) in moves)
                  ReportRow(
                    'dash-move-${e.id}',
                    p.name,
                    '${e.qtyDeltaMilli > 0 ? '+' : ''}${Quantity.milli(e.qtyDeltaMilli).format()} ${p.unit}',
                    chip: StatusChip(
                      text: l10n.ledgerReason(e.reason),
                      color: e.qtyDeltaMilli > 0 ? upColour(scheme) : scheme.error,
                    ),
                  ),
              ],
            ),
          },
        ),
        DashCard.payments => ReportPanel(
          title: title,
          child: r == null || r.byMethod.isEmpty
              ? empty(l10n.reportNoSales)
              : ReportBars([
                  for (final m in PaymentMethod.values)
                    if (r.byMethod[m] case final amount?)
                      (
                        id: 'dash-method-${m.name}',
                        label: m == PaymentMethod.cash ? l10n.sellPayCash : l10n.sellPayMpesa,
                        value: amount,
                        detail: null,
                      ),
                ]),
        ),
      },
    );
  }
}

/// Today's headline figures.
class _Kpis extends StatelessWidget {
  const _Kpis({required this.report});
  final SalesReport? report;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final r = report;
    final tiles = [
      StatTile(
        'dash-total',
        l10n.reportTotalSales,
        r?.total.format() ?? '—',
        icon: Icons.payments_outlined,
        tint: scheme.primary,
        change: r?.totalChange,
      ),
      StatTile(
        'dash-count',
        l10n.reportSaleCount,
        '${r?.saleCount ?? 0}',
        icon: Icons.receipt_long_outlined,
        tint: const Color(0xFF6366F1),
        change: r?.countChange,
      ),
      StatTile(
        'dash-average',
        l10n.reportAverageSale,
        r?.averageSale.format() ?? '—',
        icon: Icons.shopping_basket_outlined,
        tint: const Color(0xFFF59E0B),
      ),
      StatTile(
        'dash-profit',
        l10n.reportProfit,
        r?.grossProfit?.format() ?? '—',
        icon: Icons.trending_up,
        tint: const Color(0xFF10B981),
      ),
    ];
    return LayoutBuilder(
      builder: (context, box) {
        final perRow = box.maxWidth >= 760 ? 4 : 2;
        final w = (box.maxWidth - 12 * (perRow - 1)) / perRow;
        return Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [for (final t in tiles) SizedBox(width: w, child: t)],
        );
      },
    );
  }
}

/// Big buttons to the everyday screens the person may open.
class _Shortcuts extends ConsumerWidget {
  const _Shortcuts();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final session = ref.watch(sessionProvider);
    final open = ShellScope.openOf(context);
    if (session == null || open == null) return const SizedBox.shrink();
    final items = [
      ('sell', Icons.point_of_sale, l10n.tileSell, Permission.sell, const Color(0xFF16A34A)),
      ('sales', Icons.receipt_long_outlined, l10n.tileSales, Permission.sell, const Color(0xFF0EA5E9)),
      ('products', Icons.inventory_2_outlined, l10n.tileProducts, Permission.manageProducts, const Color(0xFF8B5CF6)),
      ('stock-in', Icons.local_shipping_outlined, l10n.tileStockIn, Permission.stockIn, const Color(0xFFF59E0B)),
      ('stock-levels', Icons.bar_chart, l10n.tileStockLevels, Permission.viewStockLevels, const Color(0xFF14B8A6)),
      ('reports', Icons.insights_outlined, l10n.tileReports, Permission.viewReports, const Color(0xFF6366F1)),
      ('staff', Icons.people_outline, l10n.tileStaff, Permission.manageUsers, const Color(0xFFEC4899)),
      ('shop', Icons.storefront_outlined, l10n.tileShopSettings, Permission.manageUsers, const Color(0xFF64748B)),
    ];
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        for (final (id, icon, label, perm, colour) in items)
          if (session.can(perm))
            HoverLift(
              child: Material(
                color: colour.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(12),
                child: InkWell(
                  key: Key('dash-open-$id'),
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => open(id),
                  child: SizedBox(
                    width: 132,
                    height: 84,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(icon, color: colour),
                        const SizedBox(height: 8),
                        Text(
                          label,
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
      ],
    );
  }
}
