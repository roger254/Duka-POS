import 'package:duka_pos/src/hub/auto_signup.dart';
import 'package:duka_pos/src/hub/hub_config.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/test_app.dart';

void main() {
  testWidgets('a new shop signs up on the Hub by itself and keeps the key', (tester) async {
    final db = memoryDb();
    final hub = FakeHubClient();
    final store = InMemoryHubConfigStore();
    await pumpApp(tester, db, hubClient: hub, hubStore: store, autoHubSignUp: true);

    await tester.enterText(find.byKey(const Key('setup-shop-name')), 'Mama Njeri Shop');
    await tapKey(tester, 'setup-next');
    await tester.enterText(find.byKey(const Key('setup-owner-name')), 'Amina');
    await tester.enterText(find.byKey(const Key('setup-pin')), '2580');
    await tester.enterText(find.byKey(const Key('setup-pin-again')), '2580');
    await tapKey(tester, 'setup-finish');

    expect(hub.signUps, hasLength(1));
    expect(hub.signUps.single.hubUrl, kDefaultHubUrl);
    expect(hub.signUps.single.shopName, 'Mama Njeri Shop');
    expect(hub.signUps.single.ownerName, 'Amina');
    expect(store.config, HubConfig(url: kDefaultHubUrl, apiKey: 'signup-key-1'));

    // Locking and logging back in does not sign up again.
    await tapKey(tester, 'home-lock');
    await typePin(tester, '2580');
    expect(hub.signUps, hasLength(1));
    await closeApp(tester, db);
  });

  testWidgets('offline sign-up is retried at the next owner login; cashiers never sign up', (tester) async {
    final db = memoryDb();
    final ids = await seedShop(db);
    final hub = FakeHubClient()..signUpError = Exception('offline');
    final store = InMemoryHubConfigStore();
    await pumpApp(tester, db, hubClient: hub, hubStore: store, autoHubSignUp: true);

    await loginAs(tester, ids.cashierId, '1357');
    expect(hub.signUps, isEmpty);
    await backToHome(tester); // cashiers start on Sell on phones
    await tapKey(tester, 'home-lock');

    await loginAs(tester, ids.ownerId, '2580');
    expect(store.config, isNull); // failed quietly

    hub.signUpError = null;
    await tapKey(tester, 'home-lock');
    await loginAs(tester, ids.ownerId, '2580');
    expect(hub.signUps.single.shopName, 'Test Duka');
    expect(store.config?.apiKey, 'signup-key-1');
    await closeApp(tester, db);
  });

  testWidgets('a shop that already has Hub settings is left alone', (tester) async {
    final db = memoryDb();
    final ids = await seedShop(db);
    final hub = FakeHubClient();
    const own = HubConfig(url: 'https://hub.example.co.ke', apiKey: 'own-key');
    final store = InMemoryHubConfigStore(own);
    await pumpApp(tester, db, hubClient: hub, hubStore: store, autoHubSignUp: true);

    await loginAs(tester, ids.ownerId, '2580');
    expect(hub.signUps, isEmpty);
    expect(store.config, own);
    await closeApp(tester, db);
  });
}
