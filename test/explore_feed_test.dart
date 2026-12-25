import 'package:duanju_app/explore_feed.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ranking_models.dart';
import 'package:duanju_app/ui/explore/discovery_playback.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/source_fixture.dart';

Future<ExploreFeed> _open(
  FakeRepository repository, [
  Future<void> Function(LocalStore store)? prepare,
]) async {
  final store = await openStore();
  await prepare?.call(store);
  final explore = ExploreFeed(repository, store);
  addTearDown(explore.dispose);
  await pumpEventQueue();
  return explore;
}

List<String> _titles(ExploreFeed explore) => [
  for (final item in explore.items) item.title,
];

class _SequentialRepository extends FakeRepository {
  @override
  CatalogPage pageFor(String source, String category, String query, int page) =>
      CatalogPage(
        [
          for (var index = 1; index <= 10; index++)
            drama('${(page - 1) * 10 + index}'),
        ],
        page: page,
        hasMore: page < 4,
      );
}

class _TrackingRepository extends FakeRepository {
  int recommendationCancels = 0;

  @override
  Future<void> cancelRecommendations() async {
    recommendationCancels++;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('host jump loads sequential batches for a nine card layout', () async {
    final repository = _SequentialRepository();
    final explore = await _open(repository);
    explore.select('');
    await pumpEventQueue();
    final progress = <(int, int)>[];
    expect(
      await explore.jumpToPage(
        5,
        pageSize: 9,
        cancelled: () => false,
        onProgress: (loaded, target) => progress.add((loaded, target)),
      ),
      36,
    );
    expect(explore.items[36].id, drama('37').id);
    expect(progress, [(10, 37), (20, 37), (30, 37)]);
    await expectLater(
      explore.jumpToPage(6, pageSize: 9, cancelled: () => false),
      throwsA(isA<Exception>()),
    );
    expect(explore.jumping, isFalse);
  });

  test('hongguo opens on picks with the first one featured', () async {
    final explore = await _open(FakeRepository());
    expect(explore.source?.id, 'hongguo');
    expect(
      [for (final tab in explore.tabs) tab.id],
      [recommendTab.id, '', 'short_play'],
    );
    expect(explore.recommending, isTrue);
    expect(explore.featured?.title, '推荐剧一');
    expect(_titles(explore), ['推荐剧二', '推荐剧三']);
  });

  test('recent watching takes the lead on the first tab only', () async {
    final explore = await _open(
      FakeRepository(),
      (store) => store.saveWatch(watching(drama('w'), episode: 4)),
    );
    expect(explore.resume?.episode, 4);
    expect(explore.featured, isNull);
    expect(_titles(explore), ['推荐剧一', '推荐剧二', '推荐剧三']);

    explore.select('short_play');
    await pumpEventQueue();
    expect(explore.resume, isNull);
    expect(_titles(explore), ['分类short_play']);
  });

  test('disabling explore banner hides resume and featured cards', () async {
    final explore = await _open(FakeRepository(), (store) async {
      await store.setExploreBanner(false);
      await store.saveWatch(watching(drama('w'), episode: 4));
    });
    expect(explore.resume, isNull);
    expect(explore.featured, isNull);
    expect(_titles(explore), ['推荐剧一', '推荐剧二', '推荐剧三']);

    await explore.store.setExploreBanner(true);
    expect(explore.resume?.episode, 4);

    await explore.store.clearHistory();
    expect(explore.featured?.title, '推荐剧一');
    expect(_titles(explore), ['推荐剧二', '推荐剧三']);

    await explore.store.setExploreBanner(false);
    expect(explore.featured, isNull);
    expect(_titles(explore), ['推荐剧一', '推荐剧二', '推荐剧三']);
  });

  test(
    'a visited tab comes back with its list, without asking again',
    () async {
      final repository = FakeRepository();
      final explore = await _open(repository);
      final picks = explore.feed;
      final requests = repository.recommendRequests.length;

      explore.select('short_play');
      await pumpEventQueue();
      expect(_titles(explore), ['分类short_play']);

      explore.select(recommendTab.id);
      expect(explore.feed, same(picks));
      expect(_titles(explore), ['推荐剧二', '推荐剧三']);
      await pumpEventQueue();
      expect(repository.recommendRequests.length, requests);
    },
  );

  test('refresh forces the current tab only', () async {
    final repository = FakeRepository();
    final explore = await _open(repository);
    await explore.refresh();
    expect(repository.recommendRequests.last, (more: false, force: true));

    explore.select('short_play');
    await pumpEventQueue();
    await explore.refresh();
    expect(
      repository.catalogRequests.where((request) => request.endsWith('!')),
      ['hongguo|short_play||1!'],
    );
  });

  test(
    'neighbors of a loaded tab are fetched ahead on their own lane',
    () async {
      final repository = FakeRepository();
      final explore = await _open(repository);
      expect(repository.catalogRequests, ['hongguo|||1']);

      explore.select('');
      expect(explore.feed!.loading, isFalse);
      expect(_titles(explore), ['分类']);
      await pumpEventQueue();
      expect(repository.catalogRequests, [
        'hongguo|||1',
        'hongguo|short_play||1',
      ]);
      expect(repository.catalogLanes.toSet(), hasLength(2));
      await explore.refresh();
      expect(repository.catalogLanes.last, repository.catalogLanes.first);
    },
  );

  test(
    'only changing source cancels retained recommendations during navigation',
    () async {
      final repository = _TrackingRepository();
      final explore = await _open(repository);
      final before = repository.recommendationCancels;
      explore.select('');
      await pumpEventQueue();
      expect(repository.recommendationCancels, before);
      await explore.store.setSourceEnabled('hongguo', false);
      await pumpEventQueue();
      expect(repository.recommendationCancels, greaterThan(before));
    },
  );

  test('ranking boards of this source follow all, with their ranks', () async {
    final repository = FakeRepository()
      ..boardList = const [
        RankingBoard(id: 'hongguo-hot', source: 'hongguo', name: '总热播榜'),
        RankingBoard(id: 'huangdou-all', source: 'huangdou', name: '总榜'),
      ];
    final explore = await _open(repository);
    final tabs = explore.tabs;
    expect([for (final tab in tabs) tab.name], ['推荐', '全部', '总热播榜', '真人剧']);
    expect(explore.resume, isNull);

    explore.select(tabs[2].id);
    await pumpEventQueue();
    expect(explore.featured, isNull);
    expect(_titles(explore), ['hongguo-hot第1名', 'hongguo-hot第2名']);
    await explore.feed!.loadMore();
    expect(
      [for (final item in explore.items) explore.rankOf(item)],
      [1, 2, 3, 4],
    );
    await explore.refresh();
    expect(repository.rankingRequests, [
      'hongguo-hot|1',
      'hongguo-hot|2',
      'hongguo-hot|1!',
    ]);

    explore.select('short_play');
    await pumpEventQueue();
    expect(explore.rankOf(explore.items.single), isNull);
  });

  test('completion recommendation stays in its original category', () async {
    final repository = FakeRepository()
      ..boardList = const [
        RankingBoard(id: 'hongguo-hot', source: 'hongguo', name: '总热播榜'),
      ];
    final explore = await _open(repository);
    explore.select(explore.tabs[2].id);
    await pumpEventQueue();
    final origin = DiscoveryPlaybackOrigin(
      sourceId: explore.source!.id,
      category: explore.tab,
      feed: explore.feed!,
      store: explore.store,
    );
    final [original, linkedSeason] = origin.feed.items;
    final completed = DramaDetail(
      original,
      const [],
      seasons: [DramaSeason(number: 2, drama: linkedSeason)],
    );

    explore.select('short_play');
    expect(await origin.recommend(original, completed), isNull);
    expect(repository.rankingRequests, ['hongguo-hot|1']);

    await explore.store.setDiscoveryCompletionPreferences(recommend: true);
    final recommendation = await origin.recommend(original, completed);

    expect(explore.tab.id, 'short_play');
    expect(recommendation?.title, isIn(['hongguo-hot第3名', 'hongguo-hot第4名']));
    expect(repository.rankingRequests, ['hongguo-hot|1', 'hongguo-hot|2']);
  });

  test('turning the source off moves on, then back when it returns', () async {
    late LocalStore store;
    final explore = await _open(FakeRepository(), (value) async {
      store = value;
    });
    await store.setSourceEnabled('hongguo', false);
    await pumpEventQueue();
    expect(explore.source?.id, allSourcesEnabled ? 'hanxiaoquan' : null);
    expect(explore.feed == null, !allSourcesEnabled);

    await store.setSourceEnabled('hongguo', true);
    await pumpEventQueue();
    expect(explore.source?.id, 'hongguo');
    expect(explore.featured?.title, '推荐剧一');
  });

  test('loaded and updated dramas refresh saved records', () async {
    final repository = FakeRepository();
    late LocalStore store;
    final explore = await _open(repository, (value) async {
      store = value;
      await store.toggleFavorite(drama('r1', title: '旧名'));
    });
    expect(store.favorites.single.title, '推荐剧一');

    repository.catalogUpdates.publish(drama('r2', title: '新名'));
    await pumpEventQueue();
    expect(_titles(explore), ['新名', '推荐剧三']);
  });

  test(
    'selecting a nested category works even though tabs only hold roots',
    () async {
      final repository = FakeRepository()
        ..categoryList = const [
          CatalogCategory.all,
          CatalogCategory('1', '电影', group: '影视'),
          CatalogCategory('2', '电视剧', group: '影视'),
          CatalogCategory('c1-cl01', '惊悚', group: '影视', parent: '1'),
          CatalogCategory('c2-cl01', '惊悚', group: '影视', parent: '2'),
        ];
      final explore = await _open(repository, (store) async {});
      expect(explore.tabs.map((tab) => tab.id), containsAll(['1', '2']));
      expect(
        explore.tabs
            .map((tab) => tab.id)
            .where((id) => id == 'c1-cl01' || id == 'c2-cl01'),
        isEmpty,
      );

      explore.select('c2-cl01');
      await pumpEventQueue();
      expect(explore.tab.id, 'c2-cl01');
      expect(explore.rootIdOf(explore.tab), '2');
      expect(repository.catalogRequests, contains('hongguo|c2-cl01||1'));
    },
  );
}
