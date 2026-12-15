import 'dart:io';

import 'package:drift/native.dart';
import 'package:duka_pos/src/auth/auth_service.dart';
import 'package:duka_pos/src/auth/permission.dart';
import 'package:duka_pos/src/auth/session.dart';
import 'package:duka_pos/src/backup/backup_service.dart';
import 'package:duka_pos/src/core/errors.dart';
import 'package:duka_pos/src/data/database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' as sql;

import '../support/fakes.dart';

void main() {
  late Directory dir;
  late File dbFile;
  late AppDatabase db;
  late Session owner;
  late DateTime now;
  late BackupService backups;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('duka_backup');
    dbFile = File('${dir.path}/duka_pos.sqlite');
    db = AppDatabase(NativeDatabase(dbFile));
    owner = await AuthService(db, const FakePinHasher()).completeSetup(
      shopName: 'Mama Njeri Hardware',
      themeSeedArgb: 0xFF1F6F43,
      ownerName: 'Amina',
      pin: '2580',
    );
    now = DateTime(2026, 12, 15, 9, 30);
    backups = BackupService(db, databaseFile: dbFile, backupDir: Directory('${dir.path}/backups'), clock: () => now);
  });

  tearDown(() async {
    await db.close();
    await dir.delete(recursive: true);
  });

  int newest() => db.schemaVersion;

  test('a backup is a healthy copy that can be checked before restoring', () async {
    final b = await backups.backupNow(owner);
    expect(b.name, 'duka_pos_2026-12-15_093000.sqlite');
    expect((b.automatic, b.takenAt), (false, now));
    expect(b.bytes, greaterThan(0));

    final check = BackupService.check(b.file, newestSchema: newest());
    expect((check.shopName, check.schemaVersion, check.saleCount, check.lastSaleAt), ('Mama Njeri Hardware', newest(), 0, null));

    // Two in the same second are both kept.
    final again = await backups.backupNow(owner);
    expect(again.name, 'duka_pos_2026-12-15_093000 (2).sqlite');
    expect(await backups.list(), hasLength(2));
  });

  test('only people allowed to back up can start one', () async {
    final perms = RolePreset.cashier.permissions;
    final id = await StaffService(db, const FakePinHasher()).addStaff(owner, name: 'Brian', pin: '2468', permissions: perms);
    final user = await (db.select(db.users)..where((u) => u.id.equals(id))).getSingle();
    final cashier = Session(user: user, permissions: perms);
    expect(() => backups.backupNow(cashier), throwsA(isA<PermissionDenied>()));
    expect(() => backups.safetyCopyBeforeRestore(cashier), throwsA(isA<PermissionDenied>()));
  });

  test('the automatic backup runs once a day and keeps the last 14', () async {
    expect(await backups.dailyBackupIfDue(), isNotNull);
    expect(await backups.dailyBackupIfDue(), isNull); // same day
    await backups.backupNow(owner); // manual: never pruned

    for (var d = 1; d <= 20; d++) {
      now = DateTime(2026, 12, 15 + d, 8);
      await backups.dailyBackupIfDue();
    }
    final all = await backups.list();
    expect(all.where((b) => b.automatic), hasLength(BackupService.keepAutomatic));
    expect(all.where((b) => !b.automatic), hasLength(1));
    expect(all.first.takenAt, DateTime(2027, 1, 4, 8)); // newest first
  });

  test('files that are not healthy Duka POS backups are refused', () async {
    final junk = File('${dir.path}/photo.sqlite')..writeAsStringSync('not a database');
    expect(() => BackupService.check(junk, newestSchema: newest()), throwsA(isA<UserInputException>()));

    final empty = File('${dir.path}/empty.sqlite');
    sql.sqlite3.open(empty.path)
      ..execute('CREATE TABLE x (y INTEGER)')
      ..close();
    expect(() => BackupService.check(empty, newestSchema: newest()), throwsA(isA<UserInputException>()));

    final b = await backups.backupNow(owner);
    sql.sqlite3.open(b.file.path)
      ..execute('PRAGMA user_version = 99')
      ..close();
    expect(
      () => BackupService.check(b.file, newestSchema: newest()),
      throwsA(isA<UserInputException>().having((e) => e.message, 'message', contains('newer version'))),
    );
  });

  test('restoring puts back the data as it was at the backup', () async {
    final b = await backups.backupNow(owner);
    await db.customStatement("UPDATE shop_settings SET shop_name = 'Changed later' WHERE id = 1");
    var closed = false;
    await BackupService.replaceDatabaseFile(b.file, dbFile, closeDatabase: () async {
      closed = true;
      await db.close();
    });
    expect(closed, isTrue);
    expect(File('${dbFile.path}.restoring').existsSync(), isFalse);
    expect(File('${dbFile.path}.old').existsSync(), isFalse);
    db = AppDatabase(NativeDatabase(dbFile));
    final name = await db.customSelect('SELECT shop_name FROM shop_settings').getSingle();
    expect(name.read<String>('shop_name'), 'Mama Njeri Hardware');
    expect(b.file.existsSync(), isTrue); // the backup itself is untouched
  });
}
