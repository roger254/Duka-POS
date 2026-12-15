import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/session.dart';
import '../core/tax.dart';
import '../data/database.dart';
import '../inventory/inventory_providers.dart';
import '../ui/common.dart';
import '../ui/labels.dart';

final _allTaxClassesProvider = StreamProvider.autoDispose<List<TaxClass>>(
  (ref) => ref.watch(inventoryServiceProvider).watchAllTaxClasses(),
);

/// Shop settings card: the VAT rates products can use. Add new ones, rename,
/// change the rate, or switch one off (the default rate always stays on).
class VatRatesCard extends ConsumerWidget {
  const VatRatesCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final rates = ref.watch(_allTaxClassesProvider).value ?? const <TaxClass>[];
    return SectionCard(
      key: const Key('vat-rates'),
      icon: Icons.percent,
      title: l10n.vatRatesTitle,
      hint: l10n.vatRatesHint,
      children: [
        for (final t in rates)
          ListTile(
            key: Key('vat-${t.code}'),
            contentPadding: EdgeInsets.zero,
            leading: CircleAvatar(
              backgroundColor: scheme.primary.withValues(alpha: t.active ? 0.14 : 0.05),
              child: Text(t.code, style: TextStyle(color: t.active ? scheme.primary : scheme.outline)),
            ),
            title: Text(t.name, style: t.active ? null : TextStyle(color: scheme.outline)),
            subtitle: Text(t.active ? formatRate(t.rateBp) : '${formatRate(t.rateBp)} · ${l10n.vatOff}'),
            trailing: const Icon(Icons.edit_outlined, size: 20),
            onTap: () => _edit(context, t),
          ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            key: const Key('vat-add'),
            icon: const Icon(Icons.add),
            label: Text(l10n.vatAdd),
            onPressed: () => _edit(context, null),
          ),
        ),
      ],
    );
  }

  static void _edit(BuildContext context, TaxClass? t) => showDialog<void>(
    context: context,
    builder: (_) => _VatDialog(existing: t),
  );
}

class _VatDialog extends ConsumerStatefulWidget {
  const _VatDialog({this.existing});
  final TaxClass? existing;

  @override
  ConsumerState<_VatDialog> createState() => _VatDialogState();
}

class _VatDialogState extends ConsumerState<_VatDialog> {
  late final _code = TextEditingController(text: widget.existing?.code ?? '');
  late final _name = TextEditingController(text: widget.existing?.name ?? '');
  late final _rate = TextEditingController(
    text: widget.existing == null ? '' : formatRate(widget.existing!.rateBp).replaceAll('%', ''),
  );
  late bool _active = widget.existing?.active ?? true;

  @override
  void dispose() {
    _code.dispose();
    _name.dispose();
    _rate.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final l10n = context.l10n;
    final pct = double.tryParse(_rate.text.trim().replaceAll(',', '.'));
    if (pct == null) {
      showMessage(context, l10n.vatRateInvalid);
      return;
    }
    final session = ref.read(sessionProvider);
    if (session == null) return;
    final ok = await runGuarded(
      context,
      () => ref
          .read(inventoryServiceProvider)
          .saveTaxClass(
            session,
            id: widget.existing?.id,
            code: _code.text,
            name: _name.text,
            rateBp: (pct * 100).round(),
            active: _active,
          ),
    );
    if (ok && mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final isDefault = widget.existing?.code == AppDatabase.defaultTaxCode;
    return AlertDialog(
      title: Text(widget.existing == null ? l10n.vatAdd : l10n.vatEdit),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              key: const Key('vat-code'),
              controller: _code,
              enabled: !isDefault,
              maxLength: 4,
              textCapitalization: TextCapitalization.characters,
              inputFormatters: [FilteringTextInputFormatter.allow(RegExp('[A-Za-z0-9]'))],
              decoration: InputDecoration(labelText: l10n.vatCode),
            ),
            TextField(
              key: const Key('vat-name'),
              controller: _name,
              maxLength: 60,
              decoration: InputDecoration(labelText: l10n.vatName),
            ),
            TextField(
              key: const Key('vat-rate'),
              controller: _rate,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
              decoration: InputDecoration(labelText: l10n.vatRate, suffixText: '%'),
            ),
            if (widget.existing != null && !isDefault)
              SwitchListTile(
                key: const Key('vat-active'),
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.vatInUse),
                value: _active,
                onChanged: (v) => setState(() => _active = v),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(l10n.commonCancel)),
        FilledButton(key: const Key('vat-save'), onPressed: _save, child: Text(l10n.commonSave)),
      ],
    );
  }
}
