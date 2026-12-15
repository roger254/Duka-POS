import 'package:flutter/material.dart';

import '../ui/labels.dart';
import 'inventory_service.dart';
import 'inventory_widgets.dart';
import 'product_visuals.dart';

/// Wide windows show products as a table; narrower ones as a list.
const double kInventoryTableWidth = 900;

enum ProductSort { name, price, stock }

List<ProductView> sortProducts(List<ProductView> list, ProductSort sort) => switch (sort) {
  ProductSort.name => list,
  ProductSort.price => [...list]..sort((a, b) => b.product.sellPriceCents.compareTo(a.product.sellPriceCents)),
  ProductSort.stock => [...list]..sort((a, b) => a.onHand.milli.compareTo(b.onHand.milli)),
};

/// Out of stock = nothing (or less than nothing) left.
bool isOut(ProductView v) => !v.onHand.isPositive;

/// One summary figure at the top of Products / Stock levels. Tappable when
/// [onTap] is set (a filter); [selected] draws it highlighted.
class StatPill extends StatelessWidget {
  const StatPill({
    super.key,
    required this.icon,
    required this.label,
    required this.colour,
    this.selected = false,
    this.onTap,
  });
  final IconData icon;
  final String label;
  final Color colour;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      button: onTap != null,
      selected: selected,
      child: Material(
        color: selected ? colour.withValues(alpha: 0.16) : scheme.surfaceContainer,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: selected ? colour : scheme.outlineVariant),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: colour.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(icon, size: 16, color: colour),
                ),
                const SizedBox(width: 10),
                Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Sort menu button ("Sort: Name").
class SortButton extends StatelessWidget {
  const SortButton({super.key, required this.value, required this.onChanged});
  final ProductSort value;
  final ValueChanged<ProductSort> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    String label(ProductSort s) => switch (s) {
      ProductSort.name => l10n.sortName,
      ProductSort.price => l10n.sortPrice,
      ProductSort.stock => l10n.sortStock,
    };
    return PopupMenuButton<ProductSort>(
      key: const Key('product-sort'),
      tooltip: l10n.sortBy,
      initialValue: value,
      onSelected: onChanged,
      itemBuilder: (_) => [
        for (final s in ProductSort.values) PopupMenuItem(key: Key('sort-${s.name}'), value: s, child: Text(label(s))),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [const Icon(Icons.sort, size: 20), const SizedBox(width: 6), Text(label(value))],
        ),
      ),
    );
  }
}

/// Column titles above the product table.
class InventoryTableHeader extends StatelessWidget {
  const InventoryTableHeader({super.key, required this.columns});

  /// (title, flex, right-aligned)
  final List<(String, int, bool)> columns;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.labelSmall?.copyWith(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
      letterSpacing: 0.8,
      fontWeight: FontWeight.w600,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Row(
        children: [
          for (final (title, flex, right) in columns)
            Expanded(
              flex: flex,
              child: Text(title.toUpperCase(), style: style, textAlign: right ? TextAlign.right : TextAlign.left),
            ),
        ],
      ),
    );
  }
}

/// Product photo/initials, name and a grey second line, for table rows.
class ProductCell extends StatelessWidget {
  const ProductCell({super.key, required this.view, this.detail});
  final ProductView view;
  final String? detail;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        ProductAvatar(view: view, size: 36, muted: !view.product.active),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                view.product.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              if (detail != null && detail!.isNotEmpty)
                Text(
                  detail!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Stock figure with its health bar underneath; red when low or out.
class StockCell extends StatelessWidget {
  const StockCell({super.key, required this.view});
  final ProductView view;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final warn = isOut(view) || view.isLow;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          stockText(view),
          style: TextStyle(fontWeight: FontWeight.w600, color: warn ? scheme.error : null),
        ),
        if (view.reorderLevel.isPositive) ...[
          const SizedBox(height: 4),
          SizedBox(width: 120, child: StockHealthBar(view: view)),
        ],
      ],
    );
  }
}

/// A small coloured category label ("Electrical").
class CategoryTag extends StatelessWidget {
  const CategoryTag(this.category, {super.key});
  final String? category;

  @override
  Widget build(BuildContext context) {
    final c = category;
    if (c == null || c.isEmpty) return const Text('—');
    final colour = categoryColour(c);
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(color: colour.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(8)),
        child: Text(
          c,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: colour, fontSize: 12, fontWeight: FontWeight.w600),
        ),
      ),
    );
  }
}
