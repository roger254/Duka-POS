import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/permission.dart';
import '../auth/session.dart';
import '../core/errors.dart';
import '../hub/hub_client.dart';
import '../hub/hub_config.dart';
import '../ui/common.dart';
import '../ui/labels.dart';

/// Main till: phones asking to start a shift (Approve / Decline) and phone shifts still
/// running (Revoke). Shown only when the Hub is set up and the person can manage staff.
///
/// With [hideWhenEmpty] (Dashboard) the card disappears while there is nothing to answer;
/// in Shop settings it always shows. Re-reads the Hub every [pollEvery] while on screen.
class PhoneShiftsCard extends ConsumerStatefulWidget {
  const PhoneShiftsCard({super.key, this.hideWhenEmpty = false});

  final bool hideWhenEmpty;

  static const pollEvery = Duration(seconds: 15);

  @override
  ConsumerState<PhoneShiftsCard> createState() => _PhoneShiftsCardState();
}

class _PhoneShiftsCardState extends ConsumerState<PhoneShiftsCard> {
  List<ShiftRequest>? _shifts;
  Object? _error;
  HubConfig? _loadedFor;
  Timer? _timer;
  bool _busy = false;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load(HubConfig config) async {
    if (_busy) return;
    _busy = true;
    try {
      final list = await ref.read(hubClientProvider).listShiftRequests(config);
      if (mounted) {
        setState(() {
          _shifts = list;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      _busy = false;
    }
  }

  void _start(HubConfig config) {
    _loadedFor = config;
    _timer?.cancel();
    _timer = Timer.periodic(PhoneShiftsCard.pollEvery, (_) => _load(config));
    // After this frame: _load calls setState.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load(config);
    });
  }

  Future<void> _decide(HubConfig config, ShiftRequest s, String decision) async {
    final l10n = context.l10n;
    if (decision == 'revoke') {
      final yes = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          content: Text(l10n.phoneShiftsRevokeConfirm(s.userName, s.deviceName)),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: Text(l10n.commonCancel)),
            FilledButton(
              key: const Key('phone-shift-revoke-yes'),
              onPressed: () => Navigator.pop(context, true),
              child: Text(l10n.phoneShiftsRevoke),
            ),
          ],
        ),
      );
      if (yes != true || !mounted) return;
    }
    final approver = ref.read(sessionProvider)!.user.uuid;
    final ok = await runGuarded(context, () async {
      if (approver == null) throw UserInputException(l10n.phoneShiftsNotSynced);
      await ref.read(hubClientProvider).decideShift(config, s.id, decision: decision, approverUuid: approver);
    });
    if (ok && mounted) await _load(config);
  }

  @override
  Widget build(BuildContext context) {
    final config = ref.watch(hubConfigProvider).value;
    final canManage = ref.watch(sessionProvider.select((s) => s?.can(Permission.manageUsers) ?? false));
    if (config == null || !canManage) {
      _timer?.cancel();
      _loadedFor = null;
      return const SizedBox.shrink();
    }
    if (_loadedFor != config) _start(config);
    final shifts = _shifts;
    if (widget.hideWhenEmpty && (shifts == null || shifts.isEmpty)) return const SizedBox.shrink();

    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final m = MaterialLocalizations.of(context);
    String clock(DateTime t) => m.formatTimeOfDay(TimeOfDay.fromDateTime(t.toLocal()));

    return Padding(
      padding: EdgeInsets.only(top: widget.hideWhenEmpty ? 0 : 16, bottom: widget.hideWhenEmpty ? 12 : 0),
      child: SectionCard(
        key: const Key('phone-shifts-card'),
        icon: Icons.phonelink_lock_outlined,
        title: l10n.phoneShiftsTitle,
        hint: l10n.phoneShiftsHint,
        children: [
          if (_error != null)
            Text(switch (_error) {
              final UserInputException e => e.message,
              _ => l10n.phoneShiftsLoadFailed,
            }, style: TextStyle(color: scheme.error)),
          if (shifts == null && _error == null)
            const LinearProgressIndicator()
          else if (shifts != null && shifts.isEmpty)
            Text(l10n.phoneShiftsEmpty, style: TextStyle(color: scheme.onSurfaceVariant))
          else if (shifts != null)
            for (final s in shifts)
              ListTile(
                key: Key('phone-shift-${s.id}'),
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.phone_android, color: s.status == 'approved' ? scheme.primary : scheme.tertiary),
                title: Text('${s.userName} · ${s.deviceName}'),
                subtitle: Text(
                  s.status == 'approved' && s.expiresAt != null
                      ? l10n.phoneShiftsRunning(clock(s.expiresAt!))
                      : l10n.phoneShiftsAsked(clock(s.requestedAt)),
                ),
                trailing: s.status == 'approved'
                    ? TextButton(
                        key: Key('phone-shift-revoke-${s.id}'),
                        onPressed: () => _decide(config, s, 'revoke'),
                        child: Text(l10n.phoneShiftsRevoke),
                      )
                    : Wrap(
                        spacing: 4,
                        children: [
                          TextButton(
                            key: Key('phone-shift-decline-${s.id}'),
                            onPressed: () => _decide(config, s, 'decline'),
                            child: Text(l10n.phoneShiftsDecline),
                          ),
                          FilledButton(
                            key: Key('phone-shift-approve-${s.id}'),
                            onPressed: () => _decide(config, s, 'approve'),
                            child: Text(l10n.phoneShiftsApprove),
                          ),
                        ],
                      ),
              ),
        ],
      ),
    );
  }
}
