import 'package:flutter/material.dart';

/// Stream Player's look: a deep grape-black room, warm off-white type, and
/// one amber that always means "you are here / press this".
class Sp {
  static const ink = Color(0xFF16131C); // page background
  static const inkLow = Color(0xFF1B1722);
  static const inkMid = Color(0xFF201B28);
  static const inkHigh = Color(0xFF2A2433);
  static const inkHighest = Color(0xFF352E3F);
  static const line = Color(0xFF4A4257); // outlines
  static const lineSoft = Color(0xFF2C2636); // dividers
  static const cream = Color(0xFFF3E9D2); // text
  static const creamSoft = Color(0xFFD8CEB8); // long text
  static const muted = Color(0xFFA39BB0); // secondary text
  static const amber = Color(0xFFF2B33D); // focus, primary action, progress
  static const violet = Color(0xFF5B3FD6); // the glow behind heroes

  static const body = 'Atkinson Hyperlegible';
  static const display = 'Big Shoulders Display';

  /// Big poster-style titles (show names on Home and title pages).
  static TextStyle title(double size, {Color color = cream}) => TextStyle(
        fontFamily: display,
        fontWeight: FontWeight.w800,
        fontSize: size,
        height: 0.9,
        letterSpacing: 0.4,
        color: color,
      );
}

ThemeData buildTheme() {
  const scheme = ColorScheme(
    brightness: Brightness.dark,
    primary: Sp.amber,
    onPrimary: Sp.ink,
    primaryContainer: Color(0xFF4D3B12),
    onPrimaryContainer: Color(0xFFFFE2A6),
    secondary: Color(0xFFB9A6FF),
    onSecondary: Color(0xFF241A4D),
    secondaryContainer: Color(0xFF3A2F66),
    onSecondaryContainer: Color(0xFFE4DCFF),
    tertiary: Color(0xFF8FD3C7),
    onTertiary: Color(0xFF0F2F2A),
    tertiaryContainer: Color(0xFF1F4A43),
    onTertiaryContainer: Color(0xFFC4F0E8),
    error: Color(0xFFFF8A75),
    onError: Color(0xFF3A0E06),
    errorContainer: Color(0xFF5C1C10),
    onErrorContainer: Color(0xFFFFDAD2),
    surface: Sp.ink,
    onSurface: Sp.cream,
    onSurfaceVariant: Sp.muted,
    surfaceDim: Sp.ink,
    surfaceBright: Sp.inkHighest,
    surfaceContainerLowest: Color(0xFF110E16),
    surfaceContainerLow: Sp.inkLow,
    surfaceContainer: Sp.inkMid,
    surfaceContainerHigh: Sp.inkHigh,
    surfaceContainerHighest: Sp.inkHighest,
    outline: Sp.line,
    outlineVariant: Sp.lineSoft,
    inverseSurface: Sp.cream,
    onInverseSurface: Sp.ink,
    inversePrimary: Color(0xFF8A5F00),
    surfaceTint: Colors.transparent,
    shadow: Colors.black,
    scrim: Colors.black,
  );

  final base = ThemeData(
    brightness: Brightness.dark,
    colorScheme: scheme,
    useMaterial3: true,
    fontFamily: Sp.body,
  );
  final t = base.textTheme;
  final text = t.copyWith(
    displayLarge: Sp.title(96),
    displayMedium: Sp.title(72),
    displaySmall: Sp.title(56),
    headlineLarge: t.headlineLarge?.copyWith(fontWeight: FontWeight.w700),
    headlineMedium: t.headlineMedium?.copyWith(fontWeight: FontWeight.w700),
    headlineSmall: t.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
    titleLarge: t.titleLarge?.copyWith(fontWeight: FontWeight.w700, fontSize: 21),
    titleMedium: t.titleMedium?.copyWith(fontWeight: FontWeight.w700),
    bodyLarge: t.bodyLarge?.copyWith(height: 1.5, color: Sp.creamSoft),
    labelLarge: t.labelLarge?.copyWith(fontWeight: FontWeight.w700, fontSize: 15),
  ).apply(bodyColor: Sp.cream, displayColor: Sp.cream);
  // apply() resets body colours; keep long text a touch softer.
  final texts = text.copyWith(bodyLarge: text.bodyLarge?.copyWith(color: Sp.creamSoft));

  const pill = StadiumBorder();
  const btnPad = EdgeInsets.symmetric(horizontal: 22, vertical: 14);
  final btnText = WidgetStatePropertyAll(texts.labelLarge);

  return base.copyWith(
    textTheme: texts,
    scaffoldBackgroundColor: Sp.ink,
    canvasColor: Sp.ink,
    // Easy to see where you are with the keyboard or a TV remote.
    focusColor: Sp.amber.withValues(alpha: 0.28),
    hoverColor: Colors.white.withValues(alpha: 0.05),
    dividerTheme: const DividerThemeData(color: Sp.lineSoft, space: 1),
    appBarTheme: AppBarTheme(
      backgroundColor: Sp.ink,
      foregroundColor: Sp.cream,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
      titleTextStyle: texts.titleLarge,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: ButtonStyle(
        shape: const WidgetStatePropertyAll(pill),
        padding: const WidgetStatePropertyAll(btnPad),
        textStyle: btnText,
        backgroundColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.disabled) ? Sp.inkHighest : Sp.amber),
        foregroundColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.disabled) ? Sp.muted : Sp.ink),
        overlayColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.focused) || s.contains(WidgetState.hovered)
                ? Colors.white.withValues(alpha: 0.18)
                : null),
        side: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.focused)
            ? const BorderSide(color: Sp.cream, width: 3)
            : BorderSide.none),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: ButtonStyle(
        shape: const WidgetStatePropertyAll(pill),
        padding: const WidgetStatePropertyAll(btnPad),
        textStyle: btnText,
        foregroundColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.disabled) ? Sp.muted : Sp.cream),
        backgroundColor: WidgetStateProperty.resolveWith((s) =>
            s.contains(WidgetState.focused) ? Sp.amber.withValues(alpha: 0.16) : Sp.ink.withValues(alpha: 0.55)),
        side: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.focused)
            ? const BorderSide(color: Sp.amber, width: 3)
            : const BorderSide(color: Sp.line, width: 1.5)),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: ButtonStyle(
        shape: const WidgetStatePropertyAll(pill),
        textStyle: btnText,
        foregroundColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.disabled) ? Sp.line : Sp.amber),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: ButtonStyle(
        side: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.focused)
            ? const BorderSide(color: Sp.amber, width: 2.5)
            : BorderSide.none),
      ),
    ),
    chipTheme: ChipThemeData(
      shape: pill,
      // TV remote focus gets the amber ring like buttons do.
      side: WidgetStateBorderSide.resolveWith((s) => s.contains(WidgetState.focused)
          ? const BorderSide(color: Sp.amber, width: 3)
          : s.contains(WidgetState.selected)
              ? const BorderSide(color: Sp.cream, width: 1.5)
              : const BorderSide(color: Sp.line, width: 1.5)),
      backgroundColor: Colors.transparent,
      selectedColor: Sp.cream,
      secondarySelectedColor: Sp.cream,
      checkmarkColor: Sp.ink,
      showCheckmark: false,
      // Dark text on the cream fill of a picked chip, cream text otherwise.
      labelStyle: TextStyle(
          fontFamily: Sp.body,
          fontSize: 15,
          color: WidgetStateColor.resolveWith((s) => s.contains(WidgetState.selected)
              ? Sp.ink
              : s.contains(WidgetState.disabled)
                  ? Sp.muted
                  : Sp.cream)),
      secondaryLabelStyle: const TextStyle(fontFamily: Sp.body, color: Sp.ink, fontSize: 15, fontWeight: FontWeight.w700),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: Sp.ink,
      indicatorColor: Sp.amber,
      indicatorShape: const StadiumBorder(),
      selectedIconTheme: const IconThemeData(color: Sp.ink),
      unselectedIconTheme: const IconThemeData(color: Sp.muted),
      selectedLabelTextStyle: const TextStyle(
          fontFamily: Sp.body, color: Sp.amber, fontWeight: FontWeight.w700, fontSize: 13),
      unselectedLabelTextStyle: const TextStyle(fontFamily: Sp.body, color: Sp.muted, fontSize: 13),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: Sp.ink,
      surfaceTintColor: Colors.transparent,
      indicatorColor: Sp.amber,
      indicatorShape: const StadiumBorder(),
      iconTheme: WidgetStateProperty.resolveWith((s) =>
          IconThemeData(color: s.contains(WidgetState.selected) ? Sp.ink : Sp.muted)),
      labelTextStyle: WidgetStateProperty.resolveWith((s) => TextStyle(
          fontFamily: Sp.body,
          fontSize: 12,
          fontWeight: s.contains(WidgetState.selected) ? FontWeight.w700 : FontWeight.w400,
          color: s.contains(WidgetState.selected) ? Sp.amber : Sp.muted)),
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: Sp.amber,
      linearTrackColor: Color(0x73000000),
      circularTrackColor: Colors.transparent,
    ),
    cardTheme: CardThemeData(
      color: Sp.inkMid,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: Sp.inkMid,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      titleTextStyle: texts.headlineSmall,
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Sp.inkMid,
      surfaceTintColor: Colors.transparent,
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: Sp.inkHigh,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      textStyle: texts.bodyMedium,
    ),
    menuTheme: const MenuThemeData(
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(Sp.inkHigh),
        surfaceTintColor: WidgetStatePropertyAll(Colors.transparent),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: Sp.cream,
      contentTextStyle: texts.bodyMedium?.copyWith(color: Sp.ink),
      actionTextColor: const Color(0xFF8A5F00),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(color: Sp.cream, borderRadius: BorderRadius.circular(8)),
      textStyle: const TextStyle(fontFamily: Sp.body, color: Sp.ink, fontSize: 13),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Sp.inkLow,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: Sp.line),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: Sp.line),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: Sp.amber, width: 2),
      ),
    ),
    listTileTheme: const ListTileThemeData(
      iconColor: Sp.muted,
      selectedColor: Sp.amber,
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? Sp.ink : Sp.muted),
      trackColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? Sp.amber : Sp.inkHigh),
      trackOutlineColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? Sp.amber : Sp.line),
    ),
    sliderTheme: const SliderThemeData(
      activeTrackColor: Sp.amber,
      thumbColor: Sp.amber,
      inactiveTrackColor: Sp.inkHighest,
    ),
  );
}
