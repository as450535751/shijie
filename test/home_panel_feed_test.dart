import 'dart:async';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/home_panel_feed.dart';
import 'package:duanju_app/home_panel_preferences.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_test/flutter_test.dart';

const _sites = [
  SourceSite('fog', 'Fog', ''),
  SourceSite('rain', 'Rain', '', live: true),
  SourceSite('off', 'Off', '', available: false),
  SourceSite('air', 'Air', '', group: 'live'),
  SourceSite(linkSourceId, 'Link', ''),
];

const _tree = [
  CatalogCategory('root', 'Root'),
  CatalogCategory('left', 'Left', parent: 'root'),
  CatalogCategory('leaf', 'Leaf', parent: 'left'),
  CatalogCategory('next', 'Next', parent: 'left'),
  CatalogCategory('right', 'Right', parent: 'root'),
  CatalogCategory('other', 'Leaf', parent: 'right'),
  CatalogCategory('out', 'Out'),
];

HomePanelCard _card({
  String id = 'a',
  String source = 'fog',
  List<String> path = const [],
}) => HomePanelCard(
  id: id,
  sourceId: source,
  categoryIds: path,
  categoryLabel: 'Old',
);

Drama _item(int n, [String source = 'fog']) =>
    Drama(id: '$source:$n', source: source, title: 'T$n');

CatalogPage _page(List<int> ids, {bool more = false, int page = 1}) =>
    CatalogPage(ids.map(_item).toList(), hasMore: more, page: page);

void _expectItems(HomePanelResult result, List<int> ids) {
  expect(result.status == HomePanelStatus.ready, isTrue);
  expect(
    listEquals(result.items.map((d) => d.id).toList(), [
      for (final n in ids) 'fog:$n',
    ]),
    isTrue,
  );
}

void _expectBlocked(HomePanelResult result, HomePanelStatus status) {
  expect(result.status == status, isTrue);
  expect(result.items.isEmpty && result.path.isEmpty, isTrue);
  expect(result.hasMore, isFalse);
}

class _Call {
  _Call(this.source, this.scope, this.foreground, this.category, this.page);

  final String source;
  final String scope;
  final bool foreground;
  final String? category;
  final int page;
  bool cancelled = false;
  bool done = false;
}

class _Repository implements AppRepository {
  final calls = <_Call>[];
  final _activeScopes = <String>{};
  int collisions = 0;
  int active = 0;
  int peak = 0;
  int unexpected = 0;
  FutureOr<List<CatalogCategory>> Function() tree = () => _tree;
  FutureOr<CatalogPage> Function(_Call) catalogResult = (_) => _page([1]);

  List<_Call> get pages => calls.where((c) => c.category != null).toList();
  List<String> get categoriesRead => pages.map((c) => c.category!).toList();
  List<int> get numbers => pages.map((c) => c.page).toList();

  Future<T> _record<T>(
    _Call call,
    Future<void> cancelled,
    FutureOr<T> Function() load,
  ) async {
    calls.add(call);
    if (!_activeScopes.add(call.scope)) collisions++;
    active++;
    if (active > peak) peak = active;
    unawaited(
      cancelled.then((_) {
        if (!call.done) call.cancelled = true;
      }),
    );
    try {
      return await load();
    } finally {
      call.done = true;
      _activeScopes.remove(call.scope);
      active--;
    }
  }

  @override
  Future<List<CatalogCategory>> explorationCategories(
    String source, {
    required String scope,
    required Future<void> cancelled,
    bool foreground = false,
  }) => _record(_Call(source, scope, foreground, null, 0), cancelled, tree);

  @override
  Future<CatalogPage> explorationCatalog(
    String source, {
    String category = '',
    int page = 1,
    required String scope,
    required Future<void> cancelled,
    bool foreground = false,
  }) {
    final call = _Call(source, scope, foreground, category, page);
    return _record(call, cancelled, () => catalogResult(call));
  }

  @override
  Never noSuchMethod(Invocation invocation) {
    unexpected++;
    throw StateError('Unexpected repository method');
  }
}

void main() {
  late _Repository repo;
  late HomePanelFeed feed;
  late int epoch;
  late bool allowed;
  late Iterable<SourceSite> sites;
  late bool Function(HomePanelCard) current;

  HomePanelFeed createFeed() => HomePanelFeed(
    repository: repo,
    profileEpoch: () => epoch,
    canBrowse: () => allowed,
    catalogSources: () => sites,
    isCurrent: (card) => current(card),
  );

  setUp(() {
    repo = _Repository();
    epoch = 1;
    allowed = true;
    sites = _sites;
    current = (_) => true;
    feed = createFeed();
  });

  tearDown(() async {
    feed.dispose();
    await pumpEventQueue();
    expect(repo.active, 0);
    expect(repo.collisions, 0);
    expect(repo.unexpected, 0);
  });

  test('equal leaf ids do not coalesce different saved paths', () async {
    final valid = feed.preview(_card(path: ['root', 'left', 'leaf']));
    final stale = feed.preview(_card(id: 'b', path: ['root', 'right', 'leaf']));
    _expectItems(await valid, [1]);
    _expectBlocked(await stale, HomePanelStatus.invalidCategory);
    expect(repo.pages.length, 1);
    expect(repo.calls.length, 3);
  });

  test('native category and source rejection discard prior pages', () async {
    for (final entry in {
      '内容分类无效': HomePanelStatus.invalidCategory,
      '请选择有效站源': HomePanelStatus.unavailable,
    }.entries) {
      repo.catalogResult = (call) => call.page == 1
          ? _page([1], more: true)
          : throw AppFailure.fromNative({'error': entry.key});
      final all = feed.openAll(_card(path: ['root']));
      _expectItems(await all.loadMore(), [1]);
      _expectBlocked(await all.loadMore(), entry.value);
      _expectBlocked(await all.loadMore(), entry.value);
      all.dispose();
    }
    expect(listEquals(repo.categoriesRead, List.filled(4, 'root')), isTrue);
  });

  test(
    'completed reads reuse scopes across refresh and long pagination',
    () async {
      repo.catalogResult = (call) => _page([call.page], more: true);
      final card = _card();
      final all = feed.openAll(card);
      for (var i = 1; i <= 150; i++) {
        _expectItems(await feed.preview(card), [1]);
        expect((await all.loadMore()).items.length, i);
      }
      expect(repo.calls.map((c) => c.scope).toSet().length, 2);
      expect(repo.calls.first.scope != repo.calls.last.scope, isTrue);
    },
  );

  test('a queued or failed read cannot outlive a route change', () async {
    final gate = Completer<CatalogPage>();
    repo.catalogResult = (_) => gate.future;
    final pending = feed.preview(_card(path: ['root']));
    await pumpEventQueue();
    current = (_) => false;
    gate.completeError(StateError('Late'));
    _expectBlocked(await pending, HomePanelStatus.cancelled);
    expect(repo.pages.length, 1);
    _expectBlocked(await feed.preview(_card()), HomePanelStatus.cancelled);
    expect(repo.calls.length, 2);
  });

  test(
    'whole source reads only the default first page in stable order',
    () async {
      final first = _item(3);
      repo.catalogResult = (_) => CatalogPage([
        _item(3, 'rain'),
        const Drama(id: 'rain:2', source: 'fog', title: 'X'),
        const Drama(id: ' ', source: 'fog', title: 'X'),
        const Drama(id: 'fog:', source: 'fog', title: 'X'),
        first,
        _item(1),
        _item(3),
      ], hasMore: true);
      final result = await feed.preview(_card());
      _expectItems(result, [3, 1]);
      expect(identical(result.items.first, first), isTrue);
      expect(result.path.isEmpty && !result.hasMore, isTrue);
      final call = repo.calls.single;
      expect(
        call.source == 'fog' && call.category == '' && call.page == 1,
        isTrue,
      );
      expect(!call.foreground && call.scope.startsWith('home-panel-'), isTrue);
      expect(result.items.clear, throwsUnsupportedError);
    },
  );

  test(
    'same target shares work but applies each direction limit separately',
    () async {
      final card = _card(path: ['root', 'left']);
      repo.catalogResult = (_) =>
          _page(List.generate(90, (i) => i), more: true);
      final first = feed.preview(
        card.copyWith(direction: HomePanelDirection.vertical),
      );
      final second = feed.preview(
        card.copyWith(id: 'b', layout: HomePanelLayout.wide),
      );
      _expectItems(await first, List.generate(12, (i) => i));
      _expectItems(await second, List.generate(18, (i) => i));
      expect(repo.calls.length, 2);
      expect(repo.pages.single.page, 1);
      expect(repo.calls.first.scope == repo.calls.last.scope, isTrue);
    },
  );

  test(
    'a deep selection uses its exact path and current category labels',
    () async {
      final card = _card(path: ['root', 'left', 'leaf']);
      final result = await feed.preview(card);
      _expectItems(result, [1]);
      expect(
        listEquals(result.path.map((c) => c.id).toList(), card.categoryIds),
        isTrue,
      );
      expect(result.path.last.name == 'Leaf', isTrue);
      expect(result.path.clear, throwsUnsupportedError);
      expect(repo.categoriesRead.single == 'leaf', isTrue);
    },
  );

  test(
    'missing, moved, partial and corrupt paths never become whole source',
    () async {
      for (final path in [
        ['root', 'right', 'leaf'],
        ['left', 'leaf'],
        ['root', 'leaf'],
        ['root', 'left', 'missing'],
        ['root', 'root'],
        ['root', ''],
        [' '],
      ]) {
        final card = _card(path: path);
        _expectBlocked(
          await feed.preview(card),
          HomePanelStatus.invalidCategory,
        );
        final pager = feed.openAll(card);
        _expectBlocked(await pager.loadMore(), HomePanelStatus.invalidCategory);
        pager.dispose();
      }
      expect(repo.pages.isEmpty, isTrue);
    },
  );

  test(
    'a partial first batch never triggers descendant or next-page reads',
    () async {
      repo.catalogResult = (_) => _page([2], more: true);
      final result = await feed.preview(_card(path: ['root']));
      _expectItems(result, [2]);
      expect(repo.categoriesRead.single == 'root', isTrue);
      expect(result.hasMore, isFalse);
    },
  );

  test(
    'empty parent expands in subtree order and stops at first usable page',
    () async {
      repo.catalogResult = (call) => switch (call.category) {
        'left' => throw AppFailure.fromNative({'error': '站源暂未返回剧集，请稍后刷新'}),
        'leaf' => _page([], more: true),
        _ => _page([7], more: true),
      };
      final result = await feed.preview(_card(path: ['root', 'left']));
      _expectItems(result, [7]);
      expect(listEquals(repo.categoriesRead, ['left', 'leaf', 'next']), isTrue);
      expect(repo.numbers.every((n) => n == 1), isTrue);
      expect(result.path.last.id == 'left', isTrue);
    },
  );

  test('wide and deep empty trees have a fixed expansion budget', () async {
    repo.tree = () => [
      ..._tree,
      for (var i = 0; i < 25; i++)
        CatalogCategory('c$i', 'C', parent: i == 0 ? 'leaf' : 'c${i - 1}'),
      for (var i = 0; i < 25; i++) CatalogCategory('s$i', 'S', parent: 'root'),
    ];
    repo.catalogResult = (_) => _page([], more: true);
    final card = _card(path: ['root']);
    final result = await feed.preview(card);
    expect(result.status == HomePanelStatus.empty, isTrue);
    expect(repo.pages.length, 9);
    final all = feed.openAll(card);
    expect((await all.loadMore()).status == HomePanelStatus.empty, isTrue);
    expect((await all.loadMore()).hasMore, isFalse);
    expect(repo.pages.length, 18);
    expect(repo.categoriesRead.toSet().length, 9);
    expect(repo.categoriesRead.contains('out'), isFalse);
  });

  test(
    'empty or wrong-source pages stop even with a continuation flag',
    () async {
      repo.catalogResult = (_) =>
          CatalogPage([_item(1, 'rain')], hasMore: true);
      _expectBlocked(await feed.preview(_card()), HomePanelStatus.empty);
      final all = feed.openAll(_card());
      _expectBlocked(await all.loadMore(), HomePanelStatus.empty);
      _expectBlocked(await all.loadMore(), HomePanelStatus.empty);
      expect(repo.calls.length, 2);
    },
  );

  test(
    'tree error and catalog timeout remain retryable on that card only',
    () async {
      final card = _card(path: ['root']);
      repo.tree = () => throw StateError('Tree');
      _expectBlocked(await feed.preview(card), HomePanelStatus.failed);
      expect(repo.pages.isEmpty, isTrue);
      repo.tree = () => _tree;
      repo.catalogResult = (call) => call.category == 'root'
          ? throw TimeoutException('Catalog')
          : _page([4]);
      final failed = feed.preview(card);
      final healthy = feed.preview(_card(id: 'b'));
      expect((await failed).status == HomePanelStatus.failed, isTrue);
      _expectItems(await healthy, [4]);
      expect(repo.pages.length, 2);
      repo.catalogResult = (_) => _page([9]);
      _expectItems(await feed.preview(card), [9]);
      expect(repo.pages.length, 3);
    },
  );

  test(
    'hidden, stale, disabled, live-only and forbidden sources do no work',
    () async {
      final card = _card();
      _expectBlocked(
        await feed.preview(card.copyWith(visible: false)),
        HomePanelStatus.cancelled,
      );
      current = (_) => false;
      _expectBlocked(
        await feed.openAll(card).loadMore(),
        HomePanelStatus.cancelled,
      );
      current = (_) => true;
      for (final source in ['off', 'air', 'gone', linkSourceId, '']) {
        _expectBlocked(
          await feed.preview(_card(source: source)),
          HomePanelStatus.unavailable,
        );
      }
      allowed = false;
      expect(feed.canRead(card), isFalse);
      _expectBlocked(
        await feed.openAll(card).loadMore(),
        HomePanelStatus.unavailable,
      );
      expect(repo.calls.isEmpty, isTrue);
    },
  );

  test('one shared listener may leave without cancelling the other', () async {
    final gate = Completer<List<CatalogCategory>>();
    repo.tree = () => gate.future;
    final card = _card(path: ['root']);
    final first = feed.preview(card);
    final second = feed.preview(card.copyWith(id: 'b'));
    current = (card) => card.id == 'b';
    feed.refreshEligibility();
    _expectBlocked(await first, HomePanelStatus.cancelled);
    await pumpEventQueue();
    expect(repo.calls.single.cancelled, isFalse);
    gate.complete(_tree);
    _expectItems(await second, [1]);
    expect(repo.pages.length, 1);
  });

  test(
    'changing direction mid-read reuses the request for the same card',
    () async {
      repo.catalogResult = (_) => _page(List.generate(24, (i) => i));
      final card = _card();
      final first = feed.preview(card);
      expect(identical(first, feed.preview(card)), isTrue);
      final replacement = feed.preview(
        card.copyWith(direction: HomePanelDirection.vertical),
      );
      _expectBlocked(await first, HomePanelStatus.cancelled);
      expect((await replacement).items.length, 12);
      expect(repo.calls.length, 1);
    },
  );

  test(
    'changing source cancels the final subscriber and rejects a late reply',
    () async {
      final late = Completer<CatalogPage>();
      repo.catalogResult = (call) =>
          call.source == 'fog' ? late.future : CatalogPage([_item(5, 'rain')]);
      final first = feed.preview(_card());
      final second = feed.preview(_card(source: 'rain'));
      _expectBlocked(await first, HomePanelStatus.cancelled);
      expect((await second).items.single.source == 'rain', isTrue);
      expect(repo.calls.first.cancelled, isTrue);
      late.complete(_page([1]));
      await pumpEventQueue();
      expect(repo.calls.first.scope != repo.calls.last.scope, isTrue);
    },
  );

  test(
    'revocation interrupts category validation and prevents catalog reads',
    () async {
      final gate = Completer<List<CatalogCategory>>();
      repo.tree = () => gate.future;
      final card = _card(path: ['root']);
      final pending = feed.preview(card);
      sites = const [];
      feed.refreshEligibility();
      _expectBlocked(await pending, HomePanelStatus.unavailable);
      await pumpEventQueue();
      expect(repo.calls.single.cancelled, isTrue);
      sites = _sites;
      gate.complete(_tree);
      await pumpEventQueue();
      expect(repo.pages.isEmpty, isTrue);
    },
  );

  test(
    'permission and epoch are rechecked even without notification',
    () async {
      final first = feed.preview(_card());
      allowed = false;
      _expectBlocked(await first, HomePanelStatus.unavailable);
      allowed = true;
      final second = feed.preview(_card());
      epoch++;
      _expectBlocked(await second, HomePanelStatus.cancelled);
      _expectBlocked(await feed.preview(_card()), HomePanelStatus.cancelled);
      feed.dispose();
      feed = createFeed();
      _expectItems(await feed.preview(_card()), [1]);
      expect(repo.calls.length, 3);
    },
  );

  test(
    'three preview slots cover categories, catalog and late cancellations',
    () async {
      final gate = Completer<void>();
      repo.tree = () async {
        await gate.future;
        return [for (var i = 0; i < 20; i++) CatalogCategory('c$i', 'C')];
      };
      final pending = [
        for (var i = 0; i < 20; i++)
          feed.preview(_card(id: '$i', path: ['c$i'])),
      ];
      expect(repo.active, 3);
      feed.cancelPreview('0');
      feed.cancelPreview('3');
      current = (card) => card.id != '4';
      await pumpEventQueue();
      expect(repo.calls.length, 3);
      expect(repo.calls.first.cancelled, isTrue);
      gate.complete();
      final results = await Future.wait(pending);
      expect(repo.peak, 3);
      expect(repo.calls.length, 35);
      expect(repo.pages.length, 17);
      for (var i = 0; i < results.length; i++) {
        if ({0, 3, 4}.contains(i)) {
          _expectBlocked(results[i], HomePanelStatus.cancelled);
        } else {
          _expectItems(results[i], [1]);
        }
      }
      expect(
        repo.pages.map((call) => call.scope).toSet().length,
        lessThanOrEqualTo(3),
      );
    },
  );

  test(
    'all is independent from previews, coalesces taps and loads on demand',
    () async {
      final gate = Completer<CatalogPage>();
      repo.catalogResult = (call) => call.foreground
          ? _page(List.generate(35, (i) => i), more: true)
          : gate.future;
      final card = _card();
      final preview = feed.preview(card);
      final all = feed.openAll(card);
      expect(repo.calls.length, 1);
      final first = all.loadMore();
      expect(identical(first, all.loadMore()), isTrue);
      feed.cancelPreviews();
      _expectBlocked(await preview, HomePanelStatus.cancelled);
      final result = await first;
      expect(result.items.length, 35);
      expect(result.hasMore, isTrue);
      expect(repo.calls.length, 2);
      expect(repo.calls.first.scope != repo.calls.last.scope, isTrue);
      expect(repo.calls.first.cancelled && !repo.calls.last.cancelled, isTrue);
      gate.completeError(StateError('Late'));
      all.dispose();
    },
  );

  test(
    'cached positions, overlap and numbered totals govern continuation',
    () async {
      repo.catalogResult = (call) => call.page == 1
          ? CatalogPage(
              [_item(2), _item(1)],
              page: 3,
              fresh: true,
              pagination: const CatalogPagination(page: 1, totalPages: 4),
              hasMore: true,
            )
          : _page([1, 4, 4], more: true);
      final all = feed.openAll(_card());
      final first = await all.loadMore();
      final last = await all.loadMore();
      _expectItems(first, [2, 1]);
      _expectItems(last, [2, 1, 4]);
      expect(first.hasMore && !last.hasMore, isTrue);
      expect(identical(last, await all.loadMore()), isTrue);
      expect(listEquals(repo.numbers, [1, 4]), isTrue);
    },
  );

  test(
    'incremental pages advance without metadata and stop on repeats',
    () async {
      repo.catalogResult = (call) => switch (call.page) {
        1 => _page([1, 2], more: true),
        2 => _page([3, 2], more: true),
        _ => _page([2, 1], more: true),
      };
      final all = feed.openAll(_card());
      _expectItems(await all.loadMore(), [1, 2]);
      _expectItems(await all.loadMore(), [1, 2, 3]);
      final last = await all.loadMore();
      _expectItems(last, [1, 2, 3]);
      expect(last.hasMore, isFalse);
      await all.loadMore();
      expect(listEquals(repo.numbers, [1, 2, 3]), isTrue);
    },
  );

  test(
    'empty continuation preserves direct items without descending',
    () async {
      repo.catalogResult = (call) =>
          _page(call.page == 1 ? [3] : [], more: true);
      final all = feed.openAll(_card(path: ['root']));
      _expectItems(await all.loadMore(), [3]);
      final last = await all.loadMore();
      _expectItems(last, [3]);
      expect(last.hasMore, isFalse);
      expect(listEquals(repo.categoriesRead, ['root', 'root']), isTrue);
    },
  );

  test(
    'subtrees keep order and cumulative pages replace their branch only',
    () async {
      repo.catalogResult = (call) => switch ((call.category, call.page)) {
        ('root', _) || ('left', _) => _page([]),
        ('leaf', 1) => _page([1]),
        ('next', 1) => _page([1, 2], more: true),
        ('next', 2) => CatalogPage([
          _item(3),
          _item(2),
          _item(1),
        ], cumulative: true),
        ('right', 1) => _page([4]),
        _ => throw StateError('Scope'),
      };
      final all = feed.openAll(_card(path: ['root']));
      _expectItems(await all.loadMore(), [1]);
      _expectItems(await all.loadMore(), [1, 2]);
      _expectItems(await all.loadMore(), [1, 3, 2]);
      final last = await all.loadMore();
      _expectItems(last, [1, 3, 2, 4]);
      expect(last.hasMore, isFalse);
      expect(
        listEquals(repo.categoriesRead, [
          'root',
          'left',
          'leaf',
          'next',
          'next',
          'right',
        ]),
        isTrue,
      );
      expect(repo.calls.every((c) => c.foreground), isTrue);
    },
  );

  test(
    'failed first page and warning on continuation retry the same page',
    () async {
      var count = 0;
      repo.catalogResult = (call) => switch (++count) {
        1 => throw StateError('Read'),
        2 => _page([1], more: true),
        3 => CatalogPage([_item(5)], warning: 'Partial', page: 8),
        _ => _page([2]),
      };
      final all = feed.openAll(_card());
      _expectBlocked(await all.loadMore(), HomePanelStatus.failed);
      _expectItems(await all.loadMore(), [1]);
      final failed = await all.loadMore();
      expect(
        failed.status == HomePanelStatus.failed && !failed.hasMore,
        isTrue,
      );
      expect(failed.items.single.id == 'fog:1', isTrue);
      _expectItems(await all.loadMore(), [1, 2]);
      expect(listEquals(repo.numbers, [1, 1, 2, 2]), isTrue);
    },
  );

  test(
    'moving a descendant revokes the loaded branch before continuation',
    () async {
      repo.catalogResult = (call) =>
          call.category == 'leaf' ? _page([1], more: true) : _page([]);
      final all = feed.openAll(_card(path: ['root', 'left']));
      _expectItems(await all.loadMore(), [1]);
      repo.tree = () => [
        for (final node in _tree)
          if (node.id != 'leaf') node,
        const CatalogCategory('leaf', 'Leaf', parent: 'right'),
      ];
      _expectBlocked(await all.loadMore(), HomePanelStatus.invalidCategory);
      _expectBlocked(await all.loadMore(), HomePanelStatus.invalidCategory);
      expect(repo.pages.length, 2);
    },
  );

  test(
    'an unavailable pager drops prior results and ignores late data',
    () async {
      final gate = Completer<CatalogPage>();
      repo.catalogResult = (call) =>
          call.page == 1 ? _page([1], more: true) : gate.future;
      final all = feed.openAll(_card());
      _expectItems(await all.loadMore(), [1]);
      final pending = all.loadMore();
      allowed = false;
      feed.refreshEligibility();
      _expectBlocked(await pending, HomePanelStatus.unavailable);
      await pumpEventQueue();
      expect(repo.calls.last.cancelled, isTrue);
      allowed = true;
      gate.complete(_page([2]));
      await pumpEventQueue();
      _expectBlocked(await all.loadMore(), HomePanelStatus.unavailable);
      expect(repo.calls.length, 2);
    },
  );

  test('disposing one pager leaves other scopes independent', () async {
    final gate = Completer<CatalogPage>();
    repo.catalogResult = (_) => gate.future;
    final card = _card();
    final all = feed.openAll(card);
    final first = all.loadMore();
    final second = feed.openAll(card).loadMore();
    final preview = feed.preview(card);
    all.dispose();
    _expectBlocked(await first, HomePanelStatus.cancelled);
    await pumpEventQueue();
    expect(repo.calls.where((c) => c.cancelled).length, 1);
    gate.complete(_page([8]));
    _expectItems(await second, [8]);
    _expectItems(await preview, [8]);
    expect(repo.calls.map((c) => c.scope).toSet().length, 3);
  });

  test(
    'feed disposal cancels queued, active and all-page work permanently',
    () async {
      final gate = Completer<List<CatalogCategory>>();
      repo.tree = () => gate.future;
      final futures = [
        for (final node in _tree)
          feed.preview(_card(id: node.id, path: [node.id])),
        feed.openAll(_card(path: ['root'])).loadMore(),
      ];
      feed.dispose();
      for (final result in await Future.wait(futures)) {
        _expectBlocked(result, HomePanelStatus.cancelled);
      }
      await pumpEventQueue();
      expect(repo.calls.where((call) => call.cancelled).length, 4);
      gate.complete(_tree);
      _expectBlocked(await feed.preview(_card()), HomePanelStatus.cancelled);
      _expectBlocked(
        await feed.openAll(_card()).loadMore(),
        HomePanelStatus.cancelled,
      );
      expect(repo.calls.length, 4);
    },
  );
}
