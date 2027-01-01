import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'tokens.dart' show Radii;

abstract final class FrostedTheme {
  static bool get useBackdropBlur =>
      defaultTargetPlatform != TargetPlatform.windows;

  static const sheetRadius = BorderRadius.vertical(top: Radius.circular(26));
  static const panelRadius = BorderRadius.all(Radius.circular(Radii.xl));
  static const drawerRadius = BorderRadius.horizontal(
    left: Radius.circular(22),
  );

  static Color control(ColorScheme colors, {bool selected = false}) {
    final dark = colors.brightness == Brightness.dark;
    return selected
        ? colors.primary.withValues(alpha: dark ? .22 : .14)
        : Colors.white.withValues(alpha: dark ? .08 : .46);
  }

  static BorderSide edge(ColorScheme colors, {bool selected = false}) =>
      BorderSide(
        color: selected
            ? colors.primary.withValues(alpha: .62)
            : Colors.white.withValues(
                alpha: colors.brightness == Brightness.dark ? .16 : .82,
              ),
      );

  static ThemeData apply(ThemeData theme) {
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final panel = (dark ? const Color(0xFF1A2030) : const Color(0xFFF8FAFF))
        .withValues(alpha: .94);
    final side = edge(colors);
    final divider = colors.onSurface.withValues(alpha: dark ? .14 : .11);
    return theme.copyWith(
      dividerColor: divider,
      dividerTheme: theme.dividerTheme.copyWith(color: divider),
      inputDecorationTheme: theme.inputDecorationTheme.copyWith(
        fillColor: control(colors),
      ),
      chipTheme: theme.chipTheme.copyWith(
        backgroundColor: control(colors),
        selectedColor: control(colors, selected: true),
        side: side,
      ),
      cardTheme: CardThemeData(
        color: panel,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: panelRadius, side: side),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: panel,
        surfaceTintColor: Colors.transparent,
        barrierColor: const Color(0x57101930),
        elevation: 12,
        shadowColor: const Color(0x40202B52),
        shape: RoundedRectangleBorder(borderRadius: panelRadius, side: side),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: panel,
        surfaceTintColor: Colors.transparent,
        elevation: 8,
        shadowColor: const Color(0x40202B52),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Radii.lg),
          side: side,
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        modalBarrierColor: const Color(0x47101930),
        modalBackgroundColor: panel,
        surfaceTintColor: Colors.transparent,
        modalElevation: 0,
        shape: const RoundedRectangleBorder(borderRadius: sheetRadius),
      ),
    );
  }
}

class FrostedIcon extends StatelessWidget {
  const FrostedIcon(this.icon, {super.key, this.enabled = true});

  final IconData icon;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Container(
      width: 34,
      height: 34,
      decoration: BoxDecoration(
        color: FrostedTheme.control(colors),
        border: Border.fromBorderSide(FrostedTheme.edge(colors)),
        borderRadius: BorderRadius.circular(Radii.sm),
      ),
      child: Icon(
        icon,
        size: 20,
        color: enabled ? colors.primary : theme.disabledColor,
      ),
    );
  }
}

class FrostedSurface extends StatelessWidget {
  const FrostedSurface({
    super.key,
    required this.child,
    required this.borderRadius,
    this.grouped = false,
    this.overVideo = false,
    this.tint,
  });

  final Widget child;
  final BorderRadius borderRadius;
  final bool grouped;
  final bool overVideo;
  final Color? tint;

  static final _cardBlur = ImageFilter.blur(sigmaX: 14, sigmaY: 14);
  static final _panelBlur = ImageFilter.blur(sigmaX: 22, sigmaY: 22);

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final contrast = MediaQuery.highContrastOf(context);
    final blur = !contrast && FrostedTheme.useBackdropBlur;
    final base = dark ? const Color(0xFF111726) : const Color(0xFFFAFCFF);
    final light = dark ? const Color(0xFF30394E) : Colors.white;
    final opacity = switch ((overVideo, grouped)) {
      (true, _) => blur ? .82 : .88,
      (_, true) => blur ? .48 : .60,
      _ => blur ? .76 : .86,
    };
    final reflection = Color.lerp(
      light,
      tint ?? colors.primary,
      tint == null ? .055 : .22,
    )!;
    final panel = DecoratedBox(
      decoration: BoxDecoration(
        color: contrast ? colors.surface : null,
        gradient: contrast
            ? null
            : LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                stops: const [0, .48, 1],
                colors: [
                  reflection.withValues(alpha: opacity + .12),
                  base.withValues(alpha: opacity),
                  Color.lerp(
                    base,
                    light,
                    .36,
                  )!.withValues(alpha: opacity + .07),
                ],
              ),
      ),
      child: Material(type: MaterialType.transparency, child: child),
    );
    final surface = ClipRRect(
      borderRadius: borderRadius,
      child: CustomPaint(
        foregroundPainter: _GlassRim(borderRadius, dark, contrast),
        child: !blur
            ? panel
            : grouped
            ? BackdropFilter.grouped(filter: _cardBlur, child: panel)
            : BackdropFilter(filter: _panelBlur, child: panel),
      ),
    );
    if (!blur) return surface;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: [
          BoxShadow(
            color: (dark ? Colors.black : const Color(0xFF364977)).withValues(
              alpha: grouped ? .08 : .16,
            ),
            blurStyle: BlurStyle.outer,
            blurRadius: grouped ? 12 : 24,
            offset: Offset(0, grouped ? 4 : 8),
          ),
        ],
      ),
      child: surface,
    );
  }
}

class FrostedSheet extends StatelessWidget {
  const FrostedSheet({super.key, required this.child, this.showHandle = true});

  final Widget child;
  final bool showHandle;

  @override
  Widget build(BuildContext context) => FrostedSurface(
    borderRadius: FrostedTheme.sheetRadius,
    child: !showHandle
        ? child
        : Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Semantics(
                button: true,
                label: MaterialLocalizations.of(
                  context,
                ).modalBarrierDismissLabel,
                child: InkWell(
                  borderRadius: BorderRadius.circular(20),
                  onTap: () => Navigator.maybePop(context),
                  child: SizedBox(
                    width: 72,
                    height: 44,
                    child: Center(
                      child: Container(
                        width: 36,
                        height: 4,
                        decoration: BoxDecoration(
                          color: Theme.of(
                            context,
                          ).colorScheme.onSurface.withValues(alpha: .32),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Flexible(child: child),
            ],
          ),
  );
}

class _GlassRim extends CustomPainter {
  const _GlassRim(this.radius, this.dark, this.contrast);

  final BorderRadius radius;
  final bool dark;
  final bool contrast;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.shortestSide < 2) return;
    final rect = Offset.zero & size;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    if (contrast) {
      paint.color = dark ? Colors.white70 : Colors.black54;
    } else {
      paint.shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: dark
            ? const [Color(0x73FFFFFF), Color(0x1AFFFFFF), Color(0x42D6E8FF)]
            : const [Colors.white, Color(0x80FFFFFF), Color(0xDBFFFFFF)],
      ).createShader(rect);
    }
    canvas.drawRRect(radius.toRRect(rect).scaleRadii().deflate(.5), paint);
  }

  @override
  bool shouldRepaint(_GlassRim oldDelegate) =>
      radius != oldDelegate.radius ||
      dark != oldDelegate.dark ||
      contrast != oldDelegate.contrast;
}

class FrostedBackground extends CustomPainter {
  const FrostedBackground(this.colors, {required this.pureBlack});

  final ColorScheme colors;
  final bool pureBlack;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final dark = colors.brightness == Brightness.dark;
    if (pureBlack && dark) {
      canvas.drawRect(rect, Paint()..color = Colors.black);
      return;
    }
    final base = dark ? const Color(0xFF101421) : const Color(0xFFEAF0FC);
    if (!FrostedTheme.useBackdropBlur) {
      final gradient = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          Color.lerp(base, const Color(0xFF9683FA), dark ? .22 : .32)!,
          base,
          Color.lerp(base, const Color(0xFF39CADF), dark ? .16 : .22)!,
          Color.lerp(base, colors.primary, dark ? .18 : .14)!,
        ],
      );
      canvas.drawRect(rect, Paint()..shader = gradient.createShader(rect));
      return;
    }
    canvas.drawRect(rect, Paint()..color = base);
    void glow(Alignment center, Color color, double strength) {
      final tint = color.withValues(alpha: strength);
      canvas.drawRect(
        rect,
        Paint()
          ..shader = RadialGradient(
            center: center,
            radius: .8,
            colors: [tint, tint.withValues(alpha: 0)],
          ).createShader(rect),
      );
    }

    glow(const Alignment(-.88, -.85), const Color(0xFF9683FA), dark ? .36 : .5);
    glow(const Alignment(.93, -.25), const Color(0xFF39CADF), dark ? .26 : .38);
    glow(const Alignment(-.36, .92), colors.primary, dark ? .24 : .28);
    final w = size.width;
    final h = size.height;
    final sweep = Path()
      ..moveTo(0, h * .42)
      ..cubicTo(w * .32, h * .14, w * .62, h * .64, w, h * .32)
      ..lineTo(w, h * .68)
      ..cubicTo(w * .56, h * .98, w * .42, h * .36, 0, h * .82)
      ..close();
    canvas.drawPath(
      sweep,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Colors.white.withValues(alpha: dark ? .07 : .38),
            const Color(0x008286F7),
            const Color(0xFF838BF7).withValues(alpha: dark ? .18 : .22),
          ],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(FrostedBackground oldDelegate) =>
      colors != oldDelegate.colors || pureBlack != oldDelegate.pureBlack;
}
