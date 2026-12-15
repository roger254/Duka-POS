import 'package:duka_pos/src/dashboard/dashboard_cards.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('no saved layout: every card in default order, default ones shown', () {
    final layout = parseDashLayout(null);
    expect(layout.map((e) => e.card), DashCard.values);
    expect(
      [
        for (final e in layout)
          if (e.shown) e.card,
      ],
      [
        for (final c in DashCard.values)
          if (c.onByDefault) c,
      ],
    );
  });

  test('saved order and hidden cards survive a round trip; junk and repeats are ignored', () {
    final layout = parseDashLayout('trend,!kpis,bogus,trend,payments');
    expect(layout.take(3).map((e) => (e.card, e.shown)), [
      (DashCard.trend, true),
      (DashCard.kpis, false),
      (DashCard.payments, true),
    ]);
    // Cards missing from the text follow, with their default on/off.
    expect(layout.length, DashCard.values.length);
    expect(parseDashLayout(formatDashLayout(layout)), layout);
  });
}
