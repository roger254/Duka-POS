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
import 'inventory_table.dart';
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

enum _Show { all, low, out, negative }

class _StockLevelsScreenState extends ConsumerState<StockLevelsScreen> {
  final _search = TextEditingController();
  late _Show _show = widget.lowOnly ? _Show.low : _Show.all;
  String? _category;
  ProductSort _sort = ProductSort.name;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _toggle(_Show s) => setState(() => _show = _show == s ? _Show.all : s);

  void _openDetail(ProductView v) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => StockDetailScreen(productId: v.product.id)));

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final list = ref.watch(productListProvider((search: _search.text, includeInactive: false, lowOnly: false)));
    final scheme = Theme.of(context).colorScheme;
    final inCategory = [
      for (final v in list.value ?? const <ProductView>[])
        if (_category == null || v.product.category == _category) v,
    ];
    final lowCount = inCategory.where((v) => v.isLow).length;
    final outCount = inCategory.where(isOut).length;
    final negativeCount = inCategory.where((v) => v.isNegative).length;

    return Scaffold(
      appBar: DukaAppBar(title: l10n.tileStockLevels),
      body: PageBody(
        maxWidth: 1180,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Row(
                children: [
                  Expanded(
                    child: ScanSearchField(controller: _search, onChanged: (_) => setState(() {})),
                  ),
                  const SizedBox(width: 8),
                  SortButton(value: _sort, onChanged: (s) => setState(() => _sort = s)),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    StatPill(
                      key: const Key('stock-all'),
                      icon: Icons.inventory_2_outlined,
                      label: l10n.invProductCount(inCategory.length),
                      colour: scheme.primary,
                      selected: _show == _Show.all,
                      onTap: () => setState(() => _show = _Show.all),
                    ),
                    StatPill(
                      key: const Key('stock-low-only'),
                      icon: Icons.warning_amber_rounded,
                      label: l10n.stockLowStockCount(lowCount),
                      colour: const Color(0xFFF59E0B),
                      selected: _show == _Show.low,
                      onTap: () => _toggle(_Show.low),
                    ),
                    StatPill(
                      key: const Key('stock-out-only'),
                      icon: Icons.remove_shopping_cart_outlined,
                      label: l10n.invOutCount(outCount),
                      colour: scheme.error,
                      selected: _show == _Show.out,
                      onTap: () => _toggle(_Show.out),
                    ),
                    // Only when it happens (linked devices selling the last one before syncing).
                    if (negativeCount > 0 || _show == _Show.negative)
                      StatPill(
                        key: const Key('stock-negative-only'),
                        icon: Icons.report_problem_outlined,
                        label: l10n.stockNegativeCount(negativeCount),
                        colour: scheme.error,
                        selected: _show == _Show.negative,
                        onTap: () => _toggle(_Show.negative),
                      ),
                  ],
                ),
              ),
            ),
            CategoryChips(selected: _category, onChanged: (c) => setState(() => _category = c)),
            Expanded(
              child: list
                  .whenData(
                    (_) => sortProducts([
                      for (final v in inCategory)
                        if (switch (_show) {
                          _Show.all => true,
                          _Show.low => v.isLow,
                          _Show.out => isOut(v),
                          _Show.negative => v.isNegative,
                        })
                          v,
                    ], _sort),
                  )
                  .when(
                    skipLoadingOnReload: true,
                    loading: () => const SkeletonList(),
                    error: (e, _) => Center(child: Text(l10n.loadFailed('$e'))),
                    data: (items) => items.isEmpty
                        ? EmptyState(
                            icon: _show == _Show.all ? Icons.inventory_2_outlined : Icons.check_circle_outline,
                            text: _show == _Show.all ? l10n.stockNoProducts : l10n.stockNothingLow,
                          )
                        : LayoutBuilder(
                            builder: (context, box) =>
                                box.maxWidth >= kInventoryTableWidth ? _table(context, items) : _list(context, items),
                          ),
                  ),
            ),
          ],
        ),
      ),
    );
  }

  String _warnAt(ProductView v) => v.reorderLevel.isPositive ? '${v.reorderLevel.format()} ${v.product.unit}' : '—';

  Widget _table(BuildContext context, List<ProductView> items) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    return ListPanel(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      header: InventoryTableHeader(
        columns: [
          (l10n.colProduct, 5, false),
          (l10n.colCategory, 2, false),
          (l10n.colWarnAt, 2, false),
          (l10n.colStock, 3, false),
          ('', 1, true),
        ],
      ),
      itemCount: items.length,
      itemBuilder: (_, i) {
        final v = items[i];
        return InkWell(
          key: Key('stock-${v.product.id}'),
          onTap: () => _openDetail(v),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                Expanded(
                  flex: 5,
                  child: ProductCell(view: v, detail: v.product.sku),
                ),
                Expanded(flex: 2, child: CategoryTag(v.product.category)),
                Expanded(
                  flex: 2,
                  child: Text(_warnAt(v), style: TextStyle(color: scheme.onSurfaceVariant)),
                ),
                Expanded(flex: 3, child: StockCell(view: v)),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: v.isNegative
                        ? StatusChip(text: l10n.stockNegative, color: scheme.error)
                        : isOut(v)
                        ? StatusChip(text: l10n.invOut, color: scheme.error)
                        : v.isLow
                        ? StatusChip(text: l10n.stockLowStock, color: const Color(0xFFB45309))
                        : Icon(Icons.chevron_right, color: scheme.outline),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _list(BuildContext context, List<ProductView> items) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    return ListPanel(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      itemCount: items.length,
      itemBuilder: (_, i) {
        final v = items[i];
        final warn = isOut(v) || v.isLow;
        return ListTile(
          key: Key('stock-${v.product.id}'),
          leading: ProductAvatar(view: v),
          title: Text(v.product.name),
          subtitle: v.reorderLevel.isPositive
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(l10n.stockWarnAt(_warnAt(v))),
                    const SizedBox(height: 6),
                    StockHealthBar(view: v),
                  ],
                )
              : null,
          trailing: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                stockText(v),
                style: Theme.of(context).textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.w600, color: warn ? scheme.error : null),
              ),
              if (warn)
                Text(
                  v.isNegative
                      ? l10n.stockNegative
                      : isOut(v)
                      ? l10n.invOut
                      : l10n.stockLowStock,
                  style: TextStyle(fontSize: 12, color: scheme.error),
                ),
            ],
          ),
          onTap: () => _openDetail(v),
        );
      },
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
                  Widget header = Card(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Row(
                        children: [
                          InitialsBadge(
                            icon: v.needsAttention ? Icons.warning_amber_rounded : Icons.inventory_2_outlined,
                            color: v.needsAttention ? scheme.error : null,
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
                  if (v.isNegative) {
                    header = Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        header,
                        Padding(
                          padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
                          child: Text(
                            l10n.stockNegativeHint,
                            key: const Key('stock-negative-hint'),
                            style: TextStyle(color: scheme.error),
                          ),
                        ),
                      ],
                    );
                  }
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
