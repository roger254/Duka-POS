import 'package:duka_pos/src/hub/hub_config.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/test_app.dart';

void main() {
  // TEMPORARY button (testing only). The wipe itself deletes the real database file,
  // so it is checked by hand on a device; this covers the button and the confirmation.
  testWidgets('owner sees "Delete all data" and cancelling keeps everything', (tester) async {
    final db = memoryDb();
    final ids = await seedShop(db);
    final store = InMemoryHubConfigStore(const HubConfig(url: 'https://hub.example.co.ke', apiKey: 'k'));
    await pumpApp(tester, db, hubStore: store);
    await loginAs(tester, ids.ownerId, '2580');
    await tapKey(tester, 'tile-shop');

    await tester.ensureVisible(find.byKey(const Key('settings-reset-data')));
    await tapKey(tester, 'settings-reset-data');
    expect(find.text('Delete everything on this device?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(find.text('Delete everything on this device?'), findsNothing);
    expect(store.config, isNotNull);
    expect(find.byKey(const Key('settings-reset-data')), findsOneWidget);
    await closeApp(tester, db);
  });
}
