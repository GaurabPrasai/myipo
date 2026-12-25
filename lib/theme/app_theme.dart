import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

// ── Theme notifier (ChangeNotifier for app-wide theme mode) ───────────────────
class ThemeNotifier extends ChangeNotifier {
  ThemeMode _mode;
  ThemeNotifier(this._mode);

  ThemeMode get mode => _mode;

  void setMode(ThemeMode mode) {
    if (_mode == mode) return;
    _mode = mode;
    notifyListeners();
  }
}

// ── Semantic color extension on BuildContext ───────────────────────────────────
extension AppColors on BuildContext {
  bool get isDark => Theme.of(this).brightness == Brightness.dark;

  // Backgrounds
  Color get appBg =>
      isDark ? const Color(0xFF0E0E0D) : const Color(0xFFF6F5F1);
  Color get appSurface =>
      isDark ? const Color(0xFF191918) : const Color(0xFFFFFFFF);
  Color get appSurfaceAlt =>
      isDark ? const Color(0xFF242422) : const Color(0xFFF0EFE9);
  Color get appBorder =>
      isDark ? const Color(0xFF2F2F2B) : const Color(0xFFE4E2DA);

  // Ink
  Color get appInk =>
      isDark ? const Color(0xFFF3F1EC) : const Color(0xFF171614);
  Color get appInkMuted =>
      isDark ? const Color(0xFFA3A097) : const Color(0xFF67645C);
  Color get appInkLight =>
      isDark ? const Color(0xFF7C7970) : const Color(0xFF8A877D);

  // Semantic
  Color get appAccent =>
      isDark ? const Color(0xFF7B95FA) : const Color(0xFF3D5FE8);
  Color get appAccentLight =>
      isDark ? const Color(0xFF1C2852) : const Color(0xFFEBF0FF);
  Color get appSuccess => isDark ? const Color(0xFF4CC38A) : const Color(0xFF15803D);
  Color get appSuccessLight =>
      isDark ? const Color(0xFF102A1C) : const Color(0xFFE7F6EC);
  Color get appError => isDark ? const Color(0xFFFF7A70) : const Color(0xFFCC332B);
  Color get appErrorLight =>
      isDark ? const Color(0xFF331512) : const Color(0xFFFDECEA);
  Color get appWarning => isDark ? const Color(0xFFF0B35B) : const Color(0xFFB45309);
  Color get appWarningLight =>
      isDark ? const Color(0xFF2E210D) : const Color(0xFFFEF4DC);

  /// Soft lift used on cards in light mode; flat in dark mode.
  List<BoxShadow> get appCardShadow => isDark
      ? const []
      : const [
          BoxShadow(
            color: Color(0x0A1A1917),
            blurRadius: 20,
            offset: Offset(0, 8),
          ),
        ];

  /// Opaque hero gradient blending a tint of [appAccent] into [appSurface].
  LinearGradient get appHeroGradient => LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [
      Color.alphaBlend(
        appAccent.withValues(alpha: isDark ? 0.22 : 0.10),
        appSurface,
      ),
      appSurface,
    ],
  );
}

// ── Static colors (for places that can't use context, e.g. theme definitions) ──
class AppTheme {
  AppTheme._();

  // Light palette
  static const Color bg = Color(0xFFF6F5F1);
  static const Color surface = Color(0xFFFFFFFF);
  static const Color surfaceAlt = Color(0xFFF0EFE9);
  static const Color border = Color(0xFFE4E2DA);
  static const Color ink = Color(0xFF171614);
  static const Color inkMuted = Color(0xFF67645C);
  static const Color inkLight = Color(0xFF8A877D);
  static const Color accent = Color(0xFF3D5FE8);
  static const Color accentLight = Color(0xFFEBF0FF);
  static const Color success = Color(0xFF15803D);
  static const Color successLight = Color(0xFFE7F6EC);
  static const Color error = Color(0xFFCC332B);
  static const Color errorLight = Color(0xFFFDECEA);
  static const Color warning = Color(0xFFB45309);
  static const Color warningLight = Color(0xFFFEF4DC);

  // Dark palette
  static const Color darkBg = Color(0xFF0E0E0D);
  static const Color darkSurface = Color(0xFF191918);
  static const Color darkSurfaceAlt = Color(0xFF242422);
  static const Color darkBorder = Color(0xFF2F2F2B);
  static const Color darkInk = Color(0xFFF3F1EC);
  static const Color darkInkMuted = Color(0xFFA3A097);
  static const Color darkInkLight = Color(0xFF7C7970);
  static const Color darkAccent = Color(0xFF7B95FA);
  static const Color darkAccentLight = Color(0xFF1C2852);
  static const Color darkSuccess = Color(0xFF4CC38A);
  static const Color darkSuccessLight = Color(0xFF102A1C);
  static const Color darkError = Color(0xFFFF7A70);
  static const Color darkErrorLight = Color(0xFF331512);
  static const Color darkWarning = Color(0xFFF0B35B);
  static const Color darkWarningLight = Color(0xFF2E210D);

  static TextStyle sans({
    double? fontSize,
    FontWeight? fontWeight,
    Color? color,
    double? height,
    double? letterSpacing,
  }) => GoogleFonts.dmSans(
    fontSize: fontSize,
    fontWeight: fontWeight,
    color: color,
    height: height,
    letterSpacing: letterSpacing,
  );

  static final TextTheme _lightTextTheme = _buildTextTheme(ink, inkMuted);
  static final TextTheme _darkTextTheme = _buildTextTheme(darkInk, darkInkMuted);

  static TextTheme _buildTextTheme(Color color, Color muted) =>
      GoogleFonts.dmSansTextTheme().copyWith(
        displayLarge: GoogleFonts.dmSans(
          fontSize: 34,
          fontWeight: FontWeight.w800,
          letterSpacing: -0.8,
          color: color,
        ),
        displayMedium: GoogleFonts.dmSans(
          fontSize: 28,
          fontWeight: FontWeight.w800,
          letterSpacing: -0.5,
          color: color,
        ),
        headlineMedium: GoogleFonts.dmSans(
          fontSize: 22,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.3,
          color: color,
        ),
        titleLarge: GoogleFonts.dmSans(
          fontSize: 17,
          fontWeight: FontWeight.w700,
          color: color,
        ),
        titleMedium: GoogleFonts.dmSans(
          fontSize: 15,
          fontWeight: FontWeight.w600,
          color: color,
        ),
        bodyLarge: GoogleFonts.dmSans(
          fontSize: 15,
          fontWeight: FontWeight.w400,
          color: color,
        ),
        bodyMedium: GoogleFonts.dmSans(
          fontSize: 13,
          fontWeight: FontWeight.w400,
          color: muted,
        ),
        labelLarge: GoogleFonts.dmSans(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.1,
          color: color,
        ),
        labelSmall: GoogleFonts.dmMono(
          fontSize: 11,
          fontWeight: FontWeight.w400,
          letterSpacing: 0.4,
          color: muted,
        ),
      );

  static InputDecorationTheme _inputTheme(
    Color fill,
    Color borderCol,
    Color hint,
    Color focus,
  ) {
    final baseBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: borderCol),
    );
    return InputDecorationTheme(
      filled: true,
      fillColor: fill,
      border: baseBorder,
      enabledBorder: baseBorder,
      disabledBorder: baseBorder,
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: focus, width: 1.6),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: error),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: error, width: 1.6),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      hintStyle: GoogleFonts.dmSans(fontSize: 14, color: hint),
    );
  }

  static ElevatedButtonThemeData _elevatedTheme(Color bgColor, Color fgColor) =>
      ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: bgColor,
          foregroundColor: fgColor,
          elevation: 0,
          shadowColor: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 15),
          textStyle: GoogleFonts.dmSans(fontSize: 14, fontWeight: FontWeight.w700),
        ),
      );

  static OutlinedButtonThemeData _outlinedTheme(Color fg, Color borderCol) =>
      OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: fg,
          side: BorderSide(color: borderCol),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 15),
          textStyle: GoogleFonts.dmSans(fontSize: 14, fontWeight: FontWeight.w600),
        ),
      );

  static final ThemeData light = ThemeData(
    useMaterial3: true,
    brightness: Brightness.light,
    colorScheme: ColorScheme.fromSeed(
      seedColor: accent,
      brightness: Brightness.light,
      surface: surface,
    ),
    scaffoldBackgroundColor: bg,
    textTheme: _lightTextTheme,
    splashFactory: InkSparkle.splashFactory,
    appBarTheme: AppBarTheme(
      backgroundColor: bg,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleSpacing: 20,
      titleTextStyle: GoogleFonts.dmSans(
        fontSize: 20,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.3,
        color: ink,
      ),
      iconTheme: const IconThemeData(color: ink, size: 22),
      actionsIconTheme: const IconThemeData(color: ink, size: 22),
    ),
    cardColor: surface,
    dividerColor: border,
    dividerTheme: const DividerThemeData(color: border, thickness: 1, space: 0),
    inputDecorationTheme: _inputTheme(surfaceAlt, border, inkLight, accent),
    elevatedButtonTheme: _elevatedTheme(accent, Colors.white),
    outlinedButtonTheme: _outlinedTheme(ink, border),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: accent,
        textStyle: GoogleFonts.dmSans(fontSize: 13, fontWeight: FontWeight.w700),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: surface,
      surfaceTintColor: Colors.transparent,
      modalBackgroundColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      titleTextStyle: GoogleFonts.dmSans(
        fontSize: 18,
        fontWeight: FontWeight.w700,
        color: ink,
      ),
      contentTextStyle: GoogleFonts.dmSans(
        fontSize: 14,
        color: inkMuted,
        height: 1.45,
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: ink,
      contentTextStyle: GoogleFonts.dmSans(fontSize: 13, color: surface),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      behavior: SnackBarBehavior.floating,
      insetPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? surface : inkLight,
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? accent : border,
      ),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
  );

  static final ThemeData dark = ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: ColorScheme.fromSeed(
      seedColor: accent,
      brightness: Brightness.dark,
      surface: darkSurface,
    ),
    scaffoldBackgroundColor: darkBg,
    textTheme: _darkTextTheme,
    splashFactory: InkSparkle.splashFactory,
    appBarTheme: AppBarTheme(
      backgroundColor: darkBg,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleSpacing: 20,
      titleTextStyle: GoogleFonts.dmSans(
        fontSize: 20,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.3,
        color: darkInk,
      ),
      iconTheme: const IconThemeData(color: darkInk, size: 22),
      actionsIconTheme: const IconThemeData(color: darkInk, size: 22),
    ),
    cardColor: darkSurface,
    dividerColor: darkBorder,
    dividerTheme: const DividerThemeData(color: darkBorder, thickness: 1, space: 0),
    inputDecorationTheme: _inputTheme(
      darkSurfaceAlt,
      darkBorder,
      darkInkLight,
      darkAccent,
    ),
    elevatedButtonTheme: _elevatedTheme(accent, Colors.white),
    outlinedButtonTheme: _outlinedTheme(darkInk, darkBorder),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: darkAccent,
        textStyle: GoogleFonts.dmSans(fontSize: 13, fontWeight: FontWeight.w700),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: darkSurface,
      surfaceTintColor: Colors.transparent,
      modalBackgroundColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: darkSurface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      titleTextStyle: GoogleFonts.dmSans(
        fontSize: 18,
        fontWeight: FontWeight.w700,
        color: darkInk,
      ),
      contentTextStyle: GoogleFonts.dmSans(
        fontSize: 14,
        color: darkInkMuted,
        height: 1.45,
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: darkSurfaceAlt,
      contentTextStyle: GoogleFonts.dmSans(fontSize: 13, color: darkInk),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      behavior: SnackBarBehavior.floating,
      insetPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? Colors.white : darkInkLight,
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? accent : darkBorder,
      ),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
  );
}
