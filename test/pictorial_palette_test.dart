import 'dart:math' as math;

import 'package:duanju_app/theme_color.dart';
import 'package:duanju_app/ui/theme/pictorial_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

double _contrast(Color a, Color b) {
  final x = a.computeLuminance();
  final y = b.computeLuminance();
  return (math.max(x, y) + .05) / (math.min(x, y) + .05);
}

void _readable(Color foreground, Color background, String role) {
  expect(foreground.a == 1 && background.a == 1, isTrue, reason: role);
  expect(_contrast(foreground, background) >= 4.5, isTrue, reason: role);
}

void _action(Color foreground, Color background, String role) {
  _readable(foreground, background, role);
  final overlay = foreground.withValues(alpha: .10);
  _readable(foreground, Color.alphaBlend(overlay, background), '$role focus');
}

void main() {
  final seeds = [
    for (final color in ThemeColor.values) Color(color.seed),
    Colors.black,
    const Color(0xFF0000FF),
    const Color(0xFF00FF00),
    const Color(0xFFFFEE00),
    const Color(0xFF010101),
    const Color(0xFFFEFEFE),
  ];
  for (final (brightness, pureBlack, surface) in [
    (Brightness.light, false, 0xFFFBF6EA),
    (Brightness.light, true, 0xFFFBF6EA),
    (Brightness.dark, false, 0xFF1C1B1A),
    (Brightness.dark, true, 0xFF000000),
  ]) {
    test('palette contrast: $brightness, pureBlack=$pureBlack', () {
      for (final seed in seeds) {
        final seeded = ColorScheme.fromSeed(
          seedColor: seed,
          brightness: brightness,
          dynamicSchemeVariant: seed == Colors.white || seed == Colors.black
              ? DynamicSchemeVariant.monochrome
              : DynamicSchemeVariant.tonalSpot,
        );
        final colors = PictorialTheme.colors(
          seeded,
          seed: seed,
          pureBlack: pureBlack,
        );
        expect(colors.surface.toARGB32(), surface);
        expect(colors.surfaceContainerLowest.toARGB32(), surface);
        expect(colors.error, seeded.error);
        expect(colors.onError, seeded.onError);
        for (final background in [
          colors.surface,
          colors.surfaceDim,
          colors.surfaceBright,
          colors.surfaceContainerLow,
          colors.surfaceContainer,
          colors.surfaceContainerHigh,
          colors.surfaceContainerHighest,
          colors.primaryContainer,
          colors.secondaryContainer,
          if (brightness == Brightness.dark)
            Color.alphaBlend(
              colors.primary.withValues(alpha: .09),
              colors.surfaceContainer,
            ),
        ]) {
          _readable(colors.onSurface, background, 'body');
          _readable(colors.onSurfaceVariant, background, 'caption');
          _readable(colors.primary, background, 'action');
          _readable(colors.error, background, 'error');
          _readable(colors.tertiary, background, 'warning');
        }
        _action(colors.primary, colors.surface, 'text button');
        _action(colors.onPrimary, colors.primary, 'primary');
        _readable(colors.onSecondary, colors.secondary, 'secondary');
        _action(colors.onPrimaryContainer, colors.primaryContainer, 'chip');
        _action(colors.onSecondaryContainer, colors.primaryContainer, 'choice');
        _action(
          colors.onSecondaryContainer,
          colors.secondaryContainer,
          'tonal',
        );
        _readable(colors.onInverseSurface, colors.inverseSurface, 'inverse');
        _readable(
          colors.inversePrimary,
          colors.inverseSurface,
          'inverse action',
        );
        for (final fill in [colors.primaryFixed, colors.primaryFixedDim]) {
          _readable(colors.onPrimaryFixed, fill, 'fixed');
          _readable(colors.onPrimaryFixedVariant, fill, 'fixed variant');
        }
      }
    });
  }
}
