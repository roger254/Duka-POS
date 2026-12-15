import 'package:flutter/material.dart';

/// Corner radius of cards and panels (keep list panels and cards matching).
const double kCardRadius = 14;

/// The app's look: a light or dark "dashboard" theme built from the shop's own colour.
///
/// Every shop picks a colour in Shop settings; that colour becomes the bright
/// accent (buttons, selected items, charts), and the dark surfaces get a faint
/// tint of it, so a green shop looks green-black and a blue shop blue-black.
///
/// Flutter idea: a ThemeData is one object holding default styles for every
/// Material widget (like a CSS stylesheet). Screens just use Card, FilledButton,
/// TextField... and get this look without styling each one.
///
/// [highContrast]: plain black/white surfaces, full-strength secondary text and
/// clearly visible borders, for bright shops, older screens or weaker eyesight.
ThemeData buildShopThemeFor(int seedArgb, Brightness brightness, {bool highContrast = false}) {
  final normal = _buildShopTheme(seedArgb, brightness);
  if (!highContrast) return normal;
  final dark = brightness == Brightness.dark;
  final ink = dark ? Colors.white : Colors.black;
  final scheme = normal.colorScheme.copyWith(
    surface: dark ? Colors.black : Colors.white,
    surfaceContainerLowest: dark ? Colors.black : Colors.white,
    surfaceContainerLow: dark ? const Color(0xFF0A0A0A) : Colors.white,
    surfaceContainer: dark ? const Color(0xFF111111) : Colors.white,
    onSurface: ink,
    onSurfaceVariant: ink,
    outline: ink.withValues(alpha: 0.8),
    outlineVariant: ink.withValues(alpha: 0.45),
  );
  final hairline = BorderSide(color: scheme.outlineVariant, width: 1.5);
  return normal.copyWith(
    colorScheme: scheme,
    scaffoldBackgroundColor: scheme.surface,
    appBarTheme: normal.appBarTheme.copyWith(
      backgroundColor: scheme.surface,
      titleTextStyle: normal.appBarTheme.titleTextStyle?.copyWith(color: ink, fontWeight: FontWeight.w700),
    ),
    cardTheme: normal.cardTheme.copyWith(
      color: scheme.surfaceContainer,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(kCardRadius), side: hairline),
    ),
    dividerTheme: DividerThemeData(color: scheme.outlineVariant, space: 1, thickness: 1),
    textTheme: normal.textTheme.apply(bodyColor: ink, displayColor: ink),
  );
}

ThemeData _buildShopTheme(int seedArgb, Brightness brightness) {
  final seed = Color(seedArgb);
  final dark = brightness == Brightness.dark;

  // fidelity keeps the shop colour's own strength instead of washing it out,
  // which matters for the bright accents.
  final base = ColorScheme.fromSeed(
    seedColor: seed,
    brightness: brightness,
    dynamicSchemeVariant: DynamicSchemeVariant.fidelity,
  );

  // Dark: soft slate-navy layers (not pure black), cards clearly lighter than
  // the page. Light: cool grey-blue page with white cards.
  // Each dark layer gets a touch of the shop colour mixed in.
  Color tinted(int greyArgb, double amount) => Color.alphaBlend(seed.withValues(alpha: amount), Color(greyArgb));
  final scheme = dark
      ? base.copyWith(
          surface: tinted(0xFF151B26, 0.05),
          surfaceContainerLowest: tinted(0xFF10151E, 0.04),
          surfaceContainerLow: tinted(0xFF1A212D, 0.05),
          surfaceContainer: tinted(0xFF1E2633, 0.06),
          surfaceContainerHigh: tinted(0xFF252E3D, 0.07),
          surfaceContainerHighest: tinted(0xFF2C3647, 0.08),
          outlineVariant: Colors.white.withValues(alpha: 0.09),
          onSurfaceVariant: const Color(0xFFA3ADBD),
        )
      // Light "admin" look: cool grey-blue page, plain white cards and bars, thin grey lines.
      : base.copyWith(
          surface: const Color(0xFFF1F4F9),
          surfaceContainerLowest: const Color(0xFFFFFFFF),
          surfaceContainerLow: const Color(0xFFF7F9FC),
          surfaceContainer: const Color(0xFFFFFFFF),
          surfaceContainerHigh: const Color(0xFFF4F6FA),
          surfaceContainerHighest: const Color(0xFFE9EDF3),
          outlineVariant: const Color(0xFFE4E8EF),
          onSurfaceVariant: const Color(0xFF5B6472),
        );

  const cardRadius = kCardRadius;
  const controlRadius = 10.0;
  final roundedControl = RoundedRectangleBorder(borderRadius: BorderRadius.circular(controlRadius));

  return ThemeData(
    colorScheme: scheme,
    // Opened screens fade and slide in (all platforms, including Windows tills).
    pageTransitionsTheme: PageTransitionsTheme(
      builders: {for (final p in TargetPlatform.values) p: const FadeForwardsPageTransitionsBuilder()},
    ),
    scaffoldBackgroundColor: scheme.surface,
    visualDensity: VisualDensity.standard,
    // Top bar: same colour as the cards with a hairline under it; bold title.
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surfaceContainer,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
      centerTitle: false,
      shape: Border(bottom: BorderSide(color: scheme.outlineVariant)),
      titleTextStyle: TextStyle(color: scheme.onSurface, fontSize: 20, fontWeight: FontWeight.w700, letterSpacing: 0.4),
    ),
    // Cards: rounded, flat, with a hairline border (the "glass panel" look).
    cardTheme: CardThemeData(
      color: scheme.surfaceContainer,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(cardRadius),
        side: BorderSide(color: scheme.outlineVariant),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: scheme.surfaceContainerHigh,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(cardRadius)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surfaceContainerLow,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(controlRadius),
        borderSide: BorderSide(color: scheme.outlineVariant),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(controlRadius),
        borderSide: BorderSide(color: scheme.outlineVariant),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(controlRadius),
        borderSide: BorderSide(color: scheme.primary, width: 1.5),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(shape: roundedControl)),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: roundedControl,
        side: BorderSide(color: scheme.outlineVariant),
      ),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: SegmentedButton.styleFrom(
        backgroundColor: scheme.surfaceContainerLow,
        selectedBackgroundColor: scheme.primary,
        selectedForegroundColor: scheme.onPrimary,
        side: BorderSide(color: scheme.outlineVariant),
      ),
    ),
    listTileTheme: ListTileThemeData(shape: roundedControl),
    dividerTheme: DividerThemeData(color: scheme.outlineVariant, space: 1),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: scheme.surfaceContainerHighest,
      contentTextStyle: TextStyle(color: scheme.onSurface),
      shape: roundedControl,
    ),
  );
}
