import 'package:flutter_riverpod/flutter_riverpod.dart';

/// App version, injected at build time:
///   flutter build windows --dart-define=DUKA_VERSION=0.1.0-alpha
/// `String.fromEnvironment` is a compile-time constant (like a Java `static final`
/// filled in by the compiler). Local `flutter run` without the flag shows "dev".
const String kAppVersion = String.fromEnvironment('DUKA_VERSION', defaultValue: 'dev');

/// A plain read-only Provider. Widgets read it with `ref.watch(appVersionProvider)`.
/// Tests replace it with `appVersionProvider.overrideWithValue('9.9.9-test')`;
/// that override is the reason to use a provider instead of reading the constant directly.
final appVersionProvider = Provider<String>((ref) => kAppVersion);
