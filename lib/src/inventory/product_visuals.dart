import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../ui/common.dart';
import '../ui/labels.dart';
import 'inventory_providers.dart';
import 'inventory_service.dart';

/// A product's photo (null = none). One small query per visible product row.
final productPhotoProvider = StreamProvider.autoDispose.family<Uint8List?, int>(
  (ref, id) => ref.watch(inventoryServiceProvider).watchPhoto(id),
);

/// Category names in use, A-Z.
final categoriesProvider = StreamProvider.autoDispose<List<String>>(
  (ref) => ref.watch(inventoryServiceProvider).watchCategories(),
);

/// Fixed, readable colours for categories. The same name always gets the same
/// colour, on every till, without storing anything.
const _categoryColours = [
  Color(0xFF1E88E5),
  Color(0xFF43A047),
  Color(0xFFF4511E),
  Color(0xFF8E24AA),
  Color(0xFF00897B),
  Color(0xFFFDD835),
  Color(0xFFD81B60),
  Color(0xFF6D4C41),
];

Color categoryColour(String category) {
  // A simple stable hash (String.hashCode can differ between runs/platforms).
  var h = 0;
  for (final c in category.trim().toLowerCase().codeUnits) {
    h = (h * 31 + c) & 0x7fffffff;
  }
  return _categoryColours[h % _categoryColours.length];
}

/// The product's photo if it has one, else its initials; with a small dot in
/// its category colour.
class ProductAvatar extends ConsumerWidget {
  const ProductAvatar({super.key, required this.view, this.size = 42, this.muted = false});
  final ProductView view;
  final double size;
  final bool muted;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final photo = ref.watch(productPhotoProvider(view.product.id)).value;
    final category = view.product.category;
    final badge = SizedBox.square(
      dimension: size,
      child: photo != null
          ? ClipRRect(
              borderRadius: BorderRadius.circular(size * 0.28),
              child: Opacity(
                opacity: muted ? 0.5 : 1,
                child: Image.memory(photo, fit: BoxFit.cover, gaplessPlayback: true),
              ),
            )
          : FittedBox(
              child: InitialsBadge(name: view.product.name, muted: muted),
            ),
    );
    if (category == null) return badge;
    return Tooltip(
      message: category,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          badge,
          Positioned(
            right: -2,
            bottom: -2,
            child: Container(
              width: size * 0.3,
              height: size * 0.3,
              decoration: BoxDecoration(
                color: categoryColour(category),
                shape: BoxShape.circle,
                border: Border.all(color: Theme.of(context).colorScheme.surfaceContainer, width: 2),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A row of chips, one per category, to narrow a list. Hidden when the shop
/// has no categories yet. [selected] null = all.
class CategoryChips extends ConsumerWidget {
  const CategoryChips({super.key, required this.selected, required this.onChanged});
  final String? selected;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final list = ref.watch(categoriesProvider).value ?? const [];
    if (list.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        children: [
          for (final c in list)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ExcludeFocus(
                child: FilterChip(
                  key: Key('category-$c'),
                  avatar: CircleAvatar(backgroundColor: categoryColour(c), radius: 6),
                  label: Text(c),
                  selected: c == selected,
                  onSelected: (on) => onChanged(on ? c : null),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Shrinks a picture so its longest side is at most [maxSide] pixels and saves
/// it as PNG. Keeps the database (and backups) small.
Future<Uint8List> shrinkPhoto(Uint8List bytes, {int maxSide = 320}) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  final descriptor = await ui.ImageDescriptor.encoded(buffer);
  final w = descriptor.width;
  final h = descriptor.height;
  final scale = w >= h ? maxSide / w : maxSide / h;
  final codec = await descriptor.instantiateCodec(
    targetWidth: scale < 1 ? (w * scale).round() : w,
    targetHeight: scale < 1 ? (h * scale).round() : h,
  );
  final frame = await codec.getNextFrame();
  final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
  frame.image.dispose();
  codec.dispose();
  descriptor.dispose();
  buffer.dispose();
  return data!.buffer.asUint8List();
}

/// Photo preview with Choose / Remove buttons for the product editor.
class ProductPhotoPicker extends StatelessWidget {
  const ProductPhotoPicker({super.key, required this.bytes, required this.onChanged});
  final Uint8List? bytes;
  final ValueChanged<Uint8List?> onChanged;

  Future<void> _pick(BuildContext context) async {
    final l10n = context.l10n;
    final file = await FilePicker.pickFile(type: FileType.image, dialogTitle: l10n.productPhotoChoose);
    if (file == null) return;
    try {
      onChanged(await shrinkPhoto(await file.readAsBytes()));
    } on Exception {
      if (context.mounted) showMessage(context, l10n.productPhotoUnreadable);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final photo = bytes;
    return Row(
      children: [
        Container(
          width: 72,
          height: 72,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(18)),
          child: photo == null
              ? Icon(Icons.add_a_photo_outlined, color: scheme.onSurfaceVariant)
              : Image.memory(photo, fit: BoxFit.cover, gaplessPlayback: true),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                key: const Key('product-photo-choose'),
                onPressed: () => _pick(context),
                icon: const Icon(Icons.image_outlined),
                label: Text(photo == null ? l10n.productPhotoChoose : l10n.productPhotoChange),
              ),
              if (photo != null)
                TextButton(
                  key: const Key('product-photo-remove'),
                  onPressed: () => onChanged(null),
                  child: Text(l10n.commonRemove),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
