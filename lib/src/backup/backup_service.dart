import 'dart:io';

import 'package:sqlite3/sqlite3.dart' as sql;

import '../auth/permission.dart';
import '../auth/session.dart';
import '../core/errors.dart';
import '../data/database.dart';

/// One backup file in the backups folder.
class BackupInfo {
  const BackupInfo({required this.file, required this.takenAt, required this.bytes, required this.automatic});
  final File file;
  final DateTime takenAt;
  final int bytes;

  /// Taken by the daily automatic backup (old ones are deleted), not by a person.
  final bool automatic;

  String get name => _baseName(file.path);
}

/// What a backup file holds, shown before restoring it.
class BackupCheck {
  const BackupCheck({required this.schemaVersion, required this.shopName, required this.saleCount, this.lastSaleAt});
  final int schemaVersion;
  final String shopName;
  final int saleCount;
  final DateTime? lastSaleAt;
}

/// Backups of the till's database, and restoring one.
///
/// A backup is a complete copy of the database file made with SQLite's
/// `VACUUM INTO`, which writes a consistent snapshot even while the app is
/// running. Copies go to a `backups` folder next to the database; the owner
/// can also save a copy elsewhere (USB stick, phone storage) or share it
/// (Google Drive, WhatsApp, email). A backup on the same computer does NOT
/// survive a broken disk or a lost phone: copies must leave the device too.
///
/// Not in the backup: the Hub address and key (kept in the device's secure
/// store) — they are entered again after restoring on a new device.
class BackupService {
  BackupService(this._db, {required this.databaseFile, required this.backupDir, DateTime Function()? clock})
      : _now = clock ?? DateTime.now;

  final AppDatabase _db;
  final File databaseFile;
  final Directory backupDir;
  final DateTime Function() _now;

  /// Automatic backups kept (one per day); older ones are deleted. Manual ones are never deleted.
  static const keepAutomatic = 14;

  static const _prefix = 'duka_pos_';
  static const _autoTag = '_auto';
  static final _namePattern = RegExp(r'^duka_pos_(\d{4})-(\d{2})-(\d{2})_(\d{2})(\d{2})(\d{2})(_auto|_before_restore)?\.sqlite$');

  void _require(Session actor) {
    if (!actor.can(Permission.backupRestore)) throw const PermissionDenied(Permission.backupRestore);
  }

  /// A backup started by a person (needs "Back up and restore data").
  Future<BackupInfo> backupNow(Session actor) {
    _require(actor);
    return _write('');
  }

  /// Once a day, the first time someone logs in: a backup nobody has to remember.
  /// Returns null when today's automatic backup already exists.
  Future<BackupInfo?> dailyBackupIfDue() async {
    final today = _now();
    final done = (await list()).any((b) =>
        b.automatic && b.takenAt.year == today.year && b.takenAt.month == today.month && b.takenAt.day == today.day);
    if (done) return null;
    final info = await _write(_autoTag);
    await _pruneAutomatic();
    return info;
  }

  Future<BackupInfo> _write(String tag) async {
    await backupDir.create(recursive: true);
    final t = _now();
    String two(int n) => n.toString().padLeft(2, '0');
    final stamp = '${t.year}-${two(t.month)}-${two(t.day)}_${two(t.hour)}${two(t.minute)}${two(t.second)}';
    var file = File(_join(backupDir.path, '$_prefix$stamp$tag.sqlite'));
    // Two backups in the same second: keep both rather than fail.
    for (var n = 2; file.existsSync(); n++) {
      file = File(_join(backupDir.path, '$_prefix$stamp$tag ($n).sqlite'));
    }
    await _db.customStatement('VACUUM INTO ?', [file.path]);
    return _info(file)!;
  }

  /// Backups in the folder, newest first.
  Future<List<BackupInfo>> list() async {
    if (!backupDir.existsSync()) return const [];
    // A small folder (14 automatic + a few manual files): reading it directly is quick.
    final found = [
      for (final e in backupDir.listSync())
        if (e is File) ?_info(e),
    ];
    return found..sort((a, b) => b.takenAt.compareTo(a.takenAt));
  }

  BackupInfo? _info(File f) {
    final m = _namePattern.firstMatch(_baseName(f.path).replaceAll(RegExp(r' \(\d+\)'), ''));
    if (m == null) return null;
    final g = [for (var i = 1; i <= 6; i++) int.parse(m.group(i)!)];
    return BackupInfo(
      file: f,
      takenAt: DateTime(g[0], g[1], g[2], g[3], g[4], g[5]),
      bytes: f.lengthSync(),
      automatic: m.group(7) == _autoTag,
    );
  }

  Future<void> _pruneAutomatic() async {
    final autos = (await list()).where((b) => b.automatic).toList();
    for (final old in autos.skip(keepAutomatic)) {
      await old.file.delete();
    }
  }

  /// Opens [file] read-only and checks it really is a healthy Duka POS database
  /// this version of the app can open. Throws [UserInputException] if not.
  static BackupCheck check(File file, {required int newestSchema}) {
    if (!file.existsSync()) throw const UserInputException('That file no longer exists.');
    final sql.Database db;
    try {
      db = sql.sqlite3.open(file.path, mode: sql.OpenMode.readOnly);
    } on sql.SqliteException {
      throw const UserInputException('That file is not a Duka POS backup.');
    }
    try {
      final ok = db.select('PRAGMA quick_check').first.values.first;
      if (ok != 'ok') throw const UserInputException('That backup is damaged and cannot be restored.');
      final version = db.select('PRAGMA user_version').first.values.first! as int;
      if (version < 1) throw const UserInputException('That file is not a Duka POS backup.');
      if (version > newestSchema) {
        throw const UserInputException('That backup is from a newer version of Duka POS. Update this app first.');
      }
      final shop = db.select('SELECT shop_name FROM shop_settings WHERE id = 1');
      if (shop.isEmpty) throw const UserInputException('That backup has no shop set up in it.');
      var sales = 0;
      DateTime? last;
      final hasSales = db.select("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'sales'").isNotEmpty;
      if (hasSales) {
        final row = db.select('SELECT COUNT(*) AS n, MAX(created_at) AS last FROM sales').first;
        sales = row['n'] as int;
        // Drift stores DateTime as Unix seconds by default.
        if (row['last'] case final int secs) last = DateTime.fromMillisecondsSinceEpoch(secs * 1000);
      }
      return BackupCheck(schemaVersion: version, shopName: shop.first['shop_name'] as String, saleCount: sales, lastSaleAt: last);
    } on sql.SqliteException {
      throw const UserInputException('That file is not a Duka POS backup.');
    } finally {
      db.close();
    }
  }

  /// Takes a safety copy of the current data (kept like a manual backup).
  Future<BackupInfo> safetyCopyBeforeRestore(Session actor) {
    _require(actor);
    return _write('_before_restore');
  }

  /// Replaces the database file with [from].
  ///
  /// The backup is first copied next to the database (slow part, database still
  /// open), then [closeDatabase] is called and the files are swapped by renaming
  /// (fast). If the swap fails, the old file is put back. The caller opens a
  /// fresh connection afterwards (see backup_screen). An older backup is upgraded
  /// by the normal migrations when it is opened.
  static Future<void> replaceDatabaseFile(
    File from,
    File databaseFile, {
    required Future<void> Function() closeDatabase,
  }) async {
    final staged = File('${databaseFile.path}.restoring');
    final old = File('${databaseFile.path}.old');
    await from.copy(staged.path);
    await closeDatabase();
    if (old.existsSync()) await old.delete();
    if (databaseFile.existsSync()) await databaseFile.rename(old.path);
    try {
      await staged.rename(databaseFile.path);
    } catch (_) {
      if (old.existsSync()) await old.rename(databaseFile.path);
      rethrow;
    }
    // Journal files belong to the old data and must not be applied to the restored file.
    for (final suffix in ['-wal', '-shm', '-journal']) {
      final f = File('${databaseFile.path}$suffix');
      if (f.existsSync()) await f.delete();
    }
    if (old.existsSync()) await old.delete();
  }
}

String _baseName(String path) => path.split(RegExp(r'[\\/]')).last;

String _join(String dir, String name) => '$dir${Platform.pathSeparator}$name';
