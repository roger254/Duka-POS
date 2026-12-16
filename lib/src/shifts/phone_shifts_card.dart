import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/permission.dart';
import '../auth/session.dart';
import '../core/errors.dart';
import '../hub/device_link.dart';
import '../hub/hub_client.dart';
import '../hub/hub_config.dart';
import '../push/push_client.dart';
import '../ui/common.dart';
import '../ui/labels.dart';

/// Phones asking to start a shift (Approve / Decline) and phone shifts still running (Revoke).
/// Shown only to the owner or someone who can manage staff, on the main till (Hub API key) or
/// on their own linked phone (device token; each decision asks for their PIN, which the Hub
/// checks).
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

  /// What the list was loaded with: the till's [HubConfig] or a phone's [DeviceLink].
  Object? _loadedFor;
  Timer? _timer;
  bool _busy = false;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load(Object source) async {
    if (_busy) return;
    _busy = true;
    try {
      final hub = ref.read(hubClientProvider);
      final list = switch (source) {
        final HubConfig config => await hub.listShiftRequests(config),
        _ => await hub.listShiftRequestsOnDevice(source as DeviceLink),
      };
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

  void _start(Object source) {
    _loadedFor = source;
    _timer?.cancel();
    _timer = Timer.periodic(PhoneShiftsCard.pollEvery, (_) => _load(source));
    // After this frame: _load calls setState.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load(source);
    });
  }

  /// On a phone: the approver types their PIN for every decision (it also confirms a revoke).
  Future<String?> _askPin(ShiftRequest s, String decision) => showDialog<String>(
    context: context,
    builder: (_) => _PinDialog(shift: s, decision: decision),
  );

  Future<void> _decide(Object source, ShiftRequest s, String decision) async {
    final l10n = context.l10n;
    String? pin;
    if (source is DeviceLink) {
      pin = await _askPin(s, decision);
      if (pin == null || !mounted) return;
    } else if (decision == 'revoke') {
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
      final hub = ref.read(hubClientProvider);
      if (source is HubConfig) {
        await hub.decideShift(source, s.id, decision: decision, approverUuid: approver);
      } else {
        await hub.decideShiftOnDevice(
          source as DeviceLink,
          s.id,
          decision: decision,
          approverUuid: approver,
          pin: pin!,
        );
      }
    });
    if (ok && mounted) await _load(source);
  }

  @override
  Widget build(BuildContext context) {
    // The till's API key wins; otherwise a linked phone uses its device token.
    final Object? source = ref.watch(hubConfigProvider).value ?? ref.watch(deviceLinkProvider).value;
    final canManage = ref.watch(sessionProvider.select((s) => s?.can(Permission.manageUsers) ?? false));
    if (source == null || !canManage) {
      _timer?.cancel();
      _timer = null;
      _loadedFor = null;
      return const SizedBox.shrink();
    }
    if (_loadedFor != source) _start(source);
    // A push about a new request: show it now instead of at the next 15 s check.
    ref.listen(pushMessagesProvider, (_, next) {
      if (next.value?['kind'] == 'shift_request') _load(source);
    });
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
                        onPressed: () => _decide(source, s, 'revoke'),
                        child: Text(l10n.phoneShiftsRevoke),
                      )
                    : Wrap(
                        spacing: 4,
                        children: [
                          TextButton(
                            key: Key('phone-shift-decline-${s.id}'),
                            onPressed: () => _decide(source, s, 'decline'),
                            child: Text(l10n.phoneShiftsDecline),
                          ),
                          FilledButton(
                            key: Key('phone-shift-approve-${s.id}'),
                            onPressed: () => _decide(source, s, 'approve'),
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

/// Asks the approver for their PIN on a phone; pops with the PIN, or null on Cancel.
class _PinDialog extends StatefulWidget {
  const _PinDialog({required this.shift, required this.decision});

  final ShiftRequest shift;
  final String decision;

  @override
  State<_PinDialog> createState() => _PinDialogState();
}

class _PinDialogState extends State<_PinDialog> {
  final _pin = TextEditingController();

  @override
  void dispose() {
    _pin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final s = widget.shift;
    return AlertDialog(
      title: Text(switch (widget.decision) {
        'approve' => l10n.phoneShiftsApprove,
        'decline' => l10n.phoneShiftsDecline,
        _ => l10n.phoneShiftsRevoke,
      }),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.decision == 'revoke'
                ? l10n.phoneShiftsRevokeConfirm(s.userName, s.deviceName)
                : '${s.userName} · ${s.deviceName}',
          ),
          const SizedBox(height: 8),
          PinField(
            key: const Key('phone-shift-pin'),
            controller: _pin,
            label: l10n.phoneShiftsYourPin,
            onSubmitted: (v) => Navigator.pop(context, v),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(l10n.commonCancel)),
        FilledButton(
          key: const Key('phone-shift-pin-ok'),
          onPressed: () => Navigator.pop(context, _pin.text),
          child: Text(l10n.pinOk),
        ),
      ],
    );
  }
}
