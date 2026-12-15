import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../inventory/product_visuals.dart';
import '../ui/common.dart';
import '../ui/labels.dart';
import '../ui/theme.dart';
import 'shop_settings_repository.dart';

/// Logos are stored inside the database, so keep them small.
const int kMaxLogoBytes = 1024 * 1024; // 1 MB

/// Shows the shop logo, or a store icon when there is none.
class ShopLogo extends StatelessWidget {
  const ShopLogo({super.key, required this.bytes, this.size = 64});
  final Uint8List? bytes;
  final double size;

  @override
  Widget build(BuildContext context) {
    final logo = bytes;
    return ClipRRect(
      borderRadius: BorderRadius.circular(size / 5),
      child: SizedBox.square(
        dimension: size,
        child: logo == null
            ? ColoredBox(
                color: Theme.of(context).colorScheme.primaryContainer,
                child: Icon(Icons.storefront, size: size * 0.6),
              )
            : Image.memory(logo, fit: BoxFit.contain, gaplessPlayback: true),
      ),
    );
  }
}

/// Logo preview with "Choose logo" / "Remove" buttons.
class LogoPicker extends StatelessWidget {
  const LogoPicker({super.key, required this.bytes, required this.onChanged});
  final Uint8List? bytes;
  final ValueChanged<Uint8List?> onChanged;

  Future<void> _pick(BuildContext context) async {
    final l10n = context.l10n;
    // file_picker 13: FilePicker.pickFile returns null when the user cancels.
    final file = await FilePicker.pickFile(type: FileType.image, dialogTitle: l10n.logoDialogTitle);
    if (file == null) return;
    final data = await file.readAsBytes();
    if (data.length > kMaxLogoBytes) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l10n.logoTooLarge)));
      }
      return;
    }
    onChanged(data);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Row(
      children: [
        ShopLogo(bytes: bytes, size: 72),
        const SizedBox(width: 16),
        Expanded(
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                key: const Key('logo-choose'),
                onPressed: () => _pick(context),
                icon: const Icon(Icons.image_outlined),
                label: Text(bytes == null ? l10n.logoChoose : l10n.logoChange),
              ),
              if (bytes != null)
                TextButton(
                  key: const Key('logo-remove'),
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

/// Wide preview of the login background picture with Choose / Remove buttons.
/// The picture is shrunk to 1280 px on its longest side before saving.
class BackgroundPicker extends StatelessWidget {
  const BackgroundPicker({super.key, required this.bytes, required this.onChanged});
  final Uint8List? bytes;
  final ValueChanged<Uint8List?> onChanged;

  Future<void> _pick(BuildContext context) async {
    final l10n = context.l10n;
    final file = await FilePicker.pickFile(type: FileType.image, dialogTitle: l10n.backgroundChoose);
    if (file == null) return;
    try {
      onChanged(await shrinkPhoto(await file.readAsBytes(), maxSide: 1280));
    } on Exception {
      if (context.mounted) showMessage(context, l10n.productPhotoUnreadable);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final picture = bytes;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AspectRatio(
          aspectRatio: 16 / 7,
          child: Container(
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(kCardRadius),
              gradient: LinearGradient(colors: [scheme.primary, Color.lerp(scheme.primary, Colors.black, 0.6)!]),
            ),
            child: picture == null
                ? Icon(Icons.wallpaper_outlined, size: 40, color: scheme.onPrimary.withValues(alpha: 0.7))
                : Image.memory(picture, key: const Key('background-preview'), fit: BoxFit.cover, gaplessPlayback: true),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              key: const Key('background-choose'),
              onPressed: () => _pick(context),
              icon: const Icon(Icons.image_outlined),
              label: Text(picture == null ? l10n.backgroundChoose : l10n.backgroundChange),
            ),
            if (picture != null)
              TextButton(
                key: const Key('background-remove'),
                onPressed: () => onChanged(null),
                child: Text(l10n.commonRemove),
              ),
          ],
        ),
      ],
    );
  }
}

/// Row of colour circles; the selected one gets a tick.
class ThemeColourPicker extends StatelessWidget {
  const ThemeColourPicker({super.key, required this.selected, required this.onChanged});
  final int selected;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Wrap(
      spacing: 12,
      runSpacing: 12,
      children: [
        for (final (_, argb) in kThemeColours)
          Tooltip(
            message: l10n.themeColour(argb),
            child: InkWell(
              key: Key('colour-$argb'),
              customBorder: const CircleBorder(),
              onTap: () => onChanged(argb),
              child: CircleAvatar(
                radius: 20,
                backgroundColor: Color(argb),
                child: argb == selected ? const Icon(Icons.check, color: Colors.white) : null,
              ),
            ),
          ),
      ],
    );
  }
}

/// Builds the app theme from the shop's chosen colour (see ui/theme.dart). Dark unless [brightness] says otherwise.
ThemeData buildShopTheme(int seedArgb, [Brightness brightness = Brightness.dark, bool highContrast = false]) =>
    buildShopThemeFor(seedArgb, brightness, highContrast: highContrast);
