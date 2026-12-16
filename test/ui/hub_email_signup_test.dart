import 'package:duka_pos/src/hub/auto_signup.dart';
import 'package:duka_pos/src/hub/hub_config.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/test_app.dart';

void main() {
  testWidgets('owner connects the shop to the Hub with an email code', (tester) async {
    final db = memoryDb();
    final ids = await seedShop(db);
    final hub = FakeHubClient();
    final store = InMemoryHubConfigStore();
    await pumpApp(tester, db, hubClient: hub, hubStore: store);
    await loginAs(tester, ids.ownerId, '2580');
    await tapKey(tester, 'tile-shop');

    await tapKey(tester, 'settings-hub-email');
    // A bad address is refused before anything is sent.
    await tester.enterText(find.byKey(const Key('hub-email')), 'not-an-email');
    await tapKey(tester, 'hub-email-send');
    expect(find.text('Enter a valid email address.'), findsOneWidget);
    expect(hub.emailCodes, isEmpty);

    await tester.enterText(find.byKey(const Key('hub-email')), ' Amina@Example.com ');
    await tapKey(tester, 'hub-email-send');
    expect(hub.emailCodes.single.email, 'amina@example.com');
    expect(hub.emailCodes.single.shopName, 'Test Duka');
    expect(hub.emailCodes.single.ownerName, 'Amina');
    expect(hub.emailCodes.single.hubUrl, kDefaultHubUrl);
    expect(find.byKey(const Key('hub-email-sent')), findsOneWidget);

    // Wrong code: the Hub's message is shown and nothing is saved.
    await tester.enterText(find.byKey(const Key('hub-email-code')), '111111');
    await tapKey(tester, 'hub-email-verify');
    expect(find.text('That code is wrong. Check the email and try again.'), findsOneWidget);
    expect(store.config, isNull);

    await tester.enterText(find.byKey(const Key('hub-email-code')), hub.emailCode);
    await tapKey(tester, 'hub-email-verify');

    const saved = HubConfig(url: kDefaultHubUrl, apiKey: 'email-key-amina@example.com');
    expect(store.config, saved);
    // Back in Shop settings: the key is filled in and the button is gone.
    expect(find.byKey(const Key('settings-hub-email')), findsNothing);
    final keyField = tester.widget<TextField>(find.byKey(const Key('settings-hub-key')));
    expect(keyField.controller!.text, saved.apiKey);
    await closeApp(tester, db);
  });

  testWidgets('no email button once the shop has a Hub key', (tester) async {
    final db = memoryDb();
    final ids = await seedShop(db);
    final store = InMemoryHubConfigStore(const HubConfig(url: 'https://hub.example.co.ke', apiKey: 'k'));
    await pumpApp(tester, db, hubStore: store);
    await loginAs(tester, ids.ownerId, '2580');
    await tapKey(tester, 'tile-shop');
    expect(find.byKey(const Key('settings-hub-email')), findsNothing);
    await closeApp(tester, db);
  });
}
