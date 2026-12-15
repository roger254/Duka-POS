import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/test_app.dart';

void main() {
  testWidgets('owner adds a VAT rate in Shop settings', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    await pumpApp(tester, db);
    await loginAs(tester, ids.ownerId, '2580');
    await tapKey(tester, 'tile-shop');

    await tester.scrollUntilVisible(find.byKey(const Key('vat-add')), 200, scrollable: find.byType(Scrollable).first);
    expect(find.byKey(const Key('vat-B')), findsOneWidget);
    await tapKey(tester, 'vat-add');
    await tester.enterText(find.byKey(const Key('vat-code')), 'F');
    await tester.enterText(find.byKey(const Key('vat-name')), 'Tourism levy');
    await tester.enterText(find.byKey(const Key('vat-rate')), '2.5');
    await tapKey(tester, 'vat-save');

    expect(find.byKey(const Key('vat-F')), findsOneWidget);
    expect(find.text('2.5%'), findsOneWidget);
    await closeApp(tester, db);
  });

  testWidgets('owner sees a welcome on the dashboard', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    await pumpApp(tester, db);
    await loginAs(tester, ids.ownerId, '2580');
    await tapKey(tester, 'tile-reports');

    expect(find.byKey(const Key('welcome-banner')), findsOneWidget);
    expect(find.textContaining('Amina'), findsWidgets);
    await closeApp(tester, db);
  });
}
