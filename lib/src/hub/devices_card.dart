import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/errors.dart';
import '../ui/common.dart';
import '../ui/labels.dart';
import 'hub_client.dart';
import 'hub_config.dart';

/// Shop settings card: tills and phones that joined this shop with a code, with Revoke.
/// Hidden until the Hub is set up (it reads the saved Hub address and key).
class DevicesCard extends ConsumerStatefulWidget {
  const DevicesCard({super.key});

  @override
  ConsumerState<DevicesCard> createState() => _DevicesCardState();
}

class _DevicesCardState extends ConsumerState<DevicesCard> {
  Future<List<HubDevice>>? _devices;
  HubConfig? _loadedFor;

  void _load(HubConfig config) {
    _loadedFor = config;
    _devices = ref.read(hubClientProvider).listDevices(config);
  }

  Future<void> _revoke(HubConfig config, HubDevice d) async {
    final l10n = context.l10n;
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        content: Text(l10n.devicesRevokeConfirm(d.name)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(l10n.commonCancel)),
          FilledButton(
            key: const Key('device-revoke-yes'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.devicesRevoke),
          ),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    final ok = await runGuarded(context, () => ref.read(hubClientProvider).revokeDevice(config, d.id));
    if (ok && mounted) setState(() => _load(config));
  }

  @override
  Widget build(BuildContext context) {
    final config = ref.watch(hubConfigProvider).value;
    if (config == null) return const SizedBox.shrink();
    if (_loadedFor != config) _load(config);
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final m = MaterialLocalizations.of(context);

    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: SectionCard(
        key: const Key('devices-card'),
        icon: Icons.devices_other_outlined,
        title: l10n.devicesTitle,
        hint: l10n.devicesHint,
        children: [
          FutureBuilder<List<HubDevice>>(
            future: _devices,
            builder: (context, snap) {
              if (snap.connectionState != ConnectionState.done) return const LinearProgressIndicator();
              if (snap.hasError) {
                return Row(
                  children: [
                    Expanded(
                      child: Text(switch (snap.error) {
                        final UserInputException e => e.message,
                        _ => l10n.devicesLoadFailed,
                      }, style: TextStyle(color: scheme.error)),
                    ),
                    IconButton(
                      key: const Key('devices-retry'),
                      onPressed: () => setState(() => _load(config)),
                      icon: const Icon(Icons.refresh),
                    ),
                  ],
                );
              }
              final devices = snap.data!;
              if (devices.isEmpty) {
                return Text(l10n.devicesEmpty, style: TextStyle(color: scheme.onSurfaceVariant));
              }
              return Column(
                children: [
                  for (final d in devices)
                    ListTile(
                      key: Key('device-${d.id}'),
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        d.deviceType == 'phone' ? Icons.phone_android : Icons.point_of_sale,
                        color: d.revokedAt == null ? scheme.primary : scheme.outline,
                      ),
                      title: Text(d.name),
                      subtitle: Text(
                        [
                          d.receiptPrefix,
                          if (d.lastSeenAt != null)
                            l10n.devicesLastSeen(
                              '${m.formatShortDate(d.lastSeenAt!)} '
                              '${m.formatTimeOfDay(TimeOfDay.fromDateTime(d.lastSeenAt!))}',
                            ),
                        ].join(' · '),
                      ),
                      trailing: d.revokedAt != null
                          ? StatusChip(text: l10n.devicesRevoked, color: scheme.outline)
                          : TextButton(
                              key: Key('device-revoke-${d.id}'),
                              onPressed: () => _revoke(config, d),
                              child: Text(l10n.devicesRevoke),
                            ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}
