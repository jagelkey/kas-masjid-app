import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

/// Every text/background pair below meets WCAG AA (4.5:1) for body text.
abstract final class AppColors {
  static const primary = Color(0xFF1F6B4F);
  static const primaryDark = Color(0xFF143F30);
  static const primarySoft = Color(0xFFE4F1EA);
  static const teal = Color(0xFF0F6B6B);
  static const tealSoft = Color(0xFFE0F2F1);

  /// Money going out. Not red: spending is normal, red means destructive.
  static const expense = Color(0xFFA84A12);
  static const expenseMark = Color(0xFFD07A1F);
  static const expenseSoft = Color(0xFFFBEEE2);

  /// Bars for money coming in; checked against [expenseMark] for colour-blind
  /// readers.
  static const incomeMark = Color(0xFF127A53);

  static const warning = Color(0xFF7A5200);
  static const warningMark = Color(0xFFC98A1B);
  static const warningSoft = Color(0xFFFFF2D3);
  static const danger = Color(0xFFB3372C);
  static const dangerSoft = Color(0xFFFDECEA);

  static const ink = Color(0xFF17211C);
  static const muted = Color(0xFF55645C);
  static const line = Color(0xFFDCE5DF);

  /// Border of anything the user can operate; 3:1 against white.
  static const field = Color(0xFF84938A);
  static const background = Color(0xFFF4F8F4);
  static const surface = Color(0xFFFFFFFF);
  static const neutralSoft = Color(0xFFEDF2EE);
  static const tableHead = Color(0xFFF0F5F1);
  static const track = Color(0xFFE3EBE5);

  /// Secondary text on [primaryDark].
  static const onDarkMuted = Color(0xFFDCEBE3);
}

abstract final class AppRadii {
  static const sm = 6.0;
  static const md = 8.0;
  static const lg = 12.0;
  static const xl = 18.0;
}

/// Plus Jakarta Sans for headings and big amounts, Inter for everything else.
abstract final class AppFonts {
  /// Used instead of the Google Fonts, which widget tests cannot fetch.
  @visibleForTesting
  static String? testFontFamily;

  static const _tabular = [FontFeature.tabularFigures()];

  static TextStyle heading(
    double size, {
    Color color = AppColors.ink,
    FontWeight weight = FontWeight.w700,
  }) {
    final style = TextStyle(
      fontSize: size,
      fontWeight: weight,
      color: color,
      height: 1.25,
      letterSpacing: size >= 20 ? -0.01 * size : 0,
      fontFeatures: _tabular,
    );
    return testFontFamily == null
        ? GoogleFonts.plusJakartaSans(textStyle: style)
        : style.copyWith(fontFamily: testFontFamily);
  }

  static TextStyle body(
    double size, {
    Color color = AppColors.ink,
    FontWeight weight = FontWeight.w400,
    double height = 1.45,
  }) {
    final style = TextStyle(
      fontSize: size,
      fontWeight: weight,
      color: color,
      height: height,
      letterSpacing: 0,
      fontFeatures: _tabular,
    );
    return testFontFamily == null
        ? GoogleFonts.inter(textStyle: style)
        : style.copyWith(fontFamily: testFontFamily);
  }
}

abstract final class AppTheme {
  static ThemeData get light {
    final scheme =
        ColorScheme.fromSeed(
          seedColor: AppColors.primary,
          brightness: Brightness.light,
        ).copyWith(
          primary: AppColors.primary,
          onPrimary: Colors.white,
          secondary: AppColors.teal,
          tertiary: AppColors.warningMark,
          error: AppColors.danger,
          surface: AppColors.surface,
          onSurface: AppColors.ink,
          onSurfaceVariant: AppColors.muted,
          outline: AppColors.field,
          outlineVariant: AppColors.line,
        );

    final base = ThemeData(colorScheme: scheme, useMaterial3: true);
    final textTheme = base.textTheme.copyWith(
      headlineMedium: AppFonts.heading(28),
      headlineSmall: AppFonts.heading(24),
      titleLarge: AppFonts.heading(20),
      titleMedium: AppFonts.heading(17),
      titleSmall: AppFonts.body(15, weight: FontWeight.w600),
      bodyLarge: AppFonts.body(16),
      bodyMedium: AppFonts.body(15),
      bodySmall: AppFonts.body(14, color: AppColors.muted),
      labelLarge: AppFonts.body(15, weight: FontWeight.w600, height: 1.2),
      labelMedium: AppFonts.body(14, weight: FontWeight.w500),
      labelSmall: AppFonts.body(13, weight: FontWeight.w500),
    );

    OutlineInputBorder border(Color color, [double width = 1]) =>
        OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadii.md),
          borderSide: BorderSide(color: color, width: width),
        );
    final buttonShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppRadii.md),
    );
    const buttonPadding = EdgeInsets.symmetric(horizontal: 18, vertical: 12);

    return base.copyWith(
      scaffoldBackgroundColor: AppColors.background,
      textTheme: textTheme,
      primaryTextTheme: textTheme,
      dividerTheme: const DividerThemeData(
        color: AppColors.line,
        thickness: 1,
        space: 1,
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: AppColors.ink,
        contentTextStyle: AppFonts.body(
          15,
          color: Colors.white,
          weight: FontWeight.w500,
        ),
        actionTextColor: const Color(0xFFA9E2C5),
        shape: buttonShape,
        // Clears the FAB and the sticky save bar of the forms.
        insetPadding: const EdgeInsets.fromLTRB(16, 0, 16, 92),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: WidgetStateColor.resolveWith(
          (states) => states.contains(WidgetState.disabled)
              ? AppColors.neutralSoft
              : AppColors.surface,
        ),
        border: border(AppColors.field),
        enabledBorder: border(AppColors.field),
        disabledBorder: border(AppColors.line),
        focusedBorder: border(AppColors.primary, 2),
        errorBorder: border(AppColors.danger, 2),
        focusedErrorBorder: border(AppColors.danger, 2),
        hintStyle: AppFonts.body(16, color: AppColors.muted),
        helperStyle: AppFonts.body(13, color: AppColors.muted),
        errorStyle: AppFonts.body(13, color: AppColors.danger),
        helperMaxLines: 3,
        errorMaxLines: 3,
        prefixIconColor: AppColors.muted,
        suffixIconColor: AppColors.muted,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 14,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          // Not Size.fromHeight: that demands an infinite minimum width, which
          // throws "BoxConstraints forces an infinite width" inside a Row.
          // Full-width buttons get their width from their parent instead.
          minimumSize: const Size(64, 48),
          padding: buttonPadding,
          backgroundColor: AppColors.primary,
          foregroundColor: Colors.white,
          textStyle: textTheme.labelLarge,
          shape: buttonShape,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(64, 48),
          padding: buttonPadding,
          backgroundColor: AppColors.surface,
          foregroundColor: AppColors.primary,
          side: const BorderSide(color: AppColors.field),
          textStyle: textTheme.labelLarge,
          shape: buttonShape,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          minimumSize: const Size(48, 44),
          foregroundColor: AppColors.primary,
          textStyle: textTheme.labelLarge,
          shape: buttonShape,
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          minimumSize: const Size.square(48),
          foregroundColor: AppColors.ink,
          shape: buttonShape,
        ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        elevation: 3,
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        extendedTextStyle: AppFonts.body(16, weight: FontWeight.w600),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(14)),
        ),
      ),
      switchTheme: SwitchThemeData(
        trackColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? AppColors.primary
              : AppColors.field,
        ),
        thumbColor: const WidgetStatePropertyAll(Colors.white),
        trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: AppColors.primary,
        linearTrackColor: AppColors.track,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadii.lg),
        ),
        titleTextStyle: textTheme.titleLarge,
        contentTextStyle: textTheme.bodyLarge,
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(AppRadii.xl),
          ),
        ),
      ),
    );
  }
}
