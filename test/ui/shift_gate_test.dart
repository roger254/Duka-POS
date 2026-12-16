import 'package:duka_pos/src/core/errors.dart';
import 'package:duka_pos/src/hub/device_link.dart';
import 'package:duka_pos/src/shifts/shift_pass.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/test_app.dart';

void main() {
  const phoneLink = DeviceLink(
    hubUrl: 'https://hub.example.test',
    deviceToken: 'phone-token',
    deviceId: 3,
    deviceName: 'Phone',
    deviceType: 'phone',
    receiptPrefix: 'PH1',
    shopName: 'Test Duka',
    staffName: 'Brian',
  );
  final opening = DateTime.utc(2026, 12, 16, 7);
  final closing = DateTime.utc(2026, 12, 16, 16);

  Finder sell() => find.byKey(const Key('sell-total'));
  Finder locked() => find.byKey(const Key('shift-locked'));

  testWidgets('a cashier on a phone asks, waits, sells once approved, and is locked when revoked', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    final client = FakeHubClient()..hubClock = opening;
    var now = opening;
    await pumpApp(tester, db, hubClient: client, linkStore: InMemoryDeviceLinkStore(phoneLink), clock: () => now);
    await loginAs(tester, ids.cashierId, '1357'); // cashiers start on Sell on phones
    await tester.pump();

    expect(locked(), findsOneWidget);
    expect(sell(), findsNothing);
    // Not tapKey: the waiting bar animates forever, so the screen never "settles".
    await tester.tap(find.byKey(const Key('shift-ask')));
    await tester.pump();
    await tester.pump();
    expect(client.shiftRequests, hasLength(1));
    expect(find.text('Waiting for approval on the main till…'), findsOneWidget);

    // The owner approves on the main till; the phone notices on its next check.
    client.shiftAnswer = (id: 7, status: 'approved', expiresAt: closing, serverTime: opening);
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    expect(sell(), findsOneWidget);

    // Later the owner ends the shift.
    client.shiftAnswer = (id: 7, status: 'revoked', expiresAt: closing, serverTime: opening);
    now = now.add(const Duration(minutes: 1));
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    expect(locked(), findsOneWidget);
    expect(find.text('Your shift was ended from the main till.'), findsOneWidget);
    await closeApp(tester, db);
  });

  testWidgets('an approved shift locks at closing time even when the phone is offline', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    final cashier = (await tester.runAsync(
      () => (db.select(db.users)..where((u) => u.id.equals(ids.cashierId))).getSingle(),
    ))!;
    final store = InMemoryShiftPassStore(
      ShiftPass.fromHub((id: 7, status: 'approved', expiresAt: closing, serverTime: opening), cashier.uuid!, opening),
    );
    final client = FakeHubClient()..error = const UserInputException('Could not reach the Hub.');
    var now = closing.subtract(const Duration(minutes: 1));
    await pumpApp(
      tester,
      db,
      hubClient: client,
      linkStore: InMemoryDeviceLinkStore(phoneLink),
      shiftStore: store,
      clock: () => now,
    );
    await loginAs(tester, ids.cashierId, '1357');
    await tester.pump();
    expect(sell(), findsOneWidget);

    now = closing.add(const Duration(minutes: 1));
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    expect(locked(), findsOneWidget);
    expect(find.text('Your shift has ended (closing time).'), findsOneWidget);
    await closeApp(tester, db);
  });

  testWidgets('the owner sells on a phone without asking anyone', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    await pumpApp(tester, db, linkStore: InMemoryDeviceLinkStore(phoneLink));
    await loginAs(tester, ids.ownerId, '2580');
    await tapKey(tester, 'tile-sell');
    expect(sell(), findsOneWidget);
    expect(locked(), findsNothing);
    await closeApp(tester, db);
  });
}
