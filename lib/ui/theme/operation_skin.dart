import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

enum PanelStyle { liquid, frosted }

class OperationSkin extends ThemeExtension<OperationSkin> {
  const OperationSkin({
    required this.frosted,
    this.panelStyle = PanelStyle.frosted,
  });

  final bool frosted;
  final PanelStyle panelStyle;

  static bool isFrosted(ThemeData theme) =>
      theme.extension<OperationSkin>()?.frosted ?? false;

  static PanelStyle panel(ThemeData theme) =>
      theme.extension<OperationSkin>()?.panelStyle ?? PanelStyle.frosted;

  @override
  OperationSkin copyWith({bool? frosted, PanelStyle? panelStyle}) =>
      OperationSkin(
        frosted: frosted ?? this.frosted,
        panelStyle: panelStyle ?? this.panelStyle,
      );

  @override
  OperationSkin lerp(OperationSkin? other, double t) =>
      other != null && t >= 0.5 ? other : this;
}

class FrostedSurface extends StatelessWidget {
  const FrostedSurface({
    super.key,
    required this.child,
    required this.borderRadius,
    this.blur = true,
    this.overVideo = false,
    this.tint,
  });

  final Widget child;
  final BorderRadius borderRadius;
  final bool blur;
  final bool overVideo;
  final Color? tint;

  static final _filter = ImageFilter.blur(sigmaX: 17, sigmaY: 17);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = overVideo || theme.brightness == Brightness.dark;
    final base = overVideo ? const Color(0xFF191D28) : colors.surface;
    final highlight = Color.alphaBlend(
      (tint ?? (dark ? colors.primary : Colors.white)).withValues(
        alpha: tint != null ? .24 : (dark ? .13 : .7),
      ),
      base,
    );
    final panel = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            highlight.withValues(alpha: overVideo ? .68 : .58),
            base.withValues(alpha: overVideo ? .51 : .35),
          ],
        ),
        border: Border.all(
          color: (tint ?? (dark ? Colors.white : colors.primary)).withValues(
            alpha: tint != null ? .40 : (dark ? .17 : .22),
          ),
        ),
      ),
      child: Material(type: MaterialType.transparency, child: child),
    );
    return ClipRRect(
      borderRadius: borderRadius,
      child: blur ? BackdropFilter(filter: _filter, child: panel) : panel,
    );
  }
}

class PanelSurface extends StatelessWidget {
  const PanelSurface({
    super.key,
    required this.child,
    required this.borderRadius,
  });

  final Widget child;
  final BorderRadius borderRadius;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final liquid = OperationSkin.panel(theme) == PanelStyle.liquid;
    final base = colors.surface;
    final highlight = Color.alphaBlend(
      (dark ? colors.primary : Colors.white).withValues(alpha: dark ? .13 : .7),
      base,
    );
    final panel = liquid
        ? DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  highlight.withValues(alpha: .58),
                  base.withValues(alpha: .35),
                ],
              ),
              border: Border.all(
                color: (dark ? Colors.white : colors.primary).withValues(
                  alpha: dark ? .17 : .22,
                ),
              ),
            ),
            child: Material(type: MaterialType.transparency, child: child),
          )
        : DecoratedBox(
            decoration: BoxDecoration(
              color: colors.surfaceContainerHigh.withValues(alpha: .72),
              border: Border.all(
                color: colors.outlineVariant.withValues(alpha: .6),
              ),
            ),
            child: Material(type: MaterialType.transparency, child: child),
          );
    return ClipRRect(
      borderRadius: borderRadius,
      child: OperationSkin.isFrosted(theme)
          ? BackdropFilter(filter: FrostedSurface._filter, child: panel)
          : panel,
    );
  }
}

class OperationBackdrop extends StatelessWidget {
  const OperationBackdrop({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (!OperationSkin.isFrosted(theme)) return child;
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: colors.surface,
              gradient: RadialGradient(
                center: const Alignment(-.9, -.85),
                radius: 1.28,
                colors: [
                  Color.alphaBlend(
                    colors.primary.withValues(alpha: dark ? .31 : .29),
                    colors.surface,
                  ),
                  colors.surface,
                ],
              ),
            ),
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(1, .66),
                  radius: .96,
                  colors: [
                    colors.tertiary.withValues(alpha: dark ? .28 : .29),
                    colors.tertiary.withValues(alpha: 0),
                  ],
                ),
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }
}
