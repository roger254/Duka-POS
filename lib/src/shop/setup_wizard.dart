import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app_info.dart';
import '../auth/auth_providers.dart';
import '../auth/session.dart';
import '../ui/auth_layout.dart';
import '../ui/common.dart';
import '../ui/labels.dart';
import 'branding_widgets.dart';
import 'shop_settings_repository.dart';

/// First-run wizard: (1) shop name, colour, logo -> (2) owner name and PIN.
///
/// ConsumerStatefulWidget = StatefulWidget that can also use `ref` (Riverpod).
/// The typed text lives in TextEditingControllers, which must be disposed
/// (like closing a stream in Java) when the screen goes away.
class SetupWizard extends ConsumerStatefulWidget {
  const SetupWizard({super.key});

  @override
  ConsumerState<SetupWizard> createState() => _SetupWizardState();
}

class _SetupWizardState extends ConsumerState<SetupWizard> {
  final _shopName = TextEditingController();
  final _ownerName = TextEditingController();
  final _pin = TextEditingController();
  final _pinAgain = TextEditingController();

  int _step = 0;
  int _colour = kThemeColours.first.$2;
  Uint8List? _logo;
  bool _saving = false;

  @override
  void dispose() {
    for (final c in [_shopName, _ownerName, _pin, _pinAgain]) {
      c.dispose();
    }
    super.dispose();
  }

  void _next() {
    if (_shopName.text.trim().isEmpty) {
      showMessage(context, context.l10n.setupEnterShopName);
      return;
    }
    setState(() => _step = 1);
  }

  Future<void> _finish() async {
    if (_pin.text != _pinAgain.text) {
      showMessage(context, context.l10n.setupPinsDontMatch);
      return;
    }
    setState(() => _saving = true);
    await runGuarded(context, () async {
      final session = await ref.read(authServiceProvider).completeSetup(
        shopName: _shopName.text,
        themeSeedArgb: _colour,
        logo: _logo,
        ownerName: _ownerName.text,
        pin: _pin.text,
      );
      ref.read(sessionProvider.notifier).signIn(session);
    });
    if (mounted) setState(() => _saving = false);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    // Preview the chosen colour live, before it is saved.
    return Theme(
      data: buildShopTheme(_colour, Theme.of(context).brightness),
      child: Builder(
        builder: (context) {
          final theme = Theme.of(context);
          final name = _shopName.text.trim();
          return AuthLayout(
            // The panel shows the chosen colour, logo and name as they are typed.
            brand: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _logo == null
                    ? const Icon(Icons.storefront_outlined, size: 64)
                    : ShopLogo(bytes: _logo, size: 72),
                const SizedBox(height: 20),
                Text(
                  name.isEmpty ? 'Duka POS' : name, // the app's name until the shop has one
                  style: theme.textTheme.headlineMedium?.copyWith(color: Colors.white, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 6),
                Text(l10n.setupBrandLine, style: theme.textTheme.titleMedium?.copyWith(color: Colors.white70)),
                const SizedBox(height: 20),
                Row(
                  children: [
                    for (var i = 0; i < 2; i++)
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 250),
                        margin: const EdgeInsets.only(right: 6),
                        width: i == _step ? 28 : 10,
                        height: 10,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: i == _step ? 1 : 0.4),
                          borderRadius: BorderRadius.circular(5),
                        ),
                      ),
                  ],
                ),
              ],
            ),
            footer: Text(l10n.versionLabel(ref.watch(appVersionProvider)), style: theme.textTheme.bodySmall),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  _step == 0 ? l10n.setupShopTitle : l10n.setupOwnerTitle,
                  style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                StepSwitcher(
                  child: KeyedSubtree(
                    key: ValueKey('setup-step-$_step'),
                    child: _step == 0 ? _shopStep(context) : _ownerStep(context),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _shopStep(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l10n.setupStep(1, 2), style: Theme.of(context).textTheme.labelLarge),
        const SizedBox(height: 16),
        TextField(
          key: const Key('setup-shop-name'),
          controller: _shopName,
          onChanged: (_) => setState(() {}), // the panel shows the name as it is typed
          maxLength: 80,
          textCapitalization: TextCapitalization.words,
          decoration: InputDecoration(labelText: l10n.shopNameLabel, hintText: l10n.shopNameHint),
        ),
        const SizedBox(height: 16),
        Text(l10n.themeColourLabel, style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 8),
        ThemeColourPicker(selected: _colour, onChanged: (c) => setState(() => _colour = c)),
        const SizedBox(height: 24),
        Text(l10n.logoOptionalLabel, style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 8),
        LogoPicker(bytes: _logo, onChanged: (b) => setState(() => _logo = b)),
        const SizedBox(height: 32),
        FilledButton(key: const Key('setup-next'), onPressed: _next, child: Text(l10n.commonNext)),
      ],
    );
  }

  Widget _ownerStep(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l10n.setupStep(2, 2), style: Theme.of(context).textTheme.labelLarge),
        const SizedBox(height: 8),
        Text(l10n.setupOwnerIntro),
        const SizedBox(height: 16),
        TextField(
          key: const Key('setup-owner-name'),
          controller: _ownerName,
          maxLength: 40,
          textCapitalization: TextCapitalization.words,
          decoration: InputDecoration(labelText: l10n.setupYourName),
        ),
        PinField(key: const Key('setup-pin'), controller: _pin, label: l10n.pinLabel),
        const SizedBox(height: 8),
        PinField(
          key: const Key('setup-pin-again'),
          controller: _pinAgain,
          label: l10n.setupPinAgain,
          onSubmitted: (_) => _finish(),
        ),
        const SizedBox(height: 32),
        Row(
          children: [
            TextButton(
              onPressed: _saving ? null : () => setState(() => _step = 0),
              child: Text(l10n.commonBack),
            ),
            const Spacer(),
            FilledButton(
              key: const Key('setup-finish'),
              onPressed: _saving ? null : _finish,
              child: Text(l10n.setupFinish),
            ),
          ],
        ),
      ],
    );
  }
}
