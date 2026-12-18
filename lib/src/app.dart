import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/app_localizations.dart';
import 'auth/auth_providers.dart';
import 'auth/login_screen.dart';
import 'auth/permission.dart';
import 'auth/session.dart';
import 'backup/backup_screen.dart';
import 'data/database.dart';
import 'home/home_screen.dart';
import 'hub/auto_signup.dart';
import 'hub/device_link.dart';
import 'hub/join_shop_screen.dart';
import 'intro/intro_screen.dart';
import 'push/push_client.dart';
import 'sales/sell_screen.dart';
import 'shop/branding_widgets.dart';
import 'shop/setup_wizard.dart';
import 'shop/shop_settings_repository.dart';
import 'sync/sync_engine.dart';
import 'ui/theme_sweep.dart';
import 'update/app_update.dart';
import 'update/update_gate.dart';

/// Root widget: theme (from the shop's chosen colour), translations, and [AppGate].
///
/// ConsumerWidget = StatelessWidget that can read providers via `ref`. When the
/// owner changes the theme colour, the settings stream emits and this rebuilds.
class DukaPosApp extends ConsumerWidget {
  const DukaPosApp({super.key, this.locale});

  /// Forces a language (used by tests). Null = follow the device language.
  final Locale? locale;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final seed = ref.watch(shopSettingsProvider).value?.themeSeedArgb ?? kThemeColours.first.$2;
    // Language: the logged-in person's choice, else the forced one (tests),
    // else null = follow the device.
    final userLanguage = ref.watch(sessionProvider.select((s) => s?.user.languageCode));
    // Light or dark: the logged-in person's choice; dark when nobody has chosen.
    final userTheme = ref.watch(sessionProvider.select((s) => s?.user.themeChoice));
    // High contrast: the person's own switch, or the device's accessibility setting
    // (MaterialApp picks the highContrast themes below by itself in that case).
    final contrast = ref.watch(sessionProvider.select((s) => s?.user.highContrast)) ?? false;
    return MaterialApp(
      onGenerateTitle: (context) => AppLocalizations.of(context).appTitle,
      theme: buildShopTheme(seed, Brightness.light, contrast),
      darkTheme: buildShopTheme(seed, Brightness.dark, contrast),
      highContrastTheme: buildShopTheme(seed, Brightness.light, true),
      highContrastDarkTheme: buildShopTheme(seed, Brightness.dark, true),
      themeMode: userTheme == ThemeChoice.light ? ThemeMode.light : ThemeMode.dark,
      builder: (context, child) => ThemeSweep(child: child ?? const SizedBox.shrink()),
      locale: userLanguage != null ? Locale(userLanguage) : locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: const AppGate(),
    );
  }
}

/// Decides which screen to show:
///   no shop settings yet -> setup wizard
///   nobody logged in     -> login
///   otherwise            -> home
class AppGate extends ConsumerWidget {
  const AppGate({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Linked devices sync in the background (pull the shop's changes, push their own).
    ref.watch(autoSyncProvider);
    // Ask the Hub now and then whether this device must update (admin -> App updates).
    ref.watch(appUpdateWatchProvider);
    // The owner's or a manager's phone registers for shift-request pushes (Android).
    ref.watch(pushRegistrationProvider);
    // Testing: a new shop gets its Hub address and API key by itself.
    ref.watch(autoHubSignUpProvider);
    // When someone locks the till, drop any screens opened on top of home
    // (e.g. Staff) so the next person starts from a clean home screen.
    ref.listen(sessionProvider, (previous, next) {
      if (next == null) Navigator.of(context).popUntil((route) => route.isFirst);
      // First login of the day: an automatic backup in the background.
      if (previous == null && next != null) unawaited(runDailyBackup(ref));
      // Phones: people who sell but don't see reports (cashiers) start on Sell;
      // Back still leads to the home tiles. (Wide windows start on Sell anyway.)
      if (previous == null &&
          next != null &&
          next.can(Permission.sell) &&
          !next.can(Permission.viewReports) &&
          MediaQuery.sizeOf(context).width < kRailBreakpoint) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (context.mounted && ref.read(sessionProvider) != null) {
            Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SellScreen()));
          }
        });
      }
    });

    // A forced update blocks the whole app; a prompt is offered over it.
    return UpdateGate(child: _body(context, ref));
  }

  Widget _body(BuildContext context, WidgetRef ref) {
    return ref
        .watch(shopSettingsProvider)
        .when(
          loading: () => const Scaffold(body: Center(child: CircularProgressIndicator())),
          error: (e, _) => Scaffold(
            body: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(AppLocalizations.of(context).dbOpenFailed('$e'), textAlign: TextAlign.center),
              ),
            ),
          ),
          data: (settings) {
            if (settings == null) {
              // Joined a shop with a code; the shop's data hasn't arrived from the Hub yet.
              final link = ref.watch(deviceLinkProvider).value;
              return link != null ? LinkedDeviceScreen(link: link) : const SetupWizard();
            }
            final session = ref.watch(sessionProvider);
            if (session != null) return HomeScreen(settings: settings);
            // The feature tour, once per app start (switch off in Shop settings), and only
            // for a shop that has no accounts yet: someone who is already set up goes
            // straight to the PIN pad.
            final users = ref.watch(loginUsersProvider).value;
            final noAccountsYet = users != null && users.isEmpty;
            if (settings.showIntro && noAccountsYet && !ref.watch(introDoneProvider)) {
              return IntroScreen(settings: settings, onDone: ref.read(introDoneProvider.notifier).done);
            }
            return LoginScreen(settings: settings);
          },
        );
  }
}
