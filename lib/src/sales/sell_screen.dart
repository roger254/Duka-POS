import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/session.dart';
import '../core/errors.dart';
import '../core/money.dart';
import '../core/quantity.dart';
import '../hub/hub_client.dart';
import '../hub/hub_config.dart';
import '../inventory/inventory_providers.dart';
import '../inventory/inventory_service.dart';
import '../inventory/inventory_widgets.dart';
import '../inventory/product_visuals.dart';
import '../licence/licence_widgets.dart';
import '../shifts/shift_gate.dart';
import '../ui/common.dart';
import '../ui/labels.dart';
import '../ui/shell_scope.dart';
import 'receipt_actions.dart';
import 'sales_providers.dart';
import 'sales_service.dart';

/// 8+ digits with no decimal point is a barcode (EAN-8, EAN-13, UPC...), not a
/// quantity or an amount. Shared by the quantity and cash boxes.
final looksScanned = RegExp(r'^\d{8,}$');

/// The till: scan or search -> items pile up in the cart -> Cash -> done.
///
/// The search box keeps the keyboard focus, so a USB scanner (which "types" the
/// barcode and presses Enter) adds items without anyone touching the screen.
class SellScreen extends ConsumerStatefulWidget {
  const SellScreen({super.key});

  @override
  ConsumerState<SellScreen> createState() => _SellScreenState();
}

class _SellScreenState extends ConsumerState<SellScreen> {
  final _search = TextEditingController();
  final _searchFocus = FocusNode();

  /// A category chip picked: list that category's products (cleared after adding one).
  String? _category;

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _backToScanning() {
    _search.clear();
    setState(() => _category = null);
    _searchFocus.requestFocus();
  }

  void _add(ProductView v) {
    ref.read(cartProvider.notifier).add(v);
    _backToScanning();
  }

  /// Enter / scanner: exact barcode first, then a single search match.
  Future<void> _onSubmitted(String text) async {
    final code = text.trim();
    if (code.isEmpty) return;
    final inv = ref.read(inventoryServiceProvider);
    final byBarcode = await inv.findByBarcode(code);
    if (!mounted) return;
    if (byBarcode != null && byBarcode.product.active) return _add(byBarcode);

    final matches = await inv.watchProducts(search: code).first;
    if (!mounted) return;
    if (matches.length == 1) return _add(matches.single);
    if (matches.isEmpty) {
      showMessage(context, context.l10n.sellNotFound(code));
      _backToScanning();
    }
    // Several matches: leave the list on screen to tap one.
  }

  Future<void> _editQuantity(CartLine line) async {
    final result = await showDialog<Quantity>(
      context: context,
      builder: (_) => _QuantityDialog(line: line),
    );
    if (result != null) ref.read(cartProvider.notifier).setQuantity(line.productId, result);
    _searchFocus.requestFocus();
  }

  Future<void> _clear() async {
    final l10n = context.l10n;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        content: Text(l10n.sellClearConfirm),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(l10n.commonCancel)),
          FilledButton(
            key: const Key('sell-clear-confirm'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(l10n.sellClear),
          ),
        ],
      ),
    );
    if (ok == true) ref.read(cartProvider.notifier).clear();
    _searchFocus.requestFocus();
  }

  Future<void> _payCash() async {
    final cart = ref.read(cartProvider);
    if (cart.isEmpty) return;
    final done = await showDialog<CashSaleDone>(
      context: context,
      builder: (_) => CashPaymentDialog(cart: cart),
    );
    if (!mounted) return;
    if (done != null) {
      ref.read(cartProvider.notifier).clear();
      await showDialog<void>(
        context: context,
        builder: (_) => SaleDoneDialog(saleId: done.saleId, change: done.change),
      );
      if (!mounted) return;
    }
    _backToScanning();
  }

  Future<void> _payMpesa() async {
    final l10n = context.l10n;
    final cart = ref.read(cartProvider);
    if (cart.isEmpty) return;
    final config = ref.read(hubConfigProvider).value ?? await ref.read(hubConfigStoreProvider).load();
    if (!mounted) return;
    if (config == null) {
      showMessage(context, l10n.mpesaNotConfigured);
      _searchFocus.requestFocus();
      return;
    }
    if (cart.total.cents <= 0 || !cart.total.isWholeShillings) {
      showMessage(context, l10n.mpesaWholeShillingsOnly);
      _searchFocus.requestFocus();
      return;
    }
    final done = await showDialog<MpesaSaleDone>(
      context: context,
      barrierDismissible: false,
      builder: (_) => MpesaPaymentDialog(cart: cart, hubConfig: config),
    );
    if (!mounted) return;
    if (done != null) {
      ref.read(cartProvider.notifier).clear();
      await showDialog<void>(
        context: context,
        builder: (_) =>
            SaleDoneDialog(saleId: done.saleId, change: Money.zero, paidByMpesa: true, mpesaReceipt: done.receipt),
      );
      if (!mounted) return;
    }
    _backToScanning();
  }

  @override
  // On a linked phone, cashiers sell only during a shift approved on the main till.
  Widget build(BuildContext context) => LicenceGate(
    child: ShiftGate(child: Builder(builder: _sell)),
  );

  Widget _sell(BuildContext context) {
    final l10n = context.l10n;
    final cart = ref.watch(cartProvider);
    final text = _search.text.trim();

    // Till keyboard: F2 search, F8 cash, F9 M-Pesa, Esc clear the basket.
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.f2): () {
          _searchFocus.requestFocus();
          _search.selection = TextSelection(baseOffset: 0, extentOffset: _search.text.length);
        },
        const SingleActivator(LogicalKeyboardKey.f8): () => unawaited(_payCash()),
        const SingleActivator(LogicalKeyboardKey.f9): () => unawaited(_payMpesa()),
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_search.text.isNotEmpty) return _backToScanning();
          if (!ref.read(cartProvider).isEmpty) unawaited(_clear());
        },
      },
      child: Scaffold(
        appBar: DukaAppBar(
          title: l10n.tileSell,
          actions: [
            if (!cart.isEmpty)
              IconButton(
                key: const Key('sell-clear'),
                tooltip: '${l10n.sellClear} (Esc)',
                icon: const Icon(Icons.remove_shopping_cart_outlined),
                onPressed: _clear,
              ),
          ],
        ),
        // Wide screens (till PCs, tablets): basket on the left, checkout panel on the right.
        // Narrow screens (phones): checkout bar along the bottom.
        body: LayoutBuilder(
          builder: (context, box) {
            final wide = box.maxWidth >= 900;
            final left = Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: ScanSearchField(
                    controller: _search,
                    focusNode: _searchFocus,
                    onChanged: (_) => setState(() {}),
                    onSubmitted: _onSubmitted,
                  ),
                ),
                if (text.isEmpty) _QuickPick(onPick: _add),
                if (text.isEmpty) CategoryChips(selected: _category, onChanged: (c) => setState(() => _category = c)),
                Expanded(child: text.isNotEmpty || _category != null ? _searchResults(text) : _cartList(cart)),
              ],
            );
            if (wide) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: PageBody(maxWidth: 820, child: left)),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(0, 8, 16, 16),
                    child: SizedBox(width: 340, child: _checkoutPanel(cart)),
                  ),
                ],
              );
            }
            return Column(
              children: [
                Expanded(child: PageBody(maxWidth: 720, child: left)),
                _totalBar(cart),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _payMpesaButton(Cart cart) => Tooltip(
    message: '${context.l10n.sellPayMpesa} (F9)',
    child: OutlinedButton.icon(
      key: const Key('sell-pay-mpesa'),
      onPressed: cart.isEmpty ? null : _payMpesa,
      icon: const Icon(Icons.phone_android),
      label: Text(context.l10n.sellPayMpesa),
    ),
  );

  Widget _payCashButton(Cart cart) => Tooltip(
    message: '${context.l10n.sellPayCash} (F8)',
    child: FilledButton.icon(
      key: const Key('sell-pay-cash'),
      onPressed: cart.isEmpty ? null : _payCash,
      icon: const Icon(Icons.payments_outlined),
      label: Text(context.l10n.sellPayCash),
    ),
  );

  /// The right-hand checkout card on wide screens.
  Widget _checkoutPanel(Cart cart) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final big = ButtonStyle(minimumSize: WidgetStatePropertyAll(const Size.fromHeight(56)));
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(l10n.sellTotal, style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                cart.total.format(),
                key: const Key('sell-total'),
                style: theme.textTheme.displaySmall?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            Text(l10n.sellVatIncluded(cart.vat.format()), style: theme.textTheme.bodySmall),
            const SizedBox(height: 24),
            Theme(
              data: theme.copyWith(
                filledButtonTheme: FilledButtonThemeData(style: theme.filledButtonTheme.style?.merge(big) ?? big),
                outlinedButtonTheme: OutlinedButtonThemeData(style: theme.outlinedButtonTheme.style?.merge(big) ?? big),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [_payCashButton(cart), const SizedBox(height: 12), _payMpesaButton(cart)],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _searchResults(String text) {
    final l10n = context.l10n;
    return ref
        .watch(productListProvider((search: text, includeInactive: false, lowOnly: false)))
        .when(
          skipLoadingOnReload: true,
          loading: () => const SkeletonList(rows: 4),
          error: (e, _) => Text(l10n.loadFailed('$e')),
          data: (all) {
            final list = [
              for (final v in all)
                if (_category == null || v.product.category == _category) v,
            ];
            if (list.isEmpty) {
              return EmptyState(icon: Icons.search_off, text: l10n.sellNotFound(text.isEmpty ? _category! : text));
            }
            // A whole category can be long; a search is narrowed by what was typed.
            final shown = list.take(text.isEmpty ? 100 : 30).toList();
            return ListPanel(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              itemCount: shown.length,
              itemBuilder: (context, i) {
                final v = shown[i];
                return ListTile(
                  key: Key('sell-pick-${v.product.id}'),
                  leading: ProductAvatar(view: v),
                  title: Text(v.product.name),
                  subtitle: Text(l10n.productInStock(stockText(v))),
                  trailing: Text(
                    v.sellPrice.format(),
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  onTap: () => _add(v),
                );
              },
            );
          },
        );
  }

  Widget _cartList(Cart cart) {
    final l10n = context.l10n;
    if (cart.isEmpty) return EmptyState(icon: Icons.shopping_basket_outlined, text: l10n.sellEmpty);
    final error = Theme.of(context).colorScheme.error;
    final lines = cart.lines.toList();
    return ListPanel(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      itemCount: lines.length,
      itemBuilder: (context, i) {
        final line = lines[i];
        return _CartRow(
          key: ValueKey(line.productId),
          onRemoved: () {
            ref.read(cartProvider.notifier).remove(line.productId);
            _searchFocus.requestFocus();
          },
          builder: (animateOut) => ListTile(
            key: Key('cart-line-${line.productId}'),
            title: Text(line.product.product.name),
            subtitle: Text(
              line.exceedsStock
                  ? '${l10n.sellPriceEach('${line.quantity.format()} ${line.product.product.unit}', line.unitPrice.format())}'
                        '  -  ${l10n.sellOverStock(stockText(line.product))}'
                  : l10n.sellPriceEach(
                      '${line.quantity.format()} ${line.product.product.unit}',
                      line.unitPrice.format(),
                    ),
              style: line.exceedsStock ? TextStyle(color: error) : null,
            ),
            leading: line.exceedsStock
                ? InitialsBadge(icon: Icons.warning_amber, color: error)
                : ProductAvatar(view: line.product),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Scanning the same item again makes the line total "bump".
                TweenAnimationBuilder<double>(
                  key: ValueKey(line.quantity.format()),
                  tween: Tween(begin: 1.25, end: 1),
                  duration: const Duration(milliseconds: 320),
                  curve: Curves.easeOutBack,
                  builder: (context, s, child) => Transform.scale(scale: s, child: child),
                  child: Text(line.total.format(), style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
                IconButton(
                  key: Key('cart-remove-${line.productId}'),
                  tooltip: l10n.commonRemove,
                  icon: const Icon(Icons.close),
                  onPressed: animateOut,
                ),
              ],
            ),
            onTap: () => _editQuantity(line),
          ),
        );
      },
    );
  }

  Widget _totalBar(Cart cart) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: FormWidth(
          maxWidth: 720,
          child: Card(
            color: theme.colorScheme.surfaceContainerHighest,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(l10n.sellTotal, style: theme.textTheme.labelLarge),
                        Text(
                          cart.total.format(),
                          key: const Key('sell-total'),
                          style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        Text(l10n.sellVatIncluded(cart.vat.format()), style: theme.textTheme.bodySmall),
                      ],
                    ),
                  ),
                  _payMpesaButton(cart),
                  const SizedBox(width: 8),
                  _payCashButton(cart),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Change the quantity of one cart line. Closes with the new quantity (0 = remove).
///
/// Its own State owns the text controller: the dialog is still drawn while it
/// animates closed, so the controller must live exactly as long as the dialog.
class _QuantityDialog extends StatefulWidget {
  const _QuantityDialog({required this.line});
  final CartLine line;

  @override
  State<_QuantityDialog> createState() => _QuantityDialogState();
}

class _QuantityDialogState extends State<_QuantityDialog> {
  late final _controller = TextEditingController(text: widget.line.quantity.format());

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final text = _controller.text.trim();
    final q = Quantity.tryParse(text);
    if (looksScanned.hasMatch(text) || q == null || q.isNegative || q > SalesService.maxLineQuantity) {
      _controller.clear();
      showMessage(context, context.l10n.sellInvalidQty);
      return;
    }
    Navigator.of(context).pop(q);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.sellQtyTitle(widget.line.product.product.name)),
      content: TextField(
        key: const Key('cart-qty-field'),
        controller: _controller,
        autofocus: true,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: InputDecoration(suffixText: widget.line.product.product.unit),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(l10n.commonCancel)),
        FilledButton(key: const Key('cart-qty-save'), onPressed: _submit, child: Text(l10n.commonSave)),
      ],
    );
  }
}

/// What [CashPaymentDialog] closes with after a successful sale.
typedef CashSaleDone = ({int saleId, Money change});

/// Asks for the cash handed over, shows the change, then saves the sale.
/// Closes with the sale id and change (null = cancelled).
class CashPaymentDialog extends ConsumerStatefulWidget {
  const CashPaymentDialog({super.key, required this.cart});
  final Cart cart;

  @override
  ConsumerState<CashPaymentDialog> createState() => _CashPaymentDialogState();
}

class _CashPaymentDialogState extends ConsumerState<CashPaymentDialog> {
  final _tendered = TextEditingController();
  bool _saving = false;

  @override
  void dispose() {
    _tendered.dispose();
    super.dispose();
  }

  Money get _total => widget.cart.total;

  /// Exact amount plus the next round notes above it, e.g. total 730 -> 750, 800, 1000.
  List<Money> get _suggestions {
    final out = <Money>{_total};
    for (final note in const [50, 100, 200, 500, 1000]) {
      final step = Money.shillings(note).cents;
      final rounded = Money.cents(((_total.cents + step - 1) ~/ step) * step);
      if (rounded > _total) out.add(rounded);
    }
    return out.take(4).toList();
  }

  void _setAmount(Money m) {
    _tendered.text = m.formatAmount().replaceAll(',', '');
    setState(() {});
  }

  /// A key on the on-screen pad: a digit, '00', '.', or '<' (delete one).
  void _key(String key) {
    final text = _tendered.text;
    if (key == '<') {
      if (text.isNotEmpty) _tendered.text = text.substring(0, text.length - 1);
    } else if (key == '.' && text.contains('.')) {
      return;
    } else if (text.length < 9) {
      _tendered.text = text + key;
    }
    setState(() {});
  }

  Future<void> _complete() async {
    final l10n = context.l10n;
    final text = _tendered.text.trim();
    if (looksScanned.hasMatch(text)) {
      _tendered.clear();
      setState(() {});
      return showMessage(context, l10n.cashLooksScanned);
    }
    final tendered = Money.tryParse(text);
    if (tendered == null || tendered.isNegative) return showMessage(context, l10n.cashInvalid);
    setState(() => _saving = true);
    int? saleId;
    final ok = await runGuarded(context, () async {
      saleId = await ref
          .read(salesServiceProvider)
          .checkoutCash(ref.read(sessionProvider)!, widget.cart, tendered: tendered);
    });
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) Navigator.of(context).pop<CashSaleDone>((saleId: saleId!, change: tendered - _total));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final tendered = Money.tryParse(_tendered.text.trim());
    final String? status = switch (tendered) {
      null => null,
      final t when t >= _total => l10n.cashChange((t - _total).format()),
      final t => l10n.cashShort((_total - t).format()),
    };
    return AlertDialog(
      scrollable: true,
      title: Text(l10n.cashTitle),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              _total.format(),
              style: theme.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w700),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                for (final (i, m) in _suggestions.indexed) ...[
                  if (i > 0) const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton.tonal(
                      key: Key('cash-quick-$i'),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(48),
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                      ),
                      onPressed: () => _setAmount(m),
                      child: FittedBox(child: Text(i == 0 ? l10n.cashExact : m.formatAmount())),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('cash-tendered'),
              controller: _tendered,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(labelText: l10n.cashTendered, prefixText: 'KES '),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _complete(),
            ),
            // On-screen keys for touch tills and tablets (phones have their own keyboard).
            if (MediaQuery.sizeOf(context) case Size(:final width, :final height)
                when width >= 600 && height >= 700) ...[
              const SizedBox(height: 12),
              // The keys never take focus, so Enter (and the scanner) still go to the amount box.
              ExcludeFocus(child: _CashKeypad(onKey: _key)),
            ],
            const SizedBox(height: 12),
            if (status != null)
              Text(
                status,
                key: const Key('cash-status'),
                style: theme.textTheme.titleMedium?.copyWith(
                  color: tendered! >= _total ? null : theme.colorScheme.error,
                ),
                textAlign: TextAlign.center,
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(l10n.commonCancel)),
        FilledButton(
          key: const Key('cash-complete'),
          onPressed: _saving || tendered == null || tendered < _total ? null : _complete,
          child: Text(l10n.cashComplete),
        ),
      ],
    );
  }
}

/// A basket line that slides in when added and slides out when removed with its X.
class _CartRow extends StatefulWidget {
  const _CartRow({super.key, required this.builder, required this.onRemoved});

  /// Builds the row; call the given function to play the exit and then remove it.
  final Widget Function(VoidCallback animateOut) builder;
  final VoidCallback onRemoved;

  @override
  State<_CartRow> createState() => _CartRowState();
}

class _CartRowState extends State<_CartRow> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 240))..forward();
  late final _curve = CurvedAnimation(parent: _c, curve: Curves.easeOutCubic);
  bool _leaving = false;

  Future<void> _animateOut() async {
    if (_leaving) return;
    _leaving = true;
    await _c.reverse();
    if (mounted) widget.onRemoved();
  }

  @override
  void dispose() {
    _curve.dispose();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizeTransition(
    sizeFactor: _curve,
    alignment: Alignment.topCenter,
    child: FadeTransition(
      opacity: _curve,
      child: SlideTransition(
        position: Tween(begin: const Offset(0.06, 0), end: Offset.zero).animate(_curve),
        child: widget.builder(_animateOut),
      ),
    ),
  );
}

/// A row of big tiles for the best sellers: one tap adds the item (handy for
/// things without a barcode). Hidden until the shop has made some sales.
class _QuickPick extends ConsumerWidget {
  const _QuickPick({required this.onPick});
  final ValueChanged<ProductView> onPick;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final list = ref.watch(bestSellersProvider).value ?? const [];
    if (list.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 16, 6),
          child: Text(context.l10n.sellQuickPick, style: theme.textTheme.labelLarge),
        ),
        SizedBox(
          height: 96,
          child: ListView.separated(
            key: const Key('quick-pick'),
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: list.length,
            separatorBuilder: (_, _) => const SizedBox(width: 8),
            itemBuilder: (context, i) {
              final v = list[i];
              return HoverLift(
                child: SizedBox(
                  width: 128,
                  child: Card(
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      key: Key('quick-pick-${v.product.id}'),
                      // Never take the focus from the search box (the scanner types there).
                      canRequestFocus: false,
                      onTap: () => onPick(v),
                      child: Padding(
                        padding: const EdgeInsets.all(10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                SizedBox.square(dimension: 28, child: ProductAvatar(view: v, size: 28)),
                                const Spacer(),
                                Text(
                                  v.sellPrice.formatAmount(),
                                  style: theme.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700),
                                ),
                              ],
                            ),
                            const Spacer(),
                            Text(
                              v.product.name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// 1-9, then 00 0 and delete, as big touch keys.
class _CashKeypad extends StatelessWidget {
  const _CashKeypad({required this.onKey});
  final ValueChanged<String> onKey;

  @override
  Widget build(BuildContext context) {
    const rows = [
      ['1', '2', '3'],
      ['4', '5', '6'],
      ['7', '8', '9'],
      ['00', '0', '<'],
    ];
    return Column(
      children: [
        for (final row in rows)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              children: [
                for (final (i, k) in row.indexed) ...[
                  if (i > 0) const SizedBox(width: 6),
                  Expanded(
                    child: OutlinedButton(
                      key: Key('cash-key-$k'),
                      style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                      onPressed: () => onKey(k),
                      child: k == '<'
                          ? Icon(Icons.backspace_outlined, semanticLabel: context.l10n.commonRemove)
                          : Text(k, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                    ),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }
}

/// What [MpesaPaymentDialog] closes with after payment is confirmed.
typedef MpesaSaleDone = ({int saleId, String? receipt});

enum _MpesaStep { enterPhone, waiting, failed }

/// Sends an STK push via the Hub, polls for Safaricom's answer, and settles the sale.
class MpesaPaymentDialog extends ConsumerStatefulWidget {
  const MpesaPaymentDialog({
    super.key,
    required this.cart,
    required this.hubConfig,
    this.pollInterval = const Duration(seconds: 3),
    this.maxPolls = 25,
  });

  final Cart cart;
  final HubConfig hubConfig;
  final Duration pollInterval;
  final int maxPolls;

  @override
  ConsumerState<MpesaPaymentDialog> createState() => _MpesaPaymentDialogState();
}

class _MpesaPaymentDialogState extends ConsumerState<MpesaPaymentDialog> {
  final _phone = TextEditingController();
  _MpesaStep _step = _MpesaStep.enterPhone;
  bool _busy = false;
  String? _error;
  String? _sentPhone;
  int? _saleId;
  int? _requestId;
  int _polls = 0;
  bool _timedOut = false;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    _phone.dispose();
    super.dispose();
  }

  Future<void> _sendPrompt() async {
    final l10n = context.l10n;
    final phone = normaliseKenyanPhone(_phone.text);
    if (phone == null) {
      setState(() => _error = l10n.mpesaInvalidPhone);
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
      _timedOut = false;
      _polls = 0;
    });

    final session = ref.read(sessionProvider)!;
    final sales = ref.read(salesServiceProvider);
    int? createdSaleId;
    try {
      final started = await sales.startMpesaSale(session, widget.cart);
      createdSaleId = started.saleId;
      final stk = await ref
          .read(hubClientProvider)
          .startStkPush(widget.hubConfig, saleRef: 'S-${started.saleId}', amount: started.shillings, phone: phone);
      await sales.setMpesaRequestId(started.saleId, stk.requestId);
      if (!mounted) return;
      if (stk.status == StkPushStatus.paid) {
        await sales.completeMpesaSale(session, started.saleId, receipt: stk.mpesaReceipt);
        if (!mounted) return;
        Navigator.of(context).pop<MpesaSaleDone>((saleId: started.saleId, receipt: stk.mpesaReceipt));
        return;
      }
      setState(() {
        _busy = false;
        _saleId = started.saleId;
        _requestId = stk.requestId;
        _sentPhone = phone;
        _step = _MpesaStep.waiting;
      });
      _schedulePoll();
    } on UserInputException catch (e) {
      if (createdSaleId != null) {
        await sales.abandonAwaitingSale(session, createdSaleId, reason: e.message);
      }
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.message;
      });
    } on PermissionDenied catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = l10n.errorNotAllowed(l10n.permission(e.permission));
      });
    }
  }

  void _schedulePoll() {
    _timer?.cancel();
    if (!mounted || _step != _MpesaStep.waiting) return;
    _timer = Timer(widget.pollInterval, _pollOnce);
  }

  Future<void> _pollOnce({bool manual = false}) async {
    _timer?.cancel();
    final saleId = _saleId;
    final requestId = _requestId;
    if (!mounted || saleId == null || requestId == null || _busy) return;
    final l10n = context.l10n;
    final session = ref.read(sessionProvider)!;
    final sales = ref.read(salesServiceProvider);

    setState(() {
      _busy = true;
      if (manual) _timedOut = false;
    });

    try {
      final stk = await ref.read(hubClientProvider).getStkStatus(widget.hubConfig, requestId);
      if (!mounted) return;
      switch (stk.status) {
        case StkPushStatus.paid:
          await sales.completeMpesaSale(session, saleId, receipt: stk.mpesaReceipt);
          if (!mounted) return;
          Navigator.of(context).pop<MpesaSaleDone>((saleId: saleId, receipt: stk.mpesaReceipt));
          return;
        case StkPushStatus.cancelled:
          await sales.abandonAwaitingSale(session, saleId, reason: 'Cancelled on phone');
          if (!mounted) return;
          setState(() {
            _busy = false;
            _step = _MpesaStep.failed;
            _error = l10n.mpesaCancelled;
          });
          return;
        case StkPushStatus.failed:
          final reason = stk.resultDesc ?? 'Failed';
          await sales.abandonAwaitingSale(session, saleId, reason: reason);
          if (!mounted) return;
          setState(() {
            _busy = false;
            _step = _MpesaStep.failed;
            _error = l10n.mpesaFailed(reason);
          });
          return;
        case StkPushStatus.pending:
          _polls += 1;
          final timedOut = _polls >= widget.maxPolls;
          setState(() {
            _busy = false;
            _timedOut = timedOut;
          });
          if (!timedOut) _schedulePoll();
      }
    } on UserInputException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.message;
        _timedOut = true;
      });
    }
  }

  Future<void> _cancelDialog() async {
    _timer?.cancel();
    final saleId = _saleId;
    if (saleId != null && _step == _MpesaStep.waiting) {
      await ref
          .read(salesServiceProvider)
          .abandonAwaitingSale(ref.read(sessionProvider)!, saleId, reason: 'Cancelled by cashier');
    }
    if (mounted) Navigator.of(context).pop();
  }

  void _retry() {
    _timer?.cancel();
    setState(() {
      _step = _MpesaStep.enterPhone;
      _saleId = null;
      _requestId = null;
      _error = null;
      _timedOut = false;
      _polls = 0;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);

    return AlertDialog(
      title: Text(l10n.mpesaTitle),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(widget.cart.total.format(), style: theme.textTheme.headlineMedium, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            switch (_step) {
              _MpesaStep.enterPhone => TextField(
                key: const Key('mpesa-phone'),
                controller: _phone,
                autofocus: true,
                enabled: !_busy,
                keyboardType: TextInputType.phone,
                decoration: InputDecoration(labelText: l10n.mpesaPhoneLabel, hintText: '0712 345678'),
                onSubmitted: (_) => _busy ? null : _sendPrompt(),
              ),
              _MpesaStep.waiting => Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!_timedOut) ...[const CircularProgressIndicator(), const SizedBox(height: 12)],
                  Text(
                    _timedOut ? l10n.mpesaTimedOut : l10n.mpesaWaiting(_sentPhone ?? ''),
                    key: const Key('mpesa-waiting-text'),
                    textAlign: TextAlign.center,
                  ),
                  if (_busy) ...[const SizedBox(height: 8), Text(l10n.mpesaChecking, style: theme.textTheme.bodySmall)],
                ],
              ),
              _MpesaStep.failed => const SizedBox.shrink(),
            },
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                key: const Key('mpesa-error'),
                style: TextStyle(color: theme.colorScheme.error),
                textAlign: TextAlign.center,
              ),
            ],
          ],
        ),
      ),
      actions: switch (_step) {
        _MpesaStep.enterPhone => [
          TextButton(onPressed: _busy ? null : _cancelDialog, child: Text(l10n.commonCancel)),
          FilledButton(
            key: const Key('mpesa-send'),
            onPressed: _busy ? null : _sendPrompt,
            child: Text(l10n.mpesaSendPrompt),
          ),
        ],
        _MpesaStep.waiting => [
          TextButton(key: const Key('mpesa-cancel'), onPressed: _cancelDialog, child: Text(l10n.commonCancel)),
          FilledButton(
            key: const Key('mpesa-check'),
            onPressed: _busy ? null : () => _pollOnce(manual: true),
            child: Text(l10n.mpesaCheckNow),
          ),
        ],
        _MpesaStep.failed => [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(l10n.commonCancel)),
          FilledButton(key: const Key('mpesa-retry'), onPressed: _retry, child: Text(l10n.mpesaRetry)),
        ],
      },
    );
  }
}
