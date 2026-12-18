import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/permission.dart';
import '../auth/session.dart';
import '../core/app_log_service.dart';
import '../hub/device_link.dart';
import '../hub/hub_client.dart';

/// Push notifications (multi-device Phase 5): the owner's or a manager's phone is told when a
/// staff phone asks to start a shift. Android only for now: iPhones need a paid Apple account,
/// and Firebase has no push for Windows (the main till keeps checking every 15 s instead).
abstract interface class PushClient {
  /// Starts push and returns this device's token, or null when push isn't available here
  /// (not Android, no google-services.json in this build, or the person said no).
  Future<String?> start();

  /// A new token for this device (Firebase replaces them now and then).
  Stream<String> get tokenRefreshes;

  /// Data of pushes that arrive while the app is open, or that the person tapped.
  Stream<Map<String, String>> get messages;
}

/// Firebase Cloud Messaging. Every failure means "no push"; the app works the same without it.
class FirebasePushClient implements PushClient {
  bool _ready = false;
  final _messages = StreamController<Map<String, String>>.broadcast();

  static Map<String, String> _data(RemoteMessage m) => {for (final e in m.data.entries) e.key: '${e.value}'};

  @override
  Future<String?> start() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return null;
    try {
      // Reads the config the Google services Gradle plugin built from google-services.json.
      if (Firebase.apps.isEmpty) await Firebase.initializeApp();
      final messaging = FirebaseMessaging.instance;
      final allowed = await messaging.requestPermission();
      if (allowed.authorizationStatus == AuthorizationStatus.denied) return null;
      if (!_ready) {
        _ready = true;
        // Lives as long as the app: one listener each, started once.
        FirebaseMessaging.onMessage.listen((m) => _messages.add(_data(m)));
        FirebaseMessaging.onMessageOpenedApp.listen((m) => _messages.add(_data(m)));
        final opened = await messaging.getInitialMessage(); // app started by tapping a push
        if (opened != null) _messages.add(_data(opened));
      }
      // Registration token, as the FCM HTTP v1 send docs still use (`message.token`).
      // firebase_messaging 17 deprecates it for register()/onRegistered (Firebase Installation
      // ids, off by default and needing the Hub to send `fid`). Moving needs checking against
      // the Firebase docs first. VERIFY AGAINST OFFICIAL DOCS: firebase_messaging register().
      // ignore: deprecated_member_use
      return await messaging.getToken();
    } catch (e) {
      debugPrint('Push notifications are off: ${e.runtimeType}');
      return null;
    }
  }

  @override
  Stream<String> get tokenRefreshes =>
      // ignore: deprecated_member_use
      _ready ? FirebaseMessaging.instance.onTokenRefresh : const Stream.empty();

  @override
  Stream<Map<String, String>> get messages => _messages.stream;
}

final pushClientProvider = Provider<PushClient>((ref) => FirebasePushClient());

/// Keeps this device's push token on the Hub for the person logged in on it:
///   * the owner or a manager logs in -> their token is registered (they get shift requests);
///   * anyone else logs in            -> the token is removed (cashiers get nothing);
///   * locking the phone keeps it     -> the owner still hears about requests while it's locked.
/// Watched by the app root, like auto sync. Does nothing on devices without push.
final pushRegistrationProvider = Provider<void>((ref) {
  final link = ref.watch(deviceLinkProvider).value;
  final person = ref.watch(
    sessionProvider.select((s) => s == null ? null : (uuid: s.user.uuid, approver: s.can(Permission.manageUsers))),
  );
  if (link == null || person == null) return;
  final hub = ref.read(hubClientProvider);
  final push = ref.read(pushClientProvider);
  StreamSubscription<String>? refreshes;
  var disposed = false;
  ref.onDispose(() {
    disposed = true;
    refreshes?.cancel();
  });

  Future<void> register(String token) async {
    if (person.approver && person.uuid != null) {
      await hub.setPushToken(link, userUuid: person.uuid!, token: token, platform: 'android');
    } else {
      await hub.clearPushToken(link);
    }
  }

  final log = ref.read(appLogProvider);
  unawaited(() async {
    try {
      final token = await push.start();
      if (token == null || disposed) return;
      await register(token);
      if (disposed) return;
      refreshes = push.tokenRefreshes.listen(
        (t) => register(t).catchError((Object e, StackTrace s) {
          logQuietly(log, 'push', e, s);
        }),
      );
    } catch (e, s) {
      // Offline or the Hub refused: tried again at the next login.
      logQuietly(log, 'push', e, s);
    }
  }());
});

/// Pushes received while the app is open (or tapped). The Phone shifts card reloads on them.
final pushMessagesProvider = StreamProvider<Map<String, String>>((ref) => ref.watch(pushClientProvider).messages);
