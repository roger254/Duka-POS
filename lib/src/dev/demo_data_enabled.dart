import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Whether the owner's own app shows the "load demo data" buttons in Shop settings.
///
/// On by default, so a release build (like the Play owner app) has them, and turned
/// off at build time with `--dart-define=DUKA_DEMO_DATA=false`.
///
/// Its own flag on purpose: DUKA_TEST_TOOLS also hides the temporary "Delete all data"
/// button, which is coming out before launch. This one is a real feature for trying the
/// app out, so the two must not switch off together.
final demoDataEnabledProvider = Provider<bool>(
  (ref) => const bool.fromEnvironment('DUKA_DEMO_DATA', defaultValue: true),
);
