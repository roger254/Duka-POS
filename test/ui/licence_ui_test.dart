import 'package:duka_pos/src/hub/hub_config.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/licence_signer.dart';
import '../support/test_app.dart';

void main() {
  final now = DateTime.now();

  testWidgets('trial: home shows the days left and selling works', (tester) async {
    final db = memoryDb();
    final ids = await seedShop(db);
    final (key, token) = (await tester.runAsync(
      () async => (
        await TestLicenceSigner.publicKeyB64(),
        await TestLicenceSigner.sign(paidUntil: now.add(const Duration(days: 10, hours: 1)), issuedAt: now),
      ),
    ))!;
    await pumpApp(tester, db, licenceKey: key, licenceStore: InMemoryLicenceStore(token));
    await loginAs(tester, ids.ownerId, '2580');
    // The signature check runs outside the test's fake clock.
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pumpAndSettle();

    expect(find.text('Free trial: 11 days left'), findsOneWidget);
    await tapKey(tester, 'tile-sell');
    expect(find.byKey(const Key('licence-locked')), findsNothing);
    await closeApp(tester, db);
  });

  testWidgets('after the grace period the till is read-only; the Hub licence is fetched', (tester) async {
    final db = memoryDb();
    final ids = await seedShop(db);
    final (key, token) = (await tester.runAsync(
      () async => (
        await TestLicenceSigner.publicKeyB64(),
        await TestLicenceSigner.sign(
          status: 'active',
          plan: 'monthly',
          paidUntil: now.subtract(const Duration(days: 8)),
          issuedAt: now.subtract(const Duration(days: 1)),
        ),
      ),
    ))!;
    final hub = FakeHubClient()..licenceToken = token;
    final store = InMemoryLicenceStore();
    await pumpApp(
      tester,
      db,
      licenceKey: key,
      licenceStore: store,
      hubClient: hub,
      hubStore: InMemoryHubConfigStore(const HubConfig(url: 'https://hub.example.co.ke', apiKey: 'k')),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await loginAs(tester, ids.ownerId, '2580');

    expect(hub.licenceCalls, greaterThan(0));
    expect(store.token, token);
    expect(find.text('Subscription ended: read-only'), findsOneWidget);
    await tapKey(tester, 'tile-sell');
    expect(find.byKey(const Key('licence-locked')), findsOneWidget);
    await closeApp(tester, db);
  });

  testWidgets('no licence (checks off or no Hub) never blocks selling', (tester) async {
    final db = memoryDb();
    final ids = await seedShop(db);
    await pumpApp(tester, db);
    await loginAs(tester, ids.ownerId, '2580');
    expect(find.byKey(const Key('licence-notice')), findsNothing);
    await tapKey(tester, 'tile-sell');
    expect(find.byKey(const Key('licence-locked')), findsNothing);
    await closeApp(tester, db);
  });
}
