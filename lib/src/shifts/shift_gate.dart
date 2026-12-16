import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/session.dart';
import '../core/errors.dart';
import '../hub/device_link.dart';
import '../ui/common.dart';
import '../ui/labels.dart';
import 'shift_pass.dart';

/// Wraps the Sell screen. On a phone that joined a shop, a cashier sells only with a shift
/// approved on the main till ([ShiftPass]); until then this shows "Ask to start a shift",
/// then "Waiting...", checking the Hub every [pollEvery]. An approved shift is re-checked
/// now and then, and the screen locks again at closing time or when the shift is revoked.
/// On tills, and for the owner and managers, it just shows [child].
class ShiftGate extends ConsumerStatefulWidget {
  const ShiftGate({super.key, required this.child});

  final Widget child;

  /// How often a waiting request is checked; an approved shift every [recheckEvery].
  static const pollEvery = Duration(seconds: 5);
  static const recheckEvery = Duration(seconds: 30);

  @override
  ConsumerState<ShiftGate> createState() => _ShiftGateState();
}

class _ShiftGateState extends ConsumerState<ShiftGate> {
  ShiftPass? _pass;
  bool _loaded = false;
  bool _busy = false;
  Timer? _timer;
  DateTime? _lastRecheck;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  DateTime _now() => ref.read(deviceClockProvider)();

  void _start() {
    if (_timer != null) return;
    _timer = Timer.periodic(ShiftGate.pollEvery, (_) => _tick());
    unawaited(_load());
  }

  Future<void> _load() async {
    final pass = await ref.read(shiftPassServiceProvider).current();
    if (!mounted) return;
    setState(() {
      _pass = pass;
      _loaded = true;
    });
    if (pass != null && (pass.status == 'pending' || pass.status == 'approved')) await _refresh(quiet: true);
  }

  /// Waiting: ask the Hub each tick. Approved: re-check every [ShiftGate.recheckEvery], and
  /// rebuild every tick so the screen locks right at closing time even offline.
  Future<void> _tick() async {
    if (!mounted || _busy) return;
    final pass = _pass;
    final due = _lastRecheck == null || _now().difference(_lastRecheck!) >= ShiftGate.recheckEvery;
    if (pass != null && (pass.status == 'pending' || (pass.status == 'approved' && due))) {
      await _refresh(quiet: true);
    } else {
      setState(() {});
    }
  }

  Future<void> _refresh({required bool quiet}) async {
    final link = ref.read(deviceLinkProvider).value;
    final pass = _pass;
    if (link == null || pass == null) return;
    _lastRecheck = _now();
    final service = ref.read(shiftPassServiceProvider);
    if (quiet) {
      try {
        final fresh = await service.refresh(link, pass);
        if (mounted) setState(() => _pass = fresh);
      } on Object {
        // Offline: keep the stored pass; the local expiry and clock checks still apply.
        if (mounted) setState(() {});
      }
      return;
    }
    setState(() => _busy = true);
    await runGuarded(context, () async {
      final fresh = await service.refresh(link, pass);
      if (mounted) setState(() => _pass = fresh);
    });
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _ask() async {
    final link = ref.read(deviceLinkProvider).value;
    final session = ref.read(sessionProvider);
    if (link == null || session == null) return;
    final l10n = context.l10n;
    setState(() => _busy = true);
    await runGuarded(context, () async {
      final uuid = session.user.uuid;
      if (uuid == null) throw UserInputException(l10n.shiftNotSynced);
      final pass = await ref.read(shiftPassServiceProvider).request(link, uuid);
      if (mounted) setState(() => _pass = pass);
    });
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final link = ref.watch(deviceLinkProvider).value;
    final session = ref.watch(sessionProvider);
    if (!needsShiftPass(link, session)) return widget.child;
    _start();
    if (!_loaded) return const Scaffold(body: Center(child: CircularProgressIndicator()));

    final now = _now();
    final uuid = session!.user.uuid ?? '';
    final pass = _pass;
    if (pass != null && pass.validFor(uuid, now)) return widget.child;

    final l10n = context.l10n;
    final theme = Theme.of(context);
    final mine = pass != null && pass.userUuid == uuid;
    final waiting = mine && pass.status == 'pending';
    final String? reason = !mine
        ? null
        : switch (pass.status) {
            'declined' => l10n.shiftDeclined,
            'revoked' => l10n.shiftRevoked,
            'expired' => l10n.shiftExpired,
            'approved' when pass.clockMovedBack(now) => l10n.shiftClockChanged,
            'approved' => l10n.shiftExpired,
            _ => null,
          };
    final clockIssue = mine && pass.status == 'approved' && pass.clockMovedBack(now);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.tileSell)),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: FormWidth(
            child: Column(
              key: const Key('shift-locked'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Icon(waiting ? Icons.hourglass_top : Icons.lock_clock, size: 56, color: theme.colorScheme.primary),
                const SizedBox(height: 16),
                Text(
                  waiting ? l10n.shiftWaiting : l10n.shiftLockedTitle,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 12),
                Text(
                  l10n.shiftLockedBody,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                ),
                if (reason != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    reason,
                    key: const Key('shift-reason'),
                    textAlign: TextAlign.center,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ],
                const SizedBox(height: 24),
                if (waiting || clockIssue) ...[
                  if (waiting) const LinearProgressIndicator(),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    key: const Key('shift-check'),
                    onPressed: _busy ? null : () => _refresh(quiet: false),
                    icon: const Icon(Icons.refresh),
                    label: Text(l10n.shiftCheckNow),
                  ),
                ] else
                  FilledButton.icon(
                    key: const Key('shift-ask'),
                    onPressed: _busy ? null : _ask,
                    icon: const Icon(Icons.how_to_reg_outlined),
                    label: Text(l10n.shiftAsk),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
