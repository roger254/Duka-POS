import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import 'hello_screen.dart';

/// Root widget: theme, translations and the first screen.
///
/// StatelessWidget = a widget with no mutable state of its own (Riverpod holds state).
/// `const` constructors let Flutter reuse the same instance instead of rebuilding it.
class DukaPosApp extends StatelessWidget {
  const DukaPosApp({super.key, this.locale});

  /// Forces a language (used by tests). Null = follow the device language.
  final Locale? locale;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      onGenerateTitle: (context) => AppLocalizations.of(context).appTitle,
      theme: ThemeData(colorSchemeSeed: const Color(0xFF1F6F43)),
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: const HelloScreen(),
    );
  }
}
