import 'package:duka_pos/src/app_info.dart';
import 'package:duka_pos/src/shop/shop_settings_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/test_app.dart';

void main() {
  testWidgets('first run shows the setup wizard with the injected version', (tester) async {
    final db = memoryDb();
    await pumpApp(tester, db);

    expect(find.text('Set up your shop'), findsOneWidget);
    expect(find.text('Version 9.9.9-test'), findsOneWidget);
    await closeApp(tester, db);
  });

  testWidgets('version label is translated to Swahili', (tester) async {
    final db = memoryDb();
    await pumpApp(tester, db, locale: const Locale('sw'));

    expect(find.text('Toleo 9.9.9-test'), findsOneWidget);
    await closeApp(tester, db);
  });

  testWidgets('setup wizard saves shop + owner and logs the owner in', (tester) async {
    final db = memoryDb();
    await pumpApp(tester, db);
    final blue = kThemeColours[1].$2;

    // Next with an empty name is refused.
    await tapKey(tester, 'setup-next');
    expect(find.text('Enter the shop name.'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('setup-shop-name')), 'Test Duka');
    await tapKey(tester, 'colour-$blue');
    await tapKey(tester, 'setup-next');
    expect(find.text('Create the owner account'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('setup-owner-name')), 'Amina');
    await tester.enterText(find.byKey(const Key('setup-pin')), '2580');
    await tester.enterText(find.byKey(const Key('setup-pin-again')), '2581');
    await tapKey(tester, 'setup-finish');
    expect(find.text('The two PINs do not match.'), findsOneWidget);

    // A weak PIN is rejected by the service, shown as a message.
    await tester.enterText(find.byKey(const Key('setup-pin')), '1234');
    await tester.enterText(find.byKey(const Key('setup-pin-again')), '1234');
    await tapKey(tester, 'setup-finish');
    expect(find.text('Set up your shop'), findsNothing);
    expect(find.text('Create the owner account'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('setup-pin')), '2580');
    await tester.enterText(find.byKey(const Key('setup-pin-again')), '2580');
    await tapKey(tester, 'setup-finish');

    // Home screen, branded, with every tile for the owner.
    expect(find.text('Test Duka'), findsOneWidget);
    expect(find.byKey(const Key('tile-staff')), findsOneWidget);
    expect(find.byKey(const Key('tile-sell')), findsOneWidget);

    final settings = await db.select(db.shopSettingsTable).getSingle();
    expect(settings.themeSeedArgb, blue);
    final owner = await (db.select(db.users)..where((u) => u.isOwner.equals(true))).getSingle();
    expect(owner.name, 'Amina');
    expect(owner.pinHash, isNot('2580')); // never stored as plain text
    await closeApp(tester, db);
  });

  test('version defaults to "dev" when no --dart-define is given', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    expect(container.read(appVersionProvider), 'dev');
  });
}
