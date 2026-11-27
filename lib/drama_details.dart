import 'dart:async';

import 'package:flutter/foundation.dart';

import 'core_bridge.dart';
import 'follow_state.dart';
import 'local_store.dart';
import 'models.dart';
import 'ui/detail/detail_routes.dart';

const episodeGroupSize = 30;

class DramaDetails extends ChangeNotifier {
  DramaDetails(this.repository, this.store, Drama drama)
    : _drama = repository.catalogUpdates.current(drama),
      _epoch = store.profileEpoch {
    store.addListener(_onStoreChanged);
    load();
  }
  final AppRepository repository;
  final LocalStore store;
  final int _epoch;
  Drama _drama;
  List<Episode> _episodes = const [];
  // 线路解析结果缓存：一次 build 里 routes/routeEntries/routedEpisodes 会被调上百次，
  // 每次重算相当于 O(集数) 的遍历 + 多次列表分配。
  List<EpisodeRoute>? _routesCache;
  String _entriesCacheRoute = '\u0000';
  List<RouteEntry>? _entriesCache;
  List<DramaSeason> _seasons = const [];
  String _warning = '';
  String? _error;
  bool _loading = false;
  int _group = 0;
  String _routeName = '';
  int _generation = 0;
  bool _disposed = false;

  Drama get drama => _drama;
  List<Episode> get episodes => _episodes;
  List<DramaSeason> get seasons => _seasons;
  String get warning => _warning;
  String? get error => _error;
  bool get loading => _loading;
  bool get allowed =>
      store.profileEpoch == _epoch && store.allowsSource(_drama.source);
  WatchEntry? get watch => allowed ? store.watched(_drama.id) : null;

  // ---------- 线路 ----------
  //
  // 分集标题形如「线路名 · 第01集」时按线路分组。这里与播放页的
  // episode_grid._resolveEntries 保持同一口径：一次算出线路表、当前线路、
  // 该线路的 entries，其余 API 都从这份结果派生，避免多处各自换算。
  //
  // 注意：集号在每条线路里都从 1 开始，**不能用 episode.number 反查当前集**，
  // 否则永远命中第一条线路。

  List<EpisodeRoute> get routes =>
      _routesCache ??= extractDetailRoutes(_episodes);

  String get routeName {
    final list = routes;
    if (list.isEmpty) return '';
    for (final route in list) {
      if (route.name == _routeName) return _routeName;
    }
    // 没选过线路时跟着观看记录走。这里**不能**调 _watchedGlobalIndex：
    // 它内部要用 routeName 判偏好线路，会互相递归到栈溢出。
    final number = watch?.episode;
    if (number != null) {
      for (final route in list) {
        for (final entry in route.entries) {
          if (entry.episode.number == number) return route.name;
        }
      }
    }
    return list.first.name;
  }

  /// 当前线路的 entries（含全局索引与集名）。没有线路时返回全部。
  List<RouteEntry> get routeEntries {
    final name = routeName;
    if (_entriesCache != null && _entriesCacheRoute == name) {
      return _entriesCache!;
    }
    final entries = _computeRouteEntries(name);
    _entriesCache = entries;
    _entriesCacheRoute = name;
    return entries;
  }

  List<RouteEntry> _computeRouteEntries(String name) {
    final list = routes;
    if (list.isEmpty) {
      return [
        for (var i = 0; i < _episodes.length; i++)
          (
            episode: _episodes[i],
            index: i,
            label: _episodes[i].title,
          ),
      ];
    }
    for (final route in list) {
      if (route.name == name) return route.entries;
    }
    return list.first.entries;
  }

  /// 当前线路下每一集的全局索引。
  List<int> get routedIndices => [for (final e in routeEntries) e.index];

  /// 当前线路下的分集。
  List<Episode> get routedEpisodes => [for (final e in routeEntries) e.episode];

  void selectRoute(String name) {
    if (name == routeName) return;
    if (!routes.any((route) => route.name == name)) return;
    _routeName = name;
    // 切换后 entries 缓存要作废，再按新线路算分组位置
    _entriesCache = null;
    _entriesCacheRoute = '\u0000';
    _group = 0;
    final watched = _watchedGlobalIndex;
    if (watched != null) {
      final pos = routedIndices.indexOf(watched);
      if (pos >= 0) _group = pos ~/ episodeGroupSize;
    }
    _notify();
  }

  /// 续播用的**全局**索引（`_play` 需要它）。
  int get resumeIndex => resumeEpisodeIndex(_episodes, watch);

  /// 续播集在当前线路内的位置（展示用）。
  int get resumeRouteIndex {
    if (routes.isEmpty) return resumeIndex;
    final pos = routedIndices.indexOf(resumeIndex);
    return pos < 0 ? 0 : pos;
  }

  /// 观看记录落在哪一集（全局索引）。集号跨线路重复，按「看过的那条线路」判。
  int? get _watchedGlobalIndex {
    final number = watch?.episode;
    if (number == null) return null;
    final list = routes;
    if (list.isEmpty) {
      final index = _episodes.indexWhere((e) => e.number == number);
      return index < 0 ? null : index;
    }
    // 优先在当前线路里找，其次按顺序找第一条命中的。
    // 用 _routeName 而不是 routeName：后者要靠本方法兜底，会递归。
    final preferred = _routeName;
    for (final route in list) {
      if (route.name != preferred) continue;
      for (final entry in route.entries) {
        if (entry.episode.number == number) return entry.index;
      }
    }
    for (final route in list) {
      for (final entry in route.entries) {
        if (entry.episode.number == number) return entry.index;
      }
    }
    return null;
  }

  /// 当前观看集在**线路内**的位置；用于网格高亮。
  int? get currentIndex {
    final global = _watchedGlobalIndex;
    if (global == null) return null;
    final pos = routedIndices.indexOf(global);
    return pos < 0 ? null : pos;
  }

  /// 当前观看集的全局索引；用于取集号。
  int? get currentGlobalIndex => _watchedGlobalIndex;

  // ---------- 分组 ----------

  int get groupCount =>
      (routedEpisodes.length / episodeGroupSize).ceil().clamp(0, 1 << 31);
  int get group => _group;
  List<Episode> get groupEpisodes => episodesIn(_group);

  List<Episode> episodesIn(int group) {
    final entries = routeEntries;
    return [
      for (final entry in entries.skip(group * episodeGroupSize).take(episodeGroupSize))
        entry.episode,
    ];
  }

  String groupLabel(int group) {
    final entries = routeEntries;
    if (entries.isEmpty) return '';
    final start = (group * episodeGroupSize).clamp(0, entries.length - 1);
    final end = (start + episodeGroupSize).clamp(0, entries.length) - 1;
    return '${entries[start].episode.number}-${entries[end].episode.number}';
  }

  void selectGroup(int group) {
    if (group == _group || group < 0 || group >= groupCount) return;
    _group = group;
    _notify();
  }

  Future<void> load() async {
    if (!allowed) return;
    final generation = ++_generation;
    _loading = true;
    _error = null;
    _notify();
    if (!_seasons.any((season) => season.drama.id == _drama.id)) {
      unawaited(_loadSeasons(generation));
    }
    try {
      final detail = await repository.detail(_drama);
      if (!_current(generation)) return;
      _drama = repository.catalogUpdates.current(_drama).merge(detail.drama);
      _episodes = detail.episodes;
      _invalidateRoutes();
      _warning = detail.warning;
      _group = groupCount == 0 ? 0 : resumeIndex ~/ episodeGroupSize;
      _loading = false;
      _notify();
      repository.catalogUpdates.publish(_drama, retryCover: true);
      unawaited(store.refreshDrama(_drama).catchError((Object _) {}));
      unawaited(_supplement(generation));
    } catch (error) {
      if (!_current(generation)) return;
      _error = error.toString();
      _loading = false;
      _notify();
      repository.catalogUpdates.publish(_drama, retryCover: true);
    }
  }

  Future<void> _loadSeasons(int generation) async {
    try {
      final seasons = await repository.seasons(_drama);
      if (!_current(generation)) return;
      _seasons = seasons;
      _notify();
      _seedFollowSeasons();
    } catch (_) {}
  }

  void _seedFollowSeasons() {
    if (_seasons.isEmpty ||
        !allowed ||
        !store.isFavorite(_drama.id) ||
        store.following(_drama.id)?.seasonsSeeded == true) {
      return;
    }
    unawaited(
      store
          .observeFollowSeasons(_drama.id, _seasons, baseline: true)
          .catchError((Object _) {}),
    );
  }

  void _onStoreChanged() {
    _seedFollowSeasons();
    _notify();
  }

  Future<void> selectSeason(DramaSeason season) async {
    if (!allowed || season.drama.id == _drama.id) return;
    _drama = repository.catalogUpdates.current(season.drama);
    _episodes = const [];
    _invalidateRoutes();
    _warning = '';
    _group = 0;
    _notify();
    await load();
  }

  Future<void> _supplement(int generation) async {
    try {
      final fresh = await repository.supplementMetadata(_drama);
      if (fresh == null || !_current(generation)) return;
      _drama = _drama.merge(fresh);
      _notify();
      repository.catalogUpdates.publish(_drama);
      await store.refreshDrama(_drama);
    } catch (_) {}
  }

  bool _current(int generation) =>
      !_disposed && generation == _generation && allowed;

  void _invalidateRoutes() {
    _routesCache = null;
    _entriesCache = null;
    _entriesCacheRoute = '\u0000';
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    store.removeListener(_onStoreChanged);
    super.dispose();
  }
}
