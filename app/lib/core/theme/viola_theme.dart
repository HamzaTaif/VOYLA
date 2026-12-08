import 'package:flutter/material.dart';

/// Shared 4-point spacing tokens: 4, 8, 12, 16, 24, 32, 48.
class ViolaSpace {
  static const double s4 = 4;
  static const double s8 = 8;
  static const double s12 = 12;
  static const double s16 = 16;
  static const double s24 = 24;
  static const double s32 = 32;
  static const double s48 = 48;
}

/// Shared border-radius tokens aligned to the 4-point grid.
class ViolaRadius {
  static const double sm = 6;
  static const double md = 10;
  static const double lg = 14;
}

/// Shared typography scale: 12, 14, 16, 20, 24, 32 — Source Sans 3 (400, 600, 700), no italics.
class ViolaType {
  static const String family = 'SourceSans3';
  static const List<FontFeature> tabular = [FontFeature.tabularFigures()];

  static const TextStyle display32 = TextStyle(
    fontFamily: family,
    fontSize: 32,
    height: 1.2,
    fontWeight: FontWeight.w700,
    fontStyle: FontStyle.normal,
    color: ViolaColors.ink,
  );

  static const TextStyle heading24 = TextStyle(
    fontFamily: family,
    fontSize: 24,
    height: 1.25,
    fontWeight: FontWeight.w700,
    fontStyle: FontStyle.normal,
    color: ViolaColors.ink,
  );

  static const TextStyle title20 = TextStyle(
    fontFamily: family,
    fontSize: 20,
    height: 1.3,
    fontWeight: FontWeight.w700,
    fontStyle: FontStyle.normal,
    color: ViolaColors.ink,
  );

  static const TextStyle body16 = TextStyle(
    fontFamily: family,
    fontSize: 16,
    height: 1.4,
    fontWeight: FontWeight.w400,
    fontStyle: FontStyle.normal,
    color: ViolaColors.ink,
  );

  static const TextStyle body16Semi = TextStyle(
    fontFamily: family,
    fontSize: 16,
    height: 1.4,
    fontWeight: FontWeight.w600,
    fontStyle: FontStyle.normal,
    color: ViolaColors.ink,
  );

  static const TextStyle body16Bold = TextStyle(
    fontFamily: family,
    fontSize: 16,
    height: 1.35,
    fontWeight: FontWeight.w700,
    fontStyle: FontStyle.normal,
    color: ViolaColors.ink,
  );

  static const TextStyle body14 = TextStyle(
    fontFamily: family,
    fontSize: 14,
    height: 1.4,
    fontWeight: FontWeight.w400,
    fontStyle: FontStyle.normal,
    color: ViolaColors.ink,
  );

  static const TextStyle body14Semi = TextStyle(
    fontFamily: family,
    fontSize: 14,
    height: 1.4,
    fontWeight: FontWeight.w600,
    fontStyle: FontStyle.normal,
    color: ViolaColors.ink,
  );

  static const TextStyle body14Bold = TextStyle(
    fontFamily: family,
    fontSize: 14,
    height: 1.35,
    fontWeight: FontWeight.w700,
    fontStyle: FontStyle.normal,
    color: ViolaColors.ink,
  );

  static const TextStyle caption12 = TextStyle(
    fontFamily: family,
    fontSize: 12,
    height: 1.35,
    fontWeight: FontWeight.w400,
    fontStyle: FontStyle.normal,
    color: ViolaColors.muted,
  );

  static const TextStyle caption12Semi = TextStyle(
    fontFamily: family,
    fontSize: 12,
    height: 1.35,
    fontWeight: FontWeight.w600,
    fontStyle: FontStyle.normal,
    color: ViolaColors.muted,
  );

  static TextStyle amount16({Color color = ViolaColors.ink, bool bold = true}) => TextStyle(
        fontFamily: family,
        fontSize: 16,
        height: 1.3,
        fontWeight: bold ? FontWeight.w700 : FontWeight.w600,
        fontFeatures: tabular,
        color: color,
      );

  static TextStyle amount14({Color color = ViolaColors.ink, bool bold = true}) => TextStyle(
        fontFamily: family,
        fontSize: 14,
        height: 1.3,
        fontWeight: bold ? FontWeight.w700 : FontWeight.w600,
        fontFeatures: tabular,
        color: color,
      );

  static TextStyle amount24({Color color = ViolaColors.ink}) => TextStyle(
        fontFamily: family,
        fontSize: 24,
        height: 1.2,
        fontWeight: FontWeight.w700,
        fontFeatures: tabular,
        color: color,
      );
}

/// Calm, shift-ready palette: warm white surfaces, charcoal text, thin dividers,
/// and ONE deep green accent for primary actions. Red & amber reserved for real warnings/statuses.
class ViolaColors {
  // Surfaces & neutrals
  static const canvas = Color(0xFFF6F7FB); // Clean soft neutral background
  static const surface = Color(0xFFFFFFFF); // Crisp white panel
  static const surfaceSubtle = Color(0xFFEEEFF5); // Subtle table header / inset
  static const border = Color(0xFFE1E3EC); // Thin neutral divider
  static const borderStrong = Color(0xFFC8CCD9);

  // Charcoal text
  static const ink = Color(0xFF1A1E2E);
  static const muted = Color(0xFF555B70);
  static const subtle = Color(0xFF6F758A);

  // Primary accent: VOILA deep royal navy (matches app logo)
  static const primary = Color(0xFF232B76);
  static const primaryDark = Color(0xFF192059);
  static const primaryTint = Color(0xFFEDEFF9);
  static const primaryBorder = Color(0xFFC5CBEB);

  // Semantic status colors (used only for real statuses & warnings)
  static const success = Color(0xFF166534);
  static const successBg = Color(0xFFECFDF3);
  static const successBorder = Color(0xFFBBF7D0);

  static const warning = Color(0xFF9A3412);
  static const warningBg = Color(0xFFFFFBEB);
  static const warningBorder = Color(0xFFFDE68A);

  static const danger = Color(0xFFB42318);
  static const dangerBg = Color(0xFFFEF2F2);
  static const dangerBorder = Color(0xFFFECACA);

  // Compatibility aliases kept strictly mapped to the calm palette
  static const espresso = ink;
  static const roast = primary;
  static const amber = warning;
  static const creamBg = canvas;
  static const card = surface;
  static const info = primary;
  static const infoBg = primaryTint;
}

ThemeData buildViolaTheme() {
  final scheme = const ColorScheme.light(
    primary: ViolaColors.primary,
    onPrimary: Colors.white,
    primaryContainer: ViolaColors.primaryTint,
    onPrimaryContainer: ViolaColors.primaryDark,
    secondary: ViolaColors.ink,
    onSecondary: Colors.white,
    surface: ViolaColors.surface,
    onSurface: ViolaColors.ink,
    error: ViolaColors.danger,
    onError: Colors.white,
    outline: ViolaColors.border,
  );

  return ThemeData(
    useMaterial3: true,
    // Same control sizes on Windows, Android and web (desktop default is "compact", which shrinks 48 px targets).
    visualDensity: VisualDensity.standard,
    fontFamily: ViolaType.family,
    colorScheme: scheme,
    scaffoldBackgroundColor: ViolaColors.canvas,
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.windows: FadeUpwardsPageTransitionsBuilder(),
        TargetPlatform.android: ZoomPageTransitionsBuilder(),
        TargetPlatform.linux: FadeUpwardsPageTransitionsBuilder(),
        TargetPlatform.macOS: CupertinoPageTransitionsBuilder(),
        TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
      },
    ),
    dividerColor: ViolaColors.border,
    dividerTheme: const DividerThemeData(
      color: ViolaColors.border,
      thickness: 1,
      space: 1,
    ),
    textTheme: const TextTheme(
      displaySmall: ViolaType.display32,
      headlineMedium: ViolaType.heading24,
      titleLarge: ViolaType.title20,
      titleMedium: ViolaType.body16Bold,
      bodyLarge: ViolaType.body16,
      bodyMedium: ViolaType.body14,
      bodySmall: ViolaType.caption12,
      labelLarge: ViolaType.body14Semi,
      labelMedium: ViolaType.caption12Semi,
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: ViolaColors.surface,
      foregroundColor: ViolaColors.ink,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: ViolaType.title20,
      shape: Border(bottom: BorderSide(color: ViolaColors.border, width: 1)),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: SegmentedButton.styleFrom(
        minimumSize: const Size(48, 48),
        textStyle: ViolaType.body14Semi,
        foregroundColor: ViolaColors.ink,
        backgroundColor: ViolaColors.surface,
        selectedBackgroundColor: ViolaColors.primaryTint,
        selectedForegroundColor: ViolaColors.primary,
        side: const BorderSide(color: ViolaColors.borderStrong),
      ),
    ),
    cardTheme: CardThemeData(
      color: ViolaColors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shadowColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(ViolaRadius.md),
        side: const BorderSide(color: ViolaColors.border, width: 1),
      ),
      margin: EdgeInsets.zero,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: ViolaColors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(ViolaRadius.lg),
        side: const BorderSide(color: ViolaColors.borderStrong, width: 1),
      ),
      titleTextStyle: ViolaType.title20,
      contentTextStyle: ViolaType.body14,
    ),
    drawerTheme: const DrawerThemeData(
      backgroundColor: ViolaColors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.zero),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ButtonStyle(
        backgroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) return ViolaColors.border;
          if (states.contains(WidgetState.hovered)) return ViolaColors.primaryDark;
          return ViolaColors.primary;
        }),
        foregroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) return ViolaColors.muted;
          return Colors.white;
        }),
        elevation: const WidgetStatePropertyAll(0),
        minimumSize: const WidgetStatePropertyAll(Size(48, 48)),
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: ViolaSpace.s16, vertical: ViolaSpace.s12),
        ),
        shape: WidgetStateProperty.resolveWith((states) => RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(ViolaRadius.md),
              side: states.contains(WidgetState.focused)
                  ? const BorderSide(color: ViolaColors.ink, width: 2)
                  : BorderSide.none,
            )),
        textStyle: const WidgetStatePropertyAll(ViolaType.body14Semi),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: ButtonStyle(
        foregroundColor: const WidgetStatePropertyAll(ViolaColors.ink),
        backgroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.hovered)) return ViolaColors.surfaceSubtle;
          return ViolaColors.surface;
        }),
        minimumSize: const WidgetStatePropertyAll(Size(48, 48)),
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: ViolaSpace.s16, vertical: ViolaSpace.s12),
        ),
        side: WidgetStateProperty.resolveWith((states) => BorderSide(
              color: states.contains(WidgetState.focused)
                  ? ViolaColors.primary
                  : ViolaColors.borderStrong,
              width: states.contains(WidgetState.focused) ? 2 : 1,
            )),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(ViolaRadius.md)),
        ),
        textStyle: const WidgetStatePropertyAll(ViolaType.body14Semi),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: ButtonStyle(
        foregroundColor: const WidgetStatePropertyAll(ViolaColors.primary),
        minimumSize: const WidgetStatePropertyAll(Size(48, 48)),
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: ViolaSpace.s12, vertical: ViolaSpace.s8),
        ),
        textStyle: const WidgetStatePropertyAll(ViolaType.body14Semi),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        minimumSize: const Size(48, 48),
        foregroundColor: ViolaColors.ink,
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: ViolaColors.surface,
      selectedColor: ViolaColors.primaryTint,
      disabledColor: ViolaColors.surfaceSubtle,
      side: const BorderSide(color: ViolaColors.border, width: 1),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(ViolaRadius.md)),
      labelStyle: ViolaType.body14Semi,
      secondaryLabelStyle: ViolaType.body14Semi.copyWith(color: ViolaColors.primary),
      padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s12, vertical: ViolaSpace.s8),
      showCheckmark: false,
    ),
    tabBarTheme: const TabBarThemeData(
      labelColor: ViolaColors.primary,
      unselectedLabelColor: ViolaColors.muted,
      indicatorColor: ViolaColors.primary,
      indicatorSize: TabBarIndicatorSize.tab,
      dividerColor: ViolaColors.border,
      labelStyle: ViolaType.body14Semi,
      unselectedLabelStyle: ViolaType.body14,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: ViolaColors.surface,
      surfaceTintColor: Colors.transparent,
      indicatorColor: ViolaColors.primaryTint,
      elevation: 0,
      height: 68,
      labelTextStyle: WidgetStateProperty.resolveWith((states) => states.contains(WidgetState.selected)
          ? ViolaType.caption12Semi.copyWith(color: ViolaColors.primary)
          : ViolaType.caption12.copyWith(color: ViolaColors.muted)),
      iconTheme: WidgetStateProperty.resolveWith((states) => IconThemeData(
            color: states.contains(WidgetState.selected) ? ViolaColors.primary : ViolaColors.muted,
            size: 22,
          )),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: ViolaColors.surface,
      labelStyle: ViolaType.body14.copyWith(color: ViolaColors.muted),
      hintStyle: ViolaType.body14.copyWith(color: ViolaColors.subtle),
      errorStyle: ViolaType.caption12Semi.copyWith(color: ViolaColors.danger),
      contentPadding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s12, vertical: ViolaSpace.s12),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(ViolaRadius.md),
        borderSide: const BorderSide(color: ViolaColors.borderStrong),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(ViolaRadius.md),
        borderSide: const BorderSide(color: ViolaColors.borderStrong),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(ViolaRadius.md),
        borderSide: const BorderSide(color: ViolaColors.primary, width: 2),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(ViolaRadius.md),
        borderSide: const BorderSide(color: ViolaColors.danger, width: 1.5),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: ViolaColors.ink,
      contentTextStyle: ViolaType.body14Semi.copyWith(color: Colors.white),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(ViolaRadius.md)),
      behavior: SnackBarBehavior.floating,
    ),
  );
}
