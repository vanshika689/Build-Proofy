import 'package:material_ui/material_ui.dart';

abstract final class Spacing {
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 16;
  static const double lg = 24;
  static const double xl = 40;
  // Side margin of every page
  static const double page = 22;
}

// Colors that carry the meaning of a verification outcome, kept apart from the
// accent: proven is a quiet green, a failed point is rust, the rest stays in ink
@immutable
class VerdictColors extends ThemeExtension<VerdictColors> {
  const VerdictColors({
    required this.verified,
    required this.uncertain,
    required this.rejected,
  });

  static const light = VerdictColors(
    verified: Color(0xFF3E6652),
    uncertain: Color(0xFF615C52),
    rejected: Color(0xFF9E3B26),
  );
  static const dark = VerdictColors(
    verified: Color(0xFF93BBA5),
    uncertain: Color(0xFFB7B1A3),
    rejected: Color(0xFFE3927A),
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
  // Lightest text that still reads well, for times and counts
  Color get faint => colors.outline;
  // Hairlines between rows
  Color get rule => colors.outlineVariant;
  Color get ink => colors.onSurface;
}

abstract final class AppTheme {
  static const serif = 'Newsreader';
  static const _sans = 'Archivo';
  static const _mono = 'IBMPlexMono';

  static final light = _build(
    const ColorScheme(
      brightness: Brightness.light,
      primary: Color(0xFF1F3A5C),
      onPrimary: Color(0xFFF6F3EC),
      secondary: Color(0xFF1B1A17),
      onSecondary: Color(0xFFF6F3EC),
      secondaryContainer: Color(0xFFEDE8DC),
      onSecondaryContainer: Color(0xFF1B1A17),
      error: Color(0xFF9E3B26),
      onError: Color(0xFFF6F3EC),
      surface: Color(0xFFF6F3EC),
      onSurface: Color(0xFF1B1A17),
      onSurfaceVariant: Color(0xFF615C52),
      surfaceContainer: Color(0xFFFCFAF5),
      surfaceContainerHigh: Color(0xFFFCFAF5),
      outline: Color(0xFF716B60),
      outlineVariant: Color(0xFFDED7C9),
    ),
    VerdictColors.light,
  );

  static final dark = _build(
    const ColorScheme(
      brightness: Brightness.dark,
      primary: Color(0xFF9FB9DB),
      onPrimary: Color(0xFF0E1A2B),
      secondary: Color(0xFFECE7DC),
      onSecondary: Color(0xFF121110),
      secondaryContainer: Color(0xFF23211D),
      onSecondaryContainer: Color(0xFFECE7DC),
      error: Color(0xFFE3927A),
      onError: Color(0xFF2A100A),
      surface: Color(0xFF121110),
      onSurface: Color(0xFFECE7DC),
      onSurfaceVariant: Color(0xFFB7B1A3),
      surfaceContainer: Color(0xFF1A1916),
      surfaceContainerHigh: Color(0xFF1A1916),
      outline: Color(0xFF8C8679),
      outlineVariant: Color(0xFF2C2924),
    ),
    VerdictColors.dark,
  );

  static TextStyle _sansStyle(double size, double height, int weight) =>
      TextStyle(
        fontFamily: _sans,
        fontSize: size,
        height: height / size,
        fontVariations: [FontVariation.weight(weight.toDouble())],
      );

  static TextStyle _serifStyle(double size, double height) => TextStyle(
    fontFamily: serif,
    fontSize: size,
    height: height / size,
    letterSpacing: size > 24 ? -0.3 : 0,
    fontVariations: [
      const FontVariation.weight(400),
      FontVariation('opsz', size.clamp(6, 72)),
    ],
  );

  static ThemeData _build(ColorScheme colors, VerdictColors verdicts) {
    final text = TextTheme(
      // The large count on Today
      displaySmall: _serifStyle(52, 54),
      // Page and task titles
      headlineSmall: _serifStyle(30, 35),
      // Section headings
      titleLarge: _serifStyle(20, 26),
      // Row titles
      titleMedium: _sansStyle(16, 21, 600),
      bodyLarge: _sansStyle(16, 24, 400),
      bodyMedium: _sansStyle(14, 20, 400),
      bodySmall: _sansStyle(13, 18, 400),
      labelLarge: _sansStyle(15.5, 20, 650),
      // Monospace marks recorded facts such as versions, times and hashes
      labelMedium: const TextStyle(
        fontFamily: _mono,
        fontSize: 13,
        height: 20 / 13,
      ),
      labelSmall: _sansStyle(12.5, 16, 500),
    ).apply(bodyColor: colors.onSurface, displayColor: colors.onSurface);

    final square = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(4),
    );
    const buttonSize = Size(64, 50);
    final hairline = BorderSide(color: colors.outlineVariant);
    return ThemeData(
      colorScheme: colors,
      scaffoldBackgroundColor: colors.surface,
      canvasColor: colors.surface,
      fontFamily: _sans,
      textTheme: text,
      extensions: [verdicts],
      splashFactory: InkSparkle.constantTurbulenceSeedSplashFactory,
      materialTapTargetSize: MaterialTapTargetSize.padded,
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: buttonSize,
          shape: square,
          elevation: 0,
          textStyle: text.labelLarge,
          disabledBackgroundColor: colors.outlineVariant,
          disabledForegroundColor: colors.onSurfaceVariant,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: buttonSize,
          shape: square,
          foregroundColor: colors.onSurface,
          side: BorderSide(color: colors.onSurface),
          textStyle: text.labelLarge,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          minimumSize: const Size(48, 44),
          foregroundColor: colors.primary,
          shape: square,
          textStyle: text.labelLarge,
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          foregroundColor: colors.onSurface,
          minimumSize: const Size(48, 48),
        ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: colors.onSurface,
        foregroundColor: colors.surface,
        elevation: 2,
        focusElevation: 2,
        hoverElevation: 3,
        highlightElevation: 3,
        shape: square,
        extendedTextStyle: text.labelLarge,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: false,
        contentPadding: const EdgeInsets.symmetric(vertical: 12),
        labelStyle: text.bodyLarge?.copyWith(color: colors.onSurfaceVariant),
        floatingLabelStyle: text.bodyMedium?.copyWith(
          color: colors.onSurfaceVariant,
        ),
        hintStyle: text.bodyLarge?.copyWith(color: colors.outline),
        helperStyle: text.bodySmall?.copyWith(color: colors.onSurfaceVariant),
        border: UnderlineInputBorder(borderSide: hairline),
        enabledBorder: UnderlineInputBorder(borderSide: hairline),
        focusedBorder: UnderlineInputBorder(
          borderSide: BorderSide(color: colors.onSurface, width: 1.5),
        ),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: colors.surface,
        foregroundColor: colors.onSurface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: text.titleLarge,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: colors.surface,
        surfaceTintColor: Colors.transparent,
        indicatorColor: Colors.transparent,
        elevation: 0,
        height: 68,
        labelTextStyle: WidgetStateProperty.resolveWith(
          (states) => text.labelSmall?.copyWith(
            color: states.contains(WidgetState.selected)
                ? colors.onSurface
                : colors.onSurfaceVariant,
            fontVariations: [
              FontVariation.weight(
                states.contains(WidgetState.selected) ? 700 : 500,
              ),
            ],
          ),
        ),
        iconTheme: WidgetStateProperty.resolveWith(
          (states) => IconThemeData(
            size: 22,
            color: states.contains(WidgetState.selected)
                ? colors.onSurface
                : colors.onSurfaceVariant,
          ),
        ),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: colors.surface,
        indicatorColor: colors.outlineVariant,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: colors.surface,
        surfaceTintColor: Colors.transparent,
        modalBackgroundColor: colors.surface,
        showDragHandle: true,
        dragHandleColor: colors.outlineVariant,
        dragHandleSize: const Size(36, 4),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(14)),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: colors.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        titleTextStyle: text.titleLarge,
        contentTextStyle: text.bodyLarge,
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: colors.surfaceContainer,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(6),
          side: hairline,
        ),
        textStyle: text.bodyLarge,
      ),
      chipTheme: ChipThemeData(
        backgroundColor: colors.surface,
        selectedColor: colors.onSurface,
        disabledColor: colors.surface,
        side: hairline,
        shape: square,
        showCheckmark: false,
        // Selected chips are filled with ink, so their label turns to paper
        labelStyle: text.bodyMedium?.copyWith(
          fontSize: 14.5,
          color: WidgetStateColor.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? colors.surface
                : colors.onSurface,
          ),
        ),
        secondaryLabelStyle: text.bodyMedium?.copyWith(
          fontSize: 14.5,
          color: colors.surface,
          fontVariations: const [FontVariation.weight(600)],
        ),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
      ),
      switchTheme: SwitchThemeData(
        // Off: a grey knob in an outlined track, visible on both papers
        thumbColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? colors.onPrimary
              : colors.outline,
        ),
        trackColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? colors.primary
              : colors.surfaceContainer,
        ),
        trackOutlineColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? Colors.transparent
              : colors.outline,
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? colors.onSurface
                : Colors.transparent,
          ),
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? colors.surface
                : colors.onSurface,
          ),
          side: WidgetStatePropertyAll(BorderSide(color: colors.outline)),
        ),
      ),
      checkboxTheme: CheckboxThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
        side: BorderSide(color: colors.onSurfaceVariant, width: 1.6),
        fillColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? colors.onSurface
              : Colors.transparent,
        ),
        checkColor: WidgetStatePropertyAll(colors.surface),
      ),
      radioTheme: RadioThemeData(
        fillColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? colors.onSurface
              : colors.onSurfaceVariant,
        ),
      ),
      listTileTheme: ListTileThemeData(
        iconColor: colors.onSurfaceVariant,
        titleTextStyle: text.bodyLarge,
        subtitleTextStyle: text.bodyMedium?.copyWith(
          color: colors.onSurfaceVariant,
        ),
        minVerticalPadding: 10,
      ),
      expansionTileTheme: ExpansionTileThemeData(
        iconColor: colors.onSurfaceVariant,
        collapsedIconColor: colors.onSurfaceVariant,
        textColor: colors.onSurface,
        collapsedTextColor: colors.onSurface,
        shape: const Border(),
        collapsedShape: const Border(),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: colors.primary,
        linearTrackColor: colors.outlineVariant,
        circularTrackColor: Colors.transparent,
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: colors.onSurface,
        contentTextStyle: text.bodyMedium?.copyWith(color: colors.surface),
        actionTextColor: colors.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      ),
      dividerTheme: DividerThemeData(
        color: colors.outlineVariant,
        space: 1,
        thickness: 1,
      ),
      dropdownMenuTheme: DropdownMenuThemeData(
        menuStyle: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(colors.surfaceContainer),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        ),
      ),
      datePickerTheme: DatePickerThemeData(
        backgroundColor: colors.surface,
        surfaceTintColor: Colors.transparent,
        headerHeadlineStyle: text.headlineSmall,
      ),
      timePickerTheme: TimePickerThemeData(backgroundColor: colors.surface),
      badgeTheme: BadgeThemeData(
        backgroundColor: colors.error,
        textColor: colors.onError,
      ),
    );
  }
}
