import 'package:drift/native.dart';
import 'package:duka_pos/src/core/app_log_service.dart';
import 'package:duka_pos/src/data/database.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late AppLogService log;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    log = AppLogService(db);
  });

  tearDown(() => db.close());

  test('records a failure and reads it back newest first', () async {
    await log.record('sync', 'no network');
    await log.record('backup', 'disk full', detail: 'at backup_service.dart:88');

    final rows = await log.recent();
    expect(rows.map((r) => (r.source, r.message)), [('backup', 'disk full'), ('sync', 'no network')]);
    expect(rows.first.detail, 'at backup_service.dart:88');
    expect(rows.last.detail, isNull);
  });

  test('keeps only the newest rows, so the table never grows without bound', () async {
    for (var i = 0; i < AppLogService.keep + 5; i++) {
      await log.record('sync', 'failure $i');
    }
    final rows = await log.recent(limit: 1000);
    expect(rows, hasLength(AppLogService.keep));
    // The five oldest were dropped.
    expect(rows.last.message, 'failure 5');
    expect(rows.first.message, 'failure ${AppLogService.keep + 4}');
  });

  test('clips a very long detail instead of storing it whole', () async {
    await log.record('sync', 'boom', detail: 'x' * 10000);
    final row = (await log.recent()).single;
    expect(row.detail!.length, lessThanOrEqualTo(4000));
  });

  test('clear empties the log', () async {
    await log.record('sync', 'no network');
    await log.clear();
    expect(await log.recent(), isEmpty);
  });

  test('recording never throws, even when the database is closed', () async {
    await db.close();
    // The whole point of the logger: a failure while logging must not become a crash.
    await log.record('sync', 'no network');
  });

  test('the log is local only: it has no uuid and is never queued for the Hub', () async {
    await db.into(db.syncState).insert(SyncStateCompanion.insert(key: 'enabled', value: '1'));
    await log.record('sync', 'no network');
    expect(await db.select(db.syncOutbox).get(), isEmpty);
  });
}
