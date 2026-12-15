import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../ui/labels.dart';
import 'hub_client.dart';
import 'hub_config.dart';

/// Can the till reach the Hub (needed only for M-Pesa)? Offline is normal for
/// this app: selling, stock and reports all keep working without it.
enum HubStatus { notSetUp, checking, online, offline }

/// Checks the Hub once when it is set up, then every [interval]. The check
/// stops when nobody is watching (logout) or the app closes.
class HubStatusNotifier extends Notifier<HubStatus> {
  static const interval = Duration(minutes: 2);

  @override
  HubStatus build() {
    final config = ref.watch(hubConfigProvider).value;
    if (config == null) return HubStatus.notSetUp;
    final timer = Timer.periodic(interval, (_) => unawaited(check()));
    ref.onDispose(timer.cancel);
    scheduleMicrotask(() => unawaited(check()));
    return HubStatus.checking;
  }

  Future<void> check() async {
    final config = ref.read(hubConfigProvider).value;
    if (config == null) return;
    HubStatus result;
    try {
      await ref.read(hubClientProvider).checkConnection(config);
      result = HubStatus.online;
    } on Exception {
      // Any failure (no internet, bad key, odd reply) just means "offline" here;
      // Shop settings > Test connection shows the exact reason.
      result = HubStatus.offline;
    }
    if (ref.mounted) state = result;
  }
}

final hubStatusProvider = NotifierProvider.autoDispose<HubStatusNotifier, HubStatus>(HubStatusNotifier.new);

/// A small coloured dot: green = Hub reachable, grey = offline, amber = checking.
/// Shows nothing when no Hub is set up.
class HubStatusDot extends ConsumerWidget {
  const HubStatusDot({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(hubStatusProvider);
    if (status == HubStatus.notSetUp) return const SizedBox.shrink();
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final (colour, text) = switch (status) {
      HubStatus.online => (Colors.green.shade500, l10n.hubStatusOnline),
      HubStatus.offline => (scheme.outline, l10n.hubStatusOffline),
      _ => (Colors.amber.shade600, l10n.hubStatusChecking),
    };
    return Tooltip(
      message: text,
      child: Semantics(
        label: text,
        child: AnimatedContainer(
          key: Key('hub-status-${status.name}'),
          duration: const Duration(milliseconds: 300),
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: colour,
            shape: BoxShape.circle,
            boxShadow: status == HubStatus.online
                ? [BoxShadow(color: colour.withValues(alpha: 0.6), blurRadius: 6)]
                : null,
          ),
        ),
      ),
    );
  }
}
