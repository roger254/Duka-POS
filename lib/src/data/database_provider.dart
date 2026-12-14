import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'connection.dart';
import 'database.dart';

/// The one AppDatabase for the whole app. Tests override it with an in-memory DB:
///   appDatabaseProvider.overrideWithValue(AppDatabase(NativeDatabase.memory()))
final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase(openAppDatabase());
  ref.onDispose(() => unawaited(db.close()));
  return db;
});
