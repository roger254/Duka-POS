import 'package:duka_pos/src/hub/auto_signup.dart';
import 'package:duka_pos/src/hub/hub_config.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/licence_signer.dart';
import '../support/test_app.dart';

/// docs/Hub_Required_Plan.md, phase B: the app needs a Hub shop with a licence.
void main() {
  late String key;

  setUpAll(() async => key = await TestLicenceSigner.publicKeyB64());

  testWidgets('a shop with no Hub cannot sell; the owner is offered email sign-up', (tester) async {
    final db = memoryDb();
    final ids = await seedShop(db);
    await pumpApp(tester, db, licenceKey: key);

    await loginAs(tester, ids.ownerId, '2580');
    await tapKey(tester, 'tile-sell');
    expect(find.byKey(const Key('licence-missing')), findsOneWidget);
    await tapKey(tester, 'licence-connect');
    expect(find.byKey(const Key('hub-email')), findsOneWidget);
    await closeApp(tester, db);
  });

  testWidgets('cashiers see why but cannot connect the shop', (tester) async {
    final db = memoryDb();
    final ids = await seedShop(db);
    await pumpApp(tester, db, licenceKey: key);

    await loginAs(tester, ids.cashierId, '1357'); // cashiers start on Sell
    expect(find.byKey(const Key('licence-missing')), findsOneWidget);
    expect(find.byKey(const Key('licence-connect')), findsNothing);
    await closeApp(tester, db);
  });

  testWidgets('connected but no licence yet: retry once online', (tester) async {
    final db = memoryDb();
    final ids = await seedShop(db);
    final hub = FakeHubClient(); // no licence to give: offline, as far as the app can tell
    await pumpApp(
      tester,
      db,
      licenceKey: key,
      hubClient: hub,
      hubStore: InMemoryHubConfigStore(const HubConfig(url: 'https://hub.example.co.ke', apiKey: 'k')),
    );
    await loginAs(tester, ids.ownerId, '2580');
    await tapKey(tester, 'tile-sell');
    expect(find.byKey(const Key('licence-missing')), findsOneWidget);
    expect(find.byKey(const Key('licence-connect')), findsNothing);

    // Back online: the Hub signs a licence, and Retry opens the till.
    hub.licenceToken = (await tester.runAsync(
      () => TestLicenceSigner.sign(paidUntil: DateTime.now().add(const Duration(days: 30)), issuedAt: DateTime.now()),
    ))!;
    await tapKey(tester, 'licence-retry');
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('licence-missing')), findsNothing);
    await closeApp(tester, db);
  });

  testWidgets('a new shop on a phone confirms the owner email before the owner step', (tester) async {
    final db = memoryDb();
    final hub = FakeHubClient();
    final store = InMemoryHubConfigStore();
    await pumpApp(tester, db, licenceKey: key, hubClient: hub, hubStore: store);

    expect(find.byKey(const Key('setup-email-next')), findsOneWidget);
    await tester.enterText(find.byKey(const Key('setup-shop-name')), 'Mama Njeri Shop');
    await tapKey(tester, 'setup-next');
    // Backing out of the email step keeps the wizard on the shop step.
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('setup-owner-name')), findsNothing);

    await tapKey(tester, 'setup-next');
    await tester.enterText(find.byKey(const Key('hub-email')), 'amina@example.com');
    await tapKey(tester, 'hub-email-send');
    await tester.enterText(find.byKey(const Key('hub-email-code')), '424242');
    await tapKey(tester, 'hub-email-verify');

    expect(hub.emailCodes.single.shopName, 'Mama Njeri Shop');
    expect(store.config, const HubConfig(url: kDefaultHubUrl, apiKey: 'email-key-amina@example.com'));
    await tester.enterText(find.byKey(const Key('setup-owner-name')), 'Amina');
    await tester.enterText(find.byKey(const Key('setup-pin')), '2580');
    await tester.enterText(find.byKey(const Key('setup-pin-again')), '2580');
    await tapKey(tester, 'setup-finish');
    expect(find.byKey(const Key('home-lock')), findsOneWidget);
    await closeApp(tester, db);
  });

  testWidgets('the Windows till can only join a shop with a code', (tester) async {
    final db = memoryDb();
    await pumpApp(tester, db, licenceKey: key, tillOnly: true);

    expect(find.byKey(const Key('setup-join-only')), findsOneWidget);
    expect(find.byKey(const Key('setup-shop-name')), findsNothing);
    await tapKey(tester, 'setup-join');
    expect(find.byKey(const Key('join-code')), findsOneWidget);
    await closeApp(tester, db);
  });
}
