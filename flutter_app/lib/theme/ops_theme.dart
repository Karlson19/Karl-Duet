import 'package:flutter/material.dart';

/// Carbon Editorial × Swiss Precision Telemetry palette for Karl Duet.
/// Matte high-contrast surfaces, crisp 1px hairlines, restrained warm terracotta accent.
class OpsColors {
  // Matte Carbon Surfaces (Dark — AMOLED native)
  static const Color bgDark = Color(0xFF09090B);
  static const Color surfaceDark = Color(0xFF111114);
  static const Color surfaceElevatedDark = Color(0xFF18181D);
  static const Color borderDark = Color(0xFF23232A);
  static const Color inkDark = Color(0xFFF4F4F6);
  static const Color inkMutedDark = Color(0xFF8C8C98);

  // Warm Alabaster Editorial Surfaces (Light — Claude paper)
  static const Color bgLight = Color(0xFFFAF8F5);
  static const Color surfaceLight = Color(0xFFFFFFFF);
  static const Color surfaceElevatedLight = Color(0xFFF2EFE9);
  static const Color borderLight = Color(0xFFE4E0D8);
  static const Color inkLight = Color(0xFF141413);
  static const Color inkMutedLight = Color(0xFF6B6A64);

  // Signature Warm Accent + Disciplined Functional Telemetry Colors
  static const Color accent = Color(0xFFE07352); // Signature Claude Terracotta
  static const Color vip = Color(0xFFE07352); // VIP / Duet signature
  static const Color actNow = Color(0xFFEF4444); // Critical signal red
  static const Color watch = Color(0xFFEAB308); // Instrument amber
  static const Color healthy = Color(0xFF22C55E); // Precision emerald
  static const Color human = Color(0xFF60A5FA); // Cool steel blue (info / human)
  static const Color fyi = Color(0xFF71717A); // Neutral zinc

  static Color forCategory(String category) {
    switch (category) {
      case 'noc_act_now':
      case 'act_now':
        return actNow;
      case 'noc_watch':
      case 'watch':
        return watch;
      case 'vip':
        return vip;
      case 'human':
        return human;
      default:
        return fyi;
    }
  }

  static String labelForCategory(String category) {
    switch (category) {
      case 'noc_act_now':
      case 'act_now':
        return 'Act now';
      case 'noc_watch':
      case 'watch':
        return 'Worth watching';
      case 'noc_fyi':
      case 'fyi':
        return 'Routine';
      case 'vip':
        return 'VIP';
      case 'human':
        return 'Person';
      default:
        return category.replaceAll('_', ' ');
    }
  }

  static Color forTone(String tone) {
    switch (tone) {
      case 'good':
        return healthy;
      case 'bad':
        return actNow;
      case 'warn':
        return watch;
      default:
        return fyi;
    }
  }
}

class OpsTheme {
  /// Named everywhere, or buttons fall back to whatever font the phone maker chose.
  static const _family = 'Roboto';

  static ThemeData dark() {
    const scheme = ColorScheme.dark(
      primary: OpsColors.accent,
      onPrimary: Color(0xFF09090B),
      secondary: OpsColors.human,
      onSecondary: Color(0xFF09090B),
      tertiary: OpsColors.healthy,
      error: OpsColors.actNow,
      surface: OpsColors.surfaceDark,
      onSurface: OpsColors.inkDark,
      outline: OpsColors.borderDark,
      surfaceContainerHighest: OpsColors.surfaceElevatedDark,
    );
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: scheme,
      scaffoldBackgroundColor: OpsColors.bgDark,
      textTheme: _buildTextTheme(Brightness.dark),
      cardTheme: CardThemeData(
        color: OpsColors.surfaceDark,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: OpsColors.borderDark, width: 1),
        ),
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: OpsColors.bgDark,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          fontFamily: _family,
          color: OpsColors.inkDark,
          fontSize: 18,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.4,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: OpsColors.inkDark,
          foregroundColor: OpsColors.bgDark,
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          textStyle: const TextStyle(fontFamily: _family, fontWeight: FontWeight.w600, fontSize: 13.5, letterSpacing: -0.1),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: OpsColors.inkDark,
          side: const BorderSide(color: OpsColors.borderDark),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          textStyle: const TextStyle(fontFamily: _family, fontWeight: FontWeight.w600, fontSize: 13),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: OpsColors.surfaceDark,
        selectedColor: OpsColors.accent.withValues(alpha: 0.14),
        side: const BorderSide(color: OpsColors.borderDark),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        labelStyle: const TextStyle(fontFamily: _family, fontSize: 12, fontWeight: FontWeight.w500, color: OpsColors.inkDark),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) return OpsColors.surfaceElevatedDark;
            return OpsColors.surfaceDark;
          }),
          foregroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) return OpsColors.inkDark;
            return OpsColors.inkMutedDark;
          }),
          side: WidgetStateProperty.all(const BorderSide(color: OpsColors.borderDark)),
          shape: WidgetStateProperty.all(
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
          textStyle: WidgetStateProperty.all(
            const TextStyle(fontFamily: _family, fontSize: 12.5, fontWeight: FontWeight.w600),
          ),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: OpsColors.surfaceElevatedDark,
        hintStyle: const TextStyle(fontFamily: _family, color: OpsColors.inkMutedDark, fontSize: 13.5),
        labelStyle: const TextStyle(fontFamily: _family, color: OpsColors.inkMutedDark, fontSize: 13),
        helperStyle: const TextStyle(fontFamily: _family, color: OpsColors.inkMutedDark, fontSize: 13),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: OpsColors.borderDark),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: OpsColors.borderDark),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: OpsColors.accent, width: 1.2),
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((s) =>
            s.contains(WidgetState.selected) ? OpsColors.bgDark : OpsColors.inkMutedDark),
        trackColor: WidgetStateProperty.resolveWith((s) =>
            s.contains(WidgetState.selected) ? OpsColors.accent : OpsColors.surfaceElevatedDark),
        trackOutlineColor: WidgetStateProperty.all(OpsColors.borderDark),
      ),
      dividerTheme: const DividerThemeData(color: OpsColors.borderDark, thickness: 1, space: 1),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: OpsColors.surfaceElevatedDark,
        contentTextStyle: const TextStyle(fontFamily: _family, color: OpsColors.inkDark, fontSize: 13),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: const BorderSide(color: OpsColors.borderDark),
        ),
      ),
    );
  }

  static ThemeData light() {
    const scheme = ColorScheme.light(
      primary: Color(0xFFB5492B),
      onPrimary: Colors.white,
      secondary: Color(0xFF2563EB),
      tertiary: OpsColors.healthy,
      error: Color(0xFFDC2626),
      surface: OpsColors.surfaceLight,
      onSurface: OpsColors.inkLight,
      outline: OpsColors.borderLight,
      surfaceContainerHighest: OpsColors.surfaceElevatedLight,
    );
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      colorScheme: scheme,
      scaffoldBackgroundColor: OpsColors.bgLight,
      textTheme: _buildTextTheme(Brightness.light),
      cardTheme: CardThemeData(
        color: OpsColors.surfaceLight,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: OpsColors.borderLight, width: 1),
        ),
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: OpsColors.bgLight,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          fontFamily: _family,
          color: OpsColors.inkLight,
          fontSize: 18,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.4,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: OpsColors.inkLight,
          foregroundColor: OpsColors.bgLight,
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          textStyle: const TextStyle(fontFamily: _family, fontWeight: FontWeight.w600, fontSize: 13.5),
        ),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((s) =>
            s.contains(WidgetState.selected) ? Colors.white : OpsColors.inkMutedLight),
        trackColor: WidgetStateProperty.resolveWith((s) =>
            s.contains(WidgetState.selected) ? const Color(0xFFB5492B) : OpsColors.surfaceElevatedLight),
        trackOutlineColor: WidgetStateProperty.resolveWith((s) =>
            s.contains(WidgetState.selected) ? Colors.transparent : OpsColors.inkMutedLight),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: OpsColors.inkLight,
          side: const BorderSide(color: OpsColors.borderLight),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          textStyle: const TextStyle(fontFamily: _family, fontWeight: FontWeight.w600, fontSize: 13),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: OpsColors.surfaceLight,
        selectedColor: const Color(0xFFB5492B).withValues(alpha: 0.12),
        side: const BorderSide(color: OpsColors.borderLight),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        labelStyle: const TextStyle(fontFamily: _family, fontSize: 12, fontWeight: FontWeight.w500, color: OpsColors.inkLight),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: OpsColors.surfaceElevatedLight,
        hintStyle: const TextStyle(fontFamily: _family, color: OpsColors.inkMutedLight, fontSize: 13.5),
        labelStyle: const TextStyle(fontFamily: _family, color: OpsColors.inkMutedLight, fontSize: 13),
        helperStyle: const TextStyle(fontFamily: _family, color: OpsColors.inkMutedLight, fontSize: 13),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: OpsColors.borderLight),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: OpsColors.borderLight),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: Color(0xFFB5492B), width: 1.2),
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      ),
      dividerTheme: const DividerThemeData(color: OpsColors.borderLight, thickness: 1, space: 1),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: OpsColors.inkLight,
        contentTextStyle: const TextStyle(fontFamily: _family, color: OpsColors.bgLight, fontSize: 13),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }

  static TextTheme _buildTextTheme(Brightness brightness) {
    final ink = brightness == Brightness.dark ? OpsColors.inkDark : OpsColors.inkLight;
    final muted = brightness == Brightness.dark ? OpsColors.inkMutedDark : OpsColors.inkMutedLight;
    return TextTheme(
      headlineMedium: TextStyle(
        color: ink,
        fontSize: 28,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.9,
        height: 1.15,
      ),
      headlineSmall: TextStyle(
        color: ink,
        fontSize: 22,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.6,
        height: 1.2,
      ),
      titleLarge: TextStyle(
        color: ink,
        fontSize: 18,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.4,
      ),
      titleMedium: TextStyle(
        color: ink,
        fontSize: 15.5,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.25,
      ),
      titleSmall: TextStyle(
        color: ink,
        fontSize: 14,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.15,
      ),
      bodyLarge: TextStyle(color: ink, fontSize: 15, height: 1.48, letterSpacing: 0),
      bodyMedium: TextStyle(color: ink, fontSize: 14, height: 1.45, letterSpacing: 0),
      bodySmall: TextStyle(color: muted, fontSize: 13, height: 1.4, letterSpacing: 0),
      labelMedium: TextStyle(color: muted, fontSize: 12.5, fontWeight: FontWeight.w600, letterSpacing: 0),
      labelSmall: TextStyle(color: muted, fontSize: 12, fontWeight: FontWeight.w600, letterSpacing: 0),
    );
  }
}
