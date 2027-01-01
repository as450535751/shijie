import 'package:flutter/material.dart';

import 'tokens.dart' show Sizes, TypeScale;

abstract final class PictorialTheme {
  static const pageInset = 19.0;
  static const posterGap = 11.0;
  static const posterRadius = 5.0;
  static const controlRadius = 6.0;
  static const groupRadius = 8.0;
  static const touchTarget = Size.square(Sizes.button);
  static const televisionTarget = Size(52, 48);

  static const _paper = Color(0xFFFBF6EA);
  static const _charcoal = Color(0xFF1C1B1A);
  static const _vermilion = Color(0xFFB63620);
  static const _coral = Color(0xFFFF8865);
  static const _corners = BorderRadius.all(Radius.circular(controlRadius));
  static const _control = RoundedRectangleBorder(borderRadius: _corners);

  static ColorScheme colors(
    ColorScheme seeded, {
    required Color seed,
    required bool pureBlack,
  }) {
    final dark = seeded.brightness == Brightness.dark;
    final black = dark && pureBlack;
    Color surface(int light, int night, int oled) =>
        Color(black ? oled : (dark ? night : light));

    final page = black ? Colors.black : (dark ? _charcoal : _paper);
    final group = surface(0xFFFFFAF0, 0xFF262320, 0xFF121212);
    final strong = surface(0xFFF0E5D2, 0xFF39352F, 0xFF242424);
    final ink = dark ? const Color(0xFFFAEFDD) : const Color(0xFF27231F);
    final muted = dark ? const Color(0xFFC2B6A4) : const Color(0xFF6C6257);
    final monochrome = seed == Colors.white || seed == Colors.black;
    return seeded.copyWith(
      surface: page,
      surfaceDim: page,
      surfaceBright: dark ? strong : group,
      surfaceContainerLowest: page,
      surfaceContainerLow: surface(0xFFFDF8ED, 0xFF211F1D, 0xFF0B0B0B),
      surfaceContainer: group,
      surfaceContainerHigh: surface(0xFFF6EEDF, 0xFF312E2A, 0xFF1A1A1A),
      surfaceContainerHighest: strong,
      surfaceTint: Colors.transparent,
      onSurface: ink,
      onSurfaceVariant: muted,
      outline: muted,
      outlineVariant: dark ? const Color(0xFF49423B) : const Color(0xFFD9CEBB),
      inverseSurface: ink,
      onInverseSurface: page,
      inversePrimary: dark ? _vermilion : _coral,
      primary: dark ? _coral : _vermilion,
      onPrimary: dark ? _charcoal : Colors.white,
      primaryContainer: dark
          ? const Color(0xFF472D26)
          : const Color(0xFFF9E5D9),
      onPrimaryContainer: dark
          ? const Color(0xFFFFB69E)
          : const Color(0xFF902913),
      primaryFixed: const Color(0xFFC84029),
      primaryFixedDim: const Color(0xFFC03B23),
      onPrimaryFixed: Colors.white,
      onPrimaryFixedVariant: _paper,
      secondaryContainer: monochrome
          ? strong
          : Color.alphaBlend(
              seeded.primary.withValues(alpha: dark ? .14 : .09),
              group,
            ),
      onSecondaryContainer: monochrome
          ? ink
          : Color.lerp(seeded.primary, ink, .25),
    );
  }

  static TextStyle heading(TextStyle base) => base.copyWith(
    fontFamily: 'Songti SC',
    fontFamilyFallback: [
      'Noto Serif CJK SC',
      'Source Han Serif SC',
      'SimSun',
      'Noto Serif SC',
      'Georgia',
      'serif',
      ?base.fontFamily,
      ...?base.fontFamilyFallback,
    ],
    fontWeight: FontWeight.w700,
  );

  static TextStyle number(TextStyle base) => base.copyWith(
    fontFamily: 'Georgia',
    fontFamilyFallback: [
      'Times New Roman',
      'Noto Serif',
      'serif',
      ?base.fontFamily,
      ...?base.fontFamilyFallback,
    ],
    fontWeight: FontWeight.w700,
    fontFeatures: [
      ...?base.fontFeatures,
      const FontFeature.liningFigures(),
      const FontFeature.tabularFigures(),
    ],
  );

  static ThemeData apply(ThemeData theme, {required bool television}) {
    final colors = theme.colorScheme;
    final text = theme.textTheme.apply(
      bodyColor: colors.onSurface,
      displayColor: colors.onSurface,
    );
    final title = text.titleLarge ?? const TextStyle();
    final barTitle = heading(title).copyWith(
      fontSize: title.fontSize ?? TypeScale.display,
      color: colors.onSurface,
    );
    final panel = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(groupRadius),
      side: BorderSide(color: colors.outlineVariant),
    );
    final focus = BorderSide(
      color: colors.onSurface,
      width: television ? 3 : 2,
      strokeAlign: BorderSide.strokeAlignOutside,
    );
    ButtonStyle button(ButtonStyle? base) =>
        (base ?? const ButtonStyle()).copyWith(
          minimumSize: WidgetStatePropertyAll(
            television ? televisionTarget : touchTarget,
          ),
          tapTargetSize: television ? MaterialTapTargetSize.padded : null,
          visualDensity: VisualDensity.standard,
          shape: const WidgetStatePropertyAll(_control),
          side: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.focused) &&
                !states.contains(WidgetState.disabled)) {
              return focus;
            }
            return base?.side?.resolve(states);
          }),
        );

    Color navigationColor(Set<WidgetState> states) {
      if (states.contains(WidgetState.disabled)) return theme.disabledColor;
      return states.contains(WidgetState.selected)
          ? colors.primary
          : colors.onSurfaceVariant;
    }

    final label = text.labelMedium ?? const TextStyle();
    TextStyle navigationLabel(Set<WidgetState> states) => label.copyWith(
      fontSize: label.fontSize ?? TypeScale.label,
      color: navigationColor(states),
      fontWeight: states.contains(WidgetState.selected)
          ? FontWeight.w700
          : FontWeight.w500,
    );

    return theme.copyWith(
      scaffoldBackgroundColor: colors.surface,
      canvasColor: colors.surface,
      cardColor: colors.surfaceContainer,
      dividerColor: colors.outlineVariant,
      focusColor: colors.primary.withValues(alpha: .10),
      hoverColor: colors.onSurface.withValues(alpha: .05),
      iconTheme: theme.iconTheme.copyWith(color: colors.onSurface),
      textTheme: text.copyWith(
        headlineLarge: heading(text.headlineLarge ?? const TextStyle()),
        headlineMedium: heading(text.headlineMedium ?? const TextStyle()),
        bodySmall: text.bodySmall?.copyWith(color: colors.onSurfaceVariant),
      ),
      dividerTheme: theme.dividerTheme.copyWith(
        color: colors.outlineVariant,
        thickness: 1,
        space: 1,
      ),
      appBarTheme: theme.appBarTheme.copyWith(
        backgroundColor: colors.surface,
        foregroundColor: colors.onSurface,
        elevation: 0,
        scrolledUnderElevation: 0,
        titleTextStyle: barTitle,
      ),
      tabBarTheme: theme.tabBarTheme.copyWith(
        indicatorColor: colors.primary,
        labelColor: colors.primary,
        unselectedLabelColor: colors.onSurfaceVariant,
        dividerColor: colors.outlineVariant,
      ),
      navigationBarTheme: theme.navigationBarTheme.copyWith(
        backgroundColor: colors.surface,
        elevation: 0,
        indicatorColor: colors.primaryContainer,
        indicatorShape: _control,
        labelTextStyle: WidgetStateProperty.resolveWith(navigationLabel),
        iconTheme: WidgetStateProperty.resolveWith(
          (states) => IconThemeData(color: navigationColor(states)),
        ),
      ),
      navigationRailTheme: theme.navigationRailTheme.copyWith(
        backgroundColor: colors.surface,
        indicatorColor: colors.primaryContainer,
        indicatorShape: _control,
        selectedLabelTextStyle: navigationLabel(const {WidgetState.selected}),
        unselectedLabelTextStyle: navigationLabel(const {}),
        selectedIconTheme: IconThemeData(color: colors.primary),
        unselectedIconTheme: IconThemeData(color: colors.onSurfaceVariant),
      ),
      listTileTheme: theme.listTileTheme.copyWith(
        selectedColor: colors.onPrimaryContainer,
        selectedTileColor: colors.primaryContainer,
        shape: _control,
      ),
      inputDecorationTheme: theme.inputDecorationTheme.copyWith(
        border: const OutlineInputBorder(borderRadius: _corners),
        fillColor: colors.surfaceContainerHigh,
      ),
      textSelectionTheme: theme.textSelectionTheme.copyWith(
        selectionColor: colors.primary.withValues(alpha: .2),
      ),
      chipTheme: theme.chipTheme.copyWith(
        shape: _control,
        backgroundColor: colors.surfaceContainer,
        selectedColor: colors.primaryContainer,
        secondarySelectedColor: colors.primaryContainer,
        checkmarkColor: colors.onPrimaryContainer,
        side: WidgetStateBorderSide.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) return null;
          if (states.contains(WidgetState.focused)) return focus;
          if (states.contains(WidgetState.selected)) {
            return BorderSide(color: colors.primary, width: 1.5);
          }
          return BorderSide(color: colors.outlineVariant);
        }),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: button(theme.iconButtonTheme.style),
      ),
      textButtonTheme: TextButtonThemeData(
        style: button(theme.textButtonTheme.style),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: button(theme.filledButtonTheme.style),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: button(theme.outlinedButtonTheme.style),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: button(theme.elevatedButtonTheme.style),
      ),
      segmentedButtonTheme: theme.segmentedButtonTheme.copyWith(
        style: button(theme.segmentedButtonTheme.style),
      ),
      cardTheme: theme.cardTheme.copyWith(
        color: colors.surfaceContainer,
        elevation: 0,
        shape: panel,
      ),
      dialogTheme: theme.dialogTheme.copyWith(
        backgroundColor: colors.surfaceContainer,
        shape: panel,
        titleTextStyle: barTitle,
      ),
      popupMenuTheme: theme.popupMenuTheme.copyWith(
        color: colors.surfaceContainer,
        elevation: 2,
        shape: panel,
      ),
      bottomSheetTheme: theme.bottomSheetTheme.copyWith(
        backgroundColor: colors.surfaceContainer,
        modalBackgroundColor: colors.surfaceContainer,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(groupRadius),
          ),
        ),
      ),
    );
  }
}
