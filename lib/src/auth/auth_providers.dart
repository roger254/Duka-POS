import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/database.dart';
import '../data/database_provider.dart';
import 'auth_service.dart';
import 'pin_hasher.dart';

/// Riverpod wiring for auth. `Provider` = "give me one shared instance"
/// (like a singleton bean in Spring). Tests override [pinHasherProvider] with a fake.
final pinHasherProvider = Provider<PinHasher>((ref) => const BcryptPinHasher());

final authServiceProvider = Provider<AuthService>(
  (ref) => AuthService(ref.watch(appDatabaseProvider), ref.watch(pinHasherProvider)),
);

final staffServiceProvider = Provider<StaffService>(
  (ref) => StaffService(ref.watch(appDatabaseProvider), ref.watch(pinHasherProvider)),
);

/// `StreamProvider` = a value that keeps updating (here: whenever the users table
/// changes). Widgets get an AsyncValue: loading / error / data.
final loginUsersProvider = StreamProvider<List<User>>(
  (ref) => ref.watch(authServiceProvider).watchLoginUsers(),
);

final staffListProvider = StreamProvider<List<StaffMember>>(
  (ref) => ref.watch(staffServiceProvider).watchStaff(),
);
