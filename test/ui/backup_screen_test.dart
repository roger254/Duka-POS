import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/test_app.dart';

void main() {
  testWidgets('owner backs up from the Backup screen; the first login of the day also made one', (tester) async {
    final folder = (await tester.runAsync(() => Directory.systemTemp.createTemp('duka_backup_ui')))!;
    addTearDown(() => folder.deleteSync(recursive: true));
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    await pumpApp(tester, db, backupFolder: folder);
    await loginAs(tester, ids.ownerId, '2580');
    // Let the background (real file) work finish.
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));

    await tapKey(tester, 'tile-backup');
    expect(find.byKey(const Key('backup-now')), findsOneWidget);

    await tester.tap(find.byKey(const Key('backup-now')));
    for (var i = 0; i < 5 && find.textContaining('Backup saved:').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(find.textContaining('Backup saved: duka_pos_'), findsOneWidget);
    for (var i = 0; i < 5 && find.byKey(const Key('backup-item-0')).evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pump();
    }
    expect(find.byKey(const Key('backup-item-0')), findsOneWidget);
    expect(find.textContaining('Last backup:'), findsOneWidget);
    final files = folder.listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.sqlite'));
    expect(files, isNotEmpty);
    await closeApp(tester, db);
  });

  testWidgets('a cashier has no Backup tile', (tester) async {
    final db = memoryDb();
    final ids = (await tester.runAsync(() => seedShop(db)))!;
    await pumpApp(tester, db);
    await loginAs(tester, ids.cashierId, '1357');
    expect(find.byKey(const Key('tile-backup')), findsNothing);
    await closeApp(tester, db);
  });
}
