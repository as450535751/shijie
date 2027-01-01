import 'dart:math' as math;

import '../../download_collections.dart';
import '../../download_preferences.dart';
import '../../drama_details.dart';
import '../../episode_routes.dart';
import '../../local_store.dart';
import '../../models.dart';

int tvEpisodeRangeSize(int count) {
  if (count <= 40) return math.max(count, 1);
  if (count <= 200) return 20;
  return math.max(100, (count / 1000).ceil() * 100);
}

enum TvDownloadMark { available, selected, downloaded, queued }

class TvDownloadSelection {
  TvDownloadSelection(this.details, this.detail, {int? initialIndex})
    : routes = details.routes,
      _includeVip = details.store.downloadPreferences.includeVip {
    var route = initialIndex == null
        ? -1
        : routes.indexWhere(
            (route) =>
                route.entries.any((entry) => entry.index == initialIndex),
          );
    if (route < 0 && routes.isNotEmpty) {
      final name = details.routeName;
      route = routes.indexWhere((route) => route.name == name);
    }
    _setRoute(route);
    details.addListener(_checkAccess);
  }

  final DramaDetails details;
  final DramaDetail detail;
  final List<EpisodeRoute> routes;
  final bool _includeVip;
  final _selected = <int, int>{};
  final _selectable = <int, int>{};
  var _marks = (downloaded: <int>{}, downloading: <int>{});
  late List<RouteEntry> _entries;
  late List<Episode> _episodes;
  late int _routeIndex;
  late bool _hasVip;
  int _request = 0;
  bool _disposed = false;
  bool _loading = true;
  _SelectionAccess? _access;

  static bool available(DramaDetails details, DramaDetail? detail) =>
      detail != null &&
      details.allowed &&
      !details.loading &&
      details.error == null &&
      details.episodes.isNotEmpty &&
      identical(details.episodes, detail.episodes) &&
      details.drama.id == detail.drama.id &&
      details.drama.source == detail.drama.source &&
      details.store.canDownload &&
      details.repository.supportsDownloads;

  bool get current => !_disposed && available(details, detail);
  bool get loading => _loading;
  bool get submitting => _access != null;
  bool get busy => loading || submitting;
  int get routeIndex => _routeIndex;
  List<Episode> get episodes => _episodes;
  bool get hasVip => _hasVip;
  int get count => _selected.length;
  bool get canSubmit => !busy && current && count > 0;
  bool get canToggleAll =>
      !busy && current && (_selectable.isNotEmpty || count > 0);
  bool get allSelected =>
      count > 0 &&
      count >= _selectable.length &&
      _selectable.keys.every(_selected.containsKey);

  int? availableIndex(int start) {
    int? first;
    for (final (index, episode) in _episodes.indexed) {
      if (_locked(episode.number)) continue;
      if (index >= start) return index;
      first ??= index;
    }
    return first;
  }

  int localIndex(int? globalIndex) =>
      _entries.indexWhere((entry) => entry.index == globalIndex);
  String labelAt(int index) => _entries[index].label;

  void _checkAccess() {
    if (!current) dispose();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    details.removeListener(_checkAccess);
    _selected.clear();
  }

  bool _locked(int number) =>
      _marks.downloaded.contains(number) || _marks.downloading.contains(number);

  TvDownloadMark markAt(int index) {
    final entry = _entries[index];
    final number = entry.episode.number;
    if (_marks.downloaded.contains(number)) return TvDownloadMark.downloaded;
    if (_marks.downloading.contains(number)) return TvDownloadMark.queued;
    return _selected[number] == entry.index
        ? TvDownloadMark.selected
        : TvDownloadMark.available;
  }

  void _setRoute(int index) {
    _routeIndex = index;
    _entries = index < 0 ? details.routeEntries : routes[index].entries;
    _episodes = index < 0
        ? detail.episodes
        : [for (final entry in _entries) entry.episode];
    _hasVip = _episodes.any((episode) => episode.vip);
    if (!loading) _updateSelectable(resetSelection: true);
  }

  void selectRoute(int index) {
    if (busy || !current || index == _routeIndex) return;
    if (index >= 0 && index < routes.length) _setRoute(index);
  }

  void _updateSelectable({required bool resetSelection}) {
    _selectable.clear();
    for (final entry in _entries) {
      final episode = entry.episode;
      if (_locked(episode.number) || (!_includeVip && episode.vip)) continue;
      _selectable.putIfAbsent(episode.number, () => entry.index);
    }
    if (resetSelection) {
      _selected
        ..clear()
        ..addAll(_selectable);
    } else {
      _selected.removeWhere((number, _) => _locked(number));
    }
  }

  Future<bool> refresh() async {
    if (!current || submitting) return false;
    final request = ++_request;
    try {
      final jobs = await details.repository.downloads();
      if (!current || request != _request) return false;
      _marks = downloadMarks(jobs, detail.drama.id);
      _updateSelectable(resetSelection: loading);
      _loading = false;
      return true;
    } catch (_) {
      if (!current || request != _request) return false;
      rethrow;
    }
  }

  void toggle(int index) {
    if (busy || !current || index < 0 || index >= _entries.length) return;
    final entry = _entries[index];
    final number = entry.episode.number;
    if (_locked(number)) return;
    if (_selected[number] == entry.index) {
      _selected.remove(number);
    } else {
      _selected[number] = entry.index;
    }
  }

  void toggleAll() {
    if (!canToggleAll) return;
    if (allSelected) {
      _selected.clear();
    } else {
      _selectable.forEach((number, index) {
        _selected.putIfAbsent(number, () => index);
      });
    }
  }

  Future<bool> submit(
    Future<bool> Function(LocalStore access, List<Episode> episodes) enqueue,
  ) async {
    if (!canSubmit) return false;
    _request++;
    final access = _access = _SelectionAccess(this);
    try {
      final added = await enqueue(access, [
        for (final index in _selected.values.toList()..sort())
          detail.episodes[index],
      ]);
      if (!added || !current) return false;
      dispose();
      return true;
    } finally {
      _access = null;
    }
  }
}

class _SelectionAccess implements LocalStore {
  _SelectionAccess(this.selection);

  final TvDownloadSelection selection;
  LocalStore get _store => selection.details.store;

  @override
  int get profileEpoch => _store.profileEpoch;

  @override
  bool get canDownload => selection._access == this && selection.current;

  @override
  bool allowsSource(String source) =>
      canDownload &&
      source == selection.detail.drama.source &&
      _store.allowsSource(source);

  @override
  DownloadPreferences get downloadPreferences => _store.downloadPreferences;

  @override
  Never noSuchMethod(Invocation invocation) =>
      throw UnsupportedError(invocation.memberName.toString());
}
