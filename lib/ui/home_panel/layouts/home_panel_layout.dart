import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../app_language.dart';
import '../../../explore_caption.dart';
import '../../../home_panel_preferences.dart';
import '../../../models.dart';
import '../../theme/isle_theme.dart';
import '../../theme/motion.dart';
import '../../theme/operation_skin.dart';
import '../../theme/pictorial_theme.dart';
import '../../theme/tokens.dart' show Insets, Radii, Sizes, TypeScale;
import '../../widgets/cover_aspect_cache.dart';
import '../../widgets/cover_image.dart';
import '../../widgets/drama_tile.dart';
import '../../widgets/focus_ring.dart';
import 'home_panel_geometry.dart';

export 'home_panel_frame.dart';

HomePanelGeometry homePanelGroupGeometry(
  BuildContext context, {
  required HomePanelLayout layout,
  required HomePanelStyle style,
  required double width,
  required double maxHeight,
}) => _measure(context, layout, style, width, maxHeight).geometry;

double _lineHeight(BuildContext context, TextStyle style) {
  final height = OperationSkin.isPictorial(Theme.of(context))
      ? MediaQuery.maybeLineHeightScaleFactorOverrideOf(context) ??
            style.height!
      : style.height!;
  return (MediaQuery.textScalerOf(context).scale(style.fontSize!) * height)
      .ceilToDouble();
}

typedef _Measurement = ({
  HomePanelGeometry geometry,
  TextStyle title,
  TextStyle subtitle,
});

_Measurement _measure(
  BuildContext context,
  HomePanelLayout layout,
  HomePanelStyle style,
  double width,
  double maxHeight,
) {
  final theme = Theme.of(context);
  final title = DramaTile.titleStyle(context);
  final subtitle = DramaTile.subtitleStyle(context);
  final feature = title.copyWith(
    fontSize: theme.textTheme.titleLarge?.fontSize ?? TypeScale.display,
    fontWeight: FontWeight.w700,
    height: 1.2,
  );
  final geometry = HomePanelGeometry.measure(
    layout: layout,
    style: style,
    width: width,
    maxHeight: maxHeight,
    gap: OperationSkin.isPictorial(theme)
        ? PictorialTheme.posterGap
        : OperationSkin.isIsle(theme)
        ? IsleTheme.posterGap
        : Insets.gap,
    lines: (
      title: _lineHeight(context, title),
      subtitle: _lineHeight(context, subtitle),
      feature: _lineHeight(context, feature),
      captionGap: DramaTile.captionGap(context),
    ),
  );
  final light = geometry.overlay || style == HomePanelStyle.cinema;
  final heading = geometry.layout == HomePanelLayout.feature ? feature : title;
  return (
    geometry: geometry,
    title: heading.copyWith(
      color: light ? Colors.white : theme.colorScheme.onSurface,
    ),
    subtitle: light
        ? subtitle.copyWith(color: const Color(0xE6FFFFFF))
        : subtitle,
  );
}

class HomePanelGroup extends StatelessWidget {
  const HomePanelGroup({
    super.key,
    required this.layout,
    required this.style,
    required this.items,
    required this.onOpen,
  });

  final HomePanelLayout layout;
  final HomePanelStyle style;
  final List<Drama> items;
  final ValueChanged<Drama> onOpen;

  static double minimumHeight(BuildContext context) => math.max(
    Sizes.button,
    _lineHeight(context, DramaTile.titleStyle(context)),
  );

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, constraints) {
        final measured = _measure(
          context,
          layout,
          style,
          constraints.hasBoundedWidth
              ? constraints.maxWidth
              : MediaQuery.sizeOf(context).width,
          constraints.maxHeight,
        );
        final geometry = measured.geometry;
        if (geometry.height == 0) return const SizedBox.shrink();
        final count = math.min(items.length, geometry.capacity);
        final waterfall = geometry.layout == HomePanelLayout.waterfall;
        final ids = items.take(count).map((drama) => drama.id);
        Widget render(BuildContext context) {
          final tiles = geometry.tiles(
            count,
            aspects: waterfall
                ? ids.map(CoverAspectCache.of).toList(growable: false)
                : const [],
          );
          return Stack(
            clipBehavior: Clip.none,
            children: [
              for (final (index, rect) in tiles.indexed)
                Positioned.fromRect(
                  key: ValueKey((index, items[index].id)),
                  rect: rect,
                  child: _PanelTile(
                    drama: items[index],
                    onOpen: onOpen,
                    measured: measured,
                    size: rect.size,
                  ),
                ),
            ],
          );
        }

        return SizedBox(
          width: geometry.width,
          height: geometry.height,
          child: waterfall
              ? CoverAspectBuilder(dramaIds: ids, builder: render)
              : render(context),
        );
      },
    );
  }
}

class _PanelTile extends StatelessWidget {
  const _PanelTile({
    required this.drama,
    required this.onOpen,
    required this.measured,
    required this.size,
  });

  final Drama drama;
  final ValueChanged<Drama> onOpen;
  final _Measurement measured;
  final Size size;

  HomePanelGeometry get geometry => measured.geometry;

  String _subtitle() {
    if (geometry.layout != HomePanelLayout.compact &&
        geometry.layout != HomePanelLayout.feature) {
      return '';
    }
    final caption = exploreCaption(drama);
    return [
      if (caption.subtitle.isNotEmpty) caption.subtitle,
      if (caption.badge.isNotEmpty) caption.badge,
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final radius = DramaCover.radiusFor(
      theme,
      isle ? IsleTheme.thumbnailRadius : Radii.sm,
    );
    final title = drama.title.trim().isEmpty ? tr('未命名') : drama.title;
    final subtitle = _subtitle();
    final bounds = geometry.content(size, hasSubtitle: subtitle.isNotEmpty);
    final heading = bounds.title;
    return _TileAction(
      radius: radius,
      onTap: () => onOpen(drama),
      child: Semantics(
        button: true,
        label: heading == null ? title : null,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (bounds.cover case final cover?)
              Positioned.fromRect(
                rect: cover,
                child: _cover(
                  context,
                  cover,
                  radius,
                  isle || OperationSkin.isPictorial(theme),
                ),
              ),
            if (geometry.overlay && heading != null) _shade(heading, radius),
            if (heading == null)
              Center(
                child: Icon(
                  Icons.movie_creation_outlined,
                  color: measured.title.color,
                  size: math.min(24, size.shortestSide),
                ),
              )
            else
              _line(heading, title, measured.title),
            if (bounds.subtitle case final rect?)
              _line(rect, subtitle, measured.subtitle),
          ],
        ),
      ),
    );
  }

  Widget _shade(Rect heading, double radius) => IgnorePointer(
    child: DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: [
            math.max(.5, (heading.top - 2 * heading.height) / size.height),
            heading.top / size.height,
            1,
          ],
          colors: const [
            Colors.transparent,
            Color(0x99000000),
            Color(0xE6000000),
          ],
        ),
      ),
    ),
  );

  Widget _cover(
    BuildContext context,
    Rect rect,
    double radius,
    bool compactLabels,
  ) {
    final scaler = MediaQuery.textScalerOf(context);
    final badge = geometry.overlay ? 0 : scaler.scale(12) * 1.4 + 8;
    final top = drama.vip ? scaler.scale(11) * 1.2 + 36 : 27.0;
    final details =
        geometry.layout != HomePanelLayout.compact &&
        (compactLabels || (rect.height >= top + badge && rect.width >= top));
    return DramaCover(
      drama: drama,
      radius: radius,
      details: details,
      badgeText: geometry.overlay ? '' : null,
      exploreBlur: true,
      thumbnail: true,
    );
  }

  Widget _line(Rect rect, String text, TextStyle style) => Positioned.fromRect(
    rect: rect,
    child: Text(
      text,
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.ellipsis,
      style: style,
    ),
  );
}

class _TileAction extends StatefulWidget {
  const _TileAction({
    required this.radius,
    required this.onTap,
    required this.child,
  });

  final double radius;
  final VoidCallback onTap;
  final Widget child;

  @override
  State<_TileAction> createState() => _TileActionState();
}

class _TileActionState extends State<_TileAction> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final border = BorderRadius.circular(widget.radius);
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurface;
    final opacity = _pressed ? .12 : (_hovered ? .08 : 0.0);
    return FocusRing(
      radius: widget.radius,
      offset: OperationSkin.isPictorial(theme) ? -1 : 0,
      scale: 1,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: widget.onTap,
          onHover: (hovered) => setState(() => _hovered = hovered),
          onHighlightChanged: (pressed) => setState(() => _pressed = pressed),
          borderRadius: border,
          splashFactory: NoSplash.splashFactory,
          overlayColor: const WidgetStatePropertyAll(Colors.transparent),
          child: AnimatedContainer(
            duration: Motion.of(context, Motion.short),
            foregroundDecoration: BoxDecoration(
              borderRadius: border,
              color: color.withValues(alpha: opacity),
            ),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}
