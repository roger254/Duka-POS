import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'connection.dart';
import 'database.dart';

/// The one AppDatabase for the whole app. Tests override it with an in-memory DB:
///   appDatabaseProvider.overrideWithValue(AppDatabase(NativeDatabase.memory()))
final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase(openAppDatabase());
  // Restoring a backup closes the database itself before this runs; closing twice is harmless.
  ref.onDispose(() => unawaited(db.close().catchError((Object _) {})));
  return db;
});
