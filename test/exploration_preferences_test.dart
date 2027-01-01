import 'package:duanju_app/category_tree.dart';
import 'package:duanju_app/exploration_preferences.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('exploration preferences keep defaults', () {
    const prefs = ExplorationPreferences();
    expect(prefs.enabled, isFalse);
    expect(prefs.launchOnStartup, isFalse);
    expect(prefs.orientation, ExplorationOrientation.portrait);
    expect(prefs.skipLandscapeInPortrait, isTrue);
    expect(prefs.skipPortraitInLandscape, isTrue);
    expect(prefs.preloadCount, 2);
    expect(prefs.cacheSeconds, 8);
    expect(prefs.prefetchTiming, ExplorationPrefetchTiming.duringPlayback);
    expect(prefs.groups, isEmpty);
    expect(prefs.selectedGroup, isNull);
  });

  test('exploration entry prefetch is opt-in and round trips', () {
    const defaults = ExplorationPreferences();
    expect(defaults.prefetchBeforeEntry, isFalse);
    expect(
      ExplorationPreferences.fromJson({'enabled': true}).prefetchBeforeEntry,
      isFalse,
    );
    final enabled = defaults.copyWith(enabled: true, prefetchBeforeEntry: true);
    expect(
      ExplorationPreferences.fromJson(enabled.toJson()).prefetchBeforeEntry,
      isTrue,
    );
    expect(
      enabled.copyWith(prefetchBeforeEntry: false).prefetchBeforeEntry,
      isFalse,
    );
  });

  test('exploration preferences round trip and normalize', () {
    final prefs = ExplorationPreferences(
      enabled: false,
      launchOnStartup: true,
      orientation: ExplorationOrientation.landscape,
      skipLandscapeInPortrait: false,
      skipPortraitInLandscape: false,
      preloadCount: 4,
      cacheSeconds: 30,
      prefetchTiming: ExplorationPrefetchTiming.onSwipe,
      groups: [
        ExplorationGroup(id: 'g2', name: '第二组', rules: const []),
        ExplorationGroup(
          id: 'g1',
          name: '第一组',
          rules: const [
            ExplorationRule(
              kind: ExplorationRuleKind.source,
              sourceId: 'hongguo',
              displayName: '红果',
            ),
          ],
        ),
      ],
      selectedGroupId: 'missing',
    );
    final restored = ExplorationPreferences.fromJson(prefs.toJson());
    expect(restored.enabled, isFalse);
    expect(restored.launchOnStartup, isFalse);
    expect(restored.orientation, ExplorationOrientation.landscape);
    expect(restored.skipLandscapeInPortrait, isFalse);
    expect(restored.skipPortraitInLandscape, isFalse);
    expect(restored.preloadCount, 4);
    expect(restored.cacheSeconds, 30);
    expect(restored.prefetchTiming, ExplorationPrefetchTiming.onSwipe);
    expect(restored.groups.map((group) => group.id), ['g2', 'g1']);
    expect(restored.selectedGroupId, 'g2');
  });

  test('source group rule keeps a stable id when present', () {
    final prefs = ExplorationPreferences(
      groups: [
        ExplorationGroup(
          id: 'g1',
          name: '合集',
          rules: const [
            ExplorationRule(
              kind: ExplorationRuleKind.sourceGroup,
              sourceGroupName: '合集',
              sourceGroupId: 'g-7',
            ),
          ],
        ),
      ],
    );
    final rule = ExplorationPreferences.fromJson(
      prefs.toJson(),
    ).groups.single.rules.single;
    expect(rule.kind, ExplorationRuleKind.sourceGroup);
    expect(rule.sourceGroupName, '合集');
    expect(rule.sourceGroupId, 'g-7');
  });

  test('prefetch timing and cache tiers cover the newest options', () {
    const prefs = ExplorationPreferences(
      prefetchTiming: ExplorationPrefetchTiming.afterBuffered,
      preloadCount: ExplorationPreferences.maxPreloadCount,
      cacheSeconds: ExplorationPreferences.maxCacheSeconds,
    );
    final restored = ExplorationPreferences.fromJson(prefs.toJson());
    expect(restored.prefetchTiming, ExplorationPrefetchTiming.afterBuffered);
    expect(restored.preloadCount, ExplorationPreferences.maxPreloadCount);
    expect(restored.cacheSeconds, ExplorationPreferences.maxCacheSeconds);
    expect(ExplorationPreferences.preloadCounts, [0, 1, 2, 3, 4, 5, 6, 7]);
    expect(ExplorationPreferences.cacheDurations, [
      0,
      5,
      8,
      15,
      30,
      45,
      60,
      90,
    ]);
  });

  test('category rule validates id path against a tree', () {
    final tree = CategoryTree([
      const CatalogCategory('tv', '电视剧'),
      const CatalogCategory('tv:series', '连续剧', parent: 'tv'),
    ]);
    expect(
      const ExplorationRule(
        kind: ExplorationRuleKind.category,
        sourceId: 'hongguo',
        categoryIds: ['tv', 'tv:series'],
      ).matchesCategoryTree(tree),
      isTrue,
    );
    expect(
      const ExplorationRule(
        kind: ExplorationRuleKind.category,
        sourceId: 'hongguo',
        categoryIds: ['tv:series', 'tv'],
      ).matchesCategoryTree(tree),
      isFalse,
    );
    expect(
      const ExplorationRule(
        kind: ExplorationRuleKind.category,
        sourceId: 'hongguo',
        categoryIds: ['tv:missing'],
      ).matchesCategoryTree(tree),
      isFalse,
    );
  });
}
