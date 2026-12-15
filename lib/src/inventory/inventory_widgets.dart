import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/database.dart';
import '../ui/labels.dart';
import 'camera_scan.dart';
import 'inventory_providers.dart';
import 'inventory_service.dart';

/// Filter for a product list. A Dart *record* has value equality, so two equal
/// filters share one cached query in the provider family below.
typedef ProductFilter = ({String search, bool includeInactive, bool lowOnly});

/// `family` = one provider per filter value (like a cache keyed by the filter).
/// `autoDispose` = drop the query when no screen is using it.
final productListProvider = StreamProvider.autoDispose.family<List<ProductView>, ProductFilter>(
  (ref, f) => ref
      .watch(inventoryServiceProvider)
      .watchProducts(search: f.search, includeInactive: f.includeInactive, lowOnly: f.lowOnly),
);

/// Top sellers of the last 30 days for the Sell screen's quick-pick tiles.
final bestSellersProvider = StreamProvider.autoDispose<List<ProductView>>(
  (ref) => ref.watch(inventoryServiceProvider).watchBestSellers(),
);

final productProvider = StreamProvider.autoDispose.family<ProductView?, int>(
  (ref, id) => ref.watch(inventoryServiceProvider).watchProduct(id),
);

final stockHistoryProvider = StreamProvider.autoDispose.family<List<(LedgerEntry, String?)>, int>(
  (ref, id) => ref.watch(inventoryServiceProvider).watchHistory(id),
);

/// "25.5 m", "3 pc".
String stockText(ProductView v) => '${v.onHand.format()} ${v.product.unit}';

/// A short bar showing stock against the warn level: red at or below it, amber
/// up to twice it, green above. Full bar = three times the warn level or more.
class StockHealthBar extends StatelessWidget {
  const StockHealthBar({super.key, required this.view});
  final ProductView view;

  /// 0..1 fill and its colour band (0 = red, 1 = amber, 2 = green).
  static (double, int) measure(ProductView v) {
    final level = v.reorderLevel.milli;
    final onHand = v.onHand.milli;
    final fill = level <= 0 ? 1.0 : (onHand / (level * 3)).clamp(0.0, 1.0);
    final band = onHand <= level ? 0 : (onHand <= level * 2 ? 1 : 2);
    return (fill, band);
  }

  @override
  Widget build(BuildContext context) {
    final (fill, band) = measure(view);
    final colour = switch (band) {
      0 => Theme.of(context).colorScheme.error,
      1 => Colors.amber.shade700,
      _ => Colors.green.shade600,
    };
    return ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: SizedBox(
        width: 140,
        height: 6,
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: fill),
          duration: const Duration(milliseconds: 500),
          curve: Curves.easeOutCubic,
          builder: (context, f, _) =>
              LinearProgressIndicator(value: f, color: colour, backgroundColor: colour.withValues(alpha: 0.15)),
        ),
      ),
    );
  }
}

/// Search box that also receives USB barcode scanners.
///
/// A USB scanner behaves like a keyboard: it types the code and presses Enter.
/// So this field just needs focus; [onSubmitted] fires on Enter (or the scanner).
class ScanSearchField extends StatelessWidget {
  const ScanSearchField({
    super.key,
    required this.controller,
    required this.onChanged,
    this.onSubmitted,
    this.focusNode,
    this.hint,
  });

  final TextEditingController controller;
  final FocusNode? focusNode;
  final ValueChanged<String> onChanged;
  final ValueChanged<String>? onSubmitted;

  /// Null = the standard "Search by name or code, or scan a barcode".
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return TextField(
      key: const Key('scan-search'),
      controller: controller,
      focusNode: focusNode,
      autofocus: true,
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        // Camera button only where the camera plugin works (phones, Mac).
        // Elsewhere the icon is a hint that a USB scanner can be used here.
        prefixIcon: cameraScanSupported
            ? IconButton(
                key: const Key('scan-camera'),
                tooltip: l10n.scanWithCamera,
                icon: const Icon(Icons.photo_camera_outlined),
                onPressed: () async {
                  final code = await scanWithCamera(context);
                  if (code == null) return;
                  controller.text = code;
                  onChanged(code);
                  onSubmitted?.call(code);
                },
              )
            : const Icon(Icons.qr_code_scanner),
        hintText: hint ?? l10n.searchHint,
        suffixIcon: IconButton(
          tooltip: l10n.commonClear,
          icon: const Icon(Icons.clear),
          onPressed: () {
            controller.clear();
            onChanged('');
            focusNode?.requestFocus();
          },
        ),
      ),
      onChanged: onChanged,
      onSubmitted: onSubmitted,
    );
  }
}

/// Text field for an amount in KES (up to 2 decimals) or a quantity (up to 3).
class NumberField extends StatelessWidget {
  const NumberField({
    super.key,
    required this.controller,
    required this.label,
    this.prefix,
    this.suffix,
    this.helper,
    this.onChanged,
    this.allowNegative = false,
  });

  final TextEditingController controller;
  final String label;
  final String? prefix;
  final String? suffix;
  final String? helper;
  final ValueChanged<String>? onChanged;
  final bool allowNegative;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      keyboardType: TextInputType.numberWithOptions(decimal: true, signed: allowNegative),
      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(allowNegative ? r'[0-9.,\-]' : r'[0-9.,]'))],
      decoration: InputDecoration(labelText: label, prefixText: prefix, suffixText: suffix, helperText: helper),
      onChanged: onChanged,
    );
  }
}
