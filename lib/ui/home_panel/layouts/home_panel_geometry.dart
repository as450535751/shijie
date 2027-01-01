import 'dart:math' as math;
import 'dart:ui' show Rect, Size;

import '../../../home_panel_preferences.dart';
import '../../theme/tokens.dart' show Sizes;

typedef HomePanelLines = ({
  double title,
  double subtitle,
  double feature,
  double captionGap,
});

typedef HomePanelTileBounds = ({Rect? cover, Rect? title, Rect? subtitle});

class HomePanelGeometry {
  const HomePanelGeometry._({
    required this.layout,
    required this.lines,
    required this.width,
    required this.height,
    required this.gap,
    required this.columns,
    required this.capacity,
    required this.captionHeight,
    required this.minTileHeight,
  });

  final HomePanelLayout layout;
  final HomePanelLines lines;
  final double width;
  final double height;
  final double gap;
  final int columns;
  final int capacity;
  final double captionHeight;
  final double minTileHeight;

  static const _subtitleGap = 3.0;
  static const _coverAction = 48.0;
  static const _featureInset = 12.0;
  static const _overlayInset = 7.0;

  static double _mainWidth(double width, double gap) =>
      (width - 2 * gap) * (width >= 600 ? .5 : .4);

  bool get overlay => layout != HomePanelLayout.compact && captionHeight == 0;
  double get _columnWidth => (width - (columns - 1) * gap) / columns;
  ({int capacity, double height}) get metrics =>
      (capacity: capacity, height: height);

  factory HomePanelGeometry.measure({
    required HomePanelLayout layout,
    required HomePanelStyle style,
    required HomePanelLines lines,
    required double width,
    required double maxHeight,
    required double gap,
  }) {
    if (!width.isFinite || width <= 0) width = 0;
    if (maxHeight.isNaN || maxHeight < 0 || width == 0) maxHeight = 0;
    final feature = layout == HomePanelLayout.feature;
    final overlay = feature || style == HomePanelStyle.cinema;
    final caption = overlay ? 0.0 : lines.captionGap + lines.title;
    final minHeight = overlay
        ? _coverAction +
              2 *
                  (feature
                      ? lines.feature + _featureInset
                      : lines.title + _overlayInset)
        : caption + Sizes.row;
    final rowHeight = math.max(
      64.0,
      lines.title + _subtitleGap + lines.subtitle + 12,
    );

    HomePanelGeometry group(
      int columns,
      int capacity,
      double naturalHeight, {
      bool compact = false,
    }) => HomePanelGeometry._(
      layout: compact ? HomePanelLayout.compact : layout,
      lines: lines,
      width: width,
      height: math.min(maxHeight, naturalHeight),
      gap: gap,
      columns: columns,
      capacity: capacity,
      captionHeight: compact ? 0 : caption,
      minTileHeight: compact ? Sizes.button : minHeight,
    );

    HomePanelGeometry summary() => group(1, 1, rowHeight, compact: true);
    int fit(int limit, double minWidth) =>
        ((width + gap) / (minWidth + gap)).floor().clamp(1, limit);
    double columnWidth(int count) => (width - (count - 1) * gap) / count;

    if (width < math.max(100, lines.title * 3.5) ||
        (layout != HomePanelLayout.compact && maxHeight < minHeight)) {
      return summary();
    }
    switch (layout) {
      case HomePanelLayout.poster:
      case HomePanelLayout.wide:
        final poster = layout == HomePanelLayout.poster;
        final limit = poster
            ? switch (width) {
                >= 880 => 6,
                >= 680 => 5,
                >= 510 => 4,
                _ => 3,
              }
            : switch (width) {
                >= 880 => 4,
                >= 600 => 3,
                _ => 2,
              };
        final count = fit(
          limit,
          poster
              ? math.max(80, lines.title * 4)
              : math.max(120, lines.title * 6),
        );
        final cell = columnWidth(count);
        final minimumCover = poster
            ? (cell * .85).clamp(84.0, 130.0)
            : (cell * .32).clamp(56.0, 90.0);
        if (maxHeight < caption + minimumCover) return summary();
        final natural = cell / (poster ? 2 / 3 : 16 / 9) + caption;
        return group(count, count, math.max(minHeight, natural));
      case HomePanelLayout.waterfall:
        final twoRows = 2 * minHeight + gap;
        final staggered = twoRows + 2 * gap;
        final limit = width >= 640 ? 3 : 2;
        final count = fit(limit, math.max(108, lines.title * 5));
        if (count == 1) return summary();
        final wideHeight = columnWidth(count) * 9 / 16 + caption;
        if (width >= 600 && 2 * wideHeight + gap > maxHeight * 1.2) {
          final across = fit(6, math.max(144, lines.title * 6));
          return group(
            across,
            across,
            math.max(minHeight, columnWidth(across) * 1.5 + caption),
          );
        }
        final natural = math.max(
          (columnWidth(count) * 1.5).clamp(220.0, 340.0),
          2 * wideHeight + gap,
        );
        final capacity = maxHeight < twoRows
            ? count
            : maxHeight < staggered
            ? count + 1
            : count * 2;
        return group(count, capacity, math.max(staggered, natural));
      case HomePanelLayout.feature:
        final count = fit(2, math.max(320, lines.feature * 10));
        final full = minHeight + 2 * (_subtitleGap + lines.subtitle);
        return group(count, count, math.max(full, columnWidth(count) * 9 / 16));
      case HomePanelLayout.mosaic:
        if (fit(2, math.max(120, lines.title * 5)) == 1) return summary();
        if (maxHeight < 2 * minHeight + gap) {
          return group(2, 2, math.max(minHeight, columnWidth(2) + caption));
        }
        final side = (width - 2 * gap - _mainWidth(width, gap)) / 2;
        final four = side >= math.max(64, lines.title * 3);
        final tileWidth = four ? side : (width - gap) * 5 / 11;
        final secondary = math.max(minHeight, tileWidth * 9 / 16 + caption);
        return group(four ? 3 : 2, four ? 5 : 3, 2 * secondary + gap);
      case HomePanelLayout.compact:
        final rows = ((maxHeight + gap) / (rowHeight - 8 + gap))
            .clamp(0, 3)
            .floor();
        if (rows == 0) return summary();
        final count = fit(2, math.max(310, lines.title * 10));
        return group(
          count,
          rows * count,
          rowHeight * rows + gap * (rows - 1),
          compact: true,
        );
    }
  }

  List<Rect> tiles(int itemCount, {List<double?> aspects = const []}) {
    final count = itemCount.clamp(0, capacity);
    if (count == 0 || height == 0) return const [];
    if (layout == HomePanelLayout.waterfall) return _waterfall(count, aspects);
    if (layout == HomePanelLayout.mosaic) {
      if (count == 1) return [Rect.fromLTWH(0, 0, width, height)];
      if (count == 2) {
        final half = (width - gap) / 2;
        return [
          Rect.fromLTWH(0, 0, half, height),
          Rect.fromLTRB(half + gap, 0, width, height),
        ];
      }
      if (count >= 4) {
        final main = _mainWidth(width, gap);
        final side = (width - 2 * gap - main) / 2;
        final small = (height - gap) / 2;
        return [
          Rect.fromLTWH(0, 0, main, height),
          for (var i = 0; i < count - 1; i++)
            Rect.fromLTWH(
              main + gap + (i % 2) * (side + gap),
              (i ~/ 2) * (small + gap),
              side,
              small,
            ),
        ];
      }
      if (count == 3) {
        final main = (width - gap) * 6 / 11;
        final small = (height - gap) / 2;
        return [
          Rect.fromLTWH(0, 0, main, height),
          Rect.fromLTRB(main + gap, 0, width, small),
          Rect.fromLTRB(main + gap, small + gap, width, height),
        ];
      }
    }
    final rows = layout == HomePanelLayout.compact ? capacity ~/ columns : 1;
    final cellHeight = (height - gap * (rows - 1)) / rows;
    final cellWidth = _columnWidth;
    return [
      for (var i = 0; i < count; i++)
        Rect.fromLTWH(
          (i % columns) * (cellWidth + gap),
          (i ~/ columns) * (cellHeight + gap),
          cellWidth,
          cellHeight,
        ),
    ];
  }

  List<Rect> _waterfall(int count, List<double?> aspects) {
    const fallback = [2 / 3, 1.5, .85, 1.4, .75, 1.6];
    final cellWidth = _columnWidth;
    var reservedHeight = minTileHeight;
    final heights = List.generate(count, (i) {
      final value = i < aspects.length ? aspects[i] : null;
      final known = value != null && value.isFinite && value > 0;
      final ratio = known ? value.clamp(.5, 2.2) : fallback[i];
      final natural = math.max(
        minTileHeight,
        cellWidth / ratio + captionHeight,
      );
      if (known && ratio >= 1.2) {
        final pairedHeight = math.min(natural, height - gap - natural);
        reservedHeight = math.max(reservedHeight, pairedHeight);
      }
      return natural;
    });
    final bottoms = List.filled(columns, 0.0);
    bool fits(double scale, [List<Rect>? result]) {
      bottoms.fillRange(0, columns, 0);
      for (final natural in heights) {
        var column = 0;
        for (var i = 1; i < columns; i++) {
          if (bottoms[i] < bottoms[column]) column = i;
        }
        final top = bottoms[column];
        final base = math.min(natural, reservedHeight);
        final bottom = top + base + (natural - base) * scale;
        if (bottom > height) return false;
        if (result != null) {
          final left = column * (cellWidth + gap);
          result.add(Rect.fromLTRB(left, top, left + cellWidth, bottom));
        }
        bottoms[column] = bottom + gap;
      }
      return true;
    }

    var scale = 1.0;
    if (!fits(scale)) {
      var high = scale;
      scale = 0;
      for (var i = 0; i < 20; i++) {
        final mid = (scale + high) / 2;
        if (fits(mid)) {
          scale = mid;
        } else {
          high = mid;
        }
      }
    }
    final result = <Rect>[];
    fits(scale, result);
    if (scale < 1) {
      final filled = <double>{};
      for (var i = count - 1; i >= 0; i--) {
        final tile = result[i];
        if (!filled.add(tile.left)) continue;
        final natural = tile.top + heights[i];
        result[i] = Rect.fromLTRB(
          tile.left,
          tile.top,
          tile.right,
          math.min(natural, height),
        );
      }
    }
    return result;
  }

  HomePanelTileBounds content(Size size, {required bool hasSubtitle}) {
    final w = size.width;
    final h = size.height;
    final extra = _subtitleGap + lines.subtitle;
    if (layout == HomePanelLayout.compact) {
      if (h < lines.title || w < lines.title) {
        return (cover: null, title: null, subtitle: null);
      }
      final both = hasSubtitle && h >= lines.title + extra;
      final top = (h - lines.title - (both ? extra : 0)) / 2;
      final thumbWidth = math.min(124.0, math.max(56.0, w * .28));
      final thumbHeight = math.min(72.0, h);
      final image =
          w >= thumbWidth + gap + 3 * lines.title && h >= Sizes.button;
      final left = image ? thumbWidth + gap : 0.0;
      return (
        cover: image
            ? Rect.fromLTWH(0, (h - thumbHeight) / 2, thumbWidth, thumbHeight)
            : null,
        title: Rect.fromLTWH(left, top, w - left, lines.title),
        subtitle: both
            ? Rect.fromLTWH(
                left,
                top + lines.title + _subtitleGap,
                w - left,
                lines.subtitle,
              )
            : null,
      );
    }
    if (!overlay) {
      return (
        cover: Rect.fromLTWH(0, 0, w, h - captionHeight),
        title: Rect.fromLTRB(2, h - lines.title, w - 2, h),
        subtitle: null,
      );
    }
    final feature = layout == HomePanelLayout.feature;
    final inset = feature ? _featureInset : _overlayInset;
    final both = feature && hasSubtitle && h >= minTileHeight + 2 * extra;
    final bottom = h - inset - (both ? extra : 0);
    final line = feature ? lines.feature : lines.title;
    return (
      cover: Rect.fromLTWH(0, 0, w, h),
      title: Rect.fromLTRB(inset, bottom - line, w - inset, bottom),
      subtitle: both
          ? Rect.fromLTRB(inset, bottom + _subtitleGap, w - inset, h - inset)
          : null,
    );
  }
}
