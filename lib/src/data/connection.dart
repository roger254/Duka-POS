import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:path_provider/path_provider.dart';

/// Opens the real on-disk database file `duka_pos.sqlite`.
///
/// Project rule: DB and backups live under the *application support* directory
/// (hidden from the user's Documents, not synced by default). drift_flutter's
/// default would be the Documents folder, so we override `databaseDirectory`.
///   Windows: C:\Users\<you>\AppData\Roaming\ke.dukapos\duka_pos\
///   Android: /data/data/ke.dukapos.duka_pos/files/
/// (Exact paths come from path_provider; check them with the "About" screen later.)
QueryExecutor openAppDatabase() {
  return driftDatabase(
    name: 'duka_pos',
    native: const DriftNativeOptions(databaseDirectory: getApplicationSupportDirectory),
  );
}
