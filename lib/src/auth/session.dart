import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/database.dart';
import 'permission.dart';

/// Who is logged in right now, and what they may do.
class Session {
  const Session({required this.user, required this.permissions});

  final User user;
  final Set<Permission> permissions;

  /// The owner can do everything; everyone else only what was granted.
  bool can(Permission permission) => user.isOwner || permissions.contains(permission);
}

/// Holds the current [Session] (null = nobody logged in, show the login screen).
///
/// A Riverpod `Notifier` is a small state holder: `build()` gives the starting
/// value, and changing `state` makes every widget that watches it rebuild.
class SessionNotifier extends Notifier<Session?> {
  @override
  Session? build() => null;

  void signIn(Session session) => state = session;

  void signOut() => state = null;
}

final sessionProvider = NotifierProvider<SessionNotifier, Session?>(SessionNotifier.new);

/// Thrown when someone tries an action they don't have permission for.
class PermissionDenied implements Exception {
  const PermissionDenied(this.permission);
  final Permission permission;

  @override
  String toString() => 'Permission denied: ${permission.label}';
}
