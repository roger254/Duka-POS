import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../ui/common.dart';
import '../ui/labels.dart';
import 'inventory_service.dart';
import 'inventory_widgets.dart';
import 'product_editor.dart';

/// Product catalogue. Needs "Add and edit products".
class ProductsScreen extends ConsumerStatefulWidget {
  const ProductsScreen({super.key});

  @override
  ConsumerState<ProductsScreen> createState() => _ProductsScreenState();
}

class _ProductsScreenState extends ConsumerState<ProductsScreen> {
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  bool _showInactive = false;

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

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final filter = (search: _search.text, includeInactive: _showInactive, lowOnly: false);
    final products = ref.watch(productListProvider(filter));

    return Scaffold(
      appBar: AppBar(title: Text(l10n.tileProducts)),
      floatingActionButton: FloatingActionButton.extended(
        key: const Key('product-add'),
        onPressed: _open,
        icon: const Icon(Icons.add),
        label: Text(l10n.productNew),
      ),
      body: PageBody(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Row(
                children: [
                  Expanded(
                    child: ScanSearchField(
                      controller: _search,
                      focusNode: _searchFocus,
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  const SizedBox(width: 12),
                  FilterChip(
                    key: const Key('products-show-inactive'),
                    label: Text(l10n.productsShowInactive),
                    selected: _showInactive,
                    onSelected: (v) => setState(() => _showInactive = v),
                  ),
                ],
              ),
            ),
            Expanded(
              child: products.when(
                // Keep showing the old list while a new search runs (no flicker).
                skipLoadingOnReload: true,
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (e, _) => Center(child: Text(l10n.loadFailed('$e'))),
                data: (list) => list.isEmpty
                    ? EmptyState(
                        icon: _search.text.isEmpty ? Icons.inventory_2_outlined : Icons.search_off,
                        text: _search.text.isEmpty ? l10n.productsEmpty : l10n.productsNoMatch,
                      )
                    : ListPanel(
                        itemCount: list.length,
                        itemBuilder: (_, i) {
                          final v = list[i];
                          return ListTile(
                            key: Key('product-${v.product.id}'),
                            enabled: v.product.active,
                            leading: InitialsBadge(name: v.product.name, muted: !v.product.active),
                            title: Text(v.product.name),
                            subtitle: Text(
                              [
                                ?v.product.sku,
                                l10n.productTax(v.taxClass.code),
                                l10n.productInStock(stockText(v)),
                                if (!v.product.active) l10n.commonDeactivated,
                              ].join(' · '),
                            ),
                            trailing: Text(
                              l10n.productPricePerUnit(v.sellPrice.format(), v.product.unit),
                              style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                            ),
                            onTap: () => _open(existing: v),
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
