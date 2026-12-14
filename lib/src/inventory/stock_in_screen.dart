import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/permission.dart';
import '../auth/session.dart';
import '../core/money.dart';
import '../core/quantity.dart';
import '../ui/common.dart';
import 'inventory_providers.dart';
import 'inventory_service.dart';
import 'inventory_widgets.dart';
import 'product_editor.dart';

/// Receive a delivery: scan/search -> quantity (+ cost) -> Add. Repeat per item.
/// Needs "Receive stock".
class StockInScreen extends ConsumerStatefulWidget {
  const StockInScreen({super.key});

  @override
  ConsumerState<StockInScreen> createState() => _StockInScreenState();
}

class _StockInScreenState extends ConsumerState<StockInScreen> {
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _qty = TextEditingController();
  final _cost = TextEditingController();
  final _reference = TextEditingController();

  ProductView? _selected;
  bool _saving = false;

  /// What was received while this screen was open, newest first.
  final List<String> _received = [];

  @override
  void dispose() {
    for (final c in [_search, _qty, _cost, _reference]) {
      c.dispose();
    }
    _searchFocus.dispose();
    super.dispose();
  }

  void _select(ProductView v) {
    setState(() {
      _selected = v;
      _qty.clear();
      _cost.text = v.costPrice?.formatAmount() ?? '';
    });
  }

  void _clearSelection() {
    setState(() {
      _selected = null;
      _search.clear();
    });
    _searchFocus.requestFocus();
  }

  /// Enter / scanner: exact barcode first, then a single search result,
  /// otherwise offer to create a new product.
  Future<void> _onSubmitted(String text) async {
    final code = text.trim();
    if (code.isEmpty) return;
    final inv = ref.read(inventoryServiceProvider);
    final byBarcode = await inv.findByBarcode(code);
    if (!mounted) return;
    if (byBarcode != null && byBarcode.product.active) return _select(byBarcode);

    final matches = await inv.watchProducts(search: code).first;
    if (!mounted) return;
    if (matches.length == 1) return _select(matches.single);
    if (matches.isEmpty) await _offerCreate(code);
  }

  Future<void> _offerCreate(String text) async {
    final session = ref.read(sessionProvider)!;
    if (!session.can(Permission.manageProducts)) {
      showMessage(context, 'No product found for "$text". Ask someone who can add products.');
      return;
    }
    // No spaces = probably a scanned barcode; otherwise treat it as a name.
    final looksLikeBarcode = !text.contains(' ');
    final create = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Product not found'),
        content: Text('No product has ${looksLikeBarcode ? 'barcode' : 'the name'} "$text". Create a new product?'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
          FilledButton(
            key: const Key('create-from-scan'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Create product'),
          ),
        ],
      ),
    );
    if (create != true || !mounted) return;
    final id = await Navigator.of(context).push(
      MaterialPageRoute<int>(
        builder: (_) => ProductEditor(
          initialBarcode: looksLikeBarcode ? text : null,
          initialName: looksLikeBarcode ? null : text,
        ),
      ),
    );
    if (id == null || !mounted) return;
    final created = await ref.read(inventoryServiceProvider).getProduct(id);
    if (created != null && mounted) _select(created);
  }

  /// 8+ digits with no decimal point is a barcode (EAN-8, EAN-13, UPC...), not a quantity.
  static final _looksScanned = RegExp(r'^\d{8,}$');

  Future<void> _receive() async {
    final v = _selected;
    if (v == null) return;
    // The cursor sits in the quantity box after picking a product. If the next item
    // is scanned straight away, the scanner types its barcode HERE. Treat that as
    // "switch to the scanned product" instead of receiving 6 trillion units.
    final typed = _qty.text.trim();
    if (_looksScanned.hasMatch(typed)) {
      _qty.clear();
      await _onSubmitted(typed);
      return;
    }
    final qty = Quantity.tryParse(_qty.text);
    if (qty == null || !qty.isPositive) return showMessage(context, 'Enter how many came in.');
    Money? cost;
    if (_cost.text.trim().isNotEmpty) {
      cost = Money.tryParse(_cost.text);
      if (cost == null) return showMessage(context, 'The buying price is not a valid amount.');
    }
    setState(() => _saving = true);
    final inv = ref.read(inventoryServiceProvider);
    final ok = await runGuarded(
      context,
      () => inv.stockIn(ref.read(sessionProvider)!, v.product.id, qty, unitCost: cost, reference: _reference.text),
    );
    if (!mounted) return;
    setState(() => _saving = false);
    if (!ok) return;
    final now = await inv.getProduct(v.product.id);
    if (!mounted) return;
    final line = '+${qty.format()} ${v.product.unit}  ${v.product.name}  (now ${now == null ? '?' : stockText(now)})';
    setState(() => _received.insert(0, line));
    showMessage(context, 'Added. ${v.product.name} now ${now == null ? '' : stockText(now)}.');
    // Keep the delivery note number: one delivery usually has many items.
    _clearSelection();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Receive stock')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: FormWidth(
          maxWidth: 640,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const Key('stockin-reference'),
                controller: _reference,
                maxLength: 80,
                decoration: const InputDecoration(
                  labelText: 'Delivery note / invoice number (optional)',
                  prefixIcon: Icon(Icons.receipt_long_outlined),
                ),
              ),
              const SizedBox(height: 8),
              if (_selected == null) ..._pickProduct(context) else _quantityCard(context, _selected!),
              if (_received.isNotEmpty) ...[
                const SizedBox(height: 24),
                Text('Received now', style: Theme.of(context).textTheme.titleSmall),
                for (final line in _received)
                  ListTile(dense: true, leading: const Icon(Icons.check_circle_outline), title: Text(line)),
              ],
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _pickProduct(BuildContext context) {
    final text = _search.text.trim();
    return [
      ScanSearchField(
        controller: _search,
        focusNode: _searchFocus,
        onChanged: (_) => setState(() {}),
        onSubmitted: _onSubmitted,
      ),
      if (text.isNotEmpty)
        ref.watch(productListProvider((search: text, includeInactive: false, lowOnly: false))).when(
          skipLoadingOnReload: true,
          loading: () => const LinearProgressIndicator(),
          error: (e, _) => Text('Search failed: $e'),
          data: (list) => Column(
            children: [
              for (final v in list.take(20))
                ListTile(
                  key: Key('stockin-pick-${v.product.id}'),
                  title: Text(v.product.name),
                  subtitle: Text('${stockText(v)} in stock'),
                  onTap: () => _select(v),
                ),
              if (list.isEmpty)
                ListTile(
                  leading: const Icon(Icons.search_off),
                  title: Text('Nothing matches "$text".'),
                  subtitle: const Text('Press Enter to create a new product.'),
                ),
            ],
          ),
        ),
    ];
  }

  Widget _quantityCard(BuildContext context, ProductView v) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(child: Text(v.product.name, style: Theme.of(context).textTheme.titleMedium)),
                IconButton(
                  key: const Key('stockin-change'),
                  tooltip: 'Choose another product',
                  icon: const Icon(Icons.close),
                  onPressed: _clearSelection,
                ),
              ],
            ),
            Text('In stock now: ${stockText(v)}'),
            const SizedBox(height: 8),
            // Autofocus so the next keystrokes after a scan go straight into the quantity.
            TextField(
              key: const Key('stockin-qty'),
              controller: _qty,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(labelText: 'Quantity received', suffixText: v.product.unit),
              onSubmitted: (_) => _receive(),
            ),
            NumberField(
              key: const Key('stockin-cost'),
              controller: _cost,
              label: 'Buying price per ${v.product.unit} (optional)',
              prefix: 'KES ',
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              key: const Key('stockin-save'),
              onPressed: _saving ? null : _receive,
              icon: const Icon(Icons.add_box_outlined),
              label: const Text('Add to stock'),
            ),
          ],
        ),
      ),
    );
  }
}
