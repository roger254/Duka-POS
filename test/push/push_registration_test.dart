import 'package:duka_pos/src/hub/device_link.dart';
import 'package:duka_pos/src/hub/hub_config.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/test_app.dart';

void main() {
  const ownerPhone = DeviceLink(
    hubUrl: 'https://hub.example.test',
    deviceToken: 't',
    deviceId: 9,
    deviceName: "Amina's phone",
    deviceType: 'phone',
    receiptPrefix: 'PH2',
    shopName: 'Test Duka',
    staffName: 'Amina',
  );

  testWidgets('an approver registers the push token; locking keeps it; a cashier clears it', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    final users = (await tester.runAsync(() => db.select(db.users).get()))!;
    final owner = users.firstWhere((u) => u.id == ids.ownerId);
    final client = FakeHubClient();
    final push = FakePushClient(token: 'tok-1');
    await pumpApp(tester, db, hubClient: client, linkStore: InMemoryDeviceLinkStore(ownerPhone), push: push);
    expect(client.pushTokens, isEmpty, reason: 'nobody logged in yet');

    await loginAs(tester, ids.ownerId, '2580');
    await tester.pump();
    expect(client.pushTokens, [(owner.uuid!, 'tok-1', 'android')]);

    // Firebase hands out a new token: sent again.
    push.refreshes.add('tok-2');
    await tester.pump();
    expect(client.pushTokens.last, (owner.uuid!, 'tok-2', 'android'));

    // Locking the phone keeps the owner's token (they still hear about requests).
    await tapKey(tester, 'home-lock');
    final before = client.pushTokens.length;
    await tester.pump();
    expect(client.pushTokens, hasLength(before));

    // A cashier logs in on it: the token is removed.
    await loginAs(tester, ids.cashierId, '1357');
    await tester.pump();
    expect(client.pushTokens.last, isNull);
    await closeApp(tester, db);
  });

  testWidgets('no push on this device: nothing is sent to the Hub', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    final client = FakeHubClient();
    await pumpApp(
      tester,
      db,
      hubClient: client,
      linkStore: InMemoryDeviceLinkStore(ownerPhone),
      push: FakePushClient(),
    );
    await loginAs(tester, ids.ownerId, '2580');
    await tester.pump();
    expect(client.pushTokens, isEmpty);
    await closeApp(tester, db);
  });

  testWidgets('a shift-request push shows the new request without waiting 15 s', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    final client = FakeHubClient();
    final push = FakePushClient();
    await pumpApp(
      tester,
      db,
      hubClient: client,
      hubStore: InMemoryHubConfigStore(const HubConfig(url: 'https://hub.example.test', apiKey: 'dk_test')),
      push: push,
    );
    await loginAs(tester, ids.ownerId, '2580');
    await tapKey(tester, 'tile-dashboard');
    expect(find.byKey(const Key('phone-shifts-card')), findsNothing);

    client.liveShifts = [
      (
        id: 5,
        status: 'pending',
        userUuid: 'cashier-uuid',
        userName: 'Brian',
        deviceName: "Brian's phone",
        requestedAt: DateTime(2026, 12, 16, 8, 5),
        expiresAt: null,
      ),
    ];
    push.incoming.add({'kind': 'shift_request', 'request_id': '5'});
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key('phone-shift-5')), findsOneWidget);
    await closeApp(tester, db);
  });
}
