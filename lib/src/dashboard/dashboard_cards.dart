/// The cards the owner can place on the Dashboard, in their default order.
///
/// Saved in shop settings as one short text: card ids in order, hidden ones
/// with a "!" in front, e.g. "kpis,shortcuts,trend,!payments". Unknown ids are
/// ignored; cards missing from the text (added in a later version) go at the
/// end, hidden unless they are on by default.
enum DashCard {
  kpis(true),
  shortcuts(true),
  trend(true),
  latestSales(true),
  lowStock(true),
  bestSellers(true),
  stockMoves(false),
  payments(false);

  const DashCard(this.onByDefault);
  final bool onByDefault;
}

typedef DashLayout = List<({DashCard card, bool shown})>;

DashLayout parseDashLayout(String? text) {
  final result = <({DashCard card, bool shown})>[];
  final seen = <DashCard>{};
  for (final raw in (text ?? '').split(',')) {
    final item = raw.trim();
    if (item.isEmpty) continue;
    final hidden = item.startsWith('!');
    final card = DashCard.values.where((c) => c.name == (hidden ? item.substring(1) : item)).firstOrNull;
    if (card == null || !seen.add(card)) continue;
    result.add((card: card, shown: !hidden));
  }
  for (final c in DashCard.values) {
    if (seen.add(c)) result.add((card: c, shown: c.onByDefault));
  }
  return result;
}

String formatDashLayout(DashLayout layout) =>
    [for (final e in layout) e.shown ? e.card.name : '!${e.card.name}'].join(',');
