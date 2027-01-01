import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../app_language.dart';
import '../../../home_panel_preferences.dart';
import '../../theme/isle_theme.dart';
import '../../theme/operation_skin.dart';
import '../../theme/pictorial_theme.dart';
import '../../widgets/focus_ring.dart';
import '../layouts/home_panel_geometry.dart';
import '../layouts/home_panel_layout.dart';
import '../layouts/home_panel_title.dart';
import '../pages/home_panel_controller.dart'
    show homePanelContentBudget, homePanelHeaderGap;
import '../paging/home_panel_pager.dart';
import '../paging/home_panel_paging_controls.dart';

class HomeCardAppearance extends StatelessWidget {
  const HomeCardAppearance({
    super.key,
    required this.card,
    required this.onChanged,
  });

  final HomePanelCard card;
  final ValueChanged<HomePanelCard>? onChanged;

  Widget _options<T extends Enum>(
    BuildContext context, {
    required String title,
    required List<T> values,
    required T selected,
    required String Function(T value) label,
    required HomePanelCard Function(T value) select,
    required int maxColumns,
  }) {
    final theme = Theme.of(context);
    final pictorial = OperationSkin.isPictorial(theme);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 8,
      children: [
        Semantics(
          header: true,
          child: Text(
            title,
            style: pictorial
                ? PictorialTheme.heading(theme.textTheme.titleMedium!)
                : theme.textTheme.titleSmall,
          ),
        ),
        LayoutBuilder(
          builder: (context, bounds) {
            const gap = 8.0;
            var minWidth =
                26 +
                MediaQuery.textScalerOf(context).scale(14) *
                    (maxColumns == 2 ? 7 : 5);
            if (pictorial) {
              final text = homePanelTextStyle(
                context,
                theme.textTheme.labelLarge!,
              ).copyWith(fontWeight: FontWeight.w700);
              final painter = TextPainter(
                textDirection: Directionality.of(context),
                textScaler: MediaQuery.textScalerOf(context),
                maxLines: 1,
              );
              for (final value in values) {
                painter.text = TextSpan(text: label(value), style: text);
                painter.layout();
                minWidth = math.max(
                  minWidth,
                  painter.width.ceilToDouble() + 36,
                );
              }
              painter.dispose();
            }
            final columns = ((bounds.maxWidth + gap) / (minWidth + gap))
                .floor()
                .clamp(1, maxColumns);
            final width = (bounds.maxWidth - gap * (columns - 1)) / columns;
            return Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                for (final value in values)
                  SizedBox(
                    width: width,
                    child: _Option(
                      selected: value == selected,
                      label: label(value),
                      layout: value is HomePanelLayout ? value : null,
                      onPressed: onChanged == null
                          ? null
                          : () => onChanged!(select(value)),
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 16,
    children: [
      _options(
        context,
        title: tr('布局'),
        values: HomePanelLayout.values,
        selected: card.layout,
        label: (layout) => tr(layout.label),
        select: (layout) => card.copyWith(layout: layout),
        maxColumns: 3,
      ),
      _options(
        context,
        title: tr('外观'),
        values: HomePanelStyle.values,
        selected: card.style,
        label: (style) => tr(style.label),
        select: (style) => card.copyWith(style: style),
        maxColumns: 3,
      ),
      _options(
        context,
        title: tr('滑动方向'),
        values: HomePanelDirection.values,
        selected: card.direction,
        label: (direction) => tr(direction.label),
        select: (direction) => card.copyWith(direction: direction),
        maxColumns: 2,
      ),
    ],
  );
}

class _Option extends StatelessWidget {
  const _Option({
    required this.selected,
    required this.label,
    required this.layout,
    required this.onPressed,
  });

  final bool selected;
  final String label;
  final HomePanelLayout? layout;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final pictorial = OperationSkin.isPictorial(theme);
    final radius = pictorial
        ? PictorialTheme.controlRadius
        : OperationSkin.isIsle(theme)
        ? IsleTheme.thumbnailRadius
        : 12.0;
    final ink = !selected
        ? colors.onSurface
        : pictorial
        ? colors.primary
        : colors.onPrimaryContainer;
    final outline = pictorial && MediaQuery.highContrastOf(context)
        ? colors.outline
        : colors.outlineVariant;
    return Semantics(
      selected: selected,
      child: FocusRing(
        radius: radius,
        child: OutlinedButton(
          style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.all(8),
            minimumSize: const Size(44, 48),
            foregroundColor: ink,
            backgroundColor: selected
                ? colors.primaryContainer
                : colors.surfaceContainer,
            side: BorderSide(
              color: selected ? colors.primary : outline,
              width: selected ? 2 : 1,
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(radius),
            ),
          ),
          onPressed: onPressed,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 6,
            children: [
              if (layout case final layout?)
                SizedBox(
                  width: 72,
                  height: pictorial ? 32 : 42,
                  child: _Sketch(
                    layout: layout,
                    ink: selected ? ink : colors.onSurfaceVariant,
                  ),
                ),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (selected) Icon(Icons.check_rounded, size: 16, color: ink),
                  Flexible(
                    child: Text(
                      label,
                      textAlign: TextAlign.center,
                      style: pictorial
                          ? TextStyle(
                              fontWeight: selected
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            )
                          : null,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class HomeCardPreview extends StatelessWidget {
  const HomeCardPreview({
    super.key,
    required this.card,
    required this.title,
    required this.availableHeight,
    this.subtitle = '',
    this.number,
  });

  final HomePanelCard card;
  final String title;
  final double availableHeight;
  final String subtitle;
  final int? number;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final horizontal = card.direction == HomePanelDirection.horizontal;
    final groups = card.direction.maxGroups;
    final pictorial = OperationSkin.isPictorial(theme);
    final cinema = card.style == HomePanelStyle.cinema;
    final color = cinema ? Colors.white : colors.onSurface;
    final plain = card.style == HomePanelStyle.plain;
    final background = switch (card.style) {
      HomePanelStyle.plain => Colors.transparent,
      HomePanelStyle.surface => colors.surfaceContainerHigh,
      HomePanelStyle.cinema => const Color(0xFF17191E),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        Text(
          tr('卡片预览 · 最多 {0} 组', [groups]),
          style: pictorial
              ? PictorialTheme.heading(theme.textTheme.titleMedium!)
              : theme.textTheme.titleSmall,
        ),
        if (pictorial)
          LayoutBuilder(
            builder: (context, box) {
              final frame = HomePanelFrame.paddingFor(card.style, box.maxWidth);
              return HomePanelFrame(
                style: card.style,
                child: Builder(
                  builder: (context) => _pictorialPreview(
                    context,
                    math.max(0, box.maxWidth - frame.horizontal),
                    frame.vertical,
                  ),
                ),
              );
            },
          )
        else
          DecoratedBox(
            decoration: BoxDecoration(
              color: background,
              borderRadius: BorderRadius.circular(
                OperationSkin.isIsle(theme) ? IsleTheme.groupRadius : 18,
              ),
            ),
            child: Padding(
              padding: EdgeInsets.all(plain ? 0 : 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 12,
                children: [
                  Text(
                    title,
                    style: theme.textTheme.titleMedium?.copyWith(color: color),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  for (
                    var group = 0;
                    group < (horizontal ? 1 : groups);
                    group++
                  )
                    AspectRatio(
                      aspectRatio: switch (card.layout) {
                        HomePanelLayout.wide => 3.2,
                        HomePanelLayout.compact => 2.5,
                        _ => 2,
                      },
                      child: _Sketch(
                        layout: card.layout,
                        ink: cinema ? Colors.white : colors.primary,
                        cinema: cinema,
                      ),
                    ),
                  if (horizontal)
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      spacing: 5,
                      children: [
                        for (var index = 0; index < groups; index++)
                          Container(
                            width: index == 0 ? 18 : 5,
                            height: 5,
                            decoration: BoxDecoration(
                              color: color.withValues(
                                alpha: index == 0 ? .9 : .3,
                              ),
                              borderRadius: BorderRadius.circular(3),
                            ),
                          ),
                      ],
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _pictorialPreview(BuildContext context, double width, double padding) {
    final theme = Theme.of(context);
    HomePanelGeometry measure(double width, double height) =>
        homePanelGroupGeometry(
          context,
          layout: card.layout,
          style: card.style,
          width: width,
          maxHeight: height,
        );
    final heading = pictorialHomeTitle(context, title, number);
    final detail = homePanelTextStyle(
      context,
      theme.textTheme.bodySmall!.copyWith(fontSize: 13),
    );
    double height(TextSpan span) => measureHomeText(
      context,
      span,
      lines: 2,
      maxWidth: width,
    ).height.ceilToDouble();
    final header =
        height(heading) +
        (subtitle.isEmpty
            ? 0
            : 3 + height(TextSpan(text: subtitle, style: detail)));
    final minimum = homePanelMinimumGroupHeight(context);
    final paging = HomePanelPaging(
      direction: card.direction,
      itemCount: card.direction.previewLimit,
      width: width,
      maxHeight: homePanelContentBudget(
        direction: card.direction,
        availableHeight: availableHeight,
        framePadding: padding,
        headerHeight: header,
        minimum: minimum,
      ),
      measure: (width, height) => measure(width, height).metrics,
      titleLineHeight: minimum - 16,
    );
    final geometry = measure(width, paging.groupHeight);
    final painter = _PreviewPainter(geometry, theme.colorScheme);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text.rich(heading, maxLines: 2, overflow: TextOverflow.ellipsis),
        if (subtitle.isNotEmpty) ...[
          const SizedBox(height: 3),
          Text(
            subtitle,
            style: detail,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
        const SizedBox(height: homePanelHeaderGap),
        for (var i = 0; i < (paging.paged ? 1 : paging.groupCount); i++) ...[
          if (i > 0) const SizedBox(height: HomePanelPaging.groupGap),
          CustomPaint(
            size: Size(geometry.width, geometry.height),
            painter: painter,
          ),
        ],
        if (paging.paged)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: HomePanelIndicator(page: 0, count: paging.groupCount),
          ),
      ],
    );
  }
}

class _PreviewPainter extends CustomPainter {
  const _PreviewPainter(this.geometry, this.colors);

  final HomePanelGeometry geometry;
  final ColorScheme colors;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint();
    for (final tile in geometry.tiles(geometry.capacity)) {
      final bounds = geometry.content(tile.size, hasSubtitle: true);
      if (bounds.cover case final cover?) {
        final rect = cover.shift(tile.topLeft);
        final rounded = RRect.fromRectAndRadius(
          rect,
          const Radius.circular(PictorialTheme.posterRadius),
        );
        canvas.drawRRect(
          rounded,
          paint..color = colors.surfaceContainerHighest,
        );
        if (geometry.overlay) {
          canvas.drawRRect(
            rounded,
            Paint()
              ..shader = const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.transparent, Colors.black87],
              ).createShader(rect),
          );
        }
      }
      void line(Rect? area, double fraction) {
        if (area == null) return;
        final rect = Rect.fromLTWH(
          tile.left + area.left,
          tile.top + area.center.dy - 2,
          area.width * fraction,
          4,
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(rect, const Radius.circular(2)),
          paint
            ..color = geometry.overlay ? Colors.white : colors.onSurfaceVariant,
        );
      }

      line(bounds.title, .62);
      line(bounds.subtitle, .36);
    }
  }

  @override
  bool shouldRepaint(_PreviewPainter oldDelegate) =>
      oldDelegate.geometry != geometry || oldDelegate.colors != colors;
}

class _Sketch extends StatelessWidget {
  const _Sketch({required this.layout, required this.ink, this.cinema = false});

  final HomePanelLayout layout;
  final Color ink;
  final bool cinema;

  @override
  Widget build(BuildContext context) =>
      CustomPaint(painter: _LayoutPainter(layout, ink, cinema));
}

class _LayoutPainter extends CustomPainter {
  const _LayoutPainter(this.layout, this.ink, this.cinema);

  final HomePanelLayout layout;
  final Color ink;
  final bool cinema;

  @override
  void paint(Canvas canvas, Size size) {
    final radius = Radius.circular((size.shortestSide * .07).clamp(1, 10));
    void block(double x, double y, double w, double h, {double alpha = .45}) {
      final rect = Rect.fromLTWH(
        x * size.width,
        y * size.height,
        w * size.width,
        h * size.height,
      );
      final paint = Paint()..color = ink.withValues(alpha: alpha);
      if (cinema && h > .15) {
        paint.shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            ink.withValues(alpha: alpha),
            ink.withValues(alpha: .12),
          ],
        ).createShader(rect);
      }
      canvas.drawRRect(RRect.fromRectAndRadius(rect, radius), paint);
    }

    switch (layout) {
      case HomePanelLayout.poster:
      case HomePanelLayout.wide:
        final count = layout == HomePanelLayout.poster ? 3 : 2;
        final width = (1 - (count - 1) * .035) / count;
        for (var i = 0; i < count; i++) {
          final x = i * (width + .035);
          block(x, 0, width, .88);
          block(x, .945, width * .65, .05, alpha: .7);
        }
      case HomePanelLayout.waterfall:
        block(0, 0, .48, .59);
        block(0, .65, .48, .35);
        block(.52, 0, .48, .36);
        block(.52, .42, .48, .58);
      case HomePanelLayout.feature:
        block(0, 0, 1, 1, alpha: .32);
        block(.05, .68, .37, .08, alpha: .85);
        block(.05, .82, .54, .045);
      case HomePanelLayout.mosaic:
        block(0, 0, .4, 1);
        for (final x in [.435, .735]) {
          block(x, 0, .265, .465);
          block(x, .535, .265, .465);
        }
      case HomePanelLayout.compact:
        for (var i = 0; i < 3; i++) {
          final y = i * .36;
          block(0, y, .21, .28);
          block(.255, y + .045, .55, .065, alpha: .7);
          block(.255, y + .16, .32, .045);
        }
    }
  }

  @override
  bool shouldRepaint(_LayoutPainter oldDelegate) =>
      oldDelegate.layout != layout ||
      oldDelegate.ink != ink ||
      oldDelegate.cinema != cinema;
}
