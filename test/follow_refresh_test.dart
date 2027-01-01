import 'package:duanju_app/follow_state.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart' show MemoryFiles;

Drama _drama(int count, {String name = '示例'}) =>
    Drama(id: 'demo:item', source: 'demo', title: name, episodes: count);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('首次补齐集数建立已读基线，之后只报告新增集数', () {
    final unknown = FollowState.initial(_drama(0));
    final known = unknown.observe(_drama(4));
    expect(known.knownEpisodes, 4);
    expect(known.hasUpdates, isFalse);
    expect(known.observe(_drama(3)), same(known));
    final updated = known.observe(_drama(7));
    expect(updated.newEpisodes, 3);
    expect(updated.markRead().hasUpdates, isFalse);
  });

  test('同批多次刷新保留播放进度，只通知一次，无变化时不重复通知', () async {
    final previous = SourceSite.values.toList();
    addTearDown(() => SourceSite.install(previous));
    SourceSite.install(const [SourceSite('demo', '示例', '')]);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final files = MemoryFiles();
    final store = await LocalStore.open(prefs, files);
    addTearDown(store.dispose);
    final item = _drama(4);
    await store.toggleFavorite(item);
    final date = DateTime.utc(2026);
    await store.saveWatch(
      WatchEntry(
        drama: item,
        episode: 2,
        position: 34,
        duration: 120,
        updatedAt: date,
        singleEpisode: false,
      ),
    );
    var notifications = 0;
    store.addListener(() => notifications++);
    await store.refreshDramas([item, item]);
    expect(notifications, 0);
    final updated = _drama(8, name: '示例续篇');
    await store.refreshDramas([_drama(6), updated, updated]);
    expect(notifications, 1);
    await store.refreshDrama(updated);
    expect(notifications, 1);
    final reopened = await LocalStore.open(prefs, files);
    addTearDown(reopened.dispose);
    expect(reopened.following(item.id)?.newEpisodes, 4);
    expect(reopened.favorites.single.title, updated.title);
    final watch = reopened.watched(item.id)!;
    expect(watch.drama.episodes, 8);
    expect(watch.episode, 2);
    expect(watch.position, 34);
    expect(watch.duration, 120);
    expect(watch.updatedAt, date);
    expect(watch.singleEpisode, isFalse);
  });
}
