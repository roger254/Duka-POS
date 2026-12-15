import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/test_app.dart';

void main() {
  testWidgets('owner loads demo data from Shop settings and sees the dashboard', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    await pumpApp(tester, db);
    tester.view.physicalSize = const Size(1366, 900); // till PC: sidebar layout
    await tester.pumpAndSettle();
    await loginAs(tester, ids.ownerId, '2580');

    await tapKey(tester, 'tile-shop');
    await tapKey(tester, 'settings-demo-data');
    await tester.tap(find.byKey(const Key('demo-confirm')));
    // The loader writes ~1,000 sales: let the real database work finish.
    await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 8)));
    await tester.pumpAndSettle();
    expect(find.textContaining('Demo data loaded:'), findsOneWidget);

    await tapKey(tester, 'tile-reports');
    await tapKey(tester, 'report-prev'); // yesterday: a full day of demo sales
    expect(find.byKey(const Key('report-trend')), findsOneWidget);
    expect(find.byKey(const Key('report-total-value')), findsOneWidget);

    await tapKey(tester, 'report-range-week');
    expect(find.byKey(const Key('report-busy-hours')), findsOneWidget);
    expect(find.text('Busy hours'), findsOneWidget);
    expect(find.textContaining('Demo Wanjiku'), findsOneWidget);

    // Demo products have cost prices, so profit and margin are shown.
    final profit = tester.widget<Text>(find.byKey(const Key('report-profit-value')));
    expect(profit.data, startsWith('KES'));
    expect(find.textContaining('% margin'), findsOneWidget);
    await closeApp(tester, db);
  });
}
