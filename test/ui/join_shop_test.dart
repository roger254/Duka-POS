import 'package:duka_pos/src/core/errors.dart';
import 'package:duka_pos/src/hub/auto_signup.dart';
import 'package:duka_pos/src/hub/hub_config.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/test_app.dart';

void main() {
  const hub = HubConfig(url: 'https://hub.example.test', apiKey: 'dk_test');

  testWidgets('a new phone joins a shop with a code, then can unlink', (tester) async {
    final db = memoryDb();
    final client = FakeHubClient();
    final links = InMemoryDeviceLinkStore();
    await pumpApp(tester, db, hubClient: client, linkStore: links);

    await tapKey(tester, 'setup-join');
    // No Hub address to type: the app was built for one Hub.
    expect(find.byKey(const Key('join-hub-url')), findsNothing);
    // Digits only and at most 6: stray letters are dropped.
    await tester.enterText(find.byKey(const Key('join-code')), '12a3456789');
    await tester.enterText(find.byKey(const Key('join-device-name')), "Wanjiru's phone");
    await tapKey(tester, 'join-submit');

    expect(client.redeems.single, (hubUrl: kDefaultHubUrl, code: '123456', deviceName: "Wanjiru's phone"));
    expect(links.link?.deviceToken, 'fake-device-token');
    expect(find.byKey(const Key('linked-device')), findsOneWidget);
    expect(find.text('Linked to Test Duka'), findsOneWidget);
    expect(find.textContaining('PH1'), findsOneWidget);

    await tapKey(tester, 'linked-unlink');
    await tapKey(tester, 'linked-unlink-yes');
    expect(links.link, isNull);
    expect(find.byKey(const Key('setup-join')), findsOneWidget);
    await closeApp(tester, db);
  });

  testWidgets('a wrong or short code is refused with a message', (tester) async {
    final db = memoryDb();
    final client = FakeHubClient();
    await pumpApp(tester, db, hubClient: client);

    await tapKey(tester, 'setup-join');
    await tester.enterText(find.byKey(const Key('join-code')), '123');
    await tapKey(tester, 'join-submit');
    expect(find.text('Enter the 6-digit code.'), findsOneWidget);
    expect(client.redeems, isEmpty);

    client.error = const UserInputException('Invite code not found');
    await tester.enterText(find.byKey(const Key('join-code')), '999999');
    await tapKey(tester, 'join-submit');
    expect(find.text('Invite code not found'), findsOneWidget);
    expect(find.byKey(const Key('join-submit')), findsOneWidget); // still on the Join screen
    await closeApp(tester, db);
  });

  testWidgets('owner makes a phone code for a cashier; without a Hub it says to set one up', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    final client = FakeHubClient()..inviteCode = '042917';
    final hubStore = InMemoryHubConfigStore();
    await pumpApp(tester, db, hubClient: client, hubStore: hubStore);
    await loginAs(tester, ids.ownerId, '2580');
    await tapKey(tester, 'tile-staff');
    await tester.tap(find.text('Brian'));
    await tester.pumpAndSettle();

    await tapKey(tester, 'staff-link-device');
    expect(find.byKey(const Key('invite-needs-hub')), findsOneWidget);
    await tapKey(tester, 'invite-close');
    expect(client.invites, isEmpty);
    await closeApp(tester, db);
  });

  testWidgets('invite shows the code, QR and countdown', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    final client = FakeHubClient()..inviteCode = '042917';
    await pumpApp(tester, db, hubClient: client, hubStore: InMemoryHubConfigStore(hub));
    await loginAs(tester, ids.ownerId, '2580');
    await tapKey(tester, 'tile-staff');
    await tester.tap(find.text('Brian'));
    await tester.pumpAndSettle();

    await tapKey(tester, 'staff-link-device');
    await tapKey(tester, 'invite-create');
    expect(client.invites.single, (staffName: 'Brian', deviceType: 'phone', localUserId: ids.cashierId));
    expect(find.text('042 917'), findsOneWidget);
    expect(find.byKey(const Key('invite-qr')), findsOneWidget);
    final countdown = tester.widget<Text>(find.byKey(const Key('invite-countdown'))).data!;
    expect(countdown, matches(RegExp(r'^Expires in 1[45]:\d\d$')));
    await tapKey(tester, 'invite-close');
    await closeApp(tester, db);
  });

  testWidgets('Staff links the Windows till from the top of the screen, with no phone/till choice', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    final client = FakeHubClient()..inviteCode = '514203';
    await pumpApp(tester, db, hubClient: client, hubStore: InMemoryHubConfigStore(hub));
    await loginAs(tester, ids.ownerId, '2580');

    await tapKey(tester, 'tile-staff');
    // The entry point is on Staff itself, not inside a person's card.
    await tapKey(tester, 'staff-link-till');

    // A till invite is fixed: no phone/till choice.
    expect(find.byKey(const Key('invite-type-phone')), findsNothing);
    expect(find.byKey(const Key('invite-type-till')), findsNothing);

    await tapKey(tester, 'invite-create');
    expect(client.invites.single, (staffName: 'Windows till', deviceType: 'till', localUserId: null));
    expect(find.text('514 203'), findsOneWidget);
    await tapKey(tester, 'invite-close');
    await closeApp(tester, db);
  });

  testWidgets('an expired code offers a new one', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    final client = FakeHubClient()..inviteTtl = const Duration(seconds: -1);
    await pumpApp(tester, db, hubClient: client, hubStore: InMemoryHubConfigStore(hub));
    await loginAs(tester, ids.ownerId, '2580');
    await tapKey(tester, 'tile-staff');
    await tester.tap(find.text('Brian'));
    await tester.pumpAndSettle();

    await tapKey(tester, 'staff-link-device');
    await tapKey(tester, 'invite-type-till');
    await tapKey(tester, 'invite-create');
    expect(find.text('This code has expired.'), findsOneWidget);
    client.inviteTtl = const Duration(minutes: 15);
    await tapKey(tester, 'invite-new');
    expect(client.invites.map((i) => i.deviceType), ['till', 'till']);
    expect(find.textContaining('Expires in'), findsOneWidget);
    await tapKey(tester, 'invite-close');
    await closeApp(tester, db);
  });

  testWidgets('Shop settings lists linked devices and revokes one', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    final client = FakeHubClient()
      ..devices = [
        (
          id: 3,
          name: "Wanjiru's phone",
          deviceType: 'phone',
          receiptPrefix: 'PH1',
          lastSeenAt: DateTime(2026, 12, 15, 9, 30),
          revokedAt: null,
        ),
        (id: 4, name: 'Back till', deviceType: 'till', receiptPrefix: 'TILL1', lastSeenAt: null, revokedAt: null),
      ];
    await pumpApp(tester, db, hubClient: client, hubStore: InMemoryHubConfigStore(hub));
    await loginAs(tester, ids.ownerId, '2580');
    await tapKey(tester, 'tile-shop');

    // The page scrolls; the Dashboard card inside it has its own list, so name the outer one.
    await tester.scrollUntilVisible(find.byKey(const Key('device-4')), 300, scrollable: find.byType(Scrollable).first);
    expect(find.byKey(const Key('device-3')), findsOneWidget);
    await tapKey(tester, 'device-revoke-3');
    await tapKey(tester, 'device-revoke-yes');
    expect(client.revoked, [3]);
    expect(find.text('Revoked'), findsOneWidget);
    expect(find.byKey(const Key('device-revoke-4')), findsOneWidget);
    await closeApp(tester, db);
  });
}
