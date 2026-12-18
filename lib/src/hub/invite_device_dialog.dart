import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../ui/common.dart';
import '../ui/labels.dart';
import '../ui/qr_code.dart';
import 'hub_client.dart';
import 'hub_config.dart';

/// Staff -> person -> Link a device: makes a one-time code + QR on the Hub for
/// [staffName]'s new till or phone, with a countdown until it expires.
///
/// With [till] the dialog is the Staff screen's "Link a Windows till" shortcut: the
/// device type is fixed to a till and the phone/till choice is hidden.
Future<void> showInviteDeviceDialog(
  BuildContext context, {
  required String staffName,
  int? userId,
  bool till = false,
}) => showDialog<void>(
  context: context,
  builder: (_) => InviteDeviceDialog(staffName: staffName, userId: userId, till: till),
);

class InviteDeviceDialog extends ConsumerStatefulWidget {
  const InviteDeviceDialog({super.key, required this.staffName, this.userId, this.till = false});

  final String staffName;
  final int? userId;

  /// Fixed to a till: no phone/till choice, the code is for a Windows machine.
  final bool till;

  @override
  ConsumerState<InviteDeviceDialog> createState() => _InviteDeviceDialogState();
}

class _InviteDeviceDialogState extends ConsumerState<InviteDeviceDialog> {
  late String _type = widget.till ? 'till' : 'phone';
  HubInvite? _invite;
  bool _busy = false;
  Timer? _tick;
  Duration _left = Duration.zero;

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _create(HubConfig config) async {
    setState(() => _busy = true);
    HubInvite? invite;
    await runGuarded(context, () async {
      invite = await ref
          .read(hubClientProvider)
          .createInvite(config, staffName: widget.staffName, deviceType: _type, localUserId: widget.userId);
    });
    if (!mounted) return;
    setState(() {
      _busy = false;
      _invite = invite;
    });
    if (invite != null) _startCountdown();
  }

  void _startCountdown() {
    _tick?.cancel();
    void update() {
      final left = _invite!.expiresAt.difference(DateTime.now());
      setState(() => _left = left.isNegative ? Duration.zero : left);
      if (left.isNegative) _tick?.cancel();
    }

    update();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => update());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final config = ref.watch(hubConfigProvider).value;
    final invite = _invite;
    final expired = invite != null && _left == Duration.zero;

    final Widget body;
    if (config == null) {
      body = Text(l10n.inviteNeedsHub, key: const Key('invite-needs-hub'));
    } else if (invite == null) {
      body = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!widget.till) ...[
            SegmentedButton<String>(
              segments: [
                ButtonSegment(
                  value: 'phone',
                  icon: const Icon(Icons.phone_android),
                  label: Text(l10n.invitePhone, key: const Key('invite-type-phone')),
                ),
                ButtonSegment(
                  value: 'till',
                  icon: const Icon(Icons.point_of_sale),
                  label: Text(l10n.inviteTill, key: const Key('invite-type-till')),
                ),
              ],
              selected: {_type},
              onSelectionChanged: (s) => setState(() => _type = s.first),
            ),
            const SizedBox(height: 20),
          ],
          FilledButton.icon(
            key: const Key('invite-create'),
            onPressed: _busy ? null : () => _create(config),
            icon: const Icon(Icons.qr_code_2),
            label: Text(l10n.inviteCreate),
          ),
        ],
      );
    } else {
      final mm = _left.inMinutes.toString();
      final ss = (_left.inSeconds % 60).toString().padLeft(2, '0');
      body = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Opacity(
            opacity: expired ? 0.25 : 1,
            child: QrCodeView(key: const Key('invite-qr'), data: invite.qrPayload),
          ),
          const SizedBox(height: 16),
          SelectableText(
            '${invite.code.substring(0, 3)} ${invite.code.substring(3)}',
            key: const Key('invite-code'),
            style: theme.textTheme.headlineMedium?.copyWith(
              fontWeight: FontWeight.w700,
              letterSpacing: 4,
              decoration: expired ? TextDecoration.lineThrough : null,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            expired ? l10n.inviteExpired : l10n.inviteExpiresIn('$mm:$ss'),
            key: const Key('invite-countdown'),
            style: TextStyle(color: expired ? theme.colorScheme.error : theme.colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: 12),
          Text(l10n.inviteHowTo, textAlign: TextAlign.center, style: theme.textTheme.bodySmall),
          if (expired) ...[
            const SizedBox(height: 12),
            FilledButton.icon(
              key: const Key('invite-new'),
              onPressed: _busy ? null : () => _create(config),
              icon: const Icon(Icons.refresh),
              label: Text(l10n.inviteNewCode),
            ),
          ],
        ],
      );
    }

    return AlertDialog(
      title: Text(l10n.inviteTitle(widget.staffName)),
      content: SizedBox(width: 340, child: SingleChildScrollView(child: body)),
      actions: [
        TextButton(
          key: const Key('invite-close'),
          onPressed: () => Navigator.pop(context),
          child: Text(MaterialLocalizations.of(context).closeButtonLabel),
        ),
      ],
    );
  }
}
