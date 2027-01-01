import 'dart:math' as math;
import 'dart:ui' show Rect, Size;

import 'package:duanju_app/home_panel_preferences.dart';
import 'package:duanju_app/ui/home_panel/layouts/home_panel_geometry.dart';
import 'package:flutter_test/flutter_test.dart';

const _epsilon = 1e-7;
const _extreme = [1e-20, 1e20, double.nan, double.infinity, 0.0, -1.0];

HomePanelGeometry _measure(
  HomePanelLayout layout, {
  HomePanelStyle style = HomePanelStyle.plain,
  double width = 390,
  double budget = 300,
  double scale = 1,
  double gap = 11,
}) => HomePanelGeometry.measure(
  layout: layout,
  style: style,
  width: width,
  maxHeight: budget,
  gap: gap,
  lines: (
    title: (19.5 * scale).ceilToDouble(),
    subtitle: (16.9 * scale).ceilToDouble(),
    feature: (25.2 * scale).ceilToDouble(),
    captionGap: gap == 11 ? 7.0 : 4.0,
  ),
);

void _inside(Rect rect, Size size) {
  if (!rect.isFinite ||
      rect.isEmpty ||
      rect.left < -_epsilon ||
      rect.top < -_epsilon ||
      rect.right > size.width + _epsilon ||
      rect.bottom > size.height + _epsilon) {
    fail('Rectangle outside available area');
  }
}

void _checkTiles(HomePanelGeometry group, int count, List<double?> aspects) {
  final tiles = group.tiles(count, aspects: aspects);
  if (tiles.length != count.clamp(0, group.capacity)) fail('Tile count');
  final size = Size(group.width, group.height);
  for (final (i, tile) in tiles.indexed) {
    _inside(tile, size);
    if (tile.width < math.min(44.0, size.width) - _epsilon ||
        tile.height < math.min(44.0, size.height) - _epsilon) {
      fail('Touch target');
    }
    if (tiles.take(i).any(tile.overlaps)) fail('Overlapping tiles');
    for (final show in [false, true]) {
      final bounds = group.content(tile.size, hasSubtitle: show);
      final (:cover, :title, :subtitle) = bounds;
      if (cover != null) _inside(cover, tile.size);
      if (title == null) {
        if (tile.size.shortestSide >= group.lines.title) {
          fail('Missing title area');
        }
        continue;
      }
      _inside(title, tile.size);
      if (subtitle != null) {
        _inside(subtitle, tile.size);
        if (!show || title.overlaps(subtitle)) fail('Subtitle spacing');
      }
      if (group.overlay) {
        if (title.top < tile.height / 2 + 24 - _epsilon) {
          fail('Cover action clearance');
        }
      } else if (cover != null &&
          (cover.overlaps(title) ||
              (subtitle != null && cover.overlaps(subtitle)))) {
        fail('Cover and text overlap');
      }
    }
  }
}

void _checkShortest(HomePanelGeometry group, List<Rect> tiles) {
  final next = List.filled(group.columns, 0.0);
  for (final tile in tiles) {
    final column = (tile.left / (tile.width + group.gap)).round();
    final shortest = next.reduce(math.min);
    if ((tile.top - shortest).abs() > _epsilon ||
        (next[column] - shortest).abs() > _epsilon) {
      fail('Expected shortest column');
    }
    next[column] = tile.bottom + group.gap;
  }
}

void main() {
  test(
    'Phone content widths after page and frame insets keep their layout',
    () {
      for (final width in [266.0, 282.0, 328.0, 352.0]) {
        for (final style in HomePanelStyle.values) {
          for (final (layout, capacity) in [
            (HomePanelLayout.poster, 3),
            (HomePanelLayout.wide, 2),
            (HomePanelLayout.waterfall, 4),
            (HomePanelLayout.feature, 1),
            (HomePanelLayout.mosaic, 5),
            (HomePanelLayout.compact, 3),
          ]) {
            final group = _measure(
              layout,
              style: style,
              width: width,
              budget: 252,
            );
            expect(group.layout == layout, isTrue);
            expect(group.capacity, capacity);
            _checkTiles(group, capacity, const []);
            if (layout == HomePanelLayout.waterfall) {
              final tiles = group.tiles(capacity);
              expect(tiles.first.height > tiles[1].height, isTrue);
            }
          }
        }
      }
    },
  );

  test('Three-item waterfall uses the free space in the shorter group', () {
    final group = _measure(HomePanelLayout.waterfall, budget: 185);
    expect(group.capacity, 3);
    final tiles = group.tiles(3);
    _checkShortest(group, tiles);
    _checkTiles(group, 3, const []);
    expect(tiles.first.bottom == group.height, isTrue);
    expect(tiles.last.bottom == group.height, isTrue);
  });

  test(
    'Narrow or enlarged single rows prioritize title and drop secondary content',
    () {
      for (final layout in HomePanelLayout.values) {
        final narrow = _measure(layout, width: 82, budget: 60);
        expect(narrow.capacity, 1);
        final small = narrow.content(
          narrow.tiles(1).single.size,
          hasSubtitle: true,
        );
        expect(small.cover == null && small.title != null, isTrue);
        final large = _measure(layout, scale: 2.5, budget: 56);
        final bounds = large.content(
          large.tiles(1).single.size,
          hasSubtitle: true,
        );
        expect(
          bounds.title?.height == large.lines.title && bounds.subtitle == null,
          isTrue,
        );
        _checkTiles(large, 1, const []);
      }
    },
  );

  for (final layout in HomePanelLayout.values) {
    for (final style in HomePanelStyle.values) {
      test(
        '${layout.name} ${style.name}: bounds, capacity and tight remeasure',
        () {
          for (final width in [320.0, 390.0, 768.0, 1280.0]) {
            for (final budget in [
              1.0,
              44.0,
              84.0,
              130.0,
              190.0,
              252.0,
              420.0,
            ]) {
              for (final scale in [1.0, 1.4, 2.0, 3.5]) {
                HomePanelGeometry measure(double height) => _measure(
                  layout,
                  style: style,
                  width: width,
                  budget: height,
                  scale: scale,
                );
                final group = measure(budget);
                expect(
                  group.capacity,
                  inInclusiveRange(1, HomePanelDirection.maxGroupSize),
                );
                expect(group.height > 0 && group.height <= budget, isTrue);
                final tight = measure(group.height);
                expect(
                  tight.metrics == group.metrics &&
                      tight.layout == group.layout,
                  isTrue,
                );
                for (var count = 0; count <= group.capacity + 1; count++) {
                  _checkTiles(tight, count, _extreme);
                }
              }
            }
          }
        },
      );
    }
  }

  test(
    'Natural poster and landscape ratios leave unused budget to the page',
    () {
      for (final (layout, capacity, ratio) in [
        (HomePanelLayout.poster, 3, 2 / 3),
        (HomePanelLayout.wide, 2, 16 / 9),
      ]) {
        final group = _measure(layout);
        expect(group.capacity, capacity);
        expect(group.height < 300, isTrue);
        final cell = group.tiles(1).single;
        final cover = group.content(cell.size, hasSubtitle: false).cover!;
        expect((cover.width / cover.height - ratio).abs() < _epsilon, isTrue);
      }
      expect(_measure(HomePanelLayout.poster, width: 1280).capacity, 6);
      expect(_measure(HomePanelLayout.wide, width: 1280).capacity, 4);
    },
  );

  test('Mosaic uses four secondary covers in two aligned columns', () {
    final group = _measure(HomePanelLayout.mosaic, width: 390);
    final tiles = group.tiles(5);
    expect(tiles.length, 5);
    expect(tiles.first.height, group.height);
    expect(tiles[1].left, tiles[3].left);
    expect(tiles[2].left, tiles[4].left);
    expect(tiles[1].top, tiles[2].top);
    expect(tiles[3].top, tiles[4].top);
    for (final tile in tiles.skip(1)) {
      final cover = group.content(tile.size, hasSubtitle: false).cover!;
      expect(cover.width / cover.height, closeTo(16 / 9, _epsilon));
    }
    for (var i = 1; i <= 5; i++) {
      _checkTiles(group, i, const []);
    }
  });

  test('Mosaic collapses to balanced pair or single full-width cell', () {
    final group = _measure(HomePanelLayout.mosaic);
    final tiles = group.tiles(3);
    expect(tiles.length, 3);
    expect(
      tiles.first.height == group.height && tiles.first.width > tiles[1].width,
      isTrue,
    );
    expect(
      tiles[1].left == tiles[2].left && tiles[2].top > tiles[1].bottom,
      isTrue,
    );
    final pair = group.tiles(2);
    expect(
      pair.first.size == pair.last.size && pair.first.height == group.height,
      isTrue,
    );
    expect(
      group.tiles(1).single.size == Size(group.width, group.height),
      isTrue,
    );
    expect(_measure(HomePanelLayout.mosaic, budget: 150).capacity, 2);
  });

  test(
    'Feature and compact layouts adapt columns, rows and secondary lines',
    () {
      final feature = _measure(HomePanelLayout.feature);
      expect(feature.capacity, 1);
      expect(_measure(HomePanelLayout.feature, width: 768).capacity, 2);
      final cell = feature.tiles(1).single;
      expect(
        feature.content(cell.size, hasSubtitle: true).subtitle != null,
        isTrue,
      );
      final tight = _measure(HomePanelLayout.feature, budget: 130);
      expect(tight.layout == HomePanelLayout.feature, isTrue);
      expect(
        tight.content(tight.tiles(1).single.size, hasSubtitle: true).subtitle ==
            null,
        isTrue,
      );
      expect(_measure(HomePanelLayout.compact, budget: 150).capacity, 2);
      expect(_measure(HomePanelLayout.compact, width: 768).capacity, 6);
      expect(_measure(HomePanelLayout.poster, scale: 2).capacity < 3, isTrue);
    },
  );

  test(
    'Waterfall reflows by decoded aspect, keeping the same height and count',
    () {
      final group = _measure(HomePanelLayout.waterfall, budget: 252);
      expect(group.capacity, 4);
      final before = group.tiles(4);
      final after = group.tiles(4, aspects: [2, .5, 1.2, .8]);
      expect(
        before.first.height > before[1].height &&
            before[2].left == before[1].left,
        isTrue,
      );
      expect(
        after.first.height < after[1].height &&
            after[2].left == after.first.left,
        isTrue,
      );
      for (final tiles in [before, after]) {
        expect(tiles.length, group.capacity);
        _checkShortest(group, tiles);
        final bottom = tiles.map((tile) => tile.bottom).reduce(math.max);
        expect(bottom <= group.height && group.height - bottom < .01, isTrue);
      }
      final single = group.tiles(1, aspects: [1.25]).single;
      final cover = group.content(single.size, hasSubtitle: false).cover!;
      expect((cover.width / cover.height - 1.25).abs() < _epsilon, isTrue);
    },
  );

  test('Waterfall preserves decoded wide images before cropping tall ones', () {
    final group = _measure(HomePanelLayout.waterfall, width: 352, budget: 270);
    for (final aspects in [
      [16 / 9, 16 / 9, 16 / 9, 16 / 9],
      [2 / 3, 16 / 9, 16 / 9, 2 / 3],
    ]) {
      final tiles = group.tiles(4, aspects: aspects);
      _checkShortest(group, tiles);
      for (final (i, tile) in tiles.indexed) {
        if (aspects[i] < 1.2) continue;
        final cover = group.content(tile.size, hasSubtitle: false).cover!;
        expect(cover.width / cover.height, closeTo(aspects[i], .001));
      }
    }
  });

  test('Missing or invalid aspects use the same staggered fallback', () {
    final group = _measure(HomePanelLayout.waterfall, width: 768);
    final initial = group.tiles(6);
    final invalid = group.tiles(
      6,
      aspects: [null, 0, -2, double.nan, double.infinity],
    );
    expect(initial.length, 6);
    for (final (i, tile) in initial.indexed) {
      expect(tile == invalid[i], isTrue);
    }
    expect(initial.first.height != initial[1].height, isTrue);
  });

  test(
    'Fractional widths and mixed aspect orders respect the shortest column',
    () {
      final random = math.Random(47);
      for (var i = 0; i < 500; i++) {
        final group = _measure(
          HomePanelLayout.waterfall,
          width: 320 + random.nextDouble() * 960,
          budget: 110 + random.nextDouble() * 310,
          style: HomePanelStyle.values[i % 3],
          scale: .9 + random.nextDouble() * 1.3,
          gap: 10,
        );
        final aspects = List.generate(6, (_) => random.nextDouble() * 3);
        _checkTiles(group, group.capacity, aspects);
        if (group.layout == HomePanelLayout.waterfall) {
          _checkShortest(group, group.tiles(group.capacity, aspects: aspects));
        }
      }
    },
  );

  test(
    'Exhausted space yields no rectangles, short windows use one summary',
    () {
      for (final layout in HomePanelLayout.values) {
        for (final value in [0.0, -1.0, double.nan]) {
          expect(_measure(layout, width: value).tiles(1).isEmpty, isTrue);
          expect(_measure(layout, budget: value).tiles(1).isEmpty, isTrue);
        }
        final short = _measure(layout, budget: 44);
        expect(
          short.capacity == 1 && short.layout == HomePanelLayout.compact,
          isTrue,
        );
        expect(short.height, 44);
        expect(
          _measure(layout, budget: double.infinity).height.isFinite,
          isTrue,
        );
      }
    },
  );
}
