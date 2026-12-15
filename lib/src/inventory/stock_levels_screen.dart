import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../auth/permission.dart';
import '../auth/session.dart';
import '../core/quantity.dart';
import '../ui/common.dart';
import '../ui/labels.dart';
import '../ui/shell_scope.dart';
import 'inventory_providers.dart';
import 'inventory_service.dart';
import 'inventory_widgets.dart';
import 'product_visuals.dart';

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
  String? _category;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final list = ref.watch(productListProvider((search: _search.text, includeInactive: false, lowOnly: _lowOnly)));
    final lowCount = ref.watch(productListProvider((search: '', includeInactive: false, lowOnly: true))).value?.length;
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: DukaAppBar(title: l10n.tileStockLevels),
      body: PageBody(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Row(
                children: [
                  Expanded(
                    child: ScanSearchField(controller: _search, onChanged: (_) => setState(() {})),
                  ),
                  const SizedBox(width: 12),
                  FilterChip(
                    key: const Key('stock-low-only'),
                    avatar: const Icon(Icons.warning_amber_rounded),
                    label: Text(lowCount == null ? l10n.stockLowStock : l10n.stockLowStockCount(lowCount)),
                    selected: _lowOnly,
                    onSelected: (v) => setState(() => _lowOnly = v),
                  ),
                ],
              ),
            ),
            CategoryChips(selected: _category, onChanged: (c) => setState(() => _category = c)),
            Expanded(
              child: list
                  .whenData(
                    (all) => [
                      for (final v in all)
                        if (_category == null || v.product.category == _category) v,
                    ],
                  )
                  .when(
                    skipLoadingOnReload: true,
                    loading: () => const SkeletonList(),
                    error: (e, _) => Center(child: Text(l10n.loadFailed('$e'))),
                    data: (items) => items.isEmpty
                        ? EmptyState(
                            icon: _lowOnly ? Icons.check_circle_outline : Icons.inventory_2_outlined,
                            text: _lowOnly ? l10n.stockNothingLow : l10n.stockNoProducts,
                          )
                        : ListPanel(
                            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                            itemCount: items.length,
                            itemBuilder: (_, i) {
                              final v = items[i];
                              final warn = v.onHand.isNegative || v.isLow;
                              return ListTile(
                                key: Key('stock-${v.product.id}'),
                                leading: v.isLow
                                    ? InitialsBadge(icon: Icons.warning_amber_rounded, color: scheme.error)
                                    : ProductAvatar(view: v),
                                title: Text(v.product.name),
                                subtitle: v.reorderLevel.isPositive
                                    ? Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(l10n.stockWarnAt('${v.reorderLevel.format()} ${v.product.unit}')),
                                          const SizedBox(height: 6),
                                          StockHealthBar(view: v),
                                        ],
                                      )
                                    : null,
                                trailing: Text(
                                  stockText(v),
                                  style: Theme.of(context).textTheme.titleMedium
                                      ?.copyWith(fontWeight: FontWeight.w600, color: warn ? scheme.error : null),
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
      ),
    );
  }
}

/// One product: stock now, every movement, and (with permission) "Adjust".
class StockDetailScreen extends ConsumerWidget {
  const StockDetailScreen({super.key, required this.productId});
  final int productId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final session = ref.watch(sessionProvider);
    final canAdjust = session?.can(Permission.adjustStock) ?? false;
    // Dates in the screen's language ("12 Dec" / "12 Des").
    final dateFormat = DateFormat('d MMM yyyy, HH:mm', Localizations.localeOf(context).toString());
    final v = ref.watch(productProvider(productId)).value;
    final history = ref.watch(stockHistoryProvider(productId)).value ?? const [];

    return Scaffold(
      appBar: AppBar(title: Text(v?.product.name ?? l10n.stockTitle)),
      floatingActionButton: canAdjust && v != null && v.product.active
          ? FloatingActionButton.extended(
              key: const Key('stock-adjust'),
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => AdjustStockDialog(product: v),
              ),
              icon: const Icon(Icons.tune),
              label: Text(l10n.stockAdjust),
            )
          : null,
      body: v == null
          ? const Center(child: CircularProgressIndicator())
          : PageBody(
              maxWidth: 760,
              child: Builder(
                builder: (context) {
                  final scheme = Theme.of(context).colorScheme;
                  final header = Card(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Row(
                        children: [
                          InitialsBadge(
                            icon: v.isLow ? Icons.warning_amber_rounded : Icons.inventory_2_outlined,
                            color: v.isLow ? scheme.error : null,
                          ),
                          const SizedBox(width: 16),
                          Expanded(child: Text(l10n.stockInStockNow, style: Theme.of(context).textTheme.titleMedium)),
                          Text(
                            stockText(v),
                            key: const Key('stock-on-hand'),
                            style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: v.onHand.isNegative || v.isLow ? scheme.error : null,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                  if (history.isEmpty) {
                    return Column(
                      children: [
                        Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0), child: header),
                        Expanded(
                          child: EmptyState(icon: Icons.history, text: l10n.stockNoMovements),
                        ),
                      ],
                    );
                  }
                  return ListPanel(
                    header: header,
                    itemCount: history.length,
                    itemBuilder: (context, i) {
                      final (e, who) = history[i];
                      final up = e.qtyDeltaMilli > 0;
                      return ListTile(
                        dense: true,
                        leading: InitialsBadge(
                          icon: up ? Icons.add_rounded : Icons.remove_rounded,
                          color: up ? Colors.green.shade600 : scheme.error,
                        ),
                        title: Text(
                          '${l10n.ledgerReason(e.reason)}  '
                          '${up ? '+' : ''}${Quantity.milli(e.qtyDeltaMilli).format()} '
                          '${v.product.unit}',
                        ),
                        // `?x` in a list = add x only if it isn't null (Dart 3.8+).
                        subtitle: Text(
                          [
                            dateFormat.format(e.createdAt.toLocal()),
                            ?who,
                            if (e.reference != null) l10n.stockRef(e.reference!),
                            ?e.note,
                          ].join(' · '),
                        ),
                      );
                    },
                  );
                },
              ),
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
    if (qty == null || !qty.isPositive) return showMessage(context, context.l10n.stockEnterQuantity);
    setState(() => _saving = true);
    final ok = await runGuarded(
      context,
      () => ref
          .read(inventoryServiceProvider)
          .adjust(ref.read(sessionProvider)!, widget.product.product.id, _remove ? -qty : qty, reason: _reason.text),
    );
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final unit = widget.product.product.unit;
    // Quick reasons are saved in the language of whoever taps them; the note is free text.
    final quickReasons = [
      l10n.reasonDamaged,
      l10n.reasonLost,
      l10n.reasonCount,
      l10n.reasonExpired,
      l10n.reasonShopUse,
    ];
    return AlertDialog(
      title: Text(l10n.stockAdjustTitle(widget.product.product.name)),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SegmentedButton<bool>(
              segments: [
                ButtonSegment(value: true, label: Text(l10n.commonRemove), icon: const Icon(Icons.remove)),
                ButtonSegment(value: false, label: Text(l10n.commonAdd), icon: const Icon(Icons.add)),
              ],
              selected: {_remove},
              onSelectionChanged: (s) => setState(() => _remove = s.first),
            ),
            NumberField(key: const Key('adjust-qty'), controller: _qty, label: l10n.stockQuantity, suffix: unit),
            TextField(
              key: const Key('adjust-reason'),
              controller: _reason,
              maxLength: 200,
              decoration: InputDecoration(labelText: l10n.stockReasonRequired),
            ),
            Wrap(
              spacing: 6,
              children: [
                for (final r in quickReasons)
                  ActionChip(label: Text(r), onPressed: () => setState(() => _reason.text = r)),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(l10n.commonCancel)),
        FilledButton(key: const Key('adjust-save'), onPressed: _saving ? null : _save, child: Text(l10n.commonSave)),
      ],
    );
  }
}
