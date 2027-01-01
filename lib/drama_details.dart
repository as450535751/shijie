import 'dart:async';

import 'package:flutter/foundation.dart';

import 'core_bridge.dart';
import 'episode_routes.dart';
import 'follow_state.dart';
import 'local_store.dart';
import 'models.dart';
import 'native_messages.dart';

typedef DetailResume = ({
  int episode,
  double position,
  bool finished,
  String? label,
});

const episodeGroupSize = 30;
const _detailCacheLifetime = Duration(minutes: 5);
const _detailCacheLimit = 32;

typedef _DetailKey = (String, SourceSite);

class _DetailCache {
  _DetailCache(this.repository, this.epoch, this.revision);

  final AppRepository repository;
  final int epoch;
  final int revision;
  final _clock = Stopwatch()..start();
  final _details = <_DetailKey, (Duration, DramaDetail)>{};
  final _seasons = <_DetailKey, (Duration, List<DramaSeason>)>{};

  T? _read<T>(Map<_DetailKey, (Duration, T)> entries, _DetailKey key) {
    final entry = entries.remove(key);
    if (entry == null || _clock.elapsed - entry.$1 >= _detailCacheLifetime) {
      return null;
    }
    entries[key] = entry;
    return entry.$2;
  }

  void _save<T>(
    Map<_DetailKey, (Duration, T)> entries,
    _DetailKey key,
    T data,
  ) {
    entries.remove(key);
    entries[key] = (_clock.elapsed, data);
    if (entries.length > _detailCacheLimit) entries.remove(entries.keys.first);
  }
}

class DramaDetails extends ChangeNotifier {
  DramaDetails(
    this.repository,
    this.store,
    Drama drama, {
    this.initialEpisode,
    this.initialResume,
    DramaDetail? initialDetail,
  }) : _drama = repository.catalogUpdates.current(drama),
       _epoch = store.profileEpoch,
       _watchAtOpen = _watchProgress(store.watched(drama.id)) {
    store.addListener(_onStoreChanged);
    load(initialDetail: initialDetail, preferCache: true);
  }
  static final _caches = Expando<_DetailCache>();
  final int? initialEpisode;
  final DetailResume? initialResume;
  final (int, double, double, DateTime)? _watchAtOpen;
  bool _resumeDismissed = false;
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
  AppFailure? _failure;
  bool _loading = false;
  int _group = 0;
  String _routeName = '';
  int _generation = 0;
  bool _disposed = false;

  Drama get drama => _drama;
  List<Episode> get episodes => _episodes;
  List<DramaSeason> get seasons => _seasons;
  String get warning => localizeNativeMessage(_warning);
  String? get error => _error;
  AppFailure? get failure => _failure;
  String get errorCode => _failure?.code ?? '';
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
    final transferred = _transferIndex;
    if (transferred != null) {
      return list
          .firstWhere(
            (route) => route.entries.any((entry) => entry.index == transferred),
          )
          .name;
    }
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
            label: episodeLabelWithoutRoute(
              _episodes[i].title,
              _episodes[i].number,
            ),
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

  static (int, double, double, DateTime)? _watchProgress(WatchEntry? entry) =>
      entry == null
      ? null
      : (entry.episode, entry.position, entry.duration, entry.updatedAt);

  DetailResume? get _transferredResume =>
      !_resumeDismissed && _watchProgress(watch) == _watchAtOpen
      ? initialResume
      : null;

  static String? resumeEpisodeLabel(Episode? episode) {
    if (episode == null || !episode.named) return null;
    final label = episode.label;
    return isDescriptiveEpisodeLabel(label, episode.number)
        ? label.toLowerCase()
        : null;
  }

  int? get _transferIndex {
    final transfer = _transferredResume;
    if (transfer == null) return null;
    final index = _episodes.indexWhere(
      (episode) =>
          episode.number == transfer.episode &&
          (transfer.label == null ||
              resumeEpisodeLabel(episode) == transfer.label),
    );
    return index < 0 ? null : index;
  }

  DetailResume? get searchResume {
    if (_transferredResume case final transfer? when _transferIndex != null) {
      return transfer;
    }
    final entry = watch;
    if (entry == null) return null;
    final index = _watchedGlobalIndex;
    return (
      episode: entry.episode,
      position: entry.position,
      finished: entry.finished,
      label: index == null ? null : resumeEpisodeLabel(_episodes[index]),
    );
  }

  bool get hasResume => watch != null || _transferIndex != null;
  bool get canAutoplay => _transferredResume == null || _transferIndex != null;

  double resumePositionAt(int index, {bool useHistory = true}) {
    if (_transferredResume case final transfer? when _transferIndex != null) {
      return !transfer.finished && _transferIndex == index
          ? transfer.position
          : 0;
    }
    final entry = useHistory ? watch : null;
    return entry != null &&
            !entry.finished &&
            entry.episode == _episodes[index].number
        ? entry.position
        : 0;
  }

  /// 续播用的**全局**索引（`_play` 需要它）。
  int get resumeIndex {
    if (_transferIndex case final index?) {
      final transfer = _transferredResume!;
      if (!transfer.finished) return index;
      final next = routeEntries
          .where(
            (entry) =>
                entry.index > index && entry.episode.number > transfer.episode,
          )
          .firstOrNull;
      return next?.index ?? index;
    }
    if (initialEpisode case final number? when _initialSelection) {
      final index = _episodes.indexWhere((episode) => episode.number == number);
      if (index >= 0) return index;
      final first = _episodes.indexWhere((episode) => episode.number == 1);
      return first < 0 ? 0 : first;
    }
    return resumeEpisodeIndex(_episodes, watch);
  }

  bool _initialSelection = true;

  void consumeInitialEpisode({int? playedIndex}) {
    _initialSelection = false;
    if (playedIndex != null && playedIndex != resumeIndex) {
      _resumeDismissed = true;
    }
  }

  /// 续播集在当前线路内的位置（展示用）。
  int get resumeRouteIndex {
    if (routes.isEmpty) return resumeIndex;
    final pos = routedIndices.indexOf(resumeIndex);
    return pos < 0 ? 0 : pos;
  }

  /// 观看记录落在哪一集（全局索引）。集号跨线路重复，按「看过的那条线路」判。
  int? get _watchedGlobalIndex {
    final transferred = _transferIndex;
    if (transferred != null) return transferred;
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
      for (final entry
          in entries.skip(group * episodeGroupSize).take(episodeGroupSize))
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

  Future<void> load({
    DramaDetail? initialDetail,
    bool preferCache = false,
  }) async {
    if (!allowed) return;
    final revision = repository.catalogUpdates.detailRevision;
    var cache = _caches[store];
    if (cache == null ||
        cache.repository != repository ||
        cache.epoch != _epoch ||
        cache.revision != revision) {
      cache = _caches[store] = _DetailCache(repository, _epoch, revision);
    }
    final requested = _drama;
    final key = (requested.id, SourceSite.byId(requested.source));
    final generation = ++_generation;
    _loading = true;
    _error = null;
    _failure = null;
    _notify();
    if (!preferCache ||
        !_seasons.any((season) => season.drama.id == requested.id)) {
      final seasons = preferCache ? cache._read(cache._seasons, key) : null;
      if (seasons != null) {
        _seasons = seasons;
        scheduleMicrotask(() {
          if (_current(generation)) _seedFollowSeasons();
        });
      } else {
        unawaited(_loadSeasons(generation, requested, cache, key));
      }
    }
    try {
      final cached = preferCache ? cache._read(cache._details, key) : null;
      final available = initialDetail ?? cached;
      final detail = available ?? await repository.detail(requested);
      if (!_current(generation)) return;
      if (detail.episodes.isNotEmpty &&
          detail.drama.source == requested.source &&
          (initialDetail != null || cached == null)) {
        cache._save(cache._details, key, detail);
      }
      _drama = repository.catalogUpdates
          .current(_drama)
          .merge(detail.drama, preserveCover: true);
      _episodes = detail.episodes;
      _invalidateRoutes();
      _warning = detail.warning;
      _group = groupCount == 0 ? 0 : resumeRouteIndex ~/ episodeGroupSize;
      _loading = false;
      _notify();
      if (available != null) await Future<void>.value();
      if (!_current(generation)) return;
      if (cached == null || initialDetail != null) {
        repository.catalogUpdates.publish(_drama, retryCover: true);
        unawaited(store.refreshDrama(_drama).catchError((Object _) {}));
      }
      if (initialDetail != null || cached == null) {
        unawaited(_supplement(generation));
      }
    } catch (error) {
      if (!_current(generation)) return;
      _error = error is AppFailure ? error.message : error.toString();
      _failure = error is AppFailure ? error : null;
      _loading = false;
      _notify();
      repository.catalogUpdates.publish(_drama, retryCover: true);
    }
  }

  Future<void> _loadSeasons(
    int generation,
    Drama requested,
    _DetailCache cache,
    _DetailKey key,
  ) async {
    try {
      final seasons = await repository.seasons(requested);
      if (!_current(generation)) return;
      cache._save(cache._seasons, key, seasons);
      _seasons = seasons;
      _notify();
      _seedFollowSeasons();
    } catch (_) {}
  }

  void _seedFollowSeasons() {
    if (!allowed) return;
    if (_seasons.isEmpty) {
      if (!SourceSite.byId(_drama.source).seasons ||
          !store.isFavorite(_drama.id)) {
        return;
      }
      final state = store.following(_drama.id);
      if (state == null || state.seasonsSeeded) return;
      unawaited(
        store
            .observeFollowSeasons(_drama.id, const [], baseline: true)
            .catchError((Object _) {}),
      );
      return;
    }
    if (!store.isFavorite(_drama.id) ||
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
    _initialSelection = false;
    _resumeDismissed = true;
    _drama = repository.catalogUpdates.current(season.drama);
    _episodes = const [];
    _invalidateRoutes();
    _warning = '';
    _group = 0;
    await load(preferCache: true);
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
