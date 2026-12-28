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
  Color get appBg => isDark ? AppTheme.darkBg : AppTheme.bg;
  Color get appSurface => isDark ? AppTheme.darkSurface : AppTheme.surface;
  Color get appSurfaceAlt =>
      isDark ? AppTheme.darkSurfaceAlt : AppTheme.surfaceAlt;
  Color get appBorder => isDark ? AppTheme.darkBorder : AppTheme.border;

  // Ink & controls
  Color get appInk => isDark ? AppTheme.darkInk : AppTheme.ink;
  Color get appInkMuted => isDark ? AppTheme.darkInkMuted : AppTheme.inkMuted;
  Color get appInkLight => isDark ? AppTheme.darkInkLight : AppTheme.inkLight;
  Color get appControlOutline =>
      isDark ? AppTheme.darkControlOutline : AppTheme.controlOutline;

  // Hero & highlight tokens
  Color get appHero => isDark ? AppTheme.darkHero : AppTheme.hero;
  Color get appHeroInk => AppTheme.heroInk;
  Color get appHeroMuted => AppTheme.heroMuted;
  Color get appLime => AppTheme.lime;
  Color get appOnLime => AppTheme.onLime;
  Color get appHeroAmber => AppTheme.heroAmber;

  // Primary button & selection
  Color get appButton => isDark ? AppTheme.darkButton : AppTheme.button;
  Color get appOnButton => isDark ? AppTheme.darkOnButton : AppTheme.onButton;
  Color get appSelected => isDark ? AppTheme.darkSelected : AppTheme.selected;

  // Accent (text, icons, spinners, thin strokes) & semantic status
  Color get appAccent => isDark ? AppTheme.darkAccent : AppTheme.accent;
  Color get appAccentLight =>
      isDark ? AppTheme.darkAccentLight : AppTheme.accentLight;
  Color get appSuccess => isDark ? AppTheme.darkSuccess : AppTheme.success;
  Color get appSuccessLight =>
      isDark ? AppTheme.darkSuccessLight : AppTheme.successLight;
  Color get appError => isDark ? AppTheme.darkError : AppTheme.error;
  Color get appErrorLight =>
      isDark ? AppTheme.darkErrorLight : AppTheme.errorLight;
  Color get appWarning => isDark ? AppTheme.darkWarning : AppTheme.warning;
  Color get appWarningLight =>
      isDark ? AppTheme.darkWarningLight : AppTheme.warningLight;

  /// Flat surfaces in both modes (kept for compatibility).
  List<BoxShadow> get appCardShadow => const [];

  /// Flat hero gradient (kept for compatibility).
  LinearGradient get appHeroGradient => LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [appHero, appHero],
  );
}

// ── Static colors (for places that can't use context, e.g. theme definitions) ──
class AppTheme {
  AppTheme._();

  // Light palette
  static const Color bg = Color(0xFFF4F7F5);
  static const Color surface = Color(0xFFFFFFFF);
  static const Color surfaceAlt = Color(0xFFEAF1EC);
  static const Color border = Color(0xFFE4EBE6);
  static const Color ink = Color(0xFF172B25);
  static const Color inkMuted = Color(0xFF55655D);
  static const Color inkLight = Color(0xFF74837B);
  static const Color controlOutline = Color(0xFF87958D);
  static const Color hero = Color(0xFF153F35);
  static const Color heroInk = Color(0xFFFFFFFF);
  static const Color heroMuted = Color(0xFFD3E3DC);
  static const Color lime = Color(0xFFD4F46E);
  static const Color onLime = Color(0xFF0D3029);
  static const Color heroAmber = Color(0xFFF2BA62);
  static const Color button = Color(0xFF153F35);
  static const Color onButton = Color(0xFFFFFFFF);
  static const Color accent = Color(0xFF0F6B41);
  static const Color selected = Color(0xFF188453);
  static const Color accentLight = surfaceAlt;
  static const Color success = Color(0xFF0F6B41);
  static const Color successLight = Color(0xFFE6F5EC);
  static const Color warning = Color(0xFF85500A);
  static const Color warningLight = Color(0xFFFFF4DF);
  static const Color error = Color(0xFFB03A3A);
  static const Color errorLight = Color(0xFFFCEDEC);

  // Dark palette
  static const Color darkBg = Color(0xFF0D1512);
  static const Color darkSurface = Color(0xFF16211D);
  static const Color darkSurfaceAlt = Color(0xFF213029);
  static const Color darkBorder = Color(0xFF2A3A33);
  static const Color darkInk = Color(0xFFEEF4F0);
  static const Color darkInkMuted = Color(0xFFA5B5AD);
  static const Color darkInkLight = Color(0xFF7C8D84);
  static const Color darkControlOutline = Color(0xFF7C8D84);
  static const Color darkHero = Color(0xFF1B4A3E);
  static const Color darkButton = Color(0xFFD4F46E);
  static const Color darkOnButton = Color(0xFF14231D);
  static const Color darkAccent = Color(0xFF66D9A0);
  static const Color darkSelected = Color(0xFF66D9A0);
  static const Color darkAccentLight = darkSurfaceAlt;
  static const Color darkSuccess = Color(0xFF66D9A0);
  static const Color darkSuccessLight = Color(0xFF163A2A);
  static const Color darkWarning = Color(0xFFF2BA62);
  static const Color darkWarningLight = Color(0xFF3B2D14);
  static const Color darkError = Color(0xFFF59A9A);
  static const Color darkErrorLight = Color(0xFF402426);

  static TextStyle sans({
    double? fontSize,
    FontWeight? fontWeight,
    Color? color,
    double? height,
    double? letterSpacing,
  }) => GoogleFonts.inter(
    fontSize: fontSize,
    fontWeight: fontWeight,
    color: color,
    height: height,
    letterSpacing: letterSpacing,
  );

  static final TextTheme _lightTextTheme = _buildTextTheme(ink, inkMuted);
  static final TextTheme _darkTextTheme = _buildTextTheme(darkInk, darkInkMuted);

  static TextTheme _buildTextTheme(Color color, Color muted) =>
      GoogleFonts.interTextTheme()
          .apply(bodyColor: color, displayColor: color)
          .copyWith(
            displayLarge: GoogleFonts.inter(
              fontSize: 32,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.6,
              color: color,
            ),
            displayMedium: GoogleFonts.inter(
              fontSize: 26,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.4,
              color: color,
            ),
            headlineMedium: GoogleFonts.inter(
              fontSize: 24,
              fontWeight: FontWeight.w600,
              letterSpacing: -0.4,
              color: color,
            ),
            titleLarge: GoogleFonts.inter(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: color,
            ),
            titleMedium: GoogleFonts.inter(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: color,
            ),
            bodyLarge: GoogleFonts.inter(
              fontSize: 14,
              fontWeight: FontWeight.w400,
              color: color,
            ),
            bodyMedium: GoogleFonts.inter(
              fontSize: 13,
              fontWeight: FontWeight.w400,
              color: muted,
            ),
            labelLarge: GoogleFonts.inter(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.1,
              color: color,
            ),
            labelSmall: GoogleFonts.inter(
              fontSize: 11,
              fontWeight: FontWeight.w400,
              letterSpacing: 0.2,
              color: muted,
            ),
          );

  static InputDecorationTheme _inputTheme({
    required Color fill,
    required Color borderCol,
    required Color hint,
    required Color focus,
    required Color errorCol,
  }) {
    final baseBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(color: borderCol),
    );
    return InputDecorationTheme(
      filled: true,
      fillColor: fill,
      border: baseBorder,
      enabledBorder: baseBorder,
      disabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: borderCol.withValues(alpha: 0.5)),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: focus, width: 1.6),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: errorCol),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: errorCol, width: 1.6),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      hintStyle: GoogleFonts.inter(fontSize: 14, color: hint),
      errorStyle: GoogleFonts.inter(fontSize: 12, color: errorCol),
    );
  }

  static ElevatedButtonThemeData _elevatedTheme(Color bgColor, Color fgColor) =>
      ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: bgColor,
          foregroundColor: fgColor,
          elevation: 0,
          shadowColor: Colors.transparent,
          minimumSize: const Size(64, 50),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          textStyle: GoogleFonts.inter(
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
      );

  static OutlinedButtonThemeData _outlinedTheme(Color fg, Color borderCol) =>
      OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: fg,
          side: BorderSide(color: borderCol),
          minimumSize: const Size(64, 50),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          textStyle: GoogleFonts.inter(
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
      );

  static final ThemeData light = ThemeData(
    useMaterial3: true,
    brightness: Brightness.light,
    colorScheme: ColorScheme.fromSeed(
      seedColor: hero,
      brightness: Brightness.light,
    ).copyWith(
      primary: button,
      onPrimary: onButton,
      secondary: accent,
      onSecondary: onButton,
      surface: surface,
      onSurface: ink,
      onSurfaceVariant: inkMuted,
      outline: controlOutline,
      outlineVariant: border,
      error: error,
      onError: Colors.white,
      primaryContainer: surfaceAlt,
      onPrimaryContainer: accent,
      secondaryContainer: surfaceAlt,
      onSecondaryContainer: accent,
    ),
    scaffoldBackgroundColor: bg,
    textTheme: _lightTextTheme,
    splashFactory: InkSparkle.splashFactory,
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: accent,
      selectionColor: accent.withValues(alpha: 0.22),
      selectionHandleColor: accent,
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: bg,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleSpacing: 20,
      titleTextStyle: GoogleFonts.inter(
        fontSize: 20,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.3,
        color: ink,
      ),
      iconTheme: const IconThemeData(color: ink, size: 22),
      actionsIconTheme: const IconThemeData(color: ink, size: 22),
    ),
    cardColor: surface,
    dividerColor: border,
    dividerTheme: const DividerThemeData(color: border, thickness: 1, space: 0),
    inputDecorationTheme: _inputTheme(
      fill: surface,
      borderCol: controlOutline,
      hint: inkLight,
      focus: selected,
      errorCol: error,
    ),
    elevatedButtonTheme: _elevatedTheme(button, onButton),
    outlinedButtonTheme: _outlinedTheme(ink, controlOutline),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: accent,
        minimumSize: const Size(44, 44),
        textStyle: GoogleFonts.inter(fontSize: 13, fontWeight: FontWeight.w600),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: surface,
      surfaceTintColor: Colors.transparent,
      modalBackgroundColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      titleTextStyle: GoogleFonts.inter(
        fontSize: 18,
        fontWeight: FontWeight.w600,
        color: ink,
      ),
      contentTextStyle: GoogleFonts.inter(
        fontSize: 14,
        color: inkMuted,
        height: 1.45,
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: ink,
      contentTextStyle: GoogleFonts.inter(fontSize: 13, color: Colors.white),
      actionTextColor: lime,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      behavior: SnackBarBehavior.floating,
      insetPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? onButton : controlOutline,
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? button : surfaceAlt,
      ),
      trackOutlineColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected)
            ? Colors.transparent
            : controlOutline,
      ),
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: accent,
      linearTrackColor: surfaceAlt,
      circularTrackColor: surfaceAlt,
    ),
    checkboxTheme: CheckboxThemeData(
      fillColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? button : Colors.transparent,
      ),
      checkColor: const WidgetStatePropertyAll(onButton),
      side: const BorderSide(color: controlOutline, width: 1.6),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: surface,
      selectedColor: button,
      disabledColor: surfaceAlt,
      side: const BorderSide(color: border),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      labelStyle: GoogleFonts.inter(
        fontSize: 13,
        fontWeight: FontWeight.w500,
        color: ink,
      ),
      secondaryLabelStyle: GoogleFonts.inter(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        color: onButton,
      ),
      checkmarkColor: onButton,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
    ),
  );

  static final ThemeData dark = ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: ColorScheme.fromSeed(
      seedColor: hero,
      brightness: Brightness.dark,
    ).copyWith(
      primary: darkButton,
      onPrimary: darkOnButton,
      secondary: darkAccent,
      onSecondary: darkOnButton,
      surface: darkSurface,
      onSurface: darkInk,
      onSurfaceVariant: darkInkMuted,
      outline: darkControlOutline,
      outlineVariant: darkBorder,
      error: darkError,
      onError: darkOnButton,
      primaryContainer: darkSurfaceAlt,
      onPrimaryContainer: darkAccent,
      secondaryContainer: darkSurfaceAlt,
      onSecondaryContainer: darkAccent,
    ),
    scaffoldBackgroundColor: darkBg,
    textTheme: _darkTextTheme,
    splashFactory: InkSparkle.splashFactory,
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: darkAccent,
      selectionColor: darkAccent.withValues(alpha: 0.24),
      selectionHandleColor: darkAccent,
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: darkBg,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleSpacing: 20,
      titleTextStyle: GoogleFonts.inter(
        fontSize: 20,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.3,
        color: darkInk,
      ),
      iconTheme: const IconThemeData(color: darkInk, size: 22),
      actionsIconTheme: const IconThemeData(color: darkInk, size: 22),
    ),
    cardColor: darkSurface,
    dividerColor: darkBorder,
    dividerTheme: const DividerThemeData(
      color: darkBorder,
      thickness: 1,
      space: 0,
    ),
    inputDecorationTheme: _inputTheme(
      fill: darkSurface,
      borderCol: darkControlOutline,
      hint: darkInkLight,
      focus: darkSelected,
      errorCol: darkError,
    ),
    elevatedButtonTheme: _elevatedTheme(darkButton, darkOnButton),
    outlinedButtonTheme: _outlinedTheme(darkInk, darkControlOutline),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: darkAccent,
        minimumSize: const Size(44, 44),
        textStyle: GoogleFonts.inter(fontSize: 13, fontWeight: FontWeight.w600),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: darkSurface,
      surfaceTintColor: Colors.transparent,
      modalBackgroundColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: darkSurface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      titleTextStyle: GoogleFonts.inter(
        fontSize: 18,
        fontWeight: FontWeight.w600,
        color: darkInk,
      ),
      contentTextStyle: GoogleFonts.inter(
        fontSize: 14,
        color: darkInkMuted,
        height: 1.45,
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: darkSurfaceAlt,
      contentTextStyle: GoogleFonts.inter(fontSize: 13, color: darkInk),
      actionTextColor: lime,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: darkBorder),
      ),
      behavior: SnackBarBehavior.floating,
      insetPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected)
            ? darkOnButton
            : darkControlOutline,
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? darkButton : darkSurfaceAlt,
      ),
      trackOutlineColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected)
            ? Colors.transparent
            : darkControlOutline,
      ),
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: darkAccent,
      linearTrackColor: darkSurfaceAlt,
      circularTrackColor: darkSurfaceAlt,
    ),
    checkboxTheme: CheckboxThemeData(
      fillColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected)
            ? darkButton
            : Colors.transparent,
      ),
      checkColor: const WidgetStatePropertyAll(darkOnButton),
      side: const BorderSide(color: darkControlOutline, width: 1.6),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: darkSurface,
      selectedColor: darkButton,
      disabledColor: darkSurfaceAlt,
      side: const BorderSide(color: darkBorder),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      labelStyle: GoogleFonts.inter(
        fontSize: 13,
        fontWeight: FontWeight.w500,
        color: darkInk,
      ),
      secondaryLabelStyle: GoogleFonts.inter(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        color: darkOnButton,
      ),
      checkmarkColor: darkOnButton,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
    ),
  );
}
