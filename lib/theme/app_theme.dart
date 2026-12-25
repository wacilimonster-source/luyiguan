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
  static const Color panel = Color(0xFF131822);
  static const Color card = Color(0xFF181F2C);
  static const Color cardHover = Color(0xFF1F2838);
  static const Color border = Color(0xFF252E3F);
  static const Color borderBright = Color(0xFF384660);
  static const Color text = Color(0xFFEDF1F8);
  static const Color muted = Color(0xFF8B98B2);
  static const Color accent = Color(0xFF5B8CFF);
  static const Color green = Color(0xFF2DD4BF);
  static const Color viewedBg = Color(0xFF062216);
  static const Color viewedBorder = Color(0xFF234234);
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
        fontSize: 17,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.1,
      ),
    ),
    cardTheme: CardThemeData(
      color: AppColors.card,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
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
      selectedLabelStyle: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
      unselectedLabelStyle: TextStyle(fontSize: 11),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: AppColors.card,
      surfaceTintColor: Colors.transparent,
      elevation: 8,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: AppColors.borderBright),
      ),
      textStyle: const TextStyle(
        color: AppColors.text,
        fontSize: 13.5,
        fontFamily: AppFonts.sans,
        fontFamilyFallback: AppFonts.fallback,
      ),
    ),
    chipTheme: base.chipTheme.copyWith(
      backgroundColor: AppColors.panel,
      selectedColor: AppColors.accent.withValues(alpha: 0.2),
      side: const BorderSide(color: AppColors.border),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
      labelStyle: const TextStyle(
        color: AppColors.text,
        fontSize: 12,
        fontFamily: AppFonts.sans,
        fontFamilyFallback: AppFonts.fallback,
      ),
      checkmarkColor: AppColors.accent,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 0),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: AppColors.cardHover,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.borderBright),
      ),
      textStyle: const TextStyle(
        color: AppColors.text,
        fontSize: 12,
        fontFamily: AppFonts.sans,
        fontFamilyFallback: AppFonts.fallback,
      ),
      waitDuration: const Duration(milliseconds: 450),
    ),
    scrollbarTheme: ScrollbarThemeData(
      thumbColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.hovered) ||
            states.contains(WidgetState.dragged)) {
          return AppColors.muted.withValues(alpha: 0.55);
        }
        return AppColors.muted.withValues(alpha: 0.25);
      }),
      radius: const Radius.circular(999),
      thickness: WidgetStateProperty.all(6),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: AppColors.text,
        side: const BorderSide(color: AppColors.border),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: AppColors.panel,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppColors.borderBright),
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
      backgroundColor: AppColors.cardHover,
      contentTextStyle: const TextStyle(
        color: AppColors.text,
        fontFamily: AppFonts.sans,
        fontFamilyFallback: AppFonts.fallback,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: const BorderSide(color: AppColors.borderBright),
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
