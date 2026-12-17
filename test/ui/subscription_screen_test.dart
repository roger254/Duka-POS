import 'package:duka_pos/src/data/database.dart';
import 'package:duka_pos/src/hub/hub_client.dart';
import 'package:duka_pos/src/hub/hub_config.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/test_app.dart';

const _config = HubConfig(url: 'https://hub.example.co.ke', apiKey: 'k');

Future<AppDatabase> _open(WidgetTester tester, FakeHubClient hub, {required bool direct}) async {
  final db = memoryDb();
  final ids = await seedShop(db);
  await pumpApp(tester, db, hubClient: hub, hubStore: InMemoryHubConfigStore(_config), directBilling: direct);
  await loginAs(tester, ids.ownerId, '2580');
  await tapKey(tester, 'tile-shop');
  await tester.ensureVisible(find.byKey(const Key('settings-subscription')));
  await tapKey(tester, 'settings-subscription');
  return db;
}

void main() {
  testWidgets('desktop: owner pays the monthly plan by M-Pesa', (tester) async {
    final hub = FakeHubClient()
      ..subscriptionAnswers = [
        const SubscriptionPayment(requestId: 5, amount: 1500, status: 'pending'),
        const SubscriptionPayment(requestId: 5, amount: 1500, status: 'paid', receipt: 'TST123', extended: true),
      ];
    final db = await _open(tester, hub, direct: true);

    expect(find.text('Monthly: KES 1,500.00 a month'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('sub-phone')), '0712 345678');
    await tester.tap(find.byKey(const Key('sub-pay')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(find.byKey(const Key('sub-waiting')), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();

    expect(hub.subscriptionPrompts.single, (plan: 'monthly', phone: '0712 345678'));
    expect(find.text('Paid, thank you! The subscription is extended.'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 5));
    await closeApp(tester, db);
  });

  testWidgets('desktop: says so when the Hub does not take M-Pesa yet', (tester) async {
    final hub = FakeHubClient()..billingOffer = (mpesa: false, plans: const <BillingPlan>[]);
    final db = await _open(tester, hub, direct: true);
    expect(find.byKey(const Key('sub-pay-off')), findsOneWidget);
    expect(find.byKey(const Key('sub-pay')), findsNothing);
    await closeApp(tester, db);
  });

  testWidgets('Play build: status only, no prices and no pay button', (tester) async {
    final db = await _open(tester, FakeHubClient(), direct: false);
    expect(find.byKey(const Key('sub-none')), findsOneWidget); // licence checks off in tests
    expect(find.textContaining('KES'), findsNothing);
    expect(find.byKey(const Key('sub-pay')), findsNothing);
    await closeApp(tester, db);
  });
}
