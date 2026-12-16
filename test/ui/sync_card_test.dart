import 'package:duka_pos/src/hub/hub_config.dart';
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
