import 'package:duka_pos/src/hub/device_link.dart';
import 'package:duka_pos/src/update/app_update.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/test_app.dart';

void main() {
  const link = DeviceLink(
    hubUrl: 'https://hub.example.test',
    deviceToken: 'tok',
    deviceId: 3,
    deviceName: 'Main till',
    deviceType: 'till',
    receiptPrefix: 'TILL1',
    shopName: 'Test Duka',
    staffName: '',
  );

  testWidgets('the Hub saying force blocks the app until update', (tester) async {
    final db = memoryDb();
    await tester.runAsync(() => seedShop(db));
    final client = FakeHubClient()
      ..appUpdateAnswer = (
        update: 'force',
        minVersion: '0.2.4',
        notes: 'Security fix',
        downloadUrl: 'https://example.test/duka.zip',
      );
    await pumpApp(
      tester,
      db,
      hubClient: client,
      linkStore: InMemoryDeviceLinkStore(link),
    );
    await tester.pumpAndSettle();

    // Blocked before anyone can even log in.
    expect(find.byKey(const Key('update-force')), findsOneWidget);
    expect(find.text('Security fix'), findsOneWidget);
    expect(find.byKey(const Key('tile-sell')), findsNothing);
    expect(find.text('Who is using the till?'), findsNothing);
    await closeApp(tester, db);
  });

  testWidgets('prompt shows an update dialog the owner can dismiss', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    final client = FakeHubClient()
      ..appUpdateAnswer = (
        update: 'prompt',
        minVersion: '0.2.4',
        notes: 'Faster reports',
        downloadUrl: 'https://example.test/duka.zip',
      );
    await pumpApp(
      tester,
      db,
      hubClient: client,
      linkStore: InMemoryDeviceLinkStore(link),
    );
    await loginAs(tester, ids.ownerId, '2580');
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('update-prompt')), findsOneWidget);
    expect(find.text('Faster reports'), findsOneWidget);

    await tapKey(tester, 'update-later');
    // The app works as normal after dismissing it.
    expect(find.byKey(const Key('tile-sell')), findsOneWidget);
    await closeApp(tester, db);
  });

  testWidgets('no update policy: nothing is shown', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    await pumpApp(tester, db, linkStore: InMemoryDeviceLinkStore(link));
    await loginAs(tester, ids.ownerId, '2580');

    expect(find.byKey(const Key('update-force')), findsNothing);
    expect(find.byKey(const Key('update-prompt')), findsNothing);
    await closeApp(tester, db);
  });

  test('AppUpdateState flags prompt and force', () {
    expect(AppUpdateState.none.isPrompt, isFalse);
    expect(AppUpdateState.none.isForce, isFalse);
    const force = AppUpdateState(update: 'force', minVersion: '1', notes: '', downloadUrl: '');
    expect(force.isForce, isTrue);
  });
}
