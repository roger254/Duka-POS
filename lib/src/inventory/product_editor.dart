import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/session.dart';
import '../core/money.dart';
import '../core/quantity.dart';
import '../core/tax.dart';
import '../data/database.dart';
import '../ui/common.dart';
import 'camera_scan.dart';
import 'inventory_providers.dart';
import 'inventory_service.dart';
import 'inventory_widgets.dart';

/// Add a product ([existing] == null) or edit one. Pops with the product id when saved.
class ProductEditor extends ConsumerStatefulWidget {
  const ProductEditor({super.key, this.existing, this.initialBarcode, this.initialName});
  final ProductView? existing;

  /// Pre-filled when "receive stock" scanned a code nobody has yet.
  final String? initialBarcode;
  final String? initialName;

  @override
  ConsumerState<ProductEditor> createState() => _ProductEditorState();
}

class _ProductEditorState extends ConsumerState<ProductEditor> {
  final _name = TextEditingController();
  final _sku = TextEditingController();
  final _price = TextEditingController();
  final _cost = TextEditingController();
  final _reorder = TextEditingController();
  final _barcode = TextEditingController();
  final _barcodeFocus = FocusNode();

  int? _taxClassId;
  String _unit = 'pc';
  final List<String> _barcodes = [];
  bool _active = true;
  bool _saving = false;

  bool get _isNew => widget.existing == null;

  @override
  void initState() {
    super.initState();
    final v = widget.existing;
    if (v != null) {
      _name.text = v.product.name;
      _sku.text = v.product.sku ?? '';
      _price.text = v.sellPrice.formatAmount();
      _cost.text = v.costPrice?.formatAmount() ?? '';
      _reorder.text = v.reorderLevel.isZero ? '' : v.reorderLevel.format();
      _taxClassId = v.product.taxClassId;
      _unit = v.product.unit;
      _barcodes.addAll(v.barcodes);
      _active = v.product.active;
    } else {
      _name.text = widget.initialName ?? '';
      if (widget.initialBarcode != null) _barcodes.add(widget.initialBarcode!);
    }
  }

  @override
  void dispose() {
    for (final c in [_name, _sku, _price, _cost, _reorder, _barcode]) {
      c.dispose();
    }
    _barcodeFocus.dispose();
    super.dispose();
  }

  void _addBarcode(String raw) {
    final code = raw.trim();
    _barcode.clear();
    _barcodeFocus.requestFocus(); // ready for the next scan
    if (code.isEmpty || _barcodes.contains(code)) return;
    setState(() => _barcodes.add(code));
  }

  Future<void> _save(List<TaxClass> taxClasses) async {
    final price = Money.tryParse(_price.text);
    if (price == null) return showMessage(context, 'Enter the selling price, e.g. 120 or 99.50');
    Money? cost;
    if (_cost.text.trim().isNotEmpty) {
      cost = Money.tryParse(_cost.text);
      if (cost == null) return showMessage(context, 'The buying price is not a valid amount.');
    }
    var reorder = Quantity.zero;
    if (_reorder.text.trim().isNotEmpty) {
      final q = Quantity.tryParse(_reorder.text);
      if (q == null) return showMessage(context, 'The low-stock level is not a valid number.');
      reorder = q;
    }
    // A code typed but not yet added with Enter still counts.
    if (_barcode.text.trim().isNotEmpty) _addBarcode(_barcode.text);

    final input = ProductInput(
      name: _name.text,
      sku: _sku.text,
      taxClassId: _taxClassId ?? _defaultTax(taxClasses).id,
      sellPrice: price,
      costPrice: cost,
      unit: _unit,
      reorderLevel: reorder,
      barcodes: List.of(_barcodes),
      active: _active,
    );

    setState(() => _saving = true);
    final service = ref.read(inventoryServiceProvider);
    final session = ref.read(sessionProvider)!;
    int? id;
    final ok = await runGuarded(context, () async {
      final existing = widget.existing;
      if (existing == null) {
        id = await service.createProduct(session, input);
      } else {
        await service.updateProduct(session, existing.product.id, input);
        id = existing.product.id;
      }
    });
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) Navigator.of(context).pop(id);
  }

  static TaxClass _defaultTax(List<TaxClass> all) =>
      all.firstWhere((t) => t.code == AppDatabase.defaultTaxCode, orElse: () => all.first);

  @override
  Widget build(BuildContext context) {
    final taxes = ref.watch(taxClassesProvider);
    return Scaffold(
      appBar: AppBar(title: Text(_isNew ? 'New product' : 'Edit product')),
      body: taxes.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Could not load tax classes: $e')),
        data: (list) => _form(context, list),
      ),
    );
  }

  Widget _form(BuildContext context, List<TaxClass> taxClasses) {
    final tax = taxClasses.where((t) => t.id == _taxClassId).firstOrNull ?? _defaultTax(taxClasses);
    final price = Money.tryParse(_price.text);
    final vatHint = price == null || tax.rateBp == 0
        ? 'Price the customer pays, VAT included'
        : 'Includes VAT ${vatInInclusive(price, tax.rateBp).format()}';
    final units = {...kUnits, _unit}.toList(); // keep an old custom unit selectable

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: FormWidth(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: const Key('product-name'),
              controller: _name,
              autofocus: _isNew && widget.initialName == null,
              maxLength: 120,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'Product name', hintText: 'e.g. Cable 2.5mm red'),
            ),
            NumberField(
              key: const Key('product-price'),
              controller: _price,
              label: 'Selling price',
              prefix: 'KES ',
              helper: vatHint,
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: DropdownButtonFormField<int>(
                    key: const Key('product-tax'),
                    initialValue: tax.id,
                    decoration: const InputDecoration(labelText: 'Tax class'),
                    items: [
                      for (final t in taxClasses)
                        DropdownMenuItem(value: t.id, child: Text('${t.code} - ${t.name}')),
                    ],
                    onChanged: (v) => setState(() => _taxClassId = v),
                  ),
                ),
                const SizedBox(width: 16),
                SizedBox(
                  width: 120,
                  child: DropdownButtonFormField<String>(
                    key: const Key('product-unit'),
                    initialValue: _unit,
                    decoration: const InputDecoration(labelText: 'Sold per'),
                    items: [for (final u in units) DropdownMenuItem(value: u, child: Text(u))],
                    onChanged: (v) => setState(() => _unit = v ?? 'pc'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            NumberField(
              key: const Key('product-cost'),
              controller: _cost,
              label: 'Buying price (optional)',
              prefix: 'KES ',
              helper: 'Used later for profit reports',
            ),
            NumberField(
              key: const Key('product-reorder'),
              controller: _reorder,
              label: 'Warn when stock falls to (optional)',
              suffix: _unit,
              helper: 'Shows the product in "Low stock". Leave empty for no warning.',
            ),
            TextField(
              key: const Key('product-sku'),
              controller: _sku,
              maxLength: 40,
              decoration: const InputDecoration(labelText: 'Shop code / SKU (optional)'),
            ),
            const SizedBox(height: 8),
            Text('Barcodes', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final c in _barcodes)
                  InputChip(
                    key: Key('barcode-$c'),
                    label: Text(c),
                    onDeleted: () => setState(() => _barcodes.remove(c)),
                  ),
              ],
            ),
            TextField(
              key: const Key('product-barcode'),
              controller: _barcode,
              focusNode: _barcodeFocus,
              decoration: InputDecoration(
                labelText: 'Scan or type a barcode, then Enter',
                prefixIcon: cameraScanSupported
                    ? IconButton(
                        tooltip: 'Scan with camera',
                        icon: const Icon(Icons.photo_camera_outlined),
                        onPressed: () async {
                          final code = await scanWithCamera(context);
                          if (code != null) _addBarcode(code);
                        },
                      )
                    : const Icon(Icons.qr_code),
                suffixIcon: IconButton(
                  tooltip: 'Add barcode',
                  icon: const Icon(Icons.add),
                  onPressed: () => _addBarcode(_barcode.text),
                ),
              ),
              onSubmitted: _addBarcode,
            ),
            if (!_isNew)
              SwitchListTile(
                key: const Key('product-active'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Active'),
                subtitle: const Text('Deactivated products are hidden from sales and lists, but their history stays.'),
                value: _active,
                onChanged: (v) => setState(() => _active = v),
              ),
            const SizedBox(height: 24),
            FilledButton(
              key: const Key('product-save'),
              onPressed: _saving ? null : () => _save(taxClasses),
              child: Text(_isNew ? 'Add product' : 'Save'),
            ),
          ],
        ),
      ),
    );
  }
}
