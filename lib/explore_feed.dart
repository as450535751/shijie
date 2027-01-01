import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'app_language.dart';
import 'category_tree.dart';
import 'core_bridge.dart';
import 'drama_feed.dart';
import 'local_store.dart';
import 'models.dart';
import 'ranking_models.dart';
import 'source_catalog.dart';

const recommendTab = CatalogCategory('app:recommend', '推荐');

CatalogCategory rankingTab(RankingBoard board) =>
    CatalogCategory('app:rank:${board.id}', board.name);

class ExploreFeed extends ChangeNotifier {
  ExploreFeed(this.repository, this.store) {
    store.addListener(_storeChanged);
    repository.catalogUpdates.addListener(_metadataChanged);
    _open();
  }
  final AppRepository repository;
  final LocalStore store;
  SourceCatalog? _catalog;
  CatalogCategory _tab = CatalogCategory.all;
  DramaFeed? _feed;
  final _feeds = <String, DramaFeed>{};
  final _rankings = <String, Map<String, int>>{};
  final _random = Random();
  final _highlightPicks = <String, ({List<Drama> items, List<Drama> picks})>{};
  static const _highlightLimit = 4;
  static const _jumpBatchLimit = 8;
  Object? _jump;
  bool _disposed = false;

  bool get jumping => _jump != null;

  SourceSite? get source => _catalog?.source;
  DramaFeed? get feed => _feed;
  CatalogCategory get tab => _tab;
  bool get recommending => _tab.id == recommendTab.id;

  CategoryTree? get categoryTree => _catalog?.categoryTree;

  List<CatalogCategory> get _primaryTabs {
    final catalog = _catalog;
    if (catalog == null) return const [];
    return [
      if (catalog.recommends) recommendTab,
      CatalogCategory.all,
      for (final board in catalog.boards) rankingTab(board),
    ];
  }

  List<CatalogCategory> get tabs {
    final catalog = _catalog;
    if (catalog == null) return const [];
    return [
      ..._primaryTabs,
      ...catalog.categoryTree.roots,
      ...catalog.localCategories,
    ];
  }

  List<CatalogCategory> get panelCategories {
    final catalog = _catalog;
    if (catalog == null) return const [];
    return [
      ..._primaryTabs,
      ...catalog.categoryTree.categories,
      ...catalog.localCategories,
    ];
  }

  bool get hierarchical => categoryTree?.hasBranches ?? false;

  String rootIdOf(CatalogCategory category) =>
      categoryTree?.rootIdOf(category.id) ?? category.id;

  int? rankOf(Drama drama) => rankIn(_tab, drama);
  List<Drama> get items => itemsIn(_tab);

  DramaFeed feedOf(CatalogCategory tab) => _feeds[tab.id] ?? _create(tab);

  int? rankIn(CatalogCategory tab, Drama drama) => _rankings[tab.id]?[drama.id];

  List<Drama> highlightsIn(CatalogCategory tab) {
    final site = source;
    if (!store.exploreBanner ||
        site == null ||
        !store.canBrowse ||
        !store.allowsSource(site.id)) {
      return const [];
    }
    final items = _feeds[tab.id]?.items;
    if (items == null || items.isEmpty) return const [];
    final cached = _highlightPicks[tab.id];
    if (cached != null && identical(cached.items, items)) return cached.picks;

    final seen = <String>{};
    final eligible = items
        .where((item) => item.source == site.id && seen.add(item.id))
        .skip(_highlightLimit);
    final candidates = {for (final item in eligible) item.id: item};
    final picks = [
      for (final prior in cached?.picks ?? const <Drama>[])
        ?candidates.remove(prior.id),
    ];
    if (picks.length < _highlightLimit && candidates.isNotEmpty) {
      final shuffled = candidates.values.toList()..shuffle(_random);
      picks.addAll(shuffled.take(_highlightLimit - picks.length));
    }
    final result = List<Drama>.unmodifiable(picks);
    _highlightPicks[tab.id] = (items: items, picks: result);
    return result;
  }

  List<WatchEntry> recentIn(CatalogCategory tab) {
    final site = source;
    if (!store.exploreContinueWatching ||
        site == null ||
        !store.canBrowse ||
        tab.id != tabs.first.id) {
      return const [];
    }
    return store.history
        .where((entry) => entry.drama.source == site.id)
        .take(4)
        .toList(growable: false);
  }

  List<Drama> itemsIn(CatalogCategory tab) => _feeds[tab.id]?.items ?? const [];

  void select(String id) {
    if (id == _tab.id) return;
    final category =
        _primaryTabs.where((item) => item.id == id).firstOrNull ??
        categoryTree?.byId(id) ??
        _catalog?.localCategories.where((item) => item.id == id).firstOrNull;
    if (category != null) _select(category);
  }

  Future<int> jumpToPage(
    int page, {
    required int pageSize,
    required bool Function() cancelled,
    bool? sourcePages,
    void Function(int completed, int target)? onProgress,
  }) async {
    if (page < 1 || page > 0x7fffffff || pageSize < 1) {
      throw AppFailure(tr('请输入有效页码'));
    }
    final feed = _feed;
    if (feed == null || feed.loading || feed.loadingMore || jumping) {
      throw AppFailure(tr('列表正在加载，请稍候再试'));
    }
    final tab = _tab;
    final task = _jump = Object();
    bool stopped() => _disposed || _jump != task || cancelled();
    _notify();
    try {
      if (stopped()) return -1;
      if (sourcePages ?? feed.canJumpToSourcePage) {
        if (!feed.canJumpToSourcePage) throw AppFailure(tr('此分类不支持跳页'));
        final last = feed.sourceTotalPages;
        if (last != null && page > last) {
          throw AppFailure(tr('最后一页是第 {0} 页', [last]));
        }
        return await feed.jumpToSourcePage(page, cancelled: stopped) ? 0 : -1;
      }
      final offset = (page - 1) * pageSize;
      var loaded = itemsIn(tab).length;
      var batches = 0;
      while (offset >= loaded && feed.hasMore && batches < _jumpBatchLimit) {
        onProgress?.call(loaded, offset + 1);
        if (stopped()) return -1;
        await feed.loadMore();
        if (stopped()) return -1;
        if (feed.error.isNotEmpty) {
          throw feed.failure ?? AppFailure(feed.error);
        }
        loaded = itemsIn(tab).length;
        batches++;
      }
      if (offset < loaded) return offset;
      if (loaded == 0) throw AppFailure(tr('当前分类暂无内容'));
      final last = (loaded - 1) ~/ pageSize + 1;
      throw AppFailure(
        feed.hasMore
            ? tr('本次已加载到第 {0} 页，请缩小跳转范围后重试', [last])
            : tr('最后一页是第 {0} 页', [last]),
      );
    } finally {
      if (_jump == task) {
        _jump = null;
        _notify();
      }
    }
  }

  Future<void> refresh() async {
    _jump = null;
    final catalog = _catalog;
    if (catalog == null) return;
    if (catalog.categories.length == 1) {
      unawaited(_loadCategories(catalog, force: true));
    }
    final tabId = _tab.id;
    final feed = _feed;
    if (feed == null) return;
    await feed.reload(force: true);
    if (identical(_feeds[tabId], feed) &&
        !feed.loading &&
        feed.error.isEmpty &&
        _highlightPicks.remove(tabId) != null) {
      _notify();
    }
  }

  void _open() {
    final id = store.source;
    if (id == _catalog?.source.id) return;
    unawaited(repository.cancelCatalog());
    unawaited(repository.cancelRecommendations());
    _dropFeeds();
    if (id.isEmpty) {
      _catalog = null;
      return;
    }
    final catalog = _catalog = SourceCatalog(repository, SourceSite.byId(id));
    _select(catalog.recommends ? recommendTab : CatalogCategory.all);
    unawaited(_loadCategories(catalog));
  }

  Future<void> _loadCategories(
    SourceCatalog catalog, {
    bool force = false,
  }) async {
    try {
      await catalog.loadCategories(force: force);
    } catch (_) {}
    if (_disposed || catalog != _catalog) return;
    _prefetch();
    _notify();
  }

  void _select(CatalogCategory tab) {
    _jump = null;
    _tab = tab;
    final kept = _feeds[tab.id];
    final feed = _feed = kept ?? _create(tab);
    if (feed.items.isEmpty && !feed.loading) unawaited(feed.reload());
    _prefetch();
    _notify();
  }

  DramaFeed _create(CatalogCategory tab) {
    final catalog = _catalog!;
    final board = catalog.boards
        .where((board) => rankingTab(board).id == tab.id)
        .firstOrNull;
    final ranks = _rankings[tab.id] = <String, int>{};
    final lane = 'explore-${_feeds.length}';
    final feed = _feeds[tab.id] = tab.id == recommendTab.id
        ? DramaFeed(
            cumulative: true,
            load: (page, force) =>
                _saved(catalog.recommendations(more: page > 1, force: force)),
          )
        : board != null
        ? DramaFeed(
            load: (page, force) =>
                _saved(_ranking(catalog, board, ranks, page, force)),
          )
        : DramaFeed(
            cached: () => catalog.cached(tab),
            numberedPagination: tab.numberedPagination,
            loadNumberedPage: tab.local
                ? null
                : (page, force) => _saved(
                    catalog.numberedPage(tab, page: page, force: force),
                  ),
            load: (page, force) => _saved(
              catalog.fetch(tab, page: page, lane: lane, force: force),
            ),
          );
    unawaited(feed.reload());
    feed.addListener(_feedChanged);
    return feed;
  }

  void _feedChanged() {
    _prefetch();
    _notify();
  }

  void _prefetch() {
    final feed = _feed;
    if (feed == null ||
        feed.loading ||
        feed.loadingMore ||
        feed.items.isEmpty ||
        feed.error.isNotEmpty) {
      return;
    }
    final tabs = this.tabs;
    final index = tabs.indexWhere((tab) => tab.id == _tab.id);
    if (index < 0) return;
    for (final neighbor in [index - 1, index + 1]) {
      if (neighbor < 0 || neighbor >= tabs.length) continue;
      final tab = tabs[neighbor];
      if (_feeds.containsKey(tab.id)) continue;
      _create(tab);
    }
  }

  Future<CatalogPage> _ranking(
    SourceCatalog catalog,
    RankingBoard board,
    Map<String, int> ranks,
    int page,
    bool force,
  ) async {
    final result = await catalog.ranking(board, page: page, force: force);
    for (final item in result.items) {
      ranks[item.drama.id] = item.rank;
    }
    return CatalogPage(
      [for (final item in result.items) item.drama],
      hasMore: result.hasMore,
      warning: result.warning,
      page: result.page,
    );
  }

  Future<CatalogPage> _saved(Future<CatalogPage> request) async {
    final page = await request;
    unawaited(store.refreshDramas(page.items).catchError((Object _) {}));
    return page;
  }

  void _storeChanged() {
    _open();
    _notify();
  }

  void _metadataChanged() {
    final drama = repository.catalogUpdates.latest;
    if (drama == null || drama.source != source?.id) return;
    _catalog?.remember([drama], preserveCover: true);
    for (final feed in _feeds.values) {
      feed.update(drama);
    }
    unawaited(store.refreshDrama(drama).catchError((Object _) {}));
  }

  void _dropFeeds() {
    _jump = null;
    for (final feed in _feeds.values) {
      feed.dispose();
    }
    _feeds.clear();
    _rankings.clear();
    _highlightPicks.clear();
    _feed = null;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    store.removeListener(_storeChanged);
    repository.catalogUpdates.removeListener(_metadataChanged);
    _dropFeeds();
    unawaited(repository.cancelCatalog());
    unawaited(repository.cancelRecommendations());
    super.dispose();
  }
}
