import 'package:flutter/foundation.dart';

import 'category_tree.dart';

enum ExplorationOrientation { portrait, landscape }

enum ExplorationPrefetchTiming { duringPlayback, afterBuffered, onSwipe }

enum ExplorationRuleKind { source, sourceGroup, category }

class ExplorationRule {
  const ExplorationRule({
    required this.kind,
    this.sourceId = '',
    this.sourceGroupName = '',
    this.sourceGroupId = '',
    this.categoryIds = const [],
    this.displayName = '',
  });

  static ExplorationRule? _fromJson(Object? value) {
    if (value is! Map) return null;
    final kind = ExplorationRuleKind.values
        .where((kind) => kind.name == value['kind'])
        .firstOrNull;
    if (kind == null) return null;
    final sourceId = _text(value['sourceId']);
    final groupName = _text(value['sourceGroupName']);
    final path = value['categoryIds'];
    final categoryIds =
        path is List &&
            path.isNotEmpty &&
            path.length <= 3 &&
            path.every((id) => id is String && id.trim().isNotEmpty)
        ? List<String>.unmodifiable(path.cast<String>())
        : const <String>[];
    if (kind == ExplorationRuleKind.sourceGroup
        ? groupName.isEmpty
        : sourceId.isEmpty ||
              (kind == ExplorationRuleKind.category && categoryIds.isEmpty)) {
      return null;
    }
    return ExplorationRule(
      kind: kind,
      sourceId: sourceId,
      sourceGroupName: groupName,
      sourceGroupId: _text(value['sourceGroupId']),
      categoryIds: categoryIds,
      displayName: _text(value['displayName']),
    );
  }

  final ExplorationRuleKind kind;
  final String sourceId;
  final String sourceGroupName;
  final String sourceGroupId;
  final List<String> categoryIds;
  final String displayName;

  bool matchesCategoryTree(CategoryTree tree) =>
      kind == ExplorationRuleKind.category &&
      categoryIds.isNotEmpty &&
      listEquals(
        tree.pathTo(categoryIds.last).map((item) => item.id).toList(),
        categoryIds,
      );

  bool hasSameTarget(ExplorationRule other) =>
      kind == other.kind &&
      switch (kind) {
        ExplorationRuleKind.source => sourceId == other.sourceId,
        ExplorationRuleKind.sourceGroup =>
          sourceGroupId.isNotEmpty && other.sourceGroupId.isNotEmpty
              ? sourceGroupId == other.sourceGroupId
              : sourceGroupName == other.sourceGroupName,
        ExplorationRuleKind.category =>
          sourceId == other.sourceId &&
              listEquals(categoryIds, other.categoryIds),
      };

  Map<String, Object?> toJson() => {
    'kind': kind.name,
    if (sourceId.isNotEmpty) 'sourceId': sourceId,
    if (sourceGroupName.isNotEmpty) 'sourceGroupName': sourceGroupName,
    if (sourceGroupId.isNotEmpty) 'sourceGroupId': sourceGroupId,
    if (categoryIds.isNotEmpty) 'categoryIds': categoryIds,
    'displayName': displayName,
  };
}

class ExplorationGroup {
  const ExplorationGroup({
    required this.id,
    required this.name,
    required this.rules,
  });

  static ExplorationGroup? _fromJson(Object? value) {
    if (value is! Map) return null;
    final id = _text(value['id']);
    final name = _text(value['name']);
    if (id.isEmpty || name.isEmpty) return null;
    final rules = <ExplorationRule>[];
    if (value['rules'] case final List records) {
      for (final record in records) {
        final rule = ExplorationRule._fromJson(record);
        if (rule != null && !rules.any(rule.hasSameTarget)) rules.add(rule);
      }
    }
    return ExplorationGroup(
      id: id,
      name: name,
      rules: List.unmodifiable(rules),
    );
  }

  final String id;
  final String name;
  final List<ExplorationRule> rules;

  ExplorationGroup copyWith({
    String? id,
    String? name,
    List<ExplorationRule>? rules,
  }) => ExplorationGroup(
    id: id ?? this.id,
    name: name ?? this.name,
    rules: List.unmodifiable(rules ?? this.rules),
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'rules': rules.map((rule) => rule.toJson()).toList(),
  };
}

class ExplorationPreferences {
  const ExplorationPreferences({
    this.enabled = false,
    this.launchOnStartup = false,
    this.prefetchBeforeEntry = false,
    this.orientation = ExplorationOrientation.portrait,
    this.skipLandscapeInPortrait = true,
    this.skipPortraitInLandscape = true,
    this.preloadCount = 2,
    this.cacheSeconds = 8,
    this.prefetchTiming = ExplorationPrefetchTiming.duringPlayback,
    this.groups = const [],
    this.selectedGroupId = '',
  });

  factory ExplorationPreferences.fromJson(Map<String, Object?> json) {
    final groups = <ExplorationGroup>[];
    final ids = <String>{};
    if (json['groups'] case final List records) {
      for (final record in records) {
        final group = ExplorationGroup._fromJson(record);
        if (group != null && ids.add(group.id)) groups.add(group);
      }
    }
    final selected = _text(json['selectedGroupId']);
    final enabled = json['enabled'] == true;
    return ExplorationPreferences(
      enabled: enabled,
      launchOnStartup: enabled && json['launchOnStartup'] == true,
      prefetchBeforeEntry: json['prefetchBeforeEntry'] == true,
      orientation: json['orientation'] == ExplorationOrientation.landscape.name
          ? ExplorationOrientation.landscape
          : ExplorationOrientation.portrait,
      skipLandscapeInPortrait: json['skipLandscapeInPortrait'] != false,
      skipPortraitInLandscape: json['skipPortraitInLandscape'] != false,
      preloadCount: switch (json['preloadCount']) {
        final int count when preloadCounts.contains(count) => count,
        _ => 2,
      },
      cacheSeconds: switch (json['cacheSeconds']) {
        final int seconds when cacheDurations.contains(seconds) => seconds,
        _ => 8,
      },
      prefetchTiming: ExplorationPrefetchTiming.values.firstWhere(
        (timing) => timing.name == json['prefetchTiming'],
        orElse: () => ExplorationPrefetchTiming.duringPlayback,
      ),
      groups: List.unmodifiable(groups),
      selectedGroupId: ids.contains(selected)
          ? selected
          : groups.firstOrNull?.id ?? '',
    );
  }

  static const maxPreloadCount = 7;
  static const maxCacheSeconds = 90;
  static const preloadCounts = [0, 1, 2, 3, 4, 5, 6, maxPreloadCount];
  static const cacheDurations = [0, 5, 8, 15, 30, 45, 60, maxCacheSeconds];

  final bool enabled;
  final bool launchOnStartup;
  final bool prefetchBeforeEntry;
  final ExplorationOrientation orientation;
  final bool skipLandscapeInPortrait;
  final bool skipPortraitInLandscape;
  final int preloadCount;
  final int cacheSeconds;
  final ExplorationPrefetchTiming prefetchTiming;
  final List<ExplorationGroup> groups;
  final String selectedGroupId;

  ExplorationGroup? get selectedGroup =>
      groups.where((group) => group.id == selectedGroupId).firstOrNull ??
      groups.firstOrNull;

  ExplorationPreferences copyWith({
    bool? enabled,
    bool? launchOnStartup,
    bool? prefetchBeforeEntry,
    ExplorationOrientation? orientation,
    bool? skipLandscapeInPortrait,
    bool? skipPortraitInLandscape,
    int? preloadCount,
    int? cacheSeconds,
    ExplorationPrefetchTiming? prefetchTiming,
    List<ExplorationGroup>? groups,
    String? selectedGroupId,
  }) => ExplorationPreferences(
    enabled: enabled ?? this.enabled,
    launchOnStartup:
        (enabled ?? this.enabled) && (launchOnStartup ?? this.launchOnStartup),
    prefetchBeforeEntry: prefetchBeforeEntry ?? this.prefetchBeforeEntry,
    orientation: orientation ?? this.orientation,
    skipLandscapeInPortrait:
        skipLandscapeInPortrait ?? this.skipLandscapeInPortrait,
    skipPortraitInLandscape:
        skipPortraitInLandscape ?? this.skipPortraitInLandscape,
    preloadCount: preloadCount ?? this.preloadCount,
    cacheSeconds: cacheSeconds ?? this.cacheSeconds,
    prefetchTiming: prefetchTiming ?? this.prefetchTiming,
    groups: groups ?? this.groups,
    selectedGroupId: selectedGroupId ?? this.selectedGroupId,
  );

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'launchOnStartup': launchOnStartup,
    'prefetchBeforeEntry': prefetchBeforeEntry,
    'orientation': orientation.name,
    'skipLandscapeInPortrait': skipLandscapeInPortrait,
    'skipPortraitInLandscape': skipPortraitInLandscape,
    'preloadCount': preloadCount,
    'cacheSeconds': cacheSeconds,
    'prefetchTiming': prefetchTiming.name,
    'groups': groups.map((group) => group.toJson()).toList(),
    'selectedGroupId': selectedGroupId,
  };
}

String _text(Object? value) => value is String ? value.trim() : '';
