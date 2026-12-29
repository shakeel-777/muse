import 'package:flutter/material.dart';

class MuseMotion {
  static const Duration fast = Duration(milliseconds: 140);
  static const Duration medium = Duration(milliseconds: 220);
  static const Duration stage = Duration(milliseconds: 300);
  static const Curve easeOut = Cubic(0.23, 1.0, 0.32, 1.0);
  static const Curve drawer = Cubic(0.32, 0.72, 0.0, 1.0);
}

class MuseRadius {
  static const double tile = 8;
  static const double pane = 12;
  static const double card = 14;
  static const double sheet = 22;
}

class MuseFonts {
  static const String body = 'PlusJakartaSans';
  static const String display = 'BricolageGrotesque';
}

@immutable
class MusePalette extends ThemeExtension<MusePalette> {
  final Color frame;
  final Color canvas;
  final Color surface;
  final Color surfaceElevated;
  final Color border;
  final Color ink;
  final Color inkMuted;
  final Color amberAccent;
  final Color inkOnAccent;
  final Color coralLiked;
  final Color tealOffline;
  final Color cobaltStream;
  final Color danger;

  const MusePalette({
    required this.frame,
    required this.canvas,
    required this.surface,
    required this.surfaceElevated,
    required this.border,
    required this.ink,
    required this.inkMuted,
    required this.amberAccent,
    required this.inkOnAccent,
    required this.coralLiked,
    required this.tealOffline,
    required this.cobaltStream,
    required this.danger,
  });

  static const MusePalette dark = MusePalette(
    frame: Color(0xFF070709),
    canvas: Color(0xFF101014),
    surface: Color(0xFF18181E),
    surfaceElevated: Color(0xFF22222A),
    border: Color(0xFF25252E),
    ink: Color(0xFFF8F8FA),
    inkMuted: Color(0xFF9B9BA8),
    amberAccent: Color(0xFFF5B73B),
    inkOnAccent: Color(0xFF11100C),
    coralLiked: Color(0xFFF45B7A),
    tealOffline: Color(0xFF34D399),
    cobaltStream: Color(0xFF60A5FA),
    danger: Color(0xFFEF5350),
  );

  static const MusePalette light = MusePalette(
    frame: Color(0xFFEBEAE6),
    canvas: Color(0xFFFFFFFF),
    surface: Color(0xFFF5F4F0),
    surfaceElevated: Color(0xFFEAE8E1),
    border: Color(0xFFE2DFD7),
    ink: Color(0xFF121216),
    inkMuted: Color(0xFF585864),
    amberAccent: Color(0xFF9E5100),
    inkOnAccent: Color(0xFFFFFFFF),
    coralLiked: Color(0xFFC82848),
    tealOffline: Color(0xFF0D6E4F),
    cobaltStream: Color(0xFF1D5CD6),
    danger: Color(0xFFC62828),
  );

  bool get isDark => canvas.computeLuminance() < 0.2;

  /// Subtle rim highlight for focal artwork and active frames.
  Color get bezelHighlight => isDark
      ? Colors.white.withValues(alpha: 0.08)
      : Colors.black.withValues(alpha: 0.08);

  /// Clean vertical ambient header tint based on time of day when no album art is active.
  (String greeting, Color wash) timeOfDayAtmosphere() {
    final h = DateTime.now().hour;
    if (h >= 5 && h < 12) {
      return ('Good morning', const Color(0xFF9A6820));
    }
    if (h >= 12 && h < 17) {
      return ('Good afternoon', const Color(0xFF1D6B62));
    }
    if (h >= 17 && h < 21) {
      return ('Good evening', const Color(0xFF7B3548));
    }
    return ('Late night', const Color(0xFF2A3B6E));
  }

  /// Restrained archival vinyl-sleeve color duo for playlists without cover art.
  (Color, Color) sleeveColorsFor(String seed) {
    const pairs = [
      (Color(0xFF8C3B2B), Color(0xFF471C18)),
      (Color(0xFF1B5E58), Color(0xFF11353A)),
      (Color(0xFF2B468B), Color(0xFF18254A)),
      (Color(0xFF8A5D18), Color(0xFF462E0E)),
      (Color(0xFF7D2E4B), Color(0xFF3E1629)),
      (Color(0xFF365535), Color(0xFF1B2B1C)),
    ];
    final hash = seed.codeUnits.fold<int>(
      0,
      (acc, c) => (acc * 31 + c) & 0x7fffffff,
    );
    return pairs[hash % pairs.length];
  }

  @override
  MusePalette copyWith({
    Color? frame,
    Color? canvas,
    Color? surface,
    Color? surfaceElevated,
    Color? border,
    Color? ink,
    Color? inkMuted,
    Color? amberAccent,
    Color? inkOnAccent,
    Color? coralLiked,
    Color? tealOffline,
    Color? cobaltStream,
    Color? danger,
  }) {
    return MusePalette(
      frame: frame ?? this.frame,
      canvas: canvas ?? this.canvas,
      surface: surface ?? this.surface,
      surfaceElevated: surfaceElevated ?? this.surfaceElevated,
      border: border ?? this.border,
      ink: ink ?? this.ink,
      inkMuted: inkMuted ?? this.inkMuted,
      amberAccent: amberAccent ?? this.amberAccent,
      inkOnAccent: inkOnAccent ?? this.inkOnAccent,
      coralLiked: coralLiked ?? this.coralLiked,
      tealOffline: tealOffline ?? this.tealOffline,
      cobaltStream: cobaltStream ?? this.cobaltStream,
      danger: danger ?? this.danger,
    );
  }

  @override
  MusePalette lerp(ThemeExtension<MusePalette>? other, double t) {
    if (other is! MusePalette) return this;
    return MusePalette(
      frame: Color.lerp(frame, other.frame, t)!,
      canvas: Color.lerp(canvas, other.canvas, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      surfaceElevated: Color.lerp(surfaceElevated, other.surfaceElevated, t)!,
      border: Color.lerp(border, other.border, t)!,
      ink: Color.lerp(ink, other.ink, t)!,
      inkMuted: Color.lerp(inkMuted, other.inkMuted, t)!,
      amberAccent: Color.lerp(amberAccent, other.amberAccent, t)!,
      inkOnAccent: Color.lerp(inkOnAccent, other.inkOnAccent, t)!,
      coralLiked: Color.lerp(coralLiked, other.coralLiked, t)!,
      tealOffline: Color.lerp(tealOffline, other.tealOffline, t)!,
      cobaltStream: Color.lerp(cobaltStream, other.cobaltStream, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
    );
  }
}

extension MuseThemeContext on BuildContext {
  MusePalette get muse =>
      Theme.of(this).extension<MusePalette>() ?? MusePalette.dark;
}

class MuseTheme {
  static ThemeData dark() => _build(MusePalette.dark, Brightness.dark);
  static ThemeData light() => _build(MusePalette.light, Brightness.light);

  static ThemeData _build(MusePalette p, Brightness brightness) {
    final base = brightness == Brightness.dark
        ? ThemeData.dark(useMaterial3: true)
        : ThemeData.light(useMaterial3: true);

    final colorScheme = ColorScheme(
      brightness: brightness,
      primary: p.amberAccent,
      onPrimary: p.inkOnAccent,
      secondary: p.tealOffline,
      onSecondary: p.inkOnAccent,
      tertiary: p.coralLiked,
      onTertiary: Colors.white,
      error: p.danger,
      onError: Colors.white,
      surface: p.surface,
      onSurface: p.ink,
      outline: p.border,
      surfaceContainerHighest: p.surfaceElevated,
    );

    const tabular = [FontFeature.tabularFigures()];

    return base.copyWith(
      brightness: brightness,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: p.canvas,
      canvasColor: p.canvas,
      dividerColor: p.border,
      focusColor: p.amberAccent.withValues(alpha: 0.22),
      hoverColor: p.ink.withValues(alpha: 0.05),
      splashColor: p.amberAccent.withValues(alpha: 0.12),
      extensions: [p],
      appBarTheme: AppBarTheme(
        backgroundColor: p.canvas,
        foregroundColor: p.ink,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        titleTextStyle: TextStyle(
          fontFamily: MuseFonts.display,
          color: p.ink,
          fontSize: 20,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.4,
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        labelTextStyle: WidgetStateProperty.resolveWith(
          (states) => TextStyle(
            fontFamily: MuseFonts.body,
            fontSize: 11,
            fontWeight: states.contains(WidgetState.selected)
                ? FontWeight.w700
                : FontWeight.w500,
            color: states.contains(WidgetState.selected) ? p.ink : p.inkMuted,
          ),
        ),
      ),
      textTheme: base.textTheme
          .apply(
            fontFamily: MuseFonts.body,
            bodyColor: p.ink,
            displayColor: p.ink,
          )
          .copyWith(
            displaySmall: TextStyle(
              fontFamily: MuseFonts.display,
              color: p.ink,
              fontSize: 32,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.9,
              height: 1.08,
            ),
            headlineMedium: TextStyle(
              fontFamily: MuseFonts.display,
              color: p.ink,
              fontSize: 26,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.6,
              height: 1.15,
            ),
            headlineSmall: TextStyle(
              fontFamily: MuseFonts.display,
              color: p.ink,
              fontSize: 20,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.4,
            ),
            titleLarge: TextStyle(
              fontFamily: MuseFonts.display,
              color: p.ink,
              fontSize: 18.5,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.3,
            ),
            titleMedium: TextStyle(
              fontFamily: MuseFonts.body,
              color: p.ink,
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
              letterSpacing: -0.15,
            ),
            bodyMedium: TextStyle(
              fontFamily: MuseFonts.body,
              color: p.ink,
              fontSize: 14,
              height: 1.4,
            ),
            bodySmall: TextStyle(
              fontFamily: MuseFonts.body,
              color: p.inkMuted,
              fontSize: 12.5,
              height: 1.35,
              fontFeatures: tabular,
            ),
            labelLarge: TextStyle(
              fontFamily: MuseFonts.body,
              color: p.ink,
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
              fontFeatures: tabular,
            ),
            labelSmall: TextStyle(
              fontFamily: MuseFonts.body,
              color: p.inkMuted,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              fontFeatures: tabular,
            ),
          ),
      scrollbarTheme: ScrollbarThemeData(
        thickness: const WidgetStatePropertyAll(5),
        radius: const Radius.circular(6),
        thumbColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.hovered)
              ? p.inkMuted.withValues(alpha: 0.5)
              : p.inkMuted.withValues(alpha: 0.2),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: ButtonStyle(
          minimumSize: const WidgetStatePropertyAll(Size(40, 40)),
          mouseCursor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.disabled)
                ? SystemMouseCursors.forbidden
                : SystemMouseCursors.click,
          ),
          overlayColor: WidgetStatePropertyAll(p.ink.withValues(alpha: 0.08)),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: p.amberAccent,
          foregroundColor: p.inkOnAccent,
          minimumSize: const Size(44, 42),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(999),
          ),
          textStyle: const TextStyle(
            fontFamily: MuseFonts.body,
            fontWeight: FontWeight.w700,
            fontSize: 13.5,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: p.ink,
          minimumSize: const Size(44, 42),
          side: BorderSide(color: p.border),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(999),
          ),
          textStyle: const TextStyle(
            fontFamily: MuseFonts.body,
            fontWeight: FontWeight.w600,
            fontSize: 13,
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: p.amberAccent,
          minimumSize: const Size(44, 40),
          textStyle: const TextStyle(
            fontFamily: MuseFonts.body,
            fontWeight: FontWeight.w600,
            fontSize: 13,
          ),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: p.surface,
        hintStyle: TextStyle(
          fontFamily: MuseFonts.body,
          color: p.inkMuted,
          fontSize: 14,
        ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 12,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(MuseRadius.pane),
          borderSide: BorderSide(color: p.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(MuseRadius.pane),
          borderSide: BorderSide(color: p.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(MuseRadius.pane),
          borderSide: BorderSide(color: p.amberAccent, width: 1.5),
        ),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: p.amberAccent,
        inactiveTrackColor: p.ink.withValues(alpha: 0.16),
        thumbColor: p.ink,
        overlayColor: p.amberAccent.withValues(alpha: 0.18),
        trackHeight: 3.5,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5.5),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? p.inkOnAccent
              : p.inkMuted,
        ),
        trackColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? p.amberAccent
              : p.surfaceElevated,
        ),
        trackOutlineColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? Colors.transparent
              : p.border,
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: p.surfaceElevated,
        surfaceTintColor: Colors.transparent,
        elevation: 8,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(MuseRadius.pane),
          side: BorderSide(color: p.border),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: p.surface,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(MuseRadius.sheet),
          ),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: p.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(MuseRadius.card + 2),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: p.surfaceElevated,
        actionTextColor: p.amberAccent,
        contentTextStyle: TextStyle(
          fontFamily: MuseFonts.body,
          color: p.ink,
          fontWeight: FontWeight.w500,
        ),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(MuseRadius.pane),
          side: BorderSide(color: p.border),
        ),
      ),
    );
  }
}

/// Shows a WCAG-compliant SnackBar in both Obsidian Studio and Alabaster Daylight.
void showMuseSnackBar(
  BuildContext context,
  String message, {
  bool isError = false,
  Duration duration = const Duration(seconds: 3),
}) {
  final p = context.muse;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        duration: duration,
        backgroundColor: isError ? p.danger : null,
        content: Text(
          message,
          style: isError
              ? const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                )
              : null,
        ),
      ),
    );
}
