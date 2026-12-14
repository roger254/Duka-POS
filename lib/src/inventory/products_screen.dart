import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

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
    final filter = (search: _search.text, includeInactive: _showInactive, lowOnly: false);
    final products = ref.watch(productListProvider(filter));

    return Scaffold(
      appBar: AppBar(title: const Text('Products')),
      floatingActionButton: FloatingActionButton.extended(
        key: const Key('product-add'),
        onPressed: _open,
        icon: const Icon(Icons.add),
        label: const Text('New product'),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
            child: ScanSearchField(
              controller: _search,
              focusNode: _searchFocus,
              onChanged: (_) => setState(() {}),
            ),
          ),
          SwitchListTile(
            key: const Key('products-show-inactive'),
            dense: true,
            title: const Text('Show deactivated products'),
            value: _showInactive,
            onChanged: (v) => setState(() => _showInactive = v),
          ),
          Expanded(
            child: products.when(
              // Keep showing the old list while a new search runs (no flicker).
              skipLoadingOnReload: true,
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => Center(child: Text('Could not load products: $e')),
              data: (list) => list.isEmpty
                  ? Center(
                      child: Text(
                        _search.text.isEmpty ? 'No products yet. Tap "New product" to add one.' : 'No product matches.',
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.only(bottom: 88),
                      itemCount: list.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (_, i) {
                        final v = list[i];
                        return ListTile(
                          key: Key('product-${v.product.id}'),
                          enabled: v.product.active,
                          title: Text(v.product.name),
                          subtitle: Text(
                            [
                              if (v.product.sku != null) v.product.sku!,
                              'Tax ${v.taxClass.code}',
                              '${stockText(v)} in stock',
                              if (!v.product.active) 'Deactivated',
                            ].join(' · '),
                          ),
                          trailing: Text(
                            '${v.sellPrice.format()} / ${v.product.unit}',
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                          onTap: () => _open(existing: v),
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
