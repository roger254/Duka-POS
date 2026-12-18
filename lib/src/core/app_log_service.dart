import 'dart:async';

import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/database.dart';
import '../data/database_provider.dart';
import 'app_log.dart';

/// Writes an [AppLog] row and reads them back for the Diagnostics screen.
///
/// Recording must never itself break the app: every method swallows its own errors
/// after a best-effort DebugPrint. A full disk or a closed database while logging is
/// exactly the moment we must not throw a second exception on top of the first.
class AppLogService {
  AppLogService(this._db);

  final AppDatabase _db;

  /// Rows kept before the oldest are dropped. Small on purpose: this is a bug trail,
  /// not an audit log (audit is the append-only ledgers).
  static const int keep = 200;

  /// Records one failure. [detail] is the stack trace or raw error text.
  ///
  /// Call this when you *handle* an error that the user never sees, so the reason is
  /// not lost. Do not call it for [UserInputException]: those are shown to the user
  /// as a message and are not bugs.
  Future<void> record(String source, String message, {String? detail}) async {
    try {
      await _db
          .into(_db.appLog)
          .insert(
            AppLogCompanion.insert(
              source: source,
              message: _clip(message, 400),
              detail: Value(detail == null ? null : _clip(detail, 4000)),
            ),
          );
      await _trim();
    } catch (e) {
      // Last resort: the log itself failed. Never rethrow from a logger.
      // ignore: avoid_print
      print('app_log: could not record "$source": $e');
    }
  }

  /// Newest first, for the Diagnostics screen.
  Future<List<AppLogEntry>> recent({int limit = 50}) async {
    final rows =
        await (_db.select(_db.appLog)
              ..orderBy([(t) => OrderingTerm.desc(t.at), (t) => OrderingTerm.desc(t.id)])
              ..limit(limit))
            .get();
    return [
      for (final r in rows) AppLogEntry(id: r.id, at: r.at, source: r.source, message: r.message, detail: r.detail),
    ];
  }

  /// Deletes everything. Called only from the Diagnostics screen's "Clear" button.
  Future<void> clear() => _db.delete(_db.appLog).go();

  /// Keeps only the newest [keep] rows; older ones go.
  Future<void> _trim() async {
    final rows = await (_db.select(_db.appLog)..orderBy([(t) => OrderingTerm.desc(t.id)])).get();
    if (rows.length <= keep) return;
    final oldestKept = rows[keep - 1].id; // rows[keep - 1] is the keep-th newest: it stays
    await (_db.delete(_db.appLog)..where((t) => t.id.isSmallerThanValue(oldestKept))).go();
  }

  static String _clip(String s, int max) => s.length <= max ? s : '${s.substring(0, max - 1)}…';
}

final appLogProvider = Provider<AppLogService>((ref) => AppLogService(ref.watch(appDatabaseProvider)));

/// Records a failure without awaiting it, for the `catch (_)` sites in background
/// work (auto sync, push registration, automatic backup). Fire-and-forget on purpose:
/// those callers are on a timer and must not be held up by a write that may fail.
void logQuietly(AppLogService log, String source, Object error, [StackTrace? stack]) {
  unawaited(log.record(source, error.toString(), detail: stack?.toString()));
}
