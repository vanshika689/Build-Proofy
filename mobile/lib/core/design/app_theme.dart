import 'package:material_ui/material_ui.dart';

abstract final class Spacing {
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 16;
  static const double lg = 24;
  static const double xl = 40;
}

// Colors that carry the meaning of a verification outcome
@immutable
class VerdictColors extends ThemeExtension<VerdictColors> {
  const VerdictColors({
    required this.verified,
    required this.uncertain,
    required this.rejected,
  });

  static const light = VerdictColors(
    verified: Color(0xFF0B7A53),
    uncertain: Color(0xFF8A5800),
    rejected: Color(0xFFB3261E),
  );
  static const dark = VerdictColors(
    verified: Color(0xFF5FD3A2),
    uncertain: Color(0xFFF0B95A),
    rejected: Color(0xFFFF9A8F),
  );

  final Color verified;
  final Color uncertain;
  final Color rejected;

  @override
  VerdictColors copyWith({
    Color? verified,
    Color? uncertain,
    Color? rejected,
  }) => VerdictColors(
    verified: verified ?? this.verified,
    uncertain: uncertain ?? this.uncertain,
    rejected: rejected ?? this.rejected,
  );

  @override
  VerdictColors lerp(VerdictColors? other, double t) => other == null
      ? this
      : VerdictColors(
          verified: Color.lerp(verified, other.verified, t)!,
          uncertain: Color.lerp(uncertain, other.uncertain, t)!,
          rejected: Color.lerp(rejected, other.rejected, t)!,
        );
}

extension ThemeContext on BuildContext {
  ColorScheme get colors => Theme.of(this).colorScheme;
  TextTheme get text => Theme.of(this).textTheme;
  VerdictColors get verdicts => Theme.of(this).extension<VerdictColors>()!;
}

abstract final class AppTheme {
  static const _sans = 'Archivo';
  static const _mono = 'IBMPlexMono';

  static final light = _build(
    const ColorScheme(
      brightness: Brightness.light,
      primary: Color(0xFF2349C5),
      onPrimary: Color(0xFFFFFFFF),
      secondary: Color(0xFF3F4B60),
      onSecondary: Color(0xFFFFFFFF),
      secondaryContainer: Color(0xFFDDE4F7),
      onSecondaryContainer: Color(0xFF141A24),
      error: Color(0xFFB3261E),
      onError: Color(0xFFFFFFFF),
      surface: Color(0xFFF7F8FA),
      onSurface: Color(0xFF141A24),
      onSurfaceVariant: Color(0xFF566073),
      surfaceContainer: Color(0xFFFFFFFF),
      outline: Color(0xFF7C869A),
      outlineVariant: Color(0xFFD5DAE2),
    ),
    VerdictColors.light,
  );

  static final dark = _build(
    const ColorScheme(
      brightness: Brightness.dark,
      primary: Color(0xFF9DB4FF),
      onPrimary: Color(0xFF0B1B52),
      secondary: Color(0xFFB9C3D6),
      onSecondary: Color(0xFF1A2230),
      secondaryContainer: Color(0xFF2A3654),
      onSecondaryContainer: Color(0xFFE8ECF3),
      error: Color(0xFFFF9A8F),
      onError: Color(0xFF4A0B06),
      surface: Color(0xFF0F131A),
      onSurface: Color(0xFFE8ECF3),
      onSurfaceVariant: Color(0xFF9AA5B8),
      surfaceContainer: Color(0xFF181E28),
      outline: Color(0xFF7A869B),
      outlineVariant: Color(0xFF2E3746),
    ),
    VerdictColors.dark,
  );

  static TextStyle _style(double size, double height, int weight) => TextStyle(
    fontFamily: _sans,
    fontSize: size,
    height: height / size,
    fontVariations: [FontVariation.weight(weight.toDouble())],
  );

  static ThemeData _build(ColorScheme colors, VerdictColors verdicts) {
    final text = TextTheme(
      displaySmall: _style(36, 40, 700).copyWith(letterSpacing: -0.6),
      headlineSmall: _style(24, 30, 650),
      titleMedium: _style(17, 24, 600),
      bodyLarge: _style(16, 25, 400),
      bodyMedium: _style(14, 21, 400),
      labelLarge: _style(15, 20, 600),
      // Monospace marks recorded facts such as versions, times and hashes
      labelMedium: const TextStyle(
        fontFamily: _mono,
        fontSize: 13,
        height: 20 / 13,
      ),
    ).apply(bodyColor: colors.onSurface, displayColor: colors.onSurface);

    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(10),
    );
    const buttonSize = Size(64, 52);
    return ThemeData(
      colorScheme: colors,
      scaffoldBackgroundColor: colors.surface,
      fontFamily: _sans,
      textTheme: text,
      extensions: [verdicts],
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: buttonSize,
          shape: shape,
          textStyle: text.labelLarge,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: buttonSize,
          shape: shape,
          side: BorderSide(color: colors.outline),
          textStyle: text.labelLarge,
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: colors.surfaceContainer,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: colors.outline),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: colors.outline),
        ),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: colors.surface,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: text.headlineSmall,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: colors.surfaceContainer,
        surfaceTintColor: Colors.transparent,
      ),
      snackBarTheme: const SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
      ),
      dividerTheme: DividerThemeData(
        color: colors.outlineVariant,
        space: 1,
        thickness: 1,
      ),
    );
  }
}
