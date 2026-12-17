import 'package:duka_pos/src/hub/hub_client.dart';
import 'package:duka_pos/src/hub/hub_config.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/test_app.dart';

/// docs/Hub_Required_Plan.md, phase C: the owner checks sales a till made offline.
void main() {
  OfflineSale sale(String uuid, String receipt, int cents) => (
    saleUuid: uuid,
    receiptNumber: receipt,
    status: 'paid',
    totalCents: cents,
    cashier: 'Brian',
    device: 'Till',
    madeAt: DateTime.utc(2026, 12, 17, 9),
    syncedAt: DateTime.utc(2026, 12, 17, 13),
  );

  const config = HubConfig(url: 'https://hub.example.co.ke', apiKey: 'k');

  testWidgets('the owner sees offline sales on home and accepts one, then all', (tester) async {
    final db = memoryDb();
    final ids = await seedShop(db);
    final hub = FakeHubClient()
      ..offlineSales = [sale('s1', 'TILL1-0001', 25000), sale('s2', 'TILL1-0002', 900), sale('s3', 'TILL1-0003', 100)];
    await pumpApp(tester, db, hubClient: hub, hubStore: InMemoryHubConfigStore(config));
    await loginAs(tester, ids.ownerId, '2580');

    expect(find.text('3 offline sales to check'), findsOneWidget);
    await tapKey(tester, 'offline-sales-notice');
    expect(find.textContaining('TILL1-0001'), findsOneWidget);
    expect(find.textContaining('by Brian'), findsWidgets);

    await tapKey(tester, 'offline-accept-s1');
    expect(hub.acceptedOffline.single, ['s1']);
    expect(find.textContaining('TILL1-0001'), findsNothing);

    await tapKey(tester, 'offline-accept-all');
    await tapKey(tester, 'offline-accept-all-confirm');
    expect(hub.acceptedOffline.last, isNull);
    expect(find.text('Nothing to check. Every offline sale has been accepted.'), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('offline-sales-notice')), findsNothing);
    await closeApp(tester, db);
  });

  testWidgets('cashiers never see the offline sales notice', (tester) async {
    final db = memoryDb();
    final ids = await seedShop(db);
    final hub = FakeHubClient()..offlineSales = [sale('s1', 'TILL1-0001', 25000)];
    await pumpApp(tester, db, hubClient: hub, hubStore: InMemoryHubConfigStore(config));
    await loginAs(tester, ids.cashierId, '1357');
    await backToHome(tester);
    expect(find.byKey(const Key('offline-sales-notice')), findsNothing);
    await closeApp(tester, db);
  });
}
