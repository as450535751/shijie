import 'package:duanju_app/exploration_preferences.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/source_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(installSourceFixture);

  test('source group rule resolves through manual assignments', () async {
    final store = await openStore();
    await store.setSourceGroups(['合集']);
    await store.setSourceGroupOf('hongguo', '合集');
    const rule = ExplorationRule(
      kind: ExplorationRuleKind.sourceGroup,
      sourceGroupName: '合集',
    );
    expect(store.isExplorationRuleEligible(rule), isTrue);
    expect(
      store.sourcesForExplorationRule(rule).map((site) => site.id),
      contains('hongguo'),
    );
    expect(store.explorationSourceGroups, contains('合集'));
  });

  test('exploration preferences persist per user settings', () async {
    final files = MemoryFiles();
    final store = await openStore(const {}, null, files);
    await store.setExplorationPreferences(
      const ExplorationPreferences(
        enabled: true,
        launchOnStartup: true,
        prefetchBeforeEntry: true,
        orientation: ExplorationOrientation.landscape,
        preloadCount: 3,
        cacheSeconds: 15,
        prefetchTiming: ExplorationPrefetchTiming.onSwipe,
        groups: [
          ExplorationGroup(
            id: 'g1',
            name: '红果',
            rules: [
              ExplorationRule(
                kind: ExplorationRuleKind.source,
                sourceId: 'hongguo',
                displayName: '红果',
              ),
            ],
          ),
        ],
        selectedGroupId: 'g1',
      ),
    );
    final reopened = await openStore(const {}, null, files);
    final prefs = reopened.explorationPreferences;
    expect(prefs.enabled, isTrue);
    expect(prefs.launchOnStartup, isTrue);
    expect(prefs.prefetchBeforeEntry, isTrue);
    expect(prefs.orientation, ExplorationOrientation.landscape);
    expect(prefs.preloadCount, 3);
    expect(prefs.cacheSeconds, 15);
    expect(prefs.prefetchTiming, ExplorationPrefetchTiming.onSwipe);
    expect(prefs.selectedGroup?.id, 'g1');
    expect(prefs.selectedGroup!.rules.single.sourceId, 'hongguo');
  });
}
