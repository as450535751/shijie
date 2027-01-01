import 'dart:math' as math;

import 'package:duanju_app/home_panel_preferences.dart';
import 'package:duanju_app/ui/home_panel/editor/home_panel_edits.dart';
import 'package:duanju_app/ui/home_panel/layouts/home_panel_frame.dart';
import 'package:duanju_app/ui/home_panel/layouts/home_panel_geometry.dart';
import 'package:duanju_app/ui/home_panel/layouts/home_panel_title.dart';
import 'package:duanju_app/ui/home_panel/pages/home_panel_controller.dart';
import 'package:duanju_app/ui/home_panel/paging/home_panel_paging.dart';
import 'package:duanju_app/ui/theme/pictorial_theme.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Visible order does not change page identity for duplicate targets', () {
    final cards = List.generate(
      3,
      (i) => HomePanelCard(id: 'c$i', sourceId: 'demo'),
    );
    var prefs = HomePanelPreferences(enabled: true, cards: cards);
    final access = HomePanelAccess(
      profileEpoch: () => 1,
      canBrowse: () => true,
      catalogSources: () => const [],
      read: () => prefs,
    );
    final keys = cards.map(access.pageKey).toList();
    expect(keys.toSet().length, 3);
    prefs = prefs.setCardVisible(cards.first, false);
    expect(visibleHomeNumber(prefs, cards.first), isNull);
    expect(visibleHomeNumber(prefs, cards.last), 2);
    prefs = moveHomePanelCard(prefs, cards.last, down: false);
    expect(visibleHomeNumber(prefs, cards.last), 1);
    expect(visibleHomeNumber(prefs, cards[1]), 2);
    prefs = prefs.setCardVisible(prefs.cards.first, true);
    expect(visibleHomeNumber(prefs, cards.last), 2);
    for (final (i, card) in cards.indexed) {
      expect(access.pageKey(prefs.cardById(card.id)!) == keys[i], isTrue);
    }
  });

  test('Pictorial page inset and gap keep three 2:3 covers at phone width', () {
    final group = HomePanelGeometry.measure(
      layout: HomePanelLayout.poster,
      style: HomePanelStyle.plain,
      width: 390 - 2 * PictorialTheme.pageInset,
      maxHeight: 300,
      lines: (title: 20, subtitle: 17, feature: 26, captionGap: 7),
      gap: PictorialTheme.posterGap,
    );
    final tiles = group.tiles(3);
    expect(tiles.length, 3);
    expect(tiles[1].left - tiles.first.right, 11);
    expect(tiles.last.right, 352);
    final cover = group.content(tiles.first.size, hasSubtitle: false).cover!;
    expect(cover.width, 110);
    expect(cover.height, 165);
  });

  for (final direction in HomePanelDirection.values) {
    test('Pictorial geometry and paging budgets: ${direction.name}', () {
      final horizontal = direction == HomePanelDirection.horizontal;
      var cases = 0;
      var failures = 0;
      for (final layout in HomePanelLayout.values) {
        for (final style in HomePanelStyle.values) {
          for (final width in [
            138.0,
            216.0,
            282.0,
            352.0,
            599.0,
            600.0,
            960.0,
          ]) {
            final frame = HomePanelFrame.paddingFor(style, width);
            final inner = width - frame.horizontal;
            for (final scale in [1.0, 1.6, 2.0, 3.2]) {
              final lines = (
                title: (15 * 1.3 * scale).ceilToDouble(),
                subtitle: (13 * 1.3 * scale).ceilToDouble(),
                feature: (21 * 1.2 * scale).ceilToDouble(),
                captionGap: 7.0,
              );
              final lineHeight = 15 * 1.4 * scale;
              final minimum = HomePanelPaging.minimumGroupHeight(lineHeight);
              HomePanelGeometry measure(double w, double h) =>
                  HomePanelGeometry.measure(
                    layout: layout,
                    style: style,
                    lines: lines,
                    width: w,
                    maxHeight: h,
                    gap: PictorialTheme.posterGap,
                  );
              for (final (height, header) in [
                (320.0, 132.0),
                (640.0, 94.0),
                (720.0, 48.0),
                (1024.0, 196.0),
              ]) {
                final limit = horizontal
                    ? math.min(420.0, .58 * height)
                    : math.min(600.0, .85 * height);
                final fixed = frame.vertical + header + homePanelHeaderGap;
                final budget = homePanelContentBudget(
                  direction: direction,
                  availableHeight: height,
                  framePadding: frame.vertical,
                  headerHeight: header,
                  minimum: minimum,
                );
                for (final count in [0, 1, 2, 3, 4, 5, 7, 32]) {
                  final paging = HomePanelPaging(
                    direction: direction,
                    itemCount: count,
                    width: inner,
                    maxHeight: budget,
                    measure: (w, h) => measure(w, h).metrics,
                    titleLineHeight: lineHeight,
                  );
                  cases++;
                  if ((count == 0) != (paging.groupCount == 0) ||
                      paging.groupCount > (horizontal ? 3 : 2) ||
                      paging.capacity > 6 ||
                      paging.itemCount > count ||
                      paging.paged != (horizontal && paging.groupCount > 1) ||
                      paging.paged && inner < HomePanelPaging.controlsWidth ||
                      paging.height + fixed >
                          math.max(limit, minimum + fixed) + 1e-6) {
                    failures++;
                  }
                  for (var i = 0; i < paging.groupCount; i++) {
                    final group = measure(inner, paging.groupHeight);
                    final range = paging.range(i);
                    final tiles = group.tiles(range.end - range.start);
                    if (tiles.length != range.end - range.start) failures++;
                    for (final (index, tile) in tiles.indexed) {
                      if (tile.left < 0 ||
                          tile.top < 0 ||
                          tile.width < 44 - 1e-6 ||
                          tile.height < 44 - 1e-6 ||
                          tile.right > inner + 1e-6 ||
                          tile.bottom > paging.groupHeight + 1e-6 ||
                          tiles.take(index).any(tile.overlaps)) {
                        failures++;
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
      expect(cases, 16128);
      expect(failures, 0);
    });
  }
}
