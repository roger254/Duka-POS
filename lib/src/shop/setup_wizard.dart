import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app_info.dart';
import '../auth/auth_providers.dart';
import '../auth/session.dart';
import '../backup/backup_screen.dart';
import '../hub/auto_signup.dart';
import '../hub/email_signup_screen.dart';
import '../hub/hub_config.dart';
import '../hub/join_shop_screen.dart';
import '../licence/licence.dart';
import '../ui/auth_layout.dart';
import '../ui/common.dart';
import '../ui/labels.dart';
import 'branding_widgets.dart';
import 'shop_settings_repository.dart';

/// First-run wizard: (1) shop name, colour, logo -> (2) owner name and PIN.
///
/// When the Hub is required (docs/Hub_Required_Plan.md), the owner confirms their email
/// between the two steps, which creates the shop's Hub account and free trial. A till-only
/// device (Windows in the shop) can't start a shop at all: it joins with a code.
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

  /// A new or replaced device: bring the shop back from a backup file instead of setting up again.
  Future<void> _restoreBackup() async {
    final l10n = context.l10n;
    final picked = await FilePicker.pickFile(dialogTitle: l10n.backupRestoreFile);
    final path = picked?.path;
    if (path == null || !mounted) return;
    final file = File(path);
    final check = checkBackupOrSay(context, ref, file);
    if (check == null || !await confirmRestore(context, check, warning: l10n.setupRestoreWarning)) return;
    if (!mounted) return;
    setState(() => _saving = true);
    final ok = await runGuarded(context, () => swapInBackup(ref, file));
    // On success the app reloads and shows the login screen for the restored shop.
    if (!ok && mounted) setState(() => _saving = false);
  }

  Future<void> _next() async {
    if (_shopName.text.trim().isEmpty) {
      showMessage(context, context.l10n.setupEnterShopName);
      return;
    }
    if (ref.read(hubRequiredProvider) && await ref.read(hubConfigProvider.future) == null) {
      if (!mounted) return;
      final config = await Navigator.of(context).push<HubConfig>(
        MaterialPageRoute(
          builder: (_) => EmailSignUpScreen(hubUrl: kDefaultHubUrl, shopName: _shopName.text.trim()),
        ),
      );
      if (config == null) return; // backed out: no Hub account, no shop
    }
    if (mounted) setState(() => _step = 1);
  }

  Future<void> _finish() async {
    if (ref.read(hubRequiredProvider) && ref.read(hubConfigProvider).value == null) {
      showMessage(context, context.l10n.setupNeedsEmail);
      setState(() => _step = 0);
      return;
    }
    if (_pin.text != _pinAgain.text) {
      showMessage(context, context.l10n.setupPinsDontMatch);
      return;
    }
    setState(() => _saving = true);
    await runGuarded(context, () async {
      final session = await ref
          .read(authServiceProvider)
          .completeSetup(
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
    if (ref.watch(tillOnlyProvider)) return const _JoinOnlySetup();
    final l10n = context.l10n;
    // Preview the chosen colour live, before it is saved.
    return Theme(
      data: buildShopTheme(_colour, Theme.of(context).brightness),
      child: Builder(
        builder: (context) {
          final theme = Theme.of(context);
          final name = _shopName.text.trim();
          return AuthLayout(
            watermark: _logo,
            // The panel shows the chosen colour, logo and name as they are typed.
            brand: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _logo == null ? const Icon(Icons.storefront_outlined, size: 64) : ShopLogo(bytes: _logo, size: 72),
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
        if (ref.watch(hubRequiredProvider) && ref.watch(hubConfigProvider).value == null) ...[
          const SizedBox(height: 20),
          Text(
            l10n.setupEmailNext,
            key: const Key('setup-email-next'),
            style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
        ],
        const SizedBox(height: 32),
        FilledButton(key: const Key('setup-next'), onPressed: _next, child: Text(l10n.commonNext)),
        const SizedBox(height: 12),
        TextButton.icon(
          key: const Key('setup-restore'),
          onPressed: _saving ? null : _restoreBackup,
          icon: const Icon(Icons.settings_backup_restore),
          label: Text(l10n.setupRestore),
        ),
        TextButton.icon(
          key: const Key('setup-join'),
          onPressed: _saving
              ? null
              : () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const JoinShopScreen())),
          icon: const Icon(Icons.group_add_outlined),
          label: Text(l10n.setupJoin),
        ),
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
            TextButton(onPressed: _saving ? null : () => setState(() => _step = 0), child: Text(l10n.commonBack)),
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

/// The Windows till's first screen: it never starts a shop, only joins one with a code
/// from the owner's phone.
class _JoinOnlySetup extends ConsumerWidget {
  const _JoinOnlySetup();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return AuthLayout(
      brand: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.point_of_sale_outlined, size: 64, color: Colors.white),
          const SizedBox(height: 20),
          Text(
            'Duka POS',
            style: theme.textTheme.headlineMedium?.copyWith(color: Colors.white, fontWeight: FontWeight.w700),
          ),
        ],
      ),
      footer: Text(l10n.versionLabel(ref.watch(appVersionProvider)), style: theme.textTheme.bodySmall),
      child: Column(
        key: const Key('setup-join-only'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l10n.setupJoinOnlyTitle, style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w600)),
          const SizedBox(height: 12),
          Text(l10n.setupJoinOnlyBody, style: TextStyle(color: theme.colorScheme.onSurfaceVariant)),
          const SizedBox(height: 28),
          FilledButton.icon(
            key: const Key('setup-join'),
            onPressed: () =>
                Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const JoinShopScreen())),
            icon: const Icon(Icons.group_add_outlined),
            label: Text(l10n.setupJoin),
          ),
        ],
      ),
    );
  }
}
