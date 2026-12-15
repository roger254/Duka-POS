import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../auth/session.dart';
import '../dashboard/dashboard_cards.dart';
import '../ui/common.dart';
import '../ui/labels.dart';
import 'shop_settings_repository.dart';

String dashCardTitle(AppLocalizations l10n, DashCard c) => switch (c) {
  DashCard.kpis => l10n.dashKpis,
  DashCard.shortcuts => l10n.dashShortcuts,
  DashCard.trend => l10n.reportTrend,
  DashCard.latestSales => l10n.reportLatestSales,
  DashCard.lowStock => l10n.reportLowStock,
  DashCard.bestSellers => l10n.reportBestSellers,
  DashCard.stockMoves => l10n.reportStockMoves,
  DashCard.payments => l10n.reportByMethod,
};

IconData dashCardIcon(DashCard c) => switch (c) {
  DashCard.kpis => Icons.speed_outlined,
  DashCard.shortcuts => Icons.apps_outlined,
  DashCard.trend => Icons.show_chart,
  DashCard.latestSales => Icons.receipt_long_outlined,
  DashCard.lowStock => Icons.warning_amber_rounded,
  DashCard.bestSellers => Icons.star_outline,
  DashCard.stockMoves => Icons.swap_vert,
  DashCard.payments => Icons.payments_outlined,
};

/// Shop settings card: which cards the Dashboard shows, and in what order.
/// Drag to reorder, switch to show/hide. Saved straight away.
class DashboardLayoutCard extends ConsumerWidget {
  const DashboardLayoutCard({super.key});

  Future<void> _save(BuildContext context, WidgetRef ref, DashLayout layout) => runGuarded(
    context,
    () => ref
        .read(shopSettingsRepositoryProvider)
        .update(ref.read(sessionProvider)!, dashboardLayout: formatDashLayout(layout)),
  );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final layout = parseDashLayout(ref.watch(shopSettingsProvider).value?.dashboardLayout);
    return SectionCard(
      key: const Key('dash-layout'),
      icon: Icons.dashboard_customize_outlined,
      title: l10n.dashLayoutTitle,
      hint: l10n.dashLayoutHint,
      children: [
        ReorderableListView(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          buildDefaultDragHandles: false,
          // onReorderItem: [to] is already adjusted for the removed item.
          onReorderItem: (from, to) {
            final next = [...layout];
            final item = next.removeAt(from);
            next.insert(to, item);
            _save(context, ref, next);
          },
          children: [
            for (final (i, e) in layout.indexed)
              ListTile(
                key: ValueKey(e.card),
                contentPadding: EdgeInsets.zero,
                leading: ReorderableDragStartListener(
                  index: i,
                  child: Icon(Icons.drag_indicator, color: scheme.outline),
                ),
                title: Row(
                  children: [
                    Icon(dashCardIcon(e.card), size: 18, color: e.shown ? scheme.primary : scheme.outline),
                    const SizedBox(width: 10),
                    Expanded(child: Text(dashCardTitle(l10n, e.card))),
                  ],
                ),
                trailing: Switch(
                  key: Key('dash-toggle-${e.card.name}'),
                  value: e.shown,
                  onChanged: (v) {
                    final next = [...layout];
                    next[i] = (card: e.card, shown: v);
                    _save(context, ref, next);
                  },
                ),
              ),
          ],
        ),
      ],
    );
  }
}
