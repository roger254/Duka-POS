import 'package:duka_pos/src/hub/device_link.dart';
import 'package:duka_pos/src/hub/hub_config.dart';
import 'package:duka_pos/src/shifts/phone_shifts_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/test_app.dart';

void main() {
  const hub = HubConfig(url: 'https://hub.example.test', apiKey: 'dk_test');

  FakeHubClient clientWithShifts() => FakeHubClient()
    ..liveShifts = [
      (
        id: 5,
        status: 'pending',
        userUuid: 'cashier-uuid',
        userName: 'Brian',
        deviceName: "Brian's phone",
        requestedAt: DateTime(2026, 12, 16, 8, 5),
        expiresAt: null,
      ),
      (
        id: 6,
        status: 'approved',
        userUuid: 'other-uuid',
        userName: 'Wanjiru',
        deviceName: "Wanjiru's phone",
        requestedAt: DateTime(2026, 12, 16, 7, 50),
        expiresAt: DateTime(2026, 12, 16, 19),
      ),
    ];

  testWidgets('the Dashboard lists phone shifts; owner approves, declines and ends one', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    final client = clientWithShifts();
    await pumpApp(tester, db, hubClient: client, hubStore: InMemoryHubConfigStore(hub));
    await loginAs(tester, ids.ownerId, '2580');
    await tapKey(tester, 'tile-dashboard');

    expect(find.byKey(const Key('phone-shifts-card')), findsOneWidget);
    expect(find.text("Brian · Brian's phone"), findsOneWidget);
    expect(find.textContaining('selling until'), findsOneWidget);

    await tapKey(tester, 'phone-shift-approve-5');
    final owner = client.shiftDecisions.single;
    expect((owner.$1, owner.$2), (5, 'approve'));
    expect(owner.$3, isNotEmpty);
    expect(find.byKey(const Key('phone-shift-revoke-5')), findsOneWidget);

    await tapKey(tester, 'phone-shift-revoke-6');
    await tapKey(tester, 'phone-shift-revoke-yes');
    expect(client.shiftDecisions.last.$2, 'revoke');
    expect(find.byKey(const Key('phone-shift-6')), findsNothing);

    // The Hub is read again every 15 s while the card is on screen.
    final calls = client.shiftListCalls;
    await tester.pump(PhoneShiftsCard.pollEvery);
    await tester.pump();
    expect(client.shiftListCalls, calls + 1);
    await closeApp(tester, db);
  });

  testWidgets('decline removes the request; nothing left hides the Dashboard card', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    final client = clientWithShifts()..liveShifts.removeLast();
    await pumpApp(tester, db, hubClient: client, hubStore: InMemoryHubConfigStore(hub));
    await loginAs(tester, ids.ownerId, '2580');
    await tapKey(tester, 'tile-dashboard');

    await tapKey(tester, 'phone-shift-decline-5');
    expect(client.shiftDecisions.single.$2, 'decline');
    expect(find.byKey(const Key('phone-shifts-card')), findsNothing);
    await closeApp(tester, db);
  });

  testWidgets('Shop settings always shows the card, even with nothing waiting', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    final client = FakeHubClient();
    await pumpApp(tester, db, hubClient: client, hubStore: InMemoryHubConfigStore(hub));
    await loginAs(tester, ids.ownerId, '2580');
    await tapKey(tester, 'tile-shop');
    await tester.scrollUntilVisible(
      find.byKey(const Key('phone-shifts-card')),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('No one is waiting and no phone shift is running.'), findsOneWidget);
    await closeApp(tester, db);
  });

  testWidgets('the owner approves on their own linked phone with their PIN', (tester) async {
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
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    final client = clientWithShifts()..liveShifts.removeLast();
    await pumpApp(tester, db, hubClient: client, linkStore: InMemoryDeviceLinkStore(ownerPhone));
    await loginAs(tester, ids.ownerId, '2580');
    await tapKey(tester, 'tile-dashboard');
    expect(find.byKey(const Key('phone-shift-5')), findsOneWidget);

    // A wrong PIN: the Hub refuses and nothing changes.
    await tapKey(tester, 'phone-shift-approve-5');
    await tester.enterText(find.byKey(const Key('phone-shift-pin')), '1111');
    await tapKey(tester, 'phone-shift-pin-ok');
    expect(find.text('Wrong PIN.'), findsOneWidget);
    expect(client.shiftDecisions, isEmpty);

    await tapKey(tester, 'phone-shift-approve-5');
    await tester.enterText(find.byKey(const Key('phone-shift-pin')), '2580');
    await tapKey(tester, 'phone-shift-pin-ok');
    expect(client.shiftPins, ['1111', '2580']);
    expect(client.shiftDecisions.single.$2, 'approve');
    expect(find.byKey(const Key('phone-shift-revoke-5')), findsOneWidget);
    await closeApp(tester, db);
  });

  testWidgets('no card without a Hub', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    final client = clientWithShifts();
    await pumpApp(tester, db, hubClient: client);
    await loginAs(tester, ids.ownerId, '2580');
    await tapKey(tester, 'tile-dashboard');
    expect(find.byKey(const Key('phone-shifts-card')), findsNothing);
    expect(client.shiftListCalls, 0);
    await closeApp(tester, db);
  });

  testWidgets('a cashier never sees phone shifts', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    final client = clientWithShifts();
    await pumpApp(tester, db, hubClient: client, hubStore: InMemoryHubConfigStore(hub));
    await loginAs(tester, ids.cashierId, '1357');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('phone-shifts-card')), findsNothing);
    expect(client.shiftListCalls, 0);
    await closeApp(tester, db);
  });
}
