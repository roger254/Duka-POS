import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../auth/permission.dart';
import '../auth/session.dart';
import '../core/quantity.dart';
import '../data/database.dart';
import '../ui/common.dart';
import 'inventory_providers.dart';
import 'inventory_service.dart';
import 'inventory_widgets.dart';

/// How much of everything is in the shop, with a "low stock" filter.
/// Needs "View stock levels".
class StockLevelsScreen extends ConsumerStatefulWidget {
  const StockLevelsScreen({super.key, this.lowOnly = false});
  final bool lowOnly;

  @override
  ConsumerState<StockLevelsScreen> createState() => _StockLevelsScreenState();
}

class _StockLevelsScreenState extends ConsumerState<StockLevelsScreen> {
  final _search = TextEditingController();
  late bool _lowOnly = widget.lowOnly;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final list = ref.watch(productListProvider((search: _search.text, includeInactive: false, lowOnly: _lowOnly)));
    final lowCount = ref
        .watch(productListProvider((search: '', includeInactive: false, lowOnly: true)))
        .value
        ?.length;
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('Stock levels')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: ScanSearchField(controller: _search, onChanged: (_) => setState(() {})),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                FilterChip(
                  key: const Key('stock-low-only'),
                  avatar: const Icon(Icons.warning_amber_rounded),
                  label: Text('Low stock${lowCount == null ? '' : ' ($lowCount)'}'),
                  selected: _lowOnly,
                  onSelected: (v) => setState(() => _lowOnly = v),
                ),
              ],
            ),
          ),
          Expanded(
            child: list.when(
              skipLoadingOnReload: true,
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => Center(child: Text('Could not load stock: $e')),
              data: (items) => items.isEmpty
                  ? Center(child: Text(_lowOnly ? 'Nothing is low on stock.' : 'No products found.'))
                  : ListView.separated(
                      itemCount: items.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (_, i) {
                        final v = items[i];
                        return ListTile(
                          key: Key('stock-${v.product.id}'),
                          leading: v.isLow ? Icon(Icons.warning_amber_rounded, color: scheme.error) : null,
                          title: Text(v.product.name),
                          subtitle: v.reorderLevel.isPositive
                              ? Text('Warn at ${v.reorderLevel.format()} ${v.product.unit}')
                              : null,
                          trailing: Text(
                            stockText(v),
                            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                              color: v.onHand.isNegative || v.isLow ? scheme.error : null,
                            ),
                          ),
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(builder: (_) => StockDetailScreen(productId: v.product.id)),
                          ),
                        );
                      },
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

/// One product: stock now, every movement, and (with permission) "Adjust".
class StockDetailScreen extends ConsumerWidget {
  const StockDetailScreen({super.key, required this.productId});
  final int productId;

  static String reasonLabel(LedgerReason r) => switch (r) {
    LedgerReason.stockIn => 'Received',
    LedgerReason.sale => 'Sold',
    LedgerReason.saleCancelled => 'Sale cancelled',
    LedgerReason.adjustment => 'Adjusted',
    LedgerReason.returnIn => 'Customer return',
    LedgerReason.stocktake => 'Stock count',
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(sessionProvider);
    final canAdjust = session?.can(Permission.adjustStock) ?? false;
    final dateFormat = DateFormat('d MMM yyyy, HH:mm');
    final v = ref.watch(productProvider(productId)).value;
    final history = ref.watch(stockHistoryProvider(productId)).value ?? const [];

    return Scaffold(
          appBar: AppBar(title: Text(v?.product.name ?? 'Stock')),
          floatingActionButton: canAdjust && v != null && v.product.active
              ? FloatingActionButton.extended(
                  key: const Key('stock-adjust'),
                  onPressed: () => showDialog<void>(context: context, builder: (_) => AdjustStockDialog(product: v)),
                  icon: const Icon(Icons.tune),
                  label: const Text('Adjust'),
                )
              : null,
          body: v == null
              ? const Center(child: CircularProgressIndicator())
              : Column(
                  children: [
                    ListTile(
                      title: const Text('In stock now'),
                      trailing: Text(stockText(v), key: const Key('stock-on-hand'), style: Theme.of(context).textTheme.headlineSmall),
                    ),
                    const Divider(),
                    Expanded(
                      child: history.isEmpty
                          ? const Center(child: Text('No stock movements yet.'))
                          : ListView(
                              padding: const EdgeInsets.only(bottom: 88),
                              children: [
                                for (final (e, who) in history)
                                  ListTile(
                                    dense: true,
                                    title: Text(
                                      '${reasonLabel(e.reason)}  '
                                      '${e.qtyDeltaMilli > 0 ? '+' : ''}${Quantity.milli(e.qtyDeltaMilli).format()} '
                                      '${v.product.unit}',
                                    ),
                                    // `?x` in a list = add x only if it isn't null (Dart 3.8+).
                                    subtitle: Text(
                                      [
                                        dateFormat.format(e.createdAt.toLocal()),
                                        ?who,
                                        if (e.reference != null) 'Ref ${e.reference}',
                                        ?e.note,
                                      ].join(' · '),
                                    ),
                                  ),
                              ],
                            ),
                    ),
                  ],
                ),
    );
  }
}

/// Add or remove stock with a reason (damage, loss, miscount...).
class AdjustStockDialog extends ConsumerStatefulWidget {
  const AdjustStockDialog({super.key, required this.product});
  final ProductView product;

  @override
  ConsumerState<AdjustStockDialog> createState() => _AdjustStockDialogState();
}

class _AdjustStockDialogState extends ConsumerState<AdjustStockDialog> {
  static const _quickReasons = ['Damaged', 'Lost or stolen', 'Count correction', 'Expired', 'Used in the shop'];

  final _qty = TextEditingController();
  final _reason = TextEditingController();
  bool _remove = true;
  bool _saving = false;

  @override
  void dispose() {
    _qty.dispose();
    _reason.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final qty = Quantity.tryParse(_qty.text);
    if (qty == null || !qty.isPositive) return showMessage(context, 'Enter a quantity.');
    setState(() => _saving = true);
    final ok = await runGuarded(
      context,
      () => ref.read(inventoryServiceProvider).adjust(
        ref.read(sessionProvider)!,
        widget.product.product.id,
        _remove ? -qty : qty,
        reason: _reason.text,
      ),
    );
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final unit = widget.product.product.unit;
    return AlertDialog(
      title: Text('Adjust ${widget.product.product.name}'),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: true, label: Text('Remove'), icon: Icon(Icons.remove)),
                ButtonSegment(value: false, label: Text('Add'), icon: Icon(Icons.add)),
              ],
              selected: {_remove},
              onSelectionChanged: (s) => setState(() => _remove = s.first),
            ),
            NumberField(key: const Key('adjust-qty'), controller: _qty, label: 'Quantity', suffix: unit),
            TextField(
              key: const Key('adjust-reason'),
              controller: _reason,
              maxLength: 200,
              decoration: const InputDecoration(labelText: 'Reason (required)'),
            ),
            Wrap(
              spacing: 6,
              children: [
                for (final r in _quickReasons)
                  ActionChip(label: Text(r), onPressed: () => setState(() => _reason.text = r)),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(key: const Key('adjust-save'), onPressed: _saving ? null : _save, child: const Text('Save')),
      ],
    );
  }
}
