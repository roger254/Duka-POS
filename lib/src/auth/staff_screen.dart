import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../ui/common.dart';
import '../ui/labels.dart';
import '../ui/shell_scope.dart';
import 'auth_providers.dart';
import 'auth_service.dart';
import 'permission.dart';
import 'session.dart';

/// List of everyone who can log in. Needs [Permission.manageUsers].
class StaffScreen extends ConsumerWidget {
  const StaffScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final staff = ref.watch(staffListProvider);
    return Scaffold(
      appBar: DukaAppBar(title: l10n.staffTitle),
      floatingActionButton: FloatingActionButton.extended(
        key: const Key('staff-add'),
        onPressed: () => _open(context, null),
        icon: const Icon(Icons.person_add_alt),
        label: Text(l10n.staffAdd),
      ),
      body: staff.when(
        loading: () => const SkeletonList(rows: 3),
        error: (e, _) => Center(child: Text(l10n.loadFailed('$e'))),
        data: (list) => PageBody(
          maxWidth: 760,
          child: ListPanel(
            itemCount: list.length,
            itemBuilder: (context, i) {
              final m = list[i];
              return ListTile(
                key: Key('staff-${m.user.id}'),
                leading: InitialsBadge(name: m.user.name, muted: !m.user.active),
                title: Text(m.user.name),
                subtitle: Text(_summary(l10n, m)),
                enabled: m.user.active,
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _open(context, m),
              );
            },
          ),
        ),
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
                Wrap(
                  spacing: 8,
                  children: [
                    for (final p in RolePreset.values)
                      ChoiceChip(
                        key: Key('preset-${p.name}'),
                        label: Text(l10n.role(p)),
                        selected: _sameSet(p.permissions, _perms),
                        onSelected: (_) => setState(() => _perms = {...p.permissions}),
                      ),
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
                if (!isOwner && !isSelf) ...[
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    key: const Key('staff-toggle-active'),
                    onPressed: () => _toggleActive(member),
                    icon: Icon(member.user.active ? Icons.person_off_outlined : Icons.person_outline),
                    label: Text(member.user.active ? l10n.staffDeactivate : l10n.staffReactivate),
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}
