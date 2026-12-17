import 'package:duka_pos/src/hub/device_link.dart';
import 'package:duka_pos/src/hub/hub_config.dart';
import 'package:duka_pos/src/sync/sync_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/test_app.dart';

void main() {
  const hub = HubConfig(url: 'https://hub.example.test', apiKey: 'dk_test');

  testWidgets('owner turns on sync: the till registers, sends everything, then shows status', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    final client = FakeHubClient();
    final links = InMemoryDeviceLinkStore();
    await pumpApp(tester, db, hubClient: client, hubStore: InMemoryHubConfigStore(hub), linkStore: links);
    await loginAs(tester, ids.ownerId, '2580');
    await tapKey(tester, 'tile-shop');

    final turnOn = find.byKey(const Key('sync-turn-on'));
    await tester.scrollUntilVisible(turnOn, 300, scrollable: find.byType(Scrollable).first);
    await tapKey(tester, 'sync-turn-on');

    expect(client.selfRegistrations, ['Main till']);
    expect(links.link?.deviceToken, 'fake-till-token');
    expect(client.syncBatches, isNotEmpty);
    expect(client.syncBatches.first.map((r) => r.entity), containsAll(['shop_settings', 'users']));
    expect(find.textContaining('Everything sent'), findsOneWidget);

    client.syncBatches.clear();
    await tapKey(tester, 'sync-now');
    expect(client.syncBatches, isEmpty, reason: 'nothing changed since');
    expect(find.byKey(const Key('sync-error')), findsNothing);
    await closeApp(tester, db);
  });

  testWidgets('the Sync card says which records the Hub refused', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    // The seeded shop has no products; which records are refused doesn't matter here.
    final client = FakeHubClient()..refuse = (r) => r.entity == 'users' ? 'product_limit' : null;
    await pumpApp(
      tester,
      db,
      hubClient: client,
      hubStore: InMemoryHubConfigStore(hub),
      linkStore: InMemoryDeviceLinkStore(),
    );
    await loginAs(tester, ids.ownerId, '2580');
    await tapKey(tester, 'tile-shop');
    final turnOn = find.byKey(const Key('sync-turn-on'));
    await tester.scrollUntilVisible(turnOn, 300, scrollable: find.byType(Scrollable).first);
    await tapKey(tester, 'sync-turn-on');

    expect(find.byKey(const Key('sync-refused-products')), findsOneWidget);
    expect(find.textContaining('trial product limit'), findsOneWidget);
    expect(find.byKey(const Key('sync-refused-sales')), findsNothing);

    client.refuse = null;
    await tapKey(tester, 'sync-now');
    expect(find.byKey(const Key('sync-refused-products')), findsNothing);
    await closeApp(tester, db);
  });

  testWidgets('a phone that joins gets the shop from the Hub and a cashier can log in', (tester) async {
    final client = FakeHubClient();
    // The main till: a seeded shop, synced to the (fake) Hub.
    final tillDb = memoryDb();
    await tester.runAsync(() async {
      await seedShop(tillDb);
      final engine = SyncEngine(tillDb, client);
      await engine.enable(receiptPrefix: 'TILL1');
      await engine.syncNow(
        const DeviceLink(
          hubUrl: 'https://hub.example.test',
          deviceToken: 'till',
          deviceId: 1,
          deviceName: 'Main till',
          deviceType: 'till',
          receiptPrefix: 'TILL1',
          shopName: 'Test Duka',
          staffName: '',
        ),
      );
    });

    final db = memoryDb();
    await pumpApp(tester, db, hubClient: client, linkStore: InMemoryDeviceLinkStore());
    await tapKey(tester, 'setup-join');
    await tester.enterText(find.byKey(const Key('join-hub-url')), 'https://hub.example.test');
    await tester.enterText(find.byKey(const Key('join-code')), '123456');
    await tapKey(tester, 'join-submit');
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('linked-device')), findsNothing, reason: 'the shop arrived, so login shows');
    final cashier = (await tester.runAsync(
      () => (db.select(db.users)..where((u) => u.name.equals('Brian'))).getSingle(),
    ))!;
    await loginAs(tester, cashier.id, '1357');
    expect(find.byKey(const Key('login-pick')), findsNothing);
    await closeApp(tester, db);
    await tillDb.close();
  });

  testWidgets('the Sync card stays hidden until a Hub is set up', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    await pumpApp(tester, db);
    await loginAs(tester, ids.ownerId, '2580');
    await tapKey(tester, 'tile-shop');
    expect(find.byKey(const Key('sync-card'), skipOffstage: false), findsNothing);
    await closeApp(tester, db);
  });
}
