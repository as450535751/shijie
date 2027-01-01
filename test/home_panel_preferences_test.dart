import 'dart:convert';

import 'package:duanju_app/home_panel_preferences.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final station = HomePanelCard(id: 'a', sourceId: 'demo');
  final section = HomePanelCard(
    id: 'b',
    sourceId: 'demo',
    categoryIds: const ['fiction', 'city'],
    categoryLabel: '故事 / 城市',
    title: '城市一角',
    layout: HomePanelLayout.waterfall,
    style: HomePanelStyle.surface,
    direction: HomePanelDirection.vertical,
  );
  HomePanelPreferences read(Iterable<Object?> rows) =>
      HomePanelPreferences.fromJson({
        'version': 1,
        'enabled': true,
        'cards': rows.toList(),
      });

  test('absent, damaged and unsupported panels stay off', () {
    for (final data in [
      null,
      false,
      const {},
      {'enabled': true, 'cards': []},
      {'version': 1, 'enabled': true, 'cards': {}},
      {
        'version': 2,
        'enabled': true,
        'cards': [station.toJson()],
      },
    ]) {
      final prefs = HomePanelPreferences.fromJson(data);
      expect(
        !prefs.enabled && !prefs.shouldLaunch && prefs.cards.isEmpty,
        isTrue,
      );
    }
  });

  test('appearance, source, order and visibility survive JSON', () {
    final choices = [
      for (final layout in HomePanelLayout.values)
        for (final style in HomePanelStyle.values)
          for (final direction in HomePanelDirection.values)
            section.copyWith(
              layout: layout,
              style: style,
              direction: direction,
            ),
    ];
    for (final card in choices) {
      final prefs = HomePanelPreferences(
        enabled: true,
        cards: [card, station.copyWith(visible: false)],
      );
      final saved = jsonEncode(prefs.toJson());
      final restored = HomePanelPreferences.fromJson(jsonDecode(saved));
      expect(jsonEncode(restored.toJson()) == saved, isTrue);
      expect(restored.visibleCards.single.sameTarget(section), isTrue);
      expect(restored.cards.last.wholeSource, isTrue);
      expect(restored.shouldLaunch, isTrue);
    }
  });

  test('same source and leaf do not imply same category path', () {
    final moved = section.withTarget(
      sourceId: section.sourceId,
      categoryIds: ['travel', section.category],
      categoryLabel: '旅行 / 城市',
    );
    expect(moved.sameTarget(section), isFalse);
    final whole = moved.withTarget(
      sourceId: station.sourceId,
      categoryIds: const [],
      categoryLabel: moved.categoryLabel,
    );
    expect(whole.sameTarget(station) && whole.categoryLabel.isEmpty, isTrue);
    expect(whole.title == section.title && whole.id == section.id, isTrue);
  });

  test('invalid targets never turn into whole-source cards', () {
    final row = section.toJson();
    final panel = read([
      null,
      [],
      {...row}..remove('categoryIds'),
      for (final path in [
        null,
        '',
        [' '],
        ['a', 2],
        ['a', 'a'],
      ])
        {...row, 'categoryIds': path},
      for (final source in ['', ' ', 'link', 2, 'bad/name'])
        {...row, 'sourceId': source},
      {...row, 'id': ''},
      station.toJson(),
    ]);
    expect(panel.cards.length, 1);
    expect(panel.cards.single.id == station.id, isTrue);
  });

  test('identity is per card; duplicate IDs keep their first valid row', () {
    final panel = read([
      section.toJson(),
      station.copyWith(id: section.id).toJson(),
      section.copyWith(id: 'c', layout: HomePanelLayout.feature).toJson(),
    ]);
    expect(panel.cards.length, 2);
    expect(panel.cards.every(section.sameTarget), isTrue);
    expect(panel.cards.first.layout != panel.cards.last.layout, isTrue);
  });

  test('unknown appearance falls back without changing targets', () {
    final card = read([
      {
        ...section.toJson(),
        'layout': 8,
        'direction': null,
        'style': 'other',
        'visible': 'false',
      },
    ]).cards.single;
    expect(card.sameTarget(section) && !card.visible, isTrue);
    expect(
      card.layout == station.layout && card.style == station.style,
      isTrue,
    );
    expect(card.direction == station.direction, isTrue);
  });

  test(
    'turning off or hiding all cards keeps configuration without launching',
    () {
      final on = read([station.toJson()]);
      final off = on.copyWith(enabled: false);
      expect(!off.shouldLaunch && off.cards.length == 1, isTrue);
      expect(off.copyWith(enabled: true).shouldLaunch, isTrue);
      expect(on.copyWith(launchOnStartup: false).shouldLaunch, isFalse);
      expect(
        on.copyWith(cards: [station.copyWith(visible: false)]).shouldLaunch,
        isFalse,
      );
      expect(read([]).shouldLaunch, isFalse);
    },
  );

  test('copied input cannot mutate card targets or panel order', () {
    final path = ['a'];
    final rows = [HomePanelCard(id: 'c', sourceId: 'demo', categoryIds: path)];
    final prefs = HomePanelPreferences(cards: rows);
    path.clear();
    rows.clear();
    expect(prefs.cards.length, 1);
    expect(prefs.cards.single.categoryIds.length, 1);
    expect(() => prefs.cards.clear(), throwsUnsupportedError);
    expect(
      () => prefs.cards.single.categoryIds.clear(),
      throwsUnsupportedError,
    );
  });

  test('restored panels and previews have fixed upper bounds', () {
    final panel = read([
      for (var i = 0; i < 25; i++) station.copyWith(id: 'item$i').toJson(),
    ]);
    expect(panel.cards.length, 20);
    expect(HomePanelDirection.horizontal.previewLimit, 18);
    expect(HomePanelDirection.vertical.previewLimit, 12);
  });
}
