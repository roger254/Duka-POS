import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../hub/invite_device_dialog.dart';
import '../ui/common.dart';
import '../ui/labels.dart';
import '../ui/shell_scope.dart';
import 'auth_providers.dart';
import 'auth_service.dart';
import 'permission.dart';
import 'session.dart';
import 'shift_logs_screen.dart';
import 'staff_activity_section.dart';

/// List of everyone who can log in. Needs [Permission.manageUsers].
class StaffScreen extends ConsumerWidget {
  const StaffScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final staff = ref.watch(staffListProvider);
    return Scaffold(
      appBar: DukaAppBar(
        title: l10n.staffTitle,
        actions: [
          IconButton(
            key: const Key('staff-shift-logs'),
            tooltip: l10n.shiftLogsTitle,
            icon: const Icon(Icons.schedule_outlined),
            onPressed: () =>
                Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ShiftLogsScreen())),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        key: const Key('staff-add'),
        onPressed: () => _open(context, null),
        icon: const Icon(Icons.person_add_alt),
        label: Text(l10n.staffAdd),
      ),
      body: staff.when(
        loading: () => const SkeletonList(rows: 3),
        error: (e, _) => Center(child: Text(l10n.loadFailed('$e'))),
        data: (list) {
          final active = list.where((m) => m.user.active).length;
          return PageBody(
            maxWidth: 1180,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
              children: [
                Text(
                  l10n.staffActiveCount(active, list.length),
                  style: Theme.of(context).textTheme.bodyMedium
                      ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
                const SizedBox(height: 12),
                // The Windows till joins the shop with a one-time code from here. It is
                // the till for everybody (they log in with their own PIN), so the entry
                // point sits on Staff itself, not inside one person's card.
                OutlinedButton.icon(
                  key: const Key('staff-link-till'),
                  onPressed: () => showInviteDeviceDialog(context, staffName: l10n.inviteTillName, till: true),
                  icon: const Icon(Icons.desktop_windows_outlined),
                  label: Text(l10n.staffLinkTill),
                ),
                const SizedBox(height: 16),
                LayoutBuilder(
                  builder: (context, box) {
                    final columns = (box.maxWidth / 340).floor().clamp(1, 3);
                    final width = (box.maxWidth - 12 * (columns - 1)) / columns;
                    return Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        for (final m in list)
                          SizedBox(
                            width: width,
                            child: HoverLift(
                              child: _PersonCard(member: m, summary: _summary(l10n, m), onTap: () => _open(context, m)),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  static String _summary(AppLocalizations l10n, StaffMember m) {
    if (m.user.isOwner) return l10n.staffOwnerSummary;
    final preset = RolePreset.values.where((p) => _sameSet(p.permissions, m.permissions)).firstOrNull;
    final what = m.permissions.isEmpty
        ? l10n.staffNoPermissions
        : (preset != null ? l10n.role(preset) : l10n.staffPermissionCount(m.permissions.length));
    return m.user.active ? what : l10n.staffDeactivatedSummary(what);
  }

  void _open(BuildContext context, StaffMember? member) {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => StaffEditor(member: member)));
  }
}

bool _sameSet(Set<Permission> a, Set<Permission> b) => a.length == b.length && a.containsAll(b);

IconData permissionIcon(Permission p) => switch (p) {
  Permission.sell => Icons.point_of_sale,
  Permission.cancelSales => Icons.undo,
  Permission.viewAllSales => Icons.receipt_long_outlined,
  Permission.manageProducts => Icons.inventory_2_outlined,
  Permission.stockIn => Icons.local_shipping_outlined,
  Permission.adjustStock => Icons.tune,
  Permission.viewStockLevels => Icons.bar_chart,
  Permission.viewReports => Icons.insights_outlined,
  Permission.manageUsers => Icons.people_outline,
  Permission.backupRestore => Icons.backup_outlined,
};

IconData _roleIcon(RolePreset? r, {bool owner = false}) => owner
    ? Icons.workspace_premium_outlined
    : switch (r) {
        RolePreset.cashier => Icons.point_of_sale,
        RolePreset.storekeeper => Icons.local_shipping_outlined,
        RolePreset.manager => Icons.manage_accounts_outlined,
        null => Icons.person_outline,
      };

Color _roleColour(RolePreset? r, {bool owner = false}) => owner
    ? const Color(0xFF7C3AED)
    : switch (r) {
        RolePreset.cashier => const Color(0xFF0EA5E9),
        RolePreset.storekeeper => const Color(0xFFF59E0B),
        RolePreset.manager => const Color(0xFF10B981),
        null => const Color(0xFF64748B),
      };

/// A tappable role card in the staff editor: icon, role name and what it covers.
class _PresetCard extends StatelessWidget {
  const _PresetCard({required this.preset, required this.selected, required this.onTap});
  final RolePreset preset;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final colour = _roleColour(preset);
    final hint = switch (preset) {
      RolePreset.cashier => l10n.roleCashierHint,
      RolePreset.storekeeper => l10n.roleStorekeeperHint,
      RolePreset.manager => l10n.roleManagerHint,
    };
    return Semantics(
      selected: selected,
      button: true,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        decoration: BoxDecoration(
          color: selected ? colour.withValues(alpha: 0.12) : scheme.surfaceContainer,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: selected ? colour : scheme.outlineVariant, width: selected ? 2 : 1),
        ),
        child: InkWell(
          key: Key('preset-${preset.name}'),
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(_roleIcon(preset), color: colour),
                    const Spacer(),
                    if (selected) Icon(Icons.check_circle, size: 18, color: colour),
                  ],
                ),
                const SizedBox(height: 8),
                Text(l10n.role(preset), style: const TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text(hint, style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One person on the Staff screen: avatar in their role colour, name, role,
/// active dot and a row of icons for what they may do.
class _PersonCard extends StatelessWidget {
  const _PersonCard({required this.member, required this.summary, required this.onTap});
  final StaffMember member;
  final String summary;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final u = member.user;
    final preset = RolePreset.values.where((p) => _sameSet(p.permissions, member.permissions)).firstOrNull;
    final colour = u.active ? _roleColour(preset, owner: u.isOwner) : scheme.outline;
    final perms = u.isOwner
        ? Permission.values
        : [
            for (final p in Permission.values)
              if (member.permissions.contains(p)) p,
          ];
    return Card(
      margin: EdgeInsets.zero,
      child: InkWell(
        key: Key('staff-${u.id}'),
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      CircleAvatar(
                        radius: 24,
                        backgroundColor: colour.withValues(alpha: 0.16),
                        child: Text(
                          InitialsBadge.initials(u.name),
                          style: TextStyle(color: colour, fontWeight: FontWeight.w700),
                        ),
                      ),
                      Positioned(
                        right: -1,
                        bottom: -1,
                        child: Tooltip(
                          message: u.active ? l10n.staffActive : l10n.commonDeactivated,
                          child: Container(
                            width: 14,
                            height: 14,
                            decoration: BoxDecoration(
                              color: u.active ? const Color(0xFF22C55E) : scheme.outline,
                              shape: BoxShape.circle,
                              border: Border.all(color: scheme.surfaceContainer, width: 2),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          u.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 2),
                        Row(
                          children: [
                            Icon(_roleIcon(preset, owner: u.isOwner), size: 14, color: colour),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                summary,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: colour, fontWeight: FontWeight.w600, fontSize: 13),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  Icon(Icons.chevron_right, color: scheme.outline),
                ],
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final p in perms)
                    Tooltip(
                      message: l10n.permission(p),
                      child: Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(permissionIcon(p), size: 16, color: scheme.onSurfaceVariant),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Add a new person ([member] == null) or edit an existing one.
class StaffEditor extends ConsumerStatefulWidget {
  const StaffEditor({super.key, this.member});
  final StaffMember? member;

  @override
  ConsumerState<StaffEditor> createState() => _StaffEditorState();
}

class _StaffEditorState extends ConsumerState<StaffEditor> {
  final _name = TextEditingController();
  final _pin = TextEditingController();
  late Set<Permission> _perms;
  bool _saving = false;

  bool get _isNew => widget.member == null;

  @override
  void initState() {
    super.initState();
    // Copy, so ticking boxes doesn't change the list until Save.
    _perms = {...?widget.member?.permissions};
    if (_isNew) _perms = {...RolePreset.cashier.permissions};
  }

  @override
  void dispose() {
    _name.dispose();
    _pin.dispose();
    super.dispose();
  }

  Session get _actor => ref.read(sessionProvider)!;

  Future<void> _save() async {
    setState(() => _saving = true);
    final staff = ref.read(staffServiceProvider);
    final member = widget.member;
    final ok = await runGuarded(context, () async {
      if (member == null) {
        await staff.addStaff(_actor, name: _name.text, pin: _pin.text, permissions: _perms);
      } else {
        await staff.setPermissions(_actor, member.user.id, _perms);
      }
    });
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) Navigator.of(context).pop();
  }

  Future<void> _toggleActive(StaffMember m) async {
    final ok = await runGuarded(
      context,
      () => ref.read(staffServiceProvider).setActive(_actor, m.user.id, active: !m.user.active),
    );
    if (ok && mounted) Navigator.of(context).pop();
  }

  Future<void> _resetPin(StaffMember m) async {
    final l10n = context.l10n;
    final controller = TextEditingController();
    final pin = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.staffNewPinFor(m.user.name)),
        content: SizedBox(
          width: 300,
          child: PinField(key: const Key('reset-pin'), controller: controller, label: l10n.changePinNew),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(l10n.commonCancel)),
          FilledButton(
            key: const Key('reset-pin-save'),
            onPressed: () => Navigator.of(ctx).pop(controller.text),
            child: Text(l10n.staffSetPin),
          ),
        ],
      ),
    );
    controller.dispose();
    if (pin == null || !mounted) return;
    final ok = await runGuarded(context, () => ref.read(staffServiceProvider).resetPin(_actor, m.user.id, pin));
    if (ok && mounted) showMessage(context, l10n.staffPinChanged(m.user.name));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final member = widget.member;
    final isOwner = member?.user.isOwner ?? false;
    final isSelf = member?.user.id == ref.watch(sessionProvider)?.user.id;

    return Scaffold(
      appBar: AppBar(title: Text(_isNew ? l10n.staffAdd : member!.user.name)),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: FormWidth(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_isNew) ...[
                TextField(
                  key: const Key('staff-name'),
                  controller: _name,
                  maxLength: 40,
                  textCapitalization: TextCapitalization.words,
                  decoration: InputDecoration(labelText: l10n.staffName),
                ),
                PinField(key: const Key('staff-pin'), controller: _pin, label: l10n.staffStartingPin),
                const SizedBox(height: 16),
              ],
              if (isOwner)
                Card(
                  child: ListTile(
                    leading: const InitialsBadge(icon: Icons.verified_user_outlined),
                    title: Text(l10n.staffOwnerAll),
                  ),
                )
              else ...[
                Text(l10n.staffStartFromRole, style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 8),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final (i, p) in RolePreset.values.indexed) ...[
                      if (i > 0) const SizedBox(width: 8),
                      Expanded(
                        child: _PresetCard(
                          preset: p,
                          selected: _sameSet(p.permissions, _perms),
                          onTap: () => setState(() => _perms = {...p.permissions}),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 16),
                Text(l10n.staffAllowedTo, style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 8),
                Card(
                  clipBehavior: Clip.antiAlias,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 6),
                    child: Column(
                      children: [
                        for (final p in Permission.values)
                          CheckboxListTile(
                            key: Key('perm-${p.name}'),
                            secondary: Icon(permissionIcon(p), size: 20),
                            title: Text(l10n.permission(p)),
                            value: _perms.contains(p),
                            onChanged: (v) => setState(() => v == true ? _perms.add(p) : _perms.remove(p)),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                FilledButton(
                  key: const Key('staff-save'),
                  onPressed: _saving ? null : _save,
                  child: Text(_isNew ? l10n.commonAdd : l10n.staffSavePermissions),
                ),
              ],
              if (member != null) ...[
                const Divider(height: 32),
                // The owner's PIN can only be changed by the owner (from "Change my PIN").
                if (!isOwner || isSelf)
                  OutlinedButton.icon(
                    key: const Key('staff-reset-pin'),
                    onPressed: () => _resetPin(member),
                    icon: const Icon(Icons.password),
                    label: Text(l10n.staffSetNewPin),
                  ),
                // A one-time code + QR so this person's own phone or a new till can join the shop.
                if (member.user.active) ...[
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    key: const Key('staff-link-device'),
                    onPressed: () =>
                        showInviteDeviceDialog(context, staffName: member.user.name, userId: member.user.id),
                    icon: const Icon(Icons.qr_code_2),
                    label: Text(l10n.staffLinkDevice),
                  ),
                ],
                if (!isOwner && !isSelf) ...[
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    key: const Key('staff-toggle-active'),
                    onPressed: () => _toggleActive(member),
                    icon: Icon(member.user.active ? Icons.person_off_outlined : Icons.person_outline),
                    label: Text(member.user.active ? l10n.staffDeactivate : l10n.staffReactivate),
                  ),
                ],
                StaffActivitySection(userId: member.user.id),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
