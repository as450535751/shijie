import 'package:flutter/foundation.dart';

import 'models.dart' show linkSourceId, validSourceId;

enum HomePanelLayout {
  poster('竖图网格'),
  wide('宽图网格'),
  waterfall('瀑布流'),
  feature('焦点大图'),
  mosaic('主次拼贴'),
  compact('紧凑片单');

  const HomePanelLayout(this.label);
  final String label;
}

enum HomePanelStyle {
  plain('留白'),
  surface('柔底'),
  cinema('影院');

  const HomePanelStyle(this.label);
  final String label;
}

enum HomePanelDirection {
  horizontal('横向翻页', 3),
  vertical('纵向连排', 2);

  const HomePanelDirection(this.label, this.maxGroups);
  final String label;
  final int maxGroups;

  static const maxGroupSize = 6;
  int get previewLimit => maxGroups * maxGroupSize;
}

@immutable
class HomePanelCard {
  HomePanelCard({
    required this.id,
    required this.sourceId,
    List<String> categoryIds = const [],
    this.categoryLabel = '',
    this.title = '',
    this.layout = HomePanelLayout.poster,
    this.style = HomePanelStyle.plain,
    this.direction = HomePanelDirection.horizontal,
    this.visible = true,
  }) : categoryIds = List.unmodifiable(categoryIds);

  final String id;
  final String sourceId;
  final List<String> categoryIds;
  final String categoryLabel;
  final String title;
  final HomePanelLayout layout;
  final HomePanelStyle style;
  final HomePanelDirection direction;
  final bool visible;

  bool get wholeSource => categoryIds.isEmpty;
  String get category => categoryIds.lastOrNull ?? '';

  bool sameTarget(HomePanelCard other) =>
      sourceId == other.sourceId && listEquals(categoryIds, other.categoryIds);

  HomePanelCard copyWith({
    String? id,
    String? title,
    HomePanelLayout? layout,
    HomePanelStyle? style,
    HomePanelDirection? direction,
    bool? visible,
  }) => HomePanelCard(
    id: id ?? this.id,
    sourceId: sourceId,
    categoryIds: categoryIds,
    categoryLabel: categoryLabel,
    title: title ?? this.title,
    layout: layout ?? this.layout,
    style: style ?? this.style,
    direction: direction ?? this.direction,
    visible: visible ?? this.visible,
  );

  HomePanelCard withTarget({
    required String sourceId,
    required List<String> categoryIds,
    required String categoryLabel,
  }) => HomePanelCard(
    id: id,
    sourceId: sourceId,
    categoryIds: categoryIds,
    categoryLabel: categoryIds.isEmpty ? '' : categoryLabel,
    title: title,
    layout: layout,
    style: style,
    direction: direction,
    visible: visible,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'sourceId': sourceId,
    'categoryIds': categoryIds,
    if (!wholeSource && categoryLabel.isNotEmpty)
      'categoryLabel': categoryLabel,
    if (title.isNotEmpty) 'title': title,
    'layout': layout.name,
    'style': style.name,
    'direction': direction.name,
    'visible': visible,
  };

  static HomePanelCard? _parse(Object? raw) {
    if (raw is! Map) return null;
    String text(String key) => switch (raw[key]) {
      final String value => value.trim(),
      _ => '',
    };
    final id = text('id');
    final source = text('sourceId');
    final path = raw['categoryIds'];
    if (id.isEmpty ||
        !validSourceId(source) ||
        source == linkSourceId ||
        path is! List ||
        path.any((item) => item is! String || item.trim().isEmpty) ||
        path.toSet().length != path.length) {
      return null;
    }
    return HomePanelCard(
      id: id,
      sourceId: source,
      categoryIds: path.cast<String>(),
      categoryLabel: path.isEmpty ? '' : text('categoryLabel'),
      title: text('title'),
      layout:
          HomePanelLayout.values.asNameMap()[raw['layout']] ??
          HomePanelLayout.poster,
      style:
          HomePanelStyle.values.asNameMap()[raw['style']] ??
          HomePanelStyle.plain,
      direction:
          HomePanelDirection.values.asNameMap()[raw['direction']] ??
          HomePanelDirection.horizontal,
      visible: !raw.containsKey('visible') || raw['visible'] == true,
    );
  }
}

@immutable
class HomePanelPreferences {
  const HomePanelPreferences.disabled()
    : enabled = false,
      launchOnStartup = true,
      cards = const [];

  HomePanelPreferences({
    this.enabled = false,
    this.launchOnStartup = true,
    List<HomePanelCard> cards = const [],
  }) : cards = List.unmodifiable(cards);

  static const maxCards = 20;
  final bool enabled;
  final bool launchOnStartup;
  final List<HomePanelCard> cards;

  Iterable<HomePanelCard> get visibleCards =>
      cards.where((card) => card.visible);
  bool get shouldLaunch =>
      enabled && launchOnStartup && visibleCards.isNotEmpty;

  HomePanelPreferences copyWith({
    bool? enabled,
    bool? launchOnStartup,
    List<HomePanelCard>? cards,
  }) => HomePanelPreferences(
    enabled: enabled ?? this.enabled,
    launchOnStartup: launchOnStartup ?? this.launchOnStartup,
    cards: cards ?? this.cards,
  );

  factory HomePanelPreferences.fromJson(Object? raw) {
    if (raw is! Map || raw['version'] != 1 || raw['cards'] is! List) {
      return const HomePanelPreferences.disabled();
    }
    final ids = <String>{};
    final cards = <HomePanelCard>[];
    for (final row in raw['cards'] as List) {
      final card = HomePanelCard._parse(row);
      if (card == null || !ids.add(card.id)) continue;
      cards.add(card);
      if (cards.length == maxCards) break;
    }
    return HomePanelPreferences(
      enabled: raw['enabled'] == true,
      launchOnStartup:
          !raw.containsKey('launchOnStartup') || raw['launchOnStartup'] == true,
      cards: cards,
    );
  }

  Map<String, Object?> toJson() => {
    'version': 1,
    'enabled': enabled,
    'launchOnStartup': launchOnStartup,
    'cards': cards.map((card) => card.toJson()).toList(),
  };
}
