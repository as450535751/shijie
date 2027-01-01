import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'isle_theme.dart';
import 'motion.dart';
import 'operation_skin.dart';
import 'pictorial_theme.dart';

abstract final class AppTheme {
  static final cjkTextStyle = switch (Platform.operatingSystem) {
    'windows' => const TextStyle(fontFamily: 'Microsoft YaHei'),
    'ios' || 'macos' => const TextStyle(
      fontFamily: 'PingFang SC',
      fontFamilyFallback: ['Hiragino Sans GB'],
    ),
    'linux' => const TextStyle(
      fontFamily: 'Noto Sans CJK SC',
      fontFamilyFallback: ['Source Han Sans SC', 'WenQuanYi Micro Hei'],
    ),
    _ => const TextStyle(
      fontFamily: 'Noto Sans CJK SC',
      fontFamilyFallback: ['Noto Sans SC', 'sans-serif'],
    ),
  };

  static ThemeMode mode(String preference) => switch (preference) {
    'light' => ThemeMode.light,
    'dark' => ThemeMode.dark,
    _ => ThemeMode.system,
  };

  static SystemUiOverlayStyle systemBars(Brightness brightness) {
    final icons = brightness == Brightness.dark
        ? Brightness.light
        : Brightness.dark;
    return SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: icons,
      statusBarBrightness: brightness,
      systemStatusBarContrastEnforced: false,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
      systemNavigationBarIconBrightness: icons,
      systemNavigationBarContrastEnforced: false,
    );
  }

  static ThemeData build(
    Color seed,
    Brightness brightness, {
    required bool television,
    bool pureBlack = false,
    bool? frostedSkin,
    InterfaceSkin? skin,
  }) {
    final operation = OperationSkin(
      skin: skin,
      frosted: frostedSkin,
      seed: seed,
      television: television,
      pureBlack: pureBlack,
    );
    final isle = operation.skin == InterfaceSkin.isle;
    final pictorial = operation.skin == InterfaceSkin.pictorial;
    final white = seed == Colors.white;
    final seeded = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: brightness,
      dynamicSchemeVariant: white || seed == Colors.black
          ? DynamicSchemeVariant.monochrome
          : DynamicSchemeVariant.tonalSpot,
    );
    final ColorScheme scheme;
    if (isle) {
      scheme = IsleTheme.colors(seeded, seed: seed, pureBlack: pureBlack);
    } else if (pictorial) {
      scheme = PictorialTheme.colors(seeded, seed: seed, pureBlack: pureBlack);
    } else if (white && brightness == Brightness.light) {
      scheme = seeded.copyWith(surface: Colors.white);
    } else if (pureBlack && brightness == Brightness.dark) {
      scheme = seeded.copyWith(
        surface: Colors.black,
        surfaceDim: Colors.black,
        surfaceContainerLowest: Colors.black,
        surfaceContainerLow: const Color(0xFF0B0B0B),
        surfaceContainer: const Color(0xFF121212),
        surfaceContainerHigh: const Color(0xFF1A1A1A),
        surfaceContainerHighest: const Color(0xFF242424),
      );
    } else {
      scheme = seeded;
    }
    final theme = ThemeData(
      useMaterial3: true,
      extensions: [operation],
      colorScheme: scheme,
      fontFamily: cjkTextStyle.fontFamily,
      fontFamilyFallback: cjkTextStyle.fontFamilyFallback,
      scaffoldBackgroundColor: scheme.surface,
      pageTransitionsTheme: pageTransitions(television: television),
      appBarTheme: AppBarTheme(
        backgroundColor: scheme.surface,
        foregroundColor: scheme.onSurface,
        scrolledUnderElevation: 0,
        centerTitle: false,
        systemOverlayStyle: systemBars(brightness),
      ),
      dividerTheme: DividerThemeData(
        color: scheme.outlineVariant,
        space: 1,
        thickness: 1,
      ),
    );
    if (isle) return IsleTheme.apply(theme, television: television);
    if (pictorial) return PictorialTheme.apply(theme, television: television);
    final titled = theme.copyWith(
      appBarTheme: theme.appBarTheme.copyWith(
        titleTextStyle: theme.textTheme.titleLarge?.copyWith(
          fontSize: 20,
          fontWeight: FontWeight.w700,
          color: scheme.onSurface,
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return theme.textTheme.labelMedium?.copyWith(
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? scheme.onSurface : scheme.onSurfaceVariant,
          );
        }),
      ),
    );
    final platform = television ? _television(titled) : titled;
    return operation.frosted ? FrostedTheme.apply(platform) : platform;
  }

  static ThemeData _television(ThemeData theme) {
    final colors = theme.colorScheme;
    final button = ButtonStyle(
      overlayColor: WidgetStateProperty.resolveWith<Color?>(
        (states) => states.contains(WidgetState.focused)
            ? colors.onSurface.withValues(alpha: 0.12)
            : null,
      ),
      minimumSize: const WidgetStatePropertyAll(Size(52, 48)),
    );
    return theme.copyWith(
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      hoverColor: colors.onSurface.withValues(alpha: 0.08),
      focusColor: colors.primary.withValues(alpha: 0.16),
      iconButtonTheme: IconButtonThemeData(style: button),
      filledButtonTheme: FilledButtonThemeData(style: button),
      outlinedButtonTheme: OutlinedButtonThemeData(style: button),
      textButtonTheme: TextButtonThemeData(style: button),
    );
  }
}
