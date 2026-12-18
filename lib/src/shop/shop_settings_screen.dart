import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/session.dart';
import '../dev/demo_data_button.dart';
import '../dev/demo_data_enabled.dart';
import '../dev/reset_data_button.dart';
import '../diagnostics/diagnostics_screen.dart';
import '../hub/auto_signup.dart';
import '../hub/devices_card.dart';
import '../hub/email_signup_screen.dart';
import '../hub/hub_client.dart';
import '../hub/hub_config.dart';
import '../licence/subscription_screen.dart';
import '../shifts/phone_shifts_card.dart';
import '../sync/sync_card.dart';
import '../ui/common.dart';
import '../ui/labels.dart';
import '../ui/shell_scope.dart';
import 'branding_widgets.dart';
import 'dashboard_layout_card.dart';
import 'shop_settings_repository.dart';
import 'vat_rates_card.dart';

/// Change shop name, colour, logo, receipt details, and M-Pesa Hub settings.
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
  final _openTime = TextEditingController();
  final _closeTime = TextEditingController();
  final _hubUrl = TextEditingController();
  final _hubApiKey = TextEditingController();
  int? _colour;
  Uint8List? _logo;
  bool _logoChanged = false;
  Uint8List? _background;
  bool _backgroundChanged = false;
  bool _showIntro = true;
  bool _loaded = false;
  bool _hubLoaded = false;
  bool _saving = false;
  bool _testingHub = false;
  bool _obscureKey = true;
  String? _hubStatus;

  @override
  void dispose() {
    for (final c in [_name, _phone, _location, _kraPin, _footer, _openTime, _closeTime, _hubUrl, _hubApiKey]) {
      c.dispose();
    }
    super.dispose();
  }

  /// No key yet: the Hub emails the owner a code and creates the shop's account.
  Future<void> _connectWithEmail() async {
    final url = _hubUrl.text.trim().isEmpty ? kDefaultHubUrl : _hubUrl.text.trim();
    final config = await Navigator.of(context)
        .push<HubConfig>(MaterialPageRoute(builder: (_) => EmailSignUpScreen(hubUrl: url)));
    if (config == null || !mounted) return;
    // Already saved; show it here too, so Save keeps it.
    setState(() {
      _hubUrl.text = config.url;
      _hubApiKey.text = config.apiKey;
    });
  }

  Future<void> _testHub() async {
    setState(() {
      _testingHub = true;
      _hubStatus = null;
    });
    String? message;
    final ok = await runGuarded(context, () async {
      final config = HubConfig.parse(rawUrl: _hubUrl.text, rawApiKey: _hubApiKey.text);
      final info = await ref.read(hubClientProvider).checkConnection(config);
      if (!mounted) return;
      final l10n = context.l10n;
      message = info.mpesaReady ? l10n.hubConnectedReady(info.name) : l10n.hubConnectedNotReady(info.name);
    });
    if (!mounted) return;
    setState(() {
      _testingHub = false;
      if (ok && message != null) _hubStatus = message;
    });
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    final ok = await runGuarded(context, () async {
      final rawUrl = _hubUrl.text.trim();
      final rawKey = _hubApiKey.text.trim();
      // The pre-filled default address alone (no key) means "no Hub yet".
      final HubConfig? nextHub = (rawKey.isEmpty && (rawUrl.isEmpty || rawUrl == kDefaultHubUrl))
          ? null
          : HubConfig.parse(rawUrl: rawUrl, rawApiKey: rawKey);

      await ref
          .read(shopSettingsRepositoryProvider)
          .update(
            ref.read(sessionProvider)!,
            shopName: _name.text,
            themeSeedArgb: _colour,
            logo: _logoChanged ? _logo : null,
            removeLogo: _logoChanged && _logo == null,
            phone: _phone.text,
            location: _location.text,
            kraPin: _kraPin.text,
            receiptFooter: _footer.text,
            brandBackground: _backgroundChanged ? _background : null,
            removeBrandBackground: _backgroundChanged && _background == null,
            showIntro: _showIntro,
            openTime: _openTime.text,
            closeTime: _closeTime.text,
          );
      if (nextHub == null) {
        await ref.read(hubConfigProvider.notifier).clear();
      } else {
        await ref.read(hubConfigProvider.notifier).save(nextHub);
      }
    });
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) {
      final messenger = ScaffoldMessenger.of(context);
      final saved = context.l10n.shopSettingsSaved;
      // Opened on top of home (phones): close. Shown inside the side rail (wide
      // screens): there is nothing to go back to, so stay and just confirm.
      final nav = Navigator.of(context);
      if (nav.canPop()) nav.pop();
      messenger.showSnackBar(SnackBar(content: Text(saved)));
    }
  }

  /// 24-hour time box. Digits and ":" only, 5 at most, so a stray barcode scan can't fill it.
  Widget _timeField(String key, TextEditingController controller, String label) => TextField(
    key: Key(key),
    controller: controller,
    keyboardType: TextInputType.datetime,
    inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9:]')), LengthLimitingTextInputFormatter(5)],
    decoration: InputDecoration(labelText: label, hintText: '19:00', counterText: ''),
  );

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
      _background = settings.brandBackground;
      _showIntro = settings.showIntro;
      _phone.text = settings.phone ?? '';
      _location.text = settings.location ?? '';
      _kraPin.text = settings.kraPin ?? '';
      _footer.text = settings.receiptFooter ?? '';
      _openTime.text = settings.openTime ?? '';
      _closeTime.text = settings.closeTime ?? '';
    }
    final hubAsync = ref.watch(hubConfigProvider);
    if (!_hubLoaded && !hubAsync.isLoading) {
      _hubLoaded = true;
      final hub = hubAsync.value;
      _hubUrl.text = hub?.url ?? kDefaultHubUrl;
      _hubApiKey.text = hub?.apiKey ?? '';
    }

    final l10n = context.l10n;
    return Theme(
      data: buildShopTheme(_colour!, Theme.of(context).brightness),
      child: Scaffold(
        appBar: DukaAppBar(title: l10n.tileShopSettings),
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: FormWidth(
            maxWidth: 640,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SectionCard(
                  icon: Icons.storefront_outlined,
                  title: l10n.settingsShopSection,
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
                  ],
                ),
                const SizedBox(height: 16),
                SectionCard(
                  icon: Icons.wallpaper_outlined,
                  title: l10n.settingsLoginLook,
                  hint: l10n.settingsLoginLookHint,
                  children: [
                    BackgroundPicker(
                      bytes: _background,
                      onChanged: (b) => setState(() {
                        _background = b;
                        _backgroundChanged = true;
                      }),
                    ),
                    const SizedBox(height: 8),
                    SwitchListTile(
                      key: const Key('settings-show-intro'),
                      contentPadding: EdgeInsets.zero,
                      title: Text(l10n.settingsShowIntro),
                      subtitle: Text(l10n.settingsShowIntroHint),
                      value: _showIntro,
                      onChanged: (v) => setState(() => _showIntro = v),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                const DashboardLayoutCard(),
                const SizedBox(height: 16),
                SectionCard(
                  icon: Icons.receipt_long_outlined,
                  title: l10n.receiptDetailsLabel,
                  hint: l10n.receiptDetailsHint,
                  children: [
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
                  ],
                ),
                const SizedBox(height: 16),
                SectionCard(
                  icon: Icons.schedule_outlined,
                  title: l10n.settingsHoursSection,
                  hint: l10n.settingsHoursHint,
                  children: [
                    Row(
                      children: [
                        Expanded(child: _timeField('settings-open-time', _openTime, l10n.settingsOpenTime)),
                        const SizedBox(width: 16),
                        Expanded(child: _timeField('settings-close-time', _closeTime, l10n.settingsCloseTime)),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                const VatRatesCard(),
                const SizedBox(height: 16),
                SectionCard(
                  icon: Icons.cloud_sync_outlined,
                  title: l10n.hubSectionLabel,
                  hint: l10n.hubSectionHint,
                  children: [
                    if (ref.watch(hubConfigProvider).value == null) ...[
                      Align(
                        alignment: Alignment.centerLeft,
                        child: FilledButton.tonalIcon(
                          key: const Key('settings-hub-email'),
                          onPressed: _connectWithEmail,
                          icon: const Icon(Icons.mark_email_read_outlined),
                          label: Text(l10n.hubEmailConnect),
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    TextField(
                      key: const Key('settings-hub-url'),
                      controller: _hubUrl,
                      keyboardType: TextInputType.url,
                      decoration: InputDecoration(labelText: l10n.hubUrlLabel, hintText: 'https://hub.example.co.ke'),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      key: const Key('settings-hub-key'),
                      controller: _hubApiKey,
                      obscureText: _obscureKey,
                      decoration: InputDecoration(
                        labelText: l10n.hubApiKeyLabel,
                        suffixIcon: IconButton(
                          icon: Icon(_obscureKey ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                          onPressed: () => setState(() => _obscureKey = !_obscureKey),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton.icon(
                        key: const Key('settings-hub-test'),
                        onPressed: _testingHub ? null : _testHub,
                        icon: const Icon(Icons.wifi_tethering),
                        label: Text(l10n.hubTestConnection),
                      ),
                    ),
                    if (_hubStatus != null) ...[
                      const SizedBox(height: 8),
                      Text(_hubStatus!, key: const Key('settings-hub-status')),
                    ],
                  ],
                ),
                const DevicesCard(),
                const PhoneShiftsCard(),
                const SyncCard(),
                const SizedBox(height: 24),
                FilledButton(
                  key: const Key('settings-save'),
                  onPressed: _saving ? null : _save,
                  child: Text(l10n.commonSave),
                ),
                if (ref.watch(sessionProvider)?.user.isOwner ?? false) ...[
                  const SizedBox(height: 16),
                  OutlinedButton.icon(
                    key: const Key('settings-subscription'),
                    onPressed: () =>
                        Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SubscriptionScreen())),
                    icon: const Icon(Icons.workspace_premium_outlined),
                    label: Text(l10n.subTitle),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    key: const Key('settings-diagnostics'),
                    onPressed: () =>
                        Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const DiagnosticsScreen())),
                    icon: const Icon(Icons.monitor_heart_outlined),
                    label: Text(l10n.diagnosticsTitle),
                  ),
                ],
                // The owner's own app can load made-up products and sales to try the reports
                // with. Owner only, and still gated by DUKA_TEST_TOOLS so a release build can
                // turn it off with --dart-define=DUKA_TEST_TOOLS=false.
                if (ref.watch(demoDataEnabledProvider) && (ref.watch(sessionProvider)?.user.isOwner ?? false)) ...[
                  const SizedBox(height: 32),
                  const DemoDataButton(),
                ],
                // TEMPORARY, testing only: wipe this device instead of uninstalling.
                if (ref.watch(resetDataEnabledProvider) && (ref.watch(sessionProvider)?.user.isOwner ?? false)) ...[
                  const SizedBox(height: 12),
                  const ResetDataButton(),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
