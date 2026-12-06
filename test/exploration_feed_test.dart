import 'dart:async';
import 'dart:math';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/exploration_feed.dart';
import 'package:duanju_app/exploration_preferences.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _Repository extends FakeRepository {
  final pages = <(String, String, int), CatalogPage>{};
  final brokenPages = <(String, String, int)>{};
  final openedDetails = <String>[];
  final prepared = <(String, int)>[];
  final warmed = <(PlaybackPlan, int)>[];
  final released = <String>[];
  final unplayable = <(String, int)>{};
  final detailPriorities = <bool>[];
  bool failBackgroundDetail = false;
  String stalledDetailSource = '';
  Future<PlaybackPlan?> Function(String, Future<void>)? prepareOverride;
  Future<({int bytes, double seconds})> Function(Future<void>)? warmOverride;
  int expiresAt = 0;

  @override
  CatalogPage pageFor(String source, String category, String query, int page) {
    final key = (source, category, page);
    if (brokenPages.contains(key)) throw AppFailure('offline $source');
    return pages[key] ?? CatalogPage(const [], page: page);
  }

  @override
  Future<DramaDetail> explorationDetail(
    Drama drama, {
    required String scope,
    required Future<void> cancelled,
    bool foreground = false,
  }) async {
    detailPriorities.add(foreground);
    if (drama.source == stalledDetailSource) {
      await cancelled;
      throw AppFailure('cancelled detail');
    }
    if (!foreground && failBackgroundDetail) {
      throw AppFailure('background timeout', code: 'source_timeout');
    }
    return detail(drama);
  }

  @override
  Future<DramaDetail> detail(Drama drama) async {
    openedDetails.add(drama.id);
    return details[drama.id] ??
        DramaDetail(drama, [
          Episode({'id': '${drama.id}:1', 'currentEpisode': 1}, 1),
          Episode({'id': '${drama.id}:2', 'currentEpisode': 2}, 2),
        ]);
  }

  @override
  Future<PlaybackPlan?> preparePlayback(
    Drama drama,
    Episode episode, {
    required String scope,
    required Future<void> cancelled,
    int quality = 0,
    bool online = false,
  }) async {
    prepared.add((drama.id, episode.number));
    if (prepareOverride case final override?) return override(scope, cancelled);
    if (unplayable.contains((drama.id, episode.number))) {
      throw AppFailure('episode unavailable');
    }
    return PlaybackPlan(
      url: 'http://media/${episode.id}',
      session: '$scope:${prepared.length}',
      expiresAt: expiresAt,
    );
  }

  @override
  Future<({int bytes, double seconds})> warmPlayback(
    PlaybackPlan plan, {
    required int targetSeconds,
    required String scope,
    required Future<void> cancelled,
  }) async {
    warmed.add((plan, targetSeconds));
    if (warmOverride case final override?) return override(cancelled);
    return (bytes: 1, seconds: 1.0);
  }

  @override
  Future<void> release(String session) async => released.add(session);
}

const _a = SourceSite('a', 'Alpha', '');
const _b = SourceSite('b', 'Beta', '');
const _groupRule = ExplorationRule(
  kind: ExplorationRuleKind.sourceGroup,
  sourceGroupName: 'catalog',
);

ExplorationGroup _group([List<ExplorationRule> rules = const [_groupRule]]) =>
    ExplorationGroup(id: 'one', name: 'One', rules: rules);

ExplorationRule _category(String source, List<String> ids) => ExplorationRule(
  kind: ExplorationRuleKind.category,
  sourceId: source,
  categoryIds: ids,
);

ExplorationFeedController _controller(
  _Repository repository, {
  ExplorationGroup? group,
  ExplorationPreferences preferences = const ExplorationPreferences(
    enabled: true,
  ),
  Iterable<ExplorationSeed> seeds = const [],
  Iterable<SourceSite> Function(ExplorationRule)? sourcesForRule,
  DateTime Function()? now,
  int historyCapacity = 64,
  Duration prefetchHandoff = const Duration(milliseconds: 250),
  Duration candidateTimeout = const Duration(seconds: 5),
}) {
  final feed = ExplorationFeedController(
    repository: repository,
    group: group ?? _group(),
    preferences: preferences,
    seeds: seeds,
    sourcesForRule:
        sourcesForRule ??
        (rule) => [
          if (rule.sourceId != _b.id) _a,
          if (rule.sourceId != _a.id) _b,
        ],
    random: Random(4),
    now: now,
    historyCapacity: historyCapacity,
    prefetchHandoff: prefetchHandoff,
    candidateTimeout: candidateTimeout,
  );
  addTearDown(feed.dispose);
  return feed;
}

List<Drama> _titles(String source, List<String> names) => [
  for (final name in names) drama(name, source: source),
];

void main() {
  test('seeds play first with the requested episode and position', () async {
    final repository = _Repository()
      ..cachedPages['a|'] = CatalogPage(_titles('a', ['first']), fresh: true)
      ..pages[('a', '', 8)] = CatalogPage(_titles('a', ['second']), page: 8);
    final seed = drama('seeded', source: 'a');
    final feed = _controller(
      repository,
      seeds: [
        ExplorationSeed(
          seed,
          episode: 2,
          position: const Duration(seconds: 31),
        ),
      ],
    );

    final first = (await feed.next())!;
    expect(first.drama.id, 'a:seeded');
    expect(first.episode.number, 2);
    expect(first.position, const Duration(seconds: 31));
    expect(repository.prepared, [('a:seeded', 2)]);
    expect((await feed.next())?.drama.id, 'a:first');
  });

  test(
    'rotates cached works across sources before supplementing pages',
    () async {
      final repository = _Repository()
        ..cachedPages['a|'] = CatalogPage(
          _titles('a', ['first', 'second']),
          fresh: true,
          hasMore: true,
          page: 7,
        )
        ..cachedPages['b|'] = CatalogPage(_titles('b', ['only']), fresh: true)
        ..pages[('a', '', 8)] = CatalogPage(_titles('a', ['new']), page: 8);
      final feed = _controller(repository);

      final first = (await feed.next())!;
      expect(first.drama.source, 'a');
      expect((await feed.next())?.drama.id, 'b:only');
      final third = (await feed.next())!;
      expect(third.drama.source, 'a');
      expect(third.drama.id, isNot(first.drama.id));
      expect(repository.catalogRequests, isEmpty);
      expect((await feed.next())?.drama.id, 'a:new');
      expect(repository.catalogRequests, ['a|||8']);
      expect((await feed.next())?.drama.id, first.drama.id);
    },
  );

  test(
    'merges whole-source rules, validates paths and falls back through children',
    () async {
      final repository = _Repository()
        ..categoryList = const [
          CatalogCategory('root', 'Root'),
          CatalogCategory('child', 'Child', parent: 'root'),
          CatalogCategory('leaf', 'Leaf', parent: 'child'),
          CatalogCategory('other', 'Other'),
        ]
        ..brokenPages.add(('a', 'root', 1))
        ..pages[('a', 'leaf', 1)] = CatalogPage(_titles('a', ['leaf-work']))
        ..pages[('b', '', 1)] = CatalogPage(_titles('b', ['all-work']));
      final feed = _controller(
        repository,
        group: _group([
          _category('a', ['root']),
          _category('a', ['root', 'child', 'leaf']),
          _category('a', ['wrong', 'other']),
          _category('b', ['root']),
          const ExplorationRule(
            kind: ExplorationRuleKind.source,
            sourceId: 'b',
          ),
        ]),
      );

      expect((await feed.next())?.drama.id, 'b:all-work');
      expect((await feed.next())?.drama.id, 'a:leaf-work');
      expect(
        repository.catalogRequests,
        containsAllInOrder(['a|root||1', 'b|||1', 'a|child||1', 'a|leaf||1']),
      );
      expect(
        repository.catalogRequests.where((read) => read.contains('|leaf|')),
        hasLength(1),
      );
      expect(
        repository.catalogRequests.where(
          (read) => read.contains('|other|') || read.startsWith('b|root|'),
        ),
        isEmpty,
      );
    },
  );

  test(
    'chooses the first video episode that resolves and restores visit progress',
    () async {
      final repository = _Repository()
        ..cachedPages['a|'] = CatalogPage(_titles('a', ['series']), fresh: true)
        ..cachedPages['b|'] = CatalogPage(_titles('b', ['other']), fresh: true)
        ..details['a:series'] = DramaDetail(drama('series', source: 'a'), [
          Episode({'id': 'ep3'}, 3),
          Episode({'id': 'audio', 'mediaType': 'audio'}, 1),
          Episode({'id': 'ep1'}, 1),
          Episode({'id': 'ep2'}, 2),
        ])
        ..unplayable.add(('a:series', 1));
      final feed = _controller(repository);

      final first = (await feed.next())!;
      expect(first.episodeId, 'ep2');
      expect(repository.prepared, [('a:series', 1), ('a:series', 2)]);
      expect(await feed.previous(), isNull);
      feed.recordPosition(
        episodeId: 'ep3',
        position: const Duration(seconds: 17),
      );
      final other = (await feed.next())!;
      feed.recordPosition(
        episodeId: other.episodeId,
        position: const Duration(seconds: 6),
      );
      final previous = (await feed.previous())!;
      expect(
        (previous.episodeId, previous.position, previous.isHistory),
        ('ep3', const Duration(seconds: 17), true),
      );
      final forward = (await feed.next())!;
      expect(
        (forward.drama.id, forward.position, forward.isHistory),
        ('b:other', const Duration(seconds: 6), true),
      );
      expect(repository.openedDetails, ['a:series', 'b:other']);
    },
  );

  test(
    'first playable alternate route keeps sequential episode navigation',
    () async {
      final series = drama('series', source: 'a');
      final repository = _Repository()
        ..cachedPages['a|'] = CatalogPage([series], fresh: true)
        ..details[series.id] = DramaDetail(series, [
          Episode({'id': 'primary1', 'title': 'Primary · 1'}, 1),
          Episode({'id': 'primary2', 'title': 'Primary · 2'}, 2),
          Episode({'id': 'alternate2', 'title': 'Alternate · 2'}, 2),
          Episode({'id': 'alternate1', 'title': 'Alternate · 1'}, 1),
        ]);
      repository.prepareOverride = (_, _) async =>
          repository.prepared.length == 1
          ? null
          : const PlaybackPlan(url: 'https://media/alternate');
      final feed = _controller(repository);

      final selected = (await feed.next())!;
      expect(selected.episodeId, 'alternate1');
      expect(selected.detail.episodes.map((episode) => episode.id), [
        'alternate1',
        'alternate2',
      ]);
      feed.recordPosition(
        episodeId: 'alternate2',
        position: const Duration(seconds: 15),
      );
      expect(feed.current?.episodeId, 'alternate2');
      expect(feed.current?.position, const Duration(seconds: 15));
    },
  );

  test(
    'prepares four details and three plans and cancels active warming on handoff',
    () async {
      final repository = _Repository()
        ..cachedPages['a|'] = CatalogPage(
          _titles('a', ['a', 'b', 'c', 'd', 'e']),
          fresh: true,
        );
      final warming = Completer<void>();
      repository.warmOverride = (cancelled) async {
        cancelled.then((_) => warming.complete());
        await cancelled;
        return (bytes: 2, seconds: 1.0);
      };
      final feed = _controller(
        repository,
        preferences: const ExplorationPreferences(
          enabled: true,
          preloadCount: 4,
          cacheSeconds: 15,
        ),
        historyCapacity: 2,
      );
      await feed.next();
      await feed.prefetch();
      expect(repository.openedDetails, hasLength(5));
      expect(repository.prepared, hasLength(4));
      expect(repository.warmed, hasLength(1));
      expect(repository.warmed.single.$2, 15);
      final ready = repository.warmed.single.$1;

      final second = (await feed.next())!;
      expect(second.plan, same(ready));
      await warming.future;
      expect(repository.prepared, hasLength(4));
      expect(repository.warmed, hasLength(1));
      await feed.next();
      await feed.previous();
      expect(feed.canGoBack, isFalse);
      feed.dispose();
      expect(repository.released, isNot(contains(ready.session)));
    },
  );

  test(
    'warms two queued plans in order and distinguishes media coverage',
    () async {
      final repository = _Repository()
        ..cachedPages['a|'] = CatalogPage(
          _titles('a', ['one', 'two', 'three', 'four']),
          fresh: true,
        );
      final firstRun = Completer<({int bytes, double seconds})>();
      repository.warmOverride = (_) => repository.warmed.length == 1
          ? firstRun.future
          : Future.value((bytes: 2048, seconds: 12.0));
      final feed = _controller(
        repository,
        preferences: const ExplorationPreferences(
          enabled: true,
          preloadCount: 4,
          cacheSeconds: 8,
        ),
      );
      final first = (await feed.next())!;
      expect(feed.previewWork(-1), isNull);
      expect(feed.previewWork(1), isNull);
      await feed.prefetch();
      expect(repository.warmed, hasLength(1));
      firstRun.complete((bytes: 512, seconds: 0.0));
      await Future<void>.delayed(Duration.zero);
      expect(repository.warmed.map((run) => run.$2), [8, 8]);
      expect(feed.previewWork(1)?.id, repository.prepared[1].$1);

      final second = (await feed.next())!;
      expect(second.plan, same(repository.warmed[0].$1));
      expect(second.hasWarmMedia, isFalse);
      expect(feed.previewWork(-1)?.id, first.drama.id);
      final third = (await feed.next())!;
      expect(third.plan, same(repository.warmed[1].$1));
      expect(third.hasWarmMedia, isTrue);
      await feed.previous();
      expect(feed.previewWork(1)?.id, third.drama.id);
    },
  );

  test(
    'handoff waits for the head even when the second plan resolved first',
    () async {
      final repository = _Repository()
        ..cachedPages['a|'] = CatalogPage(
          _titles('a', ['one', 'two', 'three']),
          fresh: true,
        );
      final feed = _controller(repository);
      await feed.next();
      final head = Completer<PlaybackPlan>();
      final tailStarted = Completer<void>();
      repository.prepareOverride = (scope, _) async {
        if (scope.endsWith(':lane0')) return head.future;
        if (scope.endsWith(':lane1')) tailStarted.complete();
        return PlaybackPlan(url: 'https://media/tail', session: scope);
      };
      final prefetch = feed.prefetch(warmMedia: false);
      await tailStarted.future;
      await Future<void>.delayed(Duration.zero);
      final next = feed.next();
      await Future<void>.delayed(Duration.zero);
      const shared = PlaybackPlan(url: 'https://media/head', session: 'head');
      head.complete(shared);
      expect((await next)?.plan, same(shared));
      await prefetch;
      expect(repository.prepared, hasLength(3));
    },
  );

  test(
    'entry prefetch reuses details without resolving or warming media',
    () async {
      final repository = _Repository()
        ..cachedPages['a|'] = CatalogPage(
          _titles('a', ['one', 'two']),
          fresh: true,
        );
      final feed = _controller(repository);

      await feed.prefetchEntry();
      expect(repository.openedDetails, hasLength(1));
      expect(repository.prepared, isEmpty);
      expect(repository.warmed, isEmpty);

      final selection = await feed.next();
      expect(selection?.drama.id, repository.openedDetails.single);
      expect(repository.prepared, hasLength(1));
    },
  );

  test(
    'during playback prepares an address before media warming is allowed',
    () async {
      final repository = _Repository()
        ..cachedPages['a|'] = CatalogPage(
          _titles('a', ['one', 'two']),
          fresh: true,
        );
      final feed = _controller(repository);
      await feed.next();

      await feed.prefetch(warmMedia: false);
      expect(repository.prepared, hasLength(2));
      expect(repository.warmed, isEmpty);
      await feed.prefetch();
      expect(repository.warmed, hasLength(1));
      expect(await feed.next(), isNotNull);
      expect(repository.prepared, hasLength(2));
    },
  );

  test(
    'failed detail prefetch cools down and navigation retries foreground',
    () async {
      final repository = _Repository()
        ..cachedPages['a|'] = CatalogPage(_titles('a', ['one']), fresh: true)
        ..failBackgroundDetail = true;
      final feed = _controller(repository);

      await feed.prefetchEntry();
      await feed.prefetchEntry();
      expect(repository.detailPriorities, [false]);
      expect((await feed.next())?.drama.id, 'a:one');
      expect(repository.detailPriorities, [false, true]);
    },
  );

  test('a slow source yields to another source during navigation', () async {
    final repository = _Repository()
      ..cachedPages['a|'] = CatalogPage(_titles('a', ['slow']), fresh: true)
      ..cachedPages['b|'] = CatalogPage(_titles('b', ['fast']), fresh: true)
      ..stalledDetailSource = 'a';
    final feed = _controller(repository, candidateTimeout: Duration.zero);
    expect((await feed.next())?.drama.id, 'b:fast');
  });

  test('prefetch fills ahead without reordering the next selection', () async {
    final repository = _Repository()
      ..cachedPages['a|'] = CatalogPage(
        _titles('a', ['one', 'two', 'three']),
        fresh: true,
      );
    final first = _controller(repository);
    final expected = (await first.next())!.drama.id;
    first.dispose();

    final second = _controller(repository);
    await second.prefetch();
    expect((await second.next())?.drama.id, expected);
  });

  test('history reuses the outgoing stream until expiry or clear', () async {
    var now = DateTime.utc(2026);
    final repository = _Repository()
      ..cachedPages['a|'] = CatalogPage(
        _titles('a', ['one', 'two', 'three']),
        fresh: true,
      )
      ..expiresAt = now.add(const Duration(minutes: 3)).millisecondsSinceEpoch;
    final feed = _controller(repository, now: () => now);
    final first = (await feed.next())!;
    feed.recordPosition(
      episodeId: first.episodeId,
      position: const Duration(seconds: 13),
    );
    final firstVisit = feed.current!;
    final second = (await feed.next())!;
    feed.retainVisitPlan(firstVisit, first.plan);

    final back = (await feed.previous())!;
    expect(back.plan, same(first.plan));
    expect(back.position, const Duration(seconds: 13));
    expect(back.reusesVisitPlan, isTrue);
    expect(repository.prepared, hasLength(2));
    feed.retainVisitPlan(second, second.plan);
    now = now.add(const Duration(minutes: 4));
    repository.expiresAt = now
        .add(const Duration(minutes: 3))
        .millisecondsSinceEpoch;
    final forward = (await feed.next())!;
    expect(forward.drama.id, second.drama.id);
    expect(forward.plan.session, isNot(second.plan.session));
    expect(repository.released, [second.plan.session]);

    final visit = feed.current!;
    await feed.next();
    feed.retainVisitPlan(visit, forward.plan);
    feed.clearVisitPlans();
    expect(repository.released, [second.plan.session, forward.plan.session]);
  });

  test('history keeps three playback plans and evicts the oldest', () async {
    final repository = _Repository()
      ..cachedPages['a|'] = CatalogPage(
        _titles('a', ['one', 'two', 'three', 'four', 'five']),
        fresh: true,
      );
    final feed = _controller(repository);
    final visits = <ExplorationSelection>[];
    for (var index = 0; index < 5; index++) {
      final selected = (await feed.next())!;
      if (visits.isNotEmpty) {
        final outgoing = visits.last;
        feed.retainVisitPlan(outgoing, outgoing.plan);
      }
      visits.add(selected);
    }
    expect(repository.released, [visits.first.plan.session]);
    for (final retained in visits.sublist(1, 4).reversed) {
      expect((await feed.previous())!.plan, same(retained.plan));
    }
    final oldest = (await feed.previous())!;
    expect(oldest.drama.id, visits.first.drama.id);
    expect(oldest.plan.session, isNot(visits.first.plan.session));
  });

  test('swipe prefetch shares an in-flight plan with navigation', () async {
    final repository = _Repository()
      ..cachedPages['a|'] = CatalogPage(
        _titles('a', ['one', 'two']),
        fresh: true,
      );
    final feed = _controller(
      repository,
      preferences: const ExplorationPreferences(
        enabled: true,
        preloadCount: 4,
        prefetchTiming: ExplorationPrefetchTiming.onSwipe,
      ),
    );
    await feed.next();
    await feed.prefetch();
    expect(repository.prepared, hasLength(1));
    final started = Completer<void>();
    final plan = Completer<PlaybackPlan>();
    repository.prepareOverride = (scope, cancelled) {
      started.complete();
      return plan.future;
    };
    final warming = feed.prefetch(swipeIntent: true);
    await started.future;
    final next = feed.next();
    const shared = PlaybackPlan(url: 'https://media/ready', session: 'ready');
    plan.complete(shared);
    expect((await next)?.plan, same(shared));
    await warming;
    expect(repository.prepared, hasLength(2));
    expect(repository.released, isEmpty);
  });

  test(
    'navigation stops waiting on a stuck swipe prefetch and resolves foreground',
    () async {
      final repository = _Repository()
        ..cachedPages['a|'] = CatalogPage(
          _titles('a', ['one', 'two']),
          fresh: true,
        );
      final feed = _controller(
        repository,
        preferences: const ExplorationPreferences(
          enabled: true,
          preloadCount: 4,
          prefetchTiming: ExplorationPrefetchTiming.onSwipe,
        ),
        prefetchHandoff: Duration.zero,
      );
      await feed.next();
      final backgroundStarted = Completer<void>();
      final stuck = Completer<PlaybackPlan>();
      var calls = 0;
      repository.prepareOverride = (scope, cancelled) {
        calls++;
        if (calls == 1) {
          backgroundStarted.complete();
          return stuck.future;
        }
        return Future.value(
          const PlaybackPlan(url: 'https://media/foreground', session: 'fg'),
        );
      };
      final warming = feed.prefetch(swipeIntent: true);
      await backgroundStarted.future;
      final next = await feed.next();
      expect(next?.plan.session, 'fg');
      expect(next?.plan.url, 'https://media/foreground');
      await warming;
      expect(calls, 2);
    },
  );

  test(
    'disposal and eligibility changes cancel stale work and release only the stale plan',
    () async {
      final repository = _Repository()
        ..cachedPages['a|'] = CatalogPage(_titles('a', ['old']), fresh: true)
        ..cachedPages['b|'] = CatalogPage(_titles('b', ['new']), fresh: true);
      final started = Completer<void>();
      final cancelled = Completer<void>();
      final oldPlan = Completer<PlaybackPlan>();
      repository.prepareOverride = (scope, cancellation) {
        cancellation.then((_) => cancelled.complete());
        started.complete();
        return oldPlan.future;
      };
      var sources = [_a];
      final feed = _controller(repository, sourcesForRule: (_) => sources);
      final old = feed.next();
      await started.future;
      sources = [_b];
      expect(feed.refreshEligibility(), isTrue);
      await cancelled.future;
      expect(await old, isNull);
      repository.prepareOverride = null;
      final current = (await feed.next())!;
      expect(current.drama.id, 'b:new');
      oldPlan.complete(
        const PlaybackPlan(url: 'https://media/stale', session: 'stale'),
      );
      await Future<void>.delayed(Duration.zero);
      feed.dispose();
      expect(repository.released, ['stale']);
    },
  );

  test(
    'expiry, directional rejection, and retry leave the feed recoverable',
    () async {
      var now = DateTime.utc(2030);
      final repository = _Repository()
        ..cachedPages['a|'] = CatalogPage(
          _titles('a', ['first', 'second', 'third']),
          fresh: true,
        );
      final feed = _controller(
        repository,
        now: () => now,
        preferences: const ExplorationPreferences(
          enabled: true,
          preloadCount: 1,
        ),
      );
      await feed.next();
      repository.expiresAt = now
          .add(const Duration(seconds: 12))
          .millisecondsSinceEpoch;
      await feed.prefetch();
      final stale = repository.warmed.single.$1;
      now = now.add(const Duration(seconds: 8));
      repository.expiresAt = 0;
      final selected = (await feed.next())!;
      expect(selected.plan.session, isNot(stale.session));
      expect(repository.released, contains(stale.session));
      feed.discardCurrent();
      final moved = (await feed.next(skipHistory: true))!;
      expect(moved.drama.id, isNot(selected.drama.id));
      expect((await feed.previous())?.drama.id, isNot(selected.drama.id));

      final empty = _Repository()..brokenPages.add(('a', '', 1));
      final recovery = _controller(empty, sourcesForRule: (_) => [_a]);
      expect(await recovery.next(), isNull);
      expect(recovery.exhausted, isTrue);
      expect(recovery.error, contains('offline'));
      empty.brokenPages.clear();
      empty.pages[('a', '', 1)] = CatalogPage(_titles('a', ['recovered']));
      expect((await recovery.retry())?.drama.id, 'a:recovered');
      expect(recovery.exhausted, isFalse);
      expect(recovery.error, isEmpty);
    },
  );
}
