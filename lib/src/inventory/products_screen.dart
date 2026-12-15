import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../ui/common.dart';
import '../ui/labels.dart';
import '../ui/shell_scope.dart';
import 'inventory_service.dart';
import 'inventory_table.dart';
import 'inventory_widgets.dart';
import 'product_editor.dart';
import 'product_visuals.dart';

enum _Show { all, low, out }

/// Product catalogue. Needs "Add and edit products".
/// Summary pills on top (they filter), then a table on wide windows or a list on phones.
class ProductsScreen extends ConsumerStatefulWidget {
  const ProductsScreen({super.key});

  @override
  ConsumerState<ProductsScreen> createState() => _ProductsScreenState();
}

class _ProductsScreenState extends ConsumerState<ProductsScreen> {
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  bool _showInactive = false;
  String? _category;
  _Show _show = _Show.all;
  ProductSort _sort = ProductSort.name;

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  Future<void> _open({ProductView? existing}) async {
    await Navigator.of(context).push(MaterialPageRoute<int>(builder: (_) => ProductEditor(existing: existing)));
    _searchFocus.requestFocus();
  }

  void _toggle(_Show s) => setState(() => _show = _show == s ? _Show.all : s);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final filter = (search: _search.text, includeInactive: _showInactive, lowOnly: false);
    final products = ref.watch(productListProvider(filter));
    final inCategory = [
      for (final v in products.value ?? const <ProductView>[])
        if (_category == null || v.product.category == _category) v,
    ];
    final active = inCategory.where((v) => v.product.active);
    final lowCount = active.where((v) => v.isLow).length;
    final outCount = active.where(isOut).length;

    return Scaffold(
      appBar: DukaAppBar(title: l10n.tileProducts),
      floatingActionButton: FloatingActionButton.extended(
        key: const Key('product-add'),
        onPressed: _open,
        icon: const Icon(Icons.add),
        label: Text(l10n.productNew),
      ),
      body: PageBody(
        maxWidth: 1180,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Row(
                children: [
                  Expanded(
                    child: ScanSearchField(
                      controller: _search,
                      focusNode: _searchFocus,
                      onChanged: (_) => setState(() {}),
                    ),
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
                      key: const Key('products-all'),
                      icon: Icons.inventory_2_outlined,
                      label: l10n.invProductCount(inCategory.length),
                      colour: scheme.primary,
                      selected: _show == _Show.all,
                      onTap: () => setState(() => _show = _Show.all),
                    ),
                    StatPill(
                      key: const Key('products-low'),
                      icon: Icons.warning_amber_rounded,
                      label: l10n.stockLowStockCount(lowCount),
                      colour: const Color(0xFFF59E0B),
                      selected: _show == _Show.low,
                      onTap: () => _toggle(_Show.low),
                    ),
                    StatPill(
                      key: const Key('products-out'),
                      icon: Icons.remove_shopping_cart_outlined,
                      label: l10n.invOutCount(outCount),
                      colour: scheme.error,
                      selected: _show == _Show.out,
                      onTap: () => _toggle(_Show.out),
                    ),
                    StatPill(
                      key: const Key('products-show-inactive'),
                      icon: Icons.visibility_off_outlined,
                      label: l10n.productsShowInactive,
                      colour: scheme.outline,
                      selected: _showInactive,
                      onTap: () => setState(() => _showInactive = !_showInactive),
                    ),
                  ],
                ),
              ),
            ),
            CategoryChips(selected: _category, onChanged: (c) => setState(() => _category = c)),
            Expanded(
              child: products
                  .whenData(
                    (_) => sortProducts([
                      for (final v in inCategory)
                        if (switch (_show) {
                          _Show.all => true,
                          _Show.low => v.isLow,
                          _Show.out => isOut(v),
                        })
                          v,
                    ], _sort),
                  )
                  .when(
                    // Keep showing the old list while a new search runs (no flicker).
                    skipLoadingOnReload: true,
                    loading: () => const SkeletonList(),
                    error: (e, _) => Center(child: Text(l10n.loadFailed('$e'))),
                    data: (list) => list.isEmpty
                        ? EmptyState(
                            icon: _search.text.isEmpty ? Icons.inventory_2_outlined : Icons.search_off,
                            text: _search.text.isEmpty && _show == _Show.all && _category == null
                                ? l10n.productsEmpty
                                : l10n.productsNoMatch,
                          )
                        : LayoutBuilder(
                            builder: (context, box) =>
                                box.maxWidth >= kInventoryTableWidth ? _table(context, list) : _list(context, list),
                          ),
                  ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _table(BuildContext context, List<ProductView> list) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    return ListPanel(
      header: InventoryTableHeader(
        columns: [
          (l10n.colProduct, 5, false),
          (l10n.colCategory, 2, false),
          (l10n.colVat, 1, false),
          (l10n.colStock, 3, false),
          (l10n.colPrice, 2, true),
        ],
      ),
      itemCount: list.length,
      itemBuilder: (_, i) {
        final v = list[i];
        return InkWell(
          key: Key('product-${v.product.id}'),
          onTap: () => _open(existing: v),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                Expanded(
                  flex: 5,
                  child: ProductCell(
                    view: v,
                    detail: [?v.product.sku, if (!v.product.active) l10n.commonDeactivated].join(' · '),
                  ),
                ),
                Expanded(flex: 2, child: CategoryTag(v.product.category)),
                Expanded(
                  flex: 1,
                  child: Text(v.taxClass.code, style: TextStyle(color: scheme.onSurfaceVariant)),
                ),
                Expanded(flex: 3, child: StockCell(view: v)),
                Expanded(
                  flex: 2,
                  child: Text(
                    l10n.productPricePerUnit(v.sellPrice.format(), v.product.unit),
                    textAlign: TextAlign.right,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _list(BuildContext context, List<ProductView> list) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    return ListPanel(
      itemCount: list.length,
      itemBuilder: (_, i) {
        final v = list[i];
        final warn = isOut(v) || v.isLow;
        return ListTile(
          key: Key('product-${v.product.id}'),
          enabled: v.product.active,
          leading: ProductAvatar(view: v, muted: !v.product.active),
          title: Text(v.product.name),
          subtitle: Text(
            [
              ?v.product.category,
              l10n.productTax(v.taxClass.code),
              if (!v.product.active) l10n.commonDeactivated,
            ].join(' · '),
          ),
          trailing: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                l10n.productPricePerUnit(v.sellPrice.format(), v.product.unit),
                style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
              ),
              Text(
                l10n.productInStock(stockText(v)),
                style: TextStyle(fontSize: 12, color: warn ? scheme.error : scheme.onSurfaceVariant),
              ),
            ],
          ),
          onTap: () => _open(existing: v),
        );
      },
    );
  }
}
