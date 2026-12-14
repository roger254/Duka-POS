import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../ui/common.dart';
import 'auth_providers.dart';
import 'auth_service.dart';
import 'permission.dart';
import 'session.dart';

/// List of everyone who can log in. Needs [Permission.manageUsers].
class StaffScreen extends ConsumerWidget {
  const StaffScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final staff = ref.watch(staffListProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Staff')),
      floatingActionButton: FloatingActionButton.extended(
        key: const Key('staff-add'),
        onPressed: () => _open(context, null),
        icon: const Icon(Icons.person_add_alt),
        label: const Text('Add staff'),
      ),
      body: staff.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Could not load staff: $e')),
        data: (list) => ListView(
          padding: const EdgeInsets.only(bottom: 88),
          children: [
            for (final m in list)
              ListTile(
                key: Key('staff-${m.user.id}'),
                leading: CircleAvatar(child: Text(m.user.name.characters.first.toUpperCase())),
                title: Text(m.user.name),
                subtitle: Text(_summary(m)),
                enabled: m.user.active,
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _open(context, m),
              ),
          ],
        ),
      ),
    );
  }

  static String _summary(StaffMember m) {
    if (m.user.isOwner) return 'Owner - can do everything';
    final status = m.user.active ? '' : 'Deactivated - ';
    if (m.permissions.isEmpty) return '${status}No permissions';
    final preset = RolePreset.values.where((p) => _sameSet(p.permissions, m.permissions)).firstOrNull;
    return '$status${preset != null ? _presetName(preset) : '${m.permissions.length} permissions'}';
  }

  void _open(BuildContext context, StaffMember? member) {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => StaffEditor(member: member)));
  }
}

bool _sameSet(Set<Permission> a, Set<Permission> b) => a.length == b.length && a.containsAll(b);

String _presetName(RolePreset p) => switch (p) {
  RolePreset.cashier => 'Cashier',
  RolePreset.storekeeper => 'Storekeeper',
  RolePreset.manager => 'Manager',
};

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
    final controller = TextEditingController();
    final pin = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('New PIN for ${m.user.name}'),
        content: SizedBox(width: 300, child: PinField(key: const Key('reset-pin'), controller: controller, label: 'New PIN')),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
          FilledButton(
            key: const Key('reset-pin-save'),
            onPressed: () => Navigator.of(ctx).pop(controller.text),
            child: const Text('Set PIN'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (pin == null || !mounted) return;
    final ok = await runGuarded(context, () => ref.read(staffServiceProvider).resetPin(_actor, m.user.id, pin));
    if (ok && mounted) showMessage(context, 'PIN changed. Tell ${m.user.name} the new PIN.');
  }

  @override
  Widget build(BuildContext context) {
    final member = widget.member;
    final isOwner = member?.user.isOwner ?? false;
    final isSelf = member?.user.id == ref.watch(sessionProvider)?.user.id;

    return Scaffold(
      appBar: AppBar(title: Text(_isNew ? 'Add staff' : member!.user.name)),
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
                  decoration: const InputDecoration(labelText: 'Name'),
                ),
                PinField(key: const Key('staff-pin'), controller: _pin, label: 'Starting PIN'),
                const SizedBox(height: 16),
              ],
              if (isOwner)
                const ListTile(
                  leading: Icon(Icons.verified_user_outlined),
                  title: Text('The owner can always do everything.'),
                )
              else ...[
                Text('Start from a role', style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final p in RolePreset.values)
                      ChoiceChip(
                        key: Key('preset-${p.name}'),
                        label: Text(_presetName(p)),
                        selected: _sameSet(p.permissions, _perms),
                        onSelected: (_) => setState(() => _perms = {...p.permissions}),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                Text('Allowed to', style: Theme.of(context).textTheme.titleSmall),
                for (final p in Permission.values)
                  CheckboxListTile(
                    key: Key('perm-${p.name}'),
                    title: Text(p.label),
                    value: _perms.contains(p),
                    onChanged: (v) => setState(() => v == true ? _perms.add(p) : _perms.remove(p)),
                  ),
                const SizedBox(height: 16),
                FilledButton(
                  key: const Key('staff-save'),
                  onPressed: _saving ? null : _save,
                  child: Text(_isNew ? 'Add' : 'Save permissions'),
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
                    label: const Text('Set a new PIN'),
                  ),
                if (!isOwner && !isSelf) ...[
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    key: const Key('staff-toggle-active'),
                    onPressed: () => _toggleActive(member),
                    icon: Icon(member.user.active ? Icons.person_off_outlined : Icons.person_outline),
                    label: Text(member.user.active ? 'Deactivate (cannot log in)' : 'Reactivate'),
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
