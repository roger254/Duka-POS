import 'dart:io';

import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/native.dart';
import 'package:duka_pos/src/app.dart';
import 'package:duka_pos/src/app_info.dart';
import 'package:duka_pos/src/auth/auth_providers.dart';
import 'package:duka_pos/src/auth/auth_service.dart';
import 'package:duka_pos/src/auth/permission.dart';
import 'package:duka_pos/src/backup/backup_screen.dart';
import 'package:duka_pos/src/data/database.dart';
import 'package:duka_pos/src/data/database_provider.dart';
import 'package:duka_pos/src/hub/auto_signup.dart';
import 'package:duka_pos/src/hub/device_link.dart';
import 'package:duka_pos/src/hub/hub_client.dart';
import 'package:duka_pos/src/hub/hub_config.dart';
import 'package:duka_pos/src/intro/intro_screen.dart';
import 'package:duka_pos/src/licence/licence.dart';
import 'package:duka_pos/src/licence/subscription_screen.dart';
import 'package:duka_pos/src/push/push_client.dart';
import 'package:duka_pos/src/sales/receipt.dart';
import 'package:duka_pos/src/shifts/shift_pass.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

/// Fresh in-memory database. `closeStreamsSynchronously` stops drift leaving a
/// pending timer behind when the widget tree is torn down (widget tests fail on
/// leftover timers).
AppDatabase memoryDb() => AppDatabase(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));

/// The real app, wired to a test DB, an instant fake PIN hasher, a fake receipt
/// sharer, a fake Hub store/client and a fixed version. Backups go to
/// [backupFolder]; without one, backups fail quietly (tests never write to the
/// real app folder).
Widget buildTestApp(
  AppDatabase db, {
  Locale? locale,
  ReceiptSharer? sharer,
  HubConfigStore? hubStore,
  HubClient? hubClient,
  DeviceLinkStore? linkStore,
  ShiftPassStore? shiftStore,
  DateTime Function()? clock,
  Directory? backupFolder,
  PushClient? push,
  bool skipIntro = true,
  bool autoHubSignUp = false,
  LicenceStore? licenceStore,
  String licenceKey = '',
  bool directBilling = false,
  bool tillOnly = false,
}) {
  return ProviderScope(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      // Skip the feature tour (it has its own test).
      if (skipIntro) introDoneProvider.overrideWith(IntroAlreadyDone.new),
      pinHasherProvider.overrideWithValue(const FakePinHasher()),
      // Off unless a test is about it, so other tests start with no Hub.
      autoHubSignUpEnabledProvider.overrideWithValue(autoHubSignUp),
      // Licence checks are off unless a test gives the Hub's public key.
      licencePublicKeyProvider.overrideWithValue(licenceKey),
      licenceStoreProvider.overrideWithValue(licenceStore ?? InMemoryLicenceStore()),
      // Like the Play build unless a test is about the desktop's M-Pesa payment.
      directBillingProvider.overrideWithValue(directBilling),
      // A phone unless a test is about the Windows till (tests run on a desktop host).
      tillOnlyProvider.overrideWithValue(tillOnly),
      appVersionProvider.overrideWithValue('9.9.9-test'),
      receiptSharerProvider.overrideWithValue(sharer ?? FakeReceiptSharer()),
      hubConfigStoreProvider.overrideWithValue(hubStore ?? InMemoryHubConfigStore()),
      hubClientProvider.overrideWithValue(hubClient ?? FakeHubClient()),
      deviceLinkStoreProvider.overrideWithValue(linkStore ?? InMemoryDeviceLinkStore()),
      shiftPassStoreProvider.overrideWithValue(shiftStore ?? InMemoryShiftPassStore()),
      if (clock != null) deviceClockProvider.overrideWithValue(clock),
      // Never touch Firebase in tests: no push unless a test brings its own fake.
      pushClientProvider.overrideWithValue(push ?? FakePushClient()),
      backupLocationProvider.overrideWith((ref) async {
        if (backupFolder == null) throw StateError('No backup folder in this test.');
        return (
          database: File('${backupFolder.path}/duka_pos.sqlite'),
          folder: Directory('${backupFolder.path}/backups'),
        );
      }),
    ],
    child: DukaPosApp(locale: locale ?? const Locale('en')),
  );
}

/// Starts the app on a tall "tablet" sized screen so nothing needs scrolling.
Future<void> pumpApp(
  WidgetTester tester,
  AppDatabase db, {
  Locale? locale,
  ReceiptSharer? sharer,
  HubConfigStore? hubStore,
  HubClient? hubClient,
  DeviceLinkStore? linkStore,
  ShiftPassStore? shiftStore,
  DateTime Function()? clock,
  Directory? backupFolder,
  PushClient? push,
  bool skipIntro = true,
  bool settle = true,
  bool autoHubSignUp = false,
  LicenceStore? licenceStore,
  String licenceKey = '',
  bool directBilling = false,
  bool tillOnly = false,
}) async {
  // Narrower than kRailBreakpoint (840): phone layout, screens open on top with a back
  // button. Wide-window (sidebar) tests set their own size.
  tester.view.physicalSize = const Size(820, 1800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    buildTestApp(
      db,
      locale: locale,
      sharer: sharer,
      hubStore: hubStore,
      hubClient: hubClient,
      linkStore: linkStore,
      shiftStore: shiftStore,
      clock: clock,
      backupFolder: backupFolder,
      push: push,
      skipIntro: skipIntro,
      autoHubSignUp: autoHubSignUp,
      licenceStore: licenceStore,
      licenceKey: licenceKey,
      directBilling: directBilling,
      tillOnly: tillOnly,
    ),
  );
  // The welcome tour keeps moving, so it never "settles".
  settle ? await tester.pumpAndSettle() : await tester.pump();
}

/// Owner "Amina" (PIN 2580), cashier "Brian" (PIN 1357), storekeeper "Wanjiru" (PIN 1470).
Future<({int ownerId, int cashierId, int storekeeperId})> seedShop(AppDatabase db) async {
  const hasher = FakePinHasher();
  final owner = await AuthService(
    db,
    hasher,
  ).completeSetup(shopName: 'Test Duka', themeSeedArgb: 0xFF1F6F43, ownerName: 'Amina', pin: '2580');
  final staff = StaffService(db, hasher);
  final cashierId = await staff.addStaff(
    owner,
    name: 'Brian',
    pin: '1357',
    permissions: RolePreset.cashier.permissions,
  );
  final storekeeperId = await staff.addStaff(
    owner,
    name: 'Wanjiru',
    pin: '1470',
    permissions: RolePreset.storekeeper.permissions,
  );
  return (ownerId: owner.user.id, cashierId: cashierId, storekeeperId: storekeeperId);
}

/// Picks the user on the login screen and types their PIN.
Future<void> loginAs(WidgetTester tester, int userId, String pin) async {
  await tapKey(tester, 'login-user-$userId');
  await typePin(tester, pin);
}

/// On a phone-size window cashiers land on Sell; this goes back to the home tiles.
Future<void> backToHome(WidgetTester tester) async {
  // Not tester.pageBack(): that looks for the English "Back" tooltip.
  await tester.tap(find.byType(BackButton));
  await tester.pumpAndSettle();
}

/// Removes the app and closes the DB at the end of a test.
Future<void> closeApp(WidgetTester tester, AppDatabase db) async {
  await tester.pumpWidget(const SizedBox());
  await db.close();
}

/// Types a PIN on the on-screen keypad and presses OK.
Future<void> typePin(WidgetTester tester, String pin) async {
  for (final digit in pin.split('')) {
    await tester.tap(find.byKey(Key('pin-digit-$digit')));
    await tester.pump();
  }
  await tester.tap(find.byKey(const Key('pin-ok')));
  await tester.pumpAndSettle();
}

Future<void> tapKey(WidgetTester tester, String key) async {
  await tester.ensureVisible(find.byKey(Key(key)));
  await tester.tap(find.byKey(Key(key)));
  await tester.pumpAndSettle();
}
