import 'package:flutter/material.dart';

/// Bundled, fully offline typography.
///
/// Both families ship as single *variable* font files (see pubspec.yaml). Flutter does not
/// map [FontWeight] onto a variable font's `wght` axis by itself, so every style also sets
/// a matching [FontVariation]. This replaces the `google_fonts` package, which (with runtime
/// fetching disabled) could not find weight-specific files and silently fell back to Roboto.
class AppFonts {
  AppFonts._();

  static const String spaceGroteskFamily = 'SpaceGrotesk';
  static const String workSansFamily = 'WorkSans';

  static TextStyle spaceGrotesk({
    TextStyle? textStyle,
    Color? color,
    double? fontSize,
    FontWeight? fontWeight,
    FontStyle? fontStyle,
    double? letterSpacing,
    double? height,
    TextDecoration? decoration,
  }) =>
      _style(spaceGroteskFamily, textStyle, color, fontSize, fontWeight, fontStyle,
          letterSpacing, height, decoration);

  static TextStyle workSans({
    TextStyle? textStyle,
    Color? color,
    double? fontSize,
    FontWeight? fontWeight,
    FontStyle? fontStyle,
    double? letterSpacing,
    double? height,
    TextDecoration? decoration,
  }) =>
      _style(workSansFamily, textStyle, color, fontSize, fontWeight, fontStyle,
          letterSpacing, height, decoration);

  /// Applies Work Sans to every style of [base], keeping sizes/colors/weights.
  static TextTheme workSansTextTheme(TextTheme base) {
    TextStyle? apply(TextStyle? s) => s == null ? null : workSans(textStyle: s);
    return base.copyWith(
      displayLarge: apply(base.displayLarge),
      displayMedium: apply(base.displayMedium),
      displaySmall: apply(base.displaySmall),
      headlineLarge: apply(base.headlineLarge),
      headlineMedium: apply(base.headlineMedium),
      headlineSmall: apply(base.headlineSmall),
      titleLarge: apply(base.titleLarge),
      titleMedium: apply(base.titleMedium),
      titleSmall: apply(base.titleSmall),
      bodyLarge: apply(base.bodyLarge),
      bodyMedium: apply(base.bodyMedium),
      bodySmall: apply(base.bodySmall),
      labelLarge: apply(base.labelLarge),
      labelMedium: apply(base.labelMedium),
      labelSmall: apply(base.labelSmall),
    );
  }

  // Variation lists are cached per weight so identical styles share instances.
  static final Map<int, List<FontVariation>> _variationCache = {};

  static List<FontVariation> _variationsFor(FontWeight weight) {
    // FontWeight.values is [w100 .. w900]; works on every Flutter version.
    final idx = FontWeight.values.indexOf(weight);
    final w = idx >= 0 ? (idx + 1) * 100 : 400;
    return _variationCache.putIfAbsent(w, () => [FontVariation('wght', w.toDouble())]);
  }

  static TextStyle _style(
    String family,
    TextStyle? textStyle,
    Color? color,
    double? fontSize,
    FontWeight? fontWeight,
    FontStyle? fontStyle,
    double? letterSpacing,
    double? height,
    TextDecoration? decoration,
  ) {
    final base = textStyle ?? const TextStyle();
    final weight = fontWeight ?? base.fontWeight ?? FontWeight.w400;
    return base.copyWith(
      fontFamily: family,
      color: color,
      fontSize: fontSize,
      fontWeight: weight,
      fontStyle: fontStyle,
      letterSpacing: letterSpacing,
      height: height,
      decoration: decoration,
      fontVariations: _variationsFor(weight),
    );
  }
}
