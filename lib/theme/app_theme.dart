import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

// ── Theme notifier (ChangeNotifier for app-wide dark/light toggle) ─────────────
class ThemeNotifier extends ChangeNotifier {
  ThemeMode _mode;
  ThemeNotifier(bool isDark) : _mode = isDark ? ThemeMode.dark : ThemeMode.light;

  ThemeMode get mode => _mode;
  bool get isDark => _mode == ThemeMode.dark;

  void toggle() {
    _mode = isDark ? ThemeMode.light : ThemeMode.dark;
    notifyListeners();
  }

  void setDark(bool v) {
    _mode = v ? ThemeMode.dark : ThemeMode.light;
    notifyListeners();
  }
}

// ── Semantic color extension on BuildContext ───────────────────────────────────
extension AppColors on BuildContext {
  bool get isDark => Theme.of(this).brightness == Brightness.dark;

  // Backgrounds
  Color get appBg        => isDark ? const Color(0xFF0F0F0E) : const Color(0xFFF7F6F3);
  Color get appSurface   => isDark ? const Color(0xFF1C1C1A) : const Color(0xFFFFFFFF);
  Color get appSurfaceAlt=> isDark ? const Color(0xFF252523) : const Color(0xFFF0EFE9);
  Color get appBorder    => isDark ? const Color(0xFF2E2E2B) : const Color(0xFFE5E4DE);

  // Ink
  Color get appInk       => isDark ? const Color(0xFFF2F1EE) : const Color(0xFF1A1917);
  Color get appInkMuted  => isDark ? const Color(0xFF8A8880) : const Color(0xFF8A8880);
  Color get appInkLight  => isDark ? const Color(0xFF4A4845) : const Color(0xFFB8B6B0);

  // Semantic
  Color get appAccent      => const Color(0xFF2D5BE3);
  Color get appAccentLight => isDark ? const Color(0xFF1A2A52) : const Color(0xFFEBF0FF);
  Color get appSuccess     => const Color(0xFF1A7F4B);
  Color get appSuccessLight=> isDark ? const Color(0xFF0D2E1C) : const Color(0xFFE8F5EE);
  Color get appError       => const Color(0xFFD0342C);
  Color get appErrorLight  => isDark ? const Color(0xFF2E1210) : const Color(0xFFFCECEB);
  Color get appWarning     => const Color(0xFFB45309);
  Color get appWarningLight=> isDark ? const Color(0xFF2A1A05) : const Color(0xFFFEF3C7);
}

// ── Static colors (for places that can't use context, e.g. theme definitions) ──
class AppTheme {
  AppTheme._();

  // Light palette
  static const Color bg          = Color(0xFFF7F6F3);
  static const Color surface     = Color(0xFFFFFFFF);
  static const Color surfaceAlt  = Color(0xFFF0EFE9);
  static const Color border      = Color(0xFFE5E4DE);
  static const Color ink         = Color(0xFF1A1917);
  static const Color inkMuted    = Color(0xFF8A8880);
  static const Color inkLight    = Color(0xFFB8B6B0);
  static const Color accent      = Color(0xFF2D5BE3);
  static const Color accentLight = Color(0xFFEBF0FF);
  static const Color success     = Color(0xFF1A7F4B);
  static const Color successLight= Color(0xFFE8F5EE);
  static const Color error       = Color(0xFFD0342C);
  static const Color errorLight  = Color(0xFFFCECEB);
  static const Color warning     = Color(0xFFB45309);
  static const Color warningLight= Color(0xFFFEF3C7);

  // Dark palette
  static const Color darkBg          = Color(0xFF0F0F0E);
  static const Color darkSurface     = Color(0xFF1C1C1A);
  static const Color darkSurfaceAlt  = Color(0xFF252523);
  static const Color darkBorder      = Color(0xFF2E2E2B);
  static const Color darkInk         = Color(0xFFF2F1EE);
  static const Color darkInkMuted    = Color(0xFF8A8880);
  static const Color darkInkLight    = Color(0xFF4A4845);
  static const Color darkAccentLight = Color(0xFF1A2A52);
  static const Color darkSuccessLight= Color(0xFF0D2E1C);
  static const Color darkErrorLight  = Color(0xFF2E1210);
  static const Color darkWarningLight= Color(0xFF2A1A05);

  // ✅ CACHE: Build text themes ONCE at app start, reuse them
  static late final TextTheme _lightTextTheme = _buildTextTheme(ink);
  static late final TextTheme _darkTextTheme = _buildTextTheme(darkInk);

  // ✅ Build text theme once - GoogleFonts I/O happens only once
  static TextTheme _buildTextTheme(Color color) =>
      GoogleFonts.dmSansTextTheme().copyWith(
        displayLarge: GoogleFonts.dmSans(fontSize: 32, fontWeight: FontWeight.w700, letterSpacing: -0.5, color: color),
        headlineMedium: GoogleFonts.dmSans(fontSize: 22, fontWeight: FontWeight.w600, letterSpacing: -0.3, color: color),
        titleLarge: GoogleFonts.dmSans(fontSize: 17, fontWeight: FontWeight.w600, color: color),
        titleMedium: GoogleFonts.dmSans(fontSize: 15, fontWeight: FontWeight.w500, color: color),
        bodyLarge: GoogleFonts.dmSans(fontSize: 15, fontWeight: FontWeight.w400, color: color),
        bodyMedium: GoogleFonts.dmSans(fontSize: 13, fontWeight: FontWeight.w400, color: inkMuted),
        labelLarge: GoogleFonts.dmSans(fontSize: 13, fontWeight: FontWeight.w600, letterSpacing: 0.2, color: color),
        labelSmall: GoogleFonts.dmMono(fontSize: 11, fontWeight: FontWeight.w400, letterSpacing: 0.5, color: inkMuted),
      );

  static InputDecorationTheme _inputTheme(Color fill, Color borderCol, Color hint) =>
      InputDecorationTheme(
        filled: true,
        fillColor: fill,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: borderCol)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: borderCol)),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: accent, width: 1.5)),
        errorBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: error)),
        focusedErrorBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: error, width: 1.5)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        hintStyle: GoogleFonts.dmSans(fontSize: 14, color: hint),
      );

  // ✅ Return CACHED light theme - no GoogleFonts I/O on theme switch
  static ThemeData get light => ThemeData(
    useMaterial3: true,
    brightness: Brightness.light,
    colorScheme: ColorScheme.fromSeed(seedColor: accent, brightness: Brightness.light, surface: surface),
    scaffoldBackgroundColor: bg,
    textTheme: _lightTextTheme, // ✅ Use cached instance instead of _buildTextTheme(ink)
    appBarTheme: AppBarTheme(
      backgroundColor: bg, elevation: 0, scrolledUnderElevation: 0, centerTitle: false,
      titleTextStyle: GoogleFonts.dmSans(fontSize: 17, fontWeight: FontWeight.w600, color: ink),
      iconTheme: const IconThemeData(color: ink),
    ),
    cardColor: surface,
    dividerColor: border,
    dividerTheme: const DividerThemeData(color: border, thickness: 1, space: 0),
    inputDecorationTheme: _inputTheme(surfaceAlt, border, inkLight),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: ink, foregroundColor: surface, elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        textStyle: GoogleFonts.dmSans(fontSize: 14, fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: ink, side: const BorderSide(color: border),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        textStyle: GoogleFonts.dmSans(fontSize: 14, fontWeight: FontWeight.w600),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: ink,
      contentTextStyle: GoogleFonts.dmSans(fontSize: 13, color: surface),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      behavior: SnackBarBehavior.floating,
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? surface : inkLight),
      trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? accent : border),
    ),
  );

  // ✅ Return CACHED dark theme - no GoogleFonts I/O on theme switch
  static ThemeData get dark => ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: ColorScheme.fromSeed(seedColor: accent, brightness: Brightness.dark, surface: darkSurface),
    scaffoldBackgroundColor: darkBg,
    textTheme: _darkTextTheme, // ✅ Use cached instance instead of _buildTextTheme(darkInk)
    appBarTheme: AppBarTheme(
      backgroundColor: darkBg, elevation: 0, scrolledUnderElevation: 0, centerTitle: false,
      titleTextStyle: GoogleFonts.dmSans(fontSize: 17, fontWeight: FontWeight.w600, color: darkInk),
      iconTheme: const IconThemeData(color: darkInk),
    ),
    cardColor: darkSurface,
    dividerColor: darkBorder,
    dividerTheme: const DividerThemeData(color: darkBorder, thickness: 1, space: 0),
    inputDecorationTheme: _inputTheme(darkSurfaceAlt, darkBorder, darkInkLight),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: accent, foregroundColor: Colors.white, elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        textStyle: GoogleFonts.dmSans(fontSize: 14, fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: darkInk, side: const BorderSide(color: darkBorder),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        textStyle: GoogleFonts.dmSans(fontSize: 14, fontWeight: FontWeight.w600),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: darkSurface,
      contentTextStyle: GoogleFonts.dmSans(fontSize: 13, color: darkInk),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      behavior: SnackBarBehavior.floating,
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Colors.white : darkInkLight),
      trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? accent : darkBorder),
    ),
  );
}