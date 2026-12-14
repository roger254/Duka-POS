import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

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
    // file_picker 13: FilePicker.pickFile returns null when the user cancels.
    final file = await FilePicker.pickFile(type: FileType.image, dialogTitle: 'Choose shop logo');
    if (file == null) return;
    final data = await file.readAsBytes();
    if (data.length > kMaxLogoBytes) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('That image is larger than 1 MB. Please choose a smaller one.')),
        );
      }
      return;
    }
    onChanged(data);
  }

  @override
  Widget build(BuildContext context) {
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
                label: Text(bytes == null ? 'Choose logo' : 'Change logo'),
              ),
              if (bytes != null)
                TextButton(
                  key: const Key('logo-remove'),
                  onPressed: () => onChanged(null),
                  child: const Text('Remove'),
                ),
            ],
          ),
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
    return Wrap(
      spacing: 12,
      runSpacing: 12,
      children: [
        for (final (name, argb) in kThemeColours)
          Tooltip(
            message: name,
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

/// Builds the app theme from the shop's chosen colour.
ThemeData buildShopTheme(int seedArgb) => ThemeData(colorSchemeSeed: Color(seedArgb));
