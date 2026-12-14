import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/session.dart';
import '../ui/common.dart';
import '../ui/labels.dart';
import 'branding_widgets.dart';
import 'shop_settings_repository.dart';

/// Change shop name, colour and logo after setup.
class ShopSettingsScreen extends ConsumerStatefulWidget {
  const ShopSettingsScreen({super.key});

  @override
  ConsumerState<ShopSettingsScreen> createState() => _ShopSettingsScreenState();
}

class _ShopSettingsScreenState extends ConsumerState<ShopSettingsScreen> {
  final _name = TextEditingController();
  final _phone = TextEditingController();
  final _location = TextEditingController();
  final _kraPin = TextEditingController();
  final _footer = TextEditingController();
  int? _colour;
  Uint8List? _logo;
  bool _logoChanged = false;
  bool _loaded = false;
  bool _saving = false;

  @override
  void dispose() {
    for (final c in [_name, _phone, _location, _kraPin, _footer]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    final ok = await runGuarded(context, () async {
      await ref.read(shopSettingsRepositoryProvider).update(
        ref.read(sessionProvider)!,
        shopName: _name.text,
        themeSeedArgb: _colour,
        logo: _logoChanged ? _logo : null,
        removeLogo: _logoChanged && _logo == null,
        phone: _phone.text,
        location: _location.text,
        kraPin: _kraPin.text,
        receiptFooter: _footer.text,
      );
    });
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) {
      final messenger = ScaffoldMessenger.of(context);
      final saved = context.l10n.shopSettingsSaved;
      Navigator.of(context).pop();
      messenger.showSnackBar(SnackBar(content: Text(saved)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(shopSettingsProvider).value;
    if (settings == null) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    // Fill the form once from the saved values; after that the form owns them.
    if (!_loaded) {
      _loaded = true;
      _name.text = settings.shopName;
      _colour = settings.themeSeedArgb;
      _logo = settings.logo;
      _phone.text = settings.phone ?? '';
      _location.text = settings.location ?? '';
      _kraPin.text = settings.kraPin ?? '';
      _footer.text = settings.receiptFooter ?? '';
    }

    final l10n = context.l10n;
    return Theme(
      data: buildShopTheme(_colour!),
      child: Scaffold(
        appBar: AppBar(title: Text(l10n.tileShopSettings)),
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: FormWidth(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  key: const Key('settings-shop-name'),
                  controller: _name,
                  maxLength: 80,
                  textCapitalization: TextCapitalization.words,
                  decoration: InputDecoration(labelText: l10n.shopNameLabel),
                ),
                const SizedBox(height: 16),
                Text(l10n.themeColourLabel, style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 8),
                ThemeColourPicker(selected: _colour!, onChanged: (c) => setState(() => _colour = c)),
                const SizedBox(height: 24),
                Text(l10n.logoLabel, style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 8),
                LogoPicker(
                  bytes: _logo,
                  onChanged: (b) => setState(() {
                    _logo = b;
                    _logoChanged = true;
                  }),
                ),
                const SizedBox(height: 24),
                Text(l10n.receiptDetailsLabel, style: Theme.of(context).textTheme.titleSmall),
                Text(l10n.receiptDetailsHint, style: Theme.of(context).textTheme.bodySmall),
                TextField(
                  key: const Key('settings-phone'),
                  controller: _phone,
                  maxLength: 20,
                  keyboardType: TextInputType.phone,
                  decoration: InputDecoration(labelText: l10n.shopPhoneLabel),
                ),
                TextField(
                  key: const Key('settings-location'),
                  controller: _location,
                  maxLength: 80,
                  decoration: InputDecoration(labelText: l10n.shopLocationLabel),
                ),
                TextField(
                  key: const Key('settings-kra-pin'),
                  controller: _kraPin,
                  maxLength: 11,
                  textCapitalization: TextCapitalization.characters,
                  decoration: InputDecoration(labelText: l10n.shopKraPinLabel, hintText: 'P051234567X'),
                ),
                TextField(
                  key: const Key('settings-receipt-footer'),
                  controller: _footer,
                  maxLength: 120,
                  decoration: InputDecoration(labelText: l10n.receiptFooterLabel),
                ),
                const SizedBox(height: 32),
                FilledButton(
                  key: const Key('settings-save'),
                  onPressed: _saving ? null : _save,
                  child: Text(l10n.commonSave),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
