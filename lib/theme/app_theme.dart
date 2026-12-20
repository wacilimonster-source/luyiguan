import 'package:flutter/material.dart';

/// Typography shared by every screen and Material surface.
///
/// The Windows engine's default family is Segoe UI, which has no Han glyphs.
/// Leaving Chinese text to implicit fallback can mix Japanese-style glyph
/// variants with synthetic bold weights at small UI sizes. Bundling Noto Sans
/// SC gives the app deterministic Simplified Chinese shapes and real 400/500/
/// 700 weight faces on Windows and Android alike.
class AppFonts {
  AppFonts._();

  static const String sans = 'Noto Sans SC';
  static const List<String> fallback = <String>[
    'Microsoft YaHei UI',
    'Segoe UI',
    'Roboto',
  ];
}

class AppColors {
  static const Color bg = Color(0xFF0D1017);
  static const Color panel = Color(0xFF151A24);
  static const Color card = Color(0xFF1A202D);
  static const Color border = Color(0xFF283142);
  static const Color text = Color(0xFFE8EDF7);
  static const Color muted = Color(0xFF8E9BB5);
  static const Color accent = Color(0xFF5B8CFF);
  static const Color green = Color(0xFF2DD4BF);
  static const Color viewedBg = Color(0xFF062216);
  static const Color viewedBorder = Color(0xFF2A4A3A);
  static const Color viewedText = Color(0xFF86EFAC);
  static const Color amber = Color(0xFFF59E0B);
  static const Color danger = Color(0xFFEF4444);
}

ThemeData buildAppTheme() {
  final base = ThemeData(
    brightness: Brightness.dark,
    useMaterial3: true,
    fontFamily: AppFonts.sans,
    fontFamilyFallback: AppFonts.fallback,
  );
  return base.copyWith(
    scaffoldBackgroundColor: AppColors.bg,
    colorScheme: const ColorScheme.dark(
      primary: AppColors.accent,
      secondary: AppColors.green,
      surface: AppColors.panel,
      error: AppColors.danger,
      onPrimary: Colors.white,
      onSecondary: Color(0xFF05200E),
      onSurface: AppColors.text,
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: AppColors.bg,
      foregroundColor: AppColors.text,
      elevation: 0,
      scrolledUnderElevation: 0,
      surfaceTintColor: Colors.transparent,
      titleTextStyle: TextStyle(
        fontFamily: AppFonts.sans,
        fontFamilyFallback: AppFonts.fallback,
        color: AppColors.text,
        fontSize: 18,
        fontWeight: FontWeight.w600,
      ),
    ),
    cardTheme: CardThemeData(
      color: AppColors.card,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: AppColors.border, width: 1),
      ),
      margin: EdgeInsets.zero,
    ),
    dividerTheme: const DividerThemeData(
      color: AppColors.border,
      thickness: 1,
      space: 1,
    ),
    drawerTheme: const DrawerThemeData(
      backgroundColor: AppColors.panel,
      surfaceTintColor: Colors.transparent,
    ),
    bottomNavigationBarTheme: const BottomNavigationBarThemeData(
      backgroundColor: AppColors.panel,
      selectedItemColor: AppColors.accent,
      unselectedItemColor: AppColors.muted,
      type: BottomNavigationBarType.fixed,
      elevation: 0,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: AppColors.panel,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppColors.border),
      ),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: AppColors.panel,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: AppColors.card,
      contentTextStyle: const TextStyle(
        color: AppColors.text,
        fontFamily: AppFonts.sans,
        fontFamilyFallback: AppFonts.fallback,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: const BorderSide(color: AppColors.border),
      ),
      behavior: SnackBarBehavior.floating,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: AppColors.panel,
      hintStyle: const TextStyle(
        color: AppColors.muted,
        fontFamily: AppFonts.sans,
        fontFamilyFallback: AppFonts.fallback,
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: AppColors.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: AppColors.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: AppColors.accent),
      ),
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: AppColors.accent,
      linearTrackColor: AppColors.border,
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return Colors.white;
        return AppColors.muted;
      }),
      trackColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return AppColors.accent;
        return AppColors.card;
      }),
    ),
  );
}
