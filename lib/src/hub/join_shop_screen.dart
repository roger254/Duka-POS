import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/errors.dart';
import '../inventory/camera_scan.dart';
import '../sync/sync_engine.dart';
import '../ui/common.dart';
import '../ui/labels.dart';
import 'device_link.dart';
import 'hub_client.dart';
import 'hub_config.dart';

/// A new till or phone joins an existing shop with the one-time code (or QR)
/// the owner or a manager made in Staff -> person -> Link a device.
class JoinShopScreen extends ConsumerStatefulWidget {
  const JoinShopScreen({super.key});

  @override
  ConsumerState<JoinShopScreen> createState() => _JoinShopScreenState();
}

class _JoinShopScreenState extends ConsumerState<JoinShopScreen> {
  final _hubUrl = TextEditingController();
  final _code = TextEditingController();
  late final TextEditingController _deviceName;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final phone = const {TargetPlatform.android, TargetPlatform.iOS}.contains(defaultTargetPlatform);
    _deviceName = TextEditingController(text: phone ? 'Phone' : 'Till');
  }

  @override
  void dispose() {
    for (final c in [_hubUrl, _code, _deviceName]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _scan() async {
    final raw = await scanWithCamera(context);
    if (raw == null || !mounted) return;
    final invite = parseInviteQr(raw);
    if (invite == null) {
      showMessage(context, context.l10n.joinBadQr);
      return;
    }
    setState(() {
      _hubUrl.text = invite.hubUrl;
      _code.text = invite.code;
    });
  }

  Future<void> _join() async {
    final l10n = context.l10n;
    setState(() => _busy = true);
    final navigator = Navigator.of(context);
    final ok = await runGuarded(context, () async {
      final url = HubConfig.parseUrl(_hubUrl.text);
      final code = _code.text.trim();
      if (!RegExp(r'^\d{6}$').hasMatch(code)) throw UserInputException(l10n.joinCodeInvalid);
      final name = _deviceName.text.trim();
      if (name.isEmpty) throw UserInputException(l10n.joinDeviceNameLabel);
      final link = await ref.read(hubClientProvider).redeemInvite(url, code: code, deviceName: name);
      // Sync on before the link is saved: saving starts the background sync that
      // copies the shop's products and staff here.
      await ref.read(syncEngineProvider).enable(receiptPrefix: link.receiptPrefix);
      await ref.read(deviceLinkProvider.notifier).link(link);
    });
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) navigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.joinTitle)),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: FormWidth(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(l10n.joinHint, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
                const SizedBox(height: 20),
                if (cameraScanSupported) ...[
                  FilledButton.tonalIcon(
                    key: const Key('join-scan'),
                    onPressed: _busy ? null : _scan,
                    icon: const Icon(Icons.qr_code_scanner),
                    label: Text(l10n.joinScanQr),
                  ),
                  const SizedBox(height: 20),
                ],
                TextField(
                  key: const Key('join-hub-url'),
                  controller: _hubUrl,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  decoration: InputDecoration(labelText: l10n.hubUrlLabel, hintText: 'https://hub.example.co.ke'),
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const Key('join-code'),
                  controller: _code,
                  keyboardType: TextInputType.number,
                  // Digits only, 6 at most: a stray barcode scan can't fill it with junk.
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
                  style: const TextStyle(fontSize: 22, letterSpacing: 6, fontWeight: FontWeight.w600),
                  decoration: InputDecoration(labelText: l10n.joinCodeLabel, counterText: ''),
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const Key('join-device-name'),
                  controller: _deviceName,
                  maxLength: 60,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: InputDecoration(labelText: l10n.joinDeviceNameLabel, hintText: l10n.joinDeviceNameHint),
                ),
                const SizedBox(height: 20),
                FilledButton(
                  key: const Key('join-submit'),
                  onPressed: _busy ? null : _join,
                  child: _busy
                      ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
                      : Text(l10n.joinSubmit),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Shown on a device that joined a shop until the shop's details, products and staff
/// arrive from the Hub (background sync, or Sync now). Then the login screen takes over.
class LinkedDeviceScreen extends ConsumerStatefulWidget {
  const LinkedDeviceScreen({super.key, required this.link});

  final DeviceLink link;

  @override
  ConsumerState<LinkedDeviceScreen> createState() => _LinkedDeviceScreenState();
}

class _LinkedDeviceScreenState extends ConsumerState<LinkedDeviceScreen> {
  bool _busy = false;

  Future<void> _syncNow() async {
    setState(() => _busy = true);
    await runGuarded(context, () async {
      final engine = ref.read(syncEngineProvider);
      await engine.enable(receiptPrefix: widget.link.receiptPrefix); // no-op when already on
      await engine.syncNow(widget.link);
    });
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _unlink() async {
    final l10n = context.l10n;
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        content: Text(l10n.linkedUnlinkConfirm),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(l10n.commonCancel)),
          FilledButton(
            key: const Key('linked-unlink-yes'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.linkedUnlink),
          ),
        ],
      ),
    );
    if (yes != true) return;
    await ref.read(syncEngineProvider).disable();
    await ref.read(deviceLinkProvider.notifier).unlink();
  }

  @override
  Widget build(BuildContext context) {
    final link = widget.link;
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final error = ref.watch(syncStatusProvider).value?.lastError;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: FormWidth(
              child: Column(
                key: const Key('linked-device'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Icon(Icons.link, size: 56, color: theme.colorScheme.primary),
                  const SizedBox(height: 16),
                  Text(
                    l10n.linkedTitle(link.shopName),
                    textAlign: TextAlign.center,
                    style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    l10n.linkedBody(link.deviceName, link.receiptPrefix, link.staffName),
                    textAlign: TextAlign.center,
                    style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                  ),
                  if (error != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      error,
                      key: const Key('linked-sync-error'),
                      textAlign: TextAlign.center,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ],
                  const SizedBox(height: 32),
                  FilledButton.icon(
                    key: const Key('linked-sync-now'),
                    onPressed: _busy ? null : _syncNow,
                    icon: _busy
                        ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.sync),
                    label: Text(l10n.syncNow),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    key: const Key('linked-unlink'),
                    onPressed: _unlink,
                    icon: const Icon(Icons.link_off),
                    label: Text(l10n.linkedUnlink),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
