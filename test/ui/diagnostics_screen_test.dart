import 'dart:io';

import 'package:duka_pos/src/data/database.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/test_app.dart';

/// Shop settings is a long scrolling form: the Diagnostics button is near the bottom.
Future<void> openDiagnostics(WidgetTester tester) async {
  await tapKey(tester, 'tile-shop');
  await tester.scrollUntilVisible(
    find.byKey(const Key('settings-diagnostics')),
    200,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('settings-diagnostics')));
  // The list is a FutureProvider: the route settling is not the same as the query finishing.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

/// A real backup folder, so the automatic backup on login succeeds and writes nothing
/// to the log. Without one every test would start with a recorded backup failure.
Future<Directory> backupFolderFor(WidgetTester tester) async {
  final folder = (await tester.runAsync(() => Directory.systemTemp.createTemp('duka_diag')))!;
  addTearDown(() => folder.deleteSync(recursive: true));
  return folder;
}

void main() {
  testWidgets('owner opens Diagnostics from Shop settings and sees recorded failures', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    await pumpApp(tester, db, backupFolder: await backupFolderFor(tester));
    await loginAs(tester, ids.ownerId, '2580');
    // Something the app caught and never showed the user. Added after login so the
    // automatic backup (which runs on login) is not part of the count.
    await tester.runAsync(
      () => db.into(db.appLog).insert(AppLogCompanion.insert(source: 'sync', message: 'no network')),
    );

    await openDiagnostics(tester);

    expect(find.byKey(const Key('diagnostics-row-0')), findsOneWidget);
    expect(find.text('no network'), findsOneWidget);
    expect(find.textContaining('1 problem recorded'), findsOneWidget);
    await closeApp(tester, db);
  });

  testWidgets('Diagnostics says so when there is nothing recorded', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    await pumpApp(tester, db, backupFolder: await backupFolderFor(tester));
    await loginAs(tester, ids.ownerId, '2580');
    // The automatic backup on login may have recorded something; start from empty.
    await tester.runAsync(() => db.delete(db.appLog).go());

    await openDiagnostics(tester);

    expect(find.text('No problems recorded on this device.'), findsOneWidget);
    await closeApp(tester, db);
  });
}
