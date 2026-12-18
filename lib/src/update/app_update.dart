import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../hub/device_link.dart';
import '../hub/hub_client.dart';

/// What this device should do about a newer app release, as the Hub decided it.
///
/// The Hub is the source of truth (Settings -> App updates on the admin site):
/// it answers `prompt` (offer the update and let the owner carry on), `force`
/// (the app cannot be used until it updates) or `none`. The app only applies it.
///
/// Cached per device in memory only: a restart asks again, and while offline the
/// last answer stays in force (so a shop that was told to update is not let in
/// just because it pulled the network cable).
class AppUpdateState {
  const AppUpdateState({
    required this.update,
    required this.minVersion,
    required this.notes,
    required this.downloadUrl,
  });

  /// 'none' | 'prompt' | 'force'
  final String update;
  final String minVersion;
  final String notes;
  final String downloadUrl;

  bool get isForce => update == 'force';
  bool get isPrompt => update == 'prompt';

  static const none = AppUpdateState(update: 'none', minVersion: '', notes: '', downloadUrl: '');
}

/// How often a linked device asks the Hub whether it should update.
const appUpdateEvery = Duration(minutes: 30);

/// The Hub's answer for this device. Watched by the app root.
///
/// No device link (a till that never joined, or the owner's phone before linking)
/// means no answer: nothing is enforced.
class AppUpdateNotifier extends AsyncNotifier<AppUpdateState> {
  @override
  Future<AppUpdateState> build() async {
    final link = ref.watch(deviceLinkProvider).value;
    if (link == null) return AppUpdateState.none;
    final state = await _ask(link);
    if (state != AppUpdateState.none && state.minVersion.isEmpty && state.downloadUrl.isEmpty) {
      return AppUpdateState.none;
    }
    return state;
  }

  /// Asks the Hub. Offline or refused: keep the last answer (never unlock).
  Future<AppUpdateState> _ask(DeviceLink link) async {
    try {
      final a = await ref.read(hubClientProvider).appUpdate(link);
      return AppUpdateState(
        update: a.update,
        minVersion: a.minVersion,
        notes: a.notes,
        downloadUrl: a.downloadUrl,
      );
    } catch (e) {
      debugPrint('Update check failed: $e');
      return state.value ?? AppUpdateState.none;
    }
  }

  /// Re-checks now (the periodic timer, and after a sync).
  Future<void> refresh() async {
    final link = ref.read(deviceLinkProvider).value;
    if (link == null) return;
    state = AsyncData(await _ask(link));
  }
}

final appUpdateProvider = AsyncNotifierProvider<AppUpdateNotifier, AppUpdateState>(AppUpdateNotifier.new);

/// Asks the Hub every [appUpdateEvery] while this device is linked.
/// Watched by the app root, like auto sync.
final appUpdateWatchProvider = Provider<void>((ref) {
  final link = ref.watch(deviceLinkProvider).value;
  if (link == null) return;
  final timer = Timer.periodic(appUpdateEvery, (_) => ref.read(appUpdateProvider.notifier).refresh());
  ref.onDispose(timer.cancel);
  // Ask straight away, too: a fresh link or a fresh start should not wait half an hour.
  unawaited(ref.read(appUpdateProvider.notifier).refresh());
});
