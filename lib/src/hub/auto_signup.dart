import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/session.dart';
import '../shop/shop_settings_repository.dart';
import 'device_link.dart';
import 'hub_client.dart';
import 'hub_config.dart';

/// The Hub new shops use until shops pick their own. Override at build time with
/// `--dart-define=DUKA_HUB_URL=https://...`.
const kDefaultHubUrl = String.fromEnvironment('DUKA_HUB_URL', defaultValue: 'https://dukapos-hub.duckdns.org');

/// Early testing only: a new shop signed itself up on the Hub (needs HUB_OPEN_SIGNUP).
/// Off by default now that sign-up confirms the owner's email in the setup wizard.
/// Turn on with `--dart-define=DUKA_AUTO_HUB_SIGNUP=true`.
final autoHubSignUpEnabledProvider = Provider<bool>((ref) => const bool.fromEnvironment('DUKA_AUTO_HUB_SIGNUP'));

/// When the owner is logged in on a till with no Hub settings (and not a joined staff
/// device), signs the shop up on [kDefaultHubUrl] in the background and saves the key.
/// If it fails (offline, sign-up closed) it tries again at the next owner login.
final autoHubSignUpProvider = Provider<void>((ref) {
  if (!ref.watch(autoHubSignUpEnabledProvider)) return;
  final owner = ref.watch(sessionProvider.select((s) => s != null && s.user.isOwner ? s.user.name : null));
  final config = ref.watch(hubConfigProvider);
  final link = ref.watch(deviceLinkProvider);
  final shopName = ref.watch(shopSettingsProvider.select((s) => s.value?.shopName));
  if (owner == null || shopName == null || !config.hasValue || !link.hasValue) return;
  if (config.value != null || link.value != null) return;

  if (_signingUp) return; // one request at a time, even if this provider rebuilds meanwhile
  _signingUp = true;
  final hub = ref.read(hubClientProvider);
  // Read now: once the Hub has made the shop, its key must be saved even if this provider
  // was rebuilt or disposed in the meantime (otherwise the Hub keeps a shop nobody can use).
  final store = ref.read(hubConfigProvider.notifier);
  unawaited(() async {
    try {
      final created = await hub.signUp(kDefaultHubUrl, shopName: shopName, ownerName: owner);
      await store.save(created);
    } catch (e) {
      debugPrint('Automatic Hub sign-up failed (will retry at next owner login): $e');
    } finally {
      _signingUp = false;
    }
  }());
});

var _signingUp = false;
