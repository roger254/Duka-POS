import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/database.dart';
import '../data/database_provider.dart';

/// One login or logout event with the staff member's name.
typedef ShiftLogEntry = ({ShiftLog log, String userName});

/// Records and reads staff login/logout events on this device.
class ShiftLogRepository {
  ShiftLogRepository(this._db);
  final AppDatabase _db;

  Future<void> record(
    int userId,
    ShiftEvent event, {
    String? deviceLabel,
    String? note,
    DateTime? at,
  }) async {
    await _db.into(_db.shiftLogs).insert(
          ShiftLogsCompanion.insert(
            userId: userId,
            event: event,
            occurredAt: at == null ? const Value.absent() : Value(at),
            deviceLabel: Value(deviceLabel),
            note: Value(note),
          ),
        );
  }

  /// Watches the most recent events between [from] (inclusive) and [to] (exclusive).
  Stream<List<ShiftLogEntry>> watchRecent({
    DateTime? from,
    DateTime? to,
    int? userId,
    int limit = 200,
  }) {
    final s = _db.shiftLogs;
    final u = _db.users;
    final q = _db.select(s).join([innerJoin(u, u.id.equalsExp(s.userId))])
      ..orderBy([OrderingTerm.desc(s.occurredAt), OrderingTerm.desc(s.id)])
      ..limit(limit);
    if (from != null) q.where(s.occurredAt.isBiggerOrEqualValue(from));
    if (to != null) q.where(s.occurredAt.isSmallerThanValue(to));
    if (userId != null) q.where(s.userId.equals(userId));
    return q.watch().map(
          (rows) => [
            for (final r in rows) (log: r.readTable(s), userName: r.readTable(u).name),
          ],
        );
  }
}

final shiftLogRepositoryProvider = Provider<ShiftLogRepository>(
  (ref) => ShiftLogRepository(ref.watch(appDatabaseProvider)),
);
