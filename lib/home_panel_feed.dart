import 'dart:async';
import 'dart:math' show max;

import 'package:flutter/foundation.dart' show listEquals;

import 'category_tree.dart';
import 'core_bridge.dart';
import 'home_panel_preferences.dart';
import 'models.dart';

enum HomePanelStatus {
  ready,
  empty,
  invalidCategory,
  unavailable,
  failed,
  cancelled,
}

class HomePanelResult {
  const HomePanelResult._(
    this.status, {
    this.items = const [],
    this.path = const [],
    this.hasMore = false,
  });

  final HomePanelStatus status;
  final List<Drama> items;
  final List<CatalogCategory> path;
  final bool hasMore;

  HomePanelResult _preview(int limit) => items.length <= limit
      ? this
      : HomePanelResult._(
          status,
          items: List.unmodifiable(items.take(limit)),
          path: path,
        );
}

class HomePanelFeed {
  HomePanelFeed({
    required this._repository,
    required int Function() profileEpoch,
    required this._canBrowse,
    required this._catalogSources,
    required this._isCurrent,
  }) : _profileEpoch = profileEpoch,
       _epoch = profileEpoch();

  final AppRepository _repository;
  final int Function() _profileEpoch;
  final int _epoch;
  final bool Function() _canBrowse;
  final Iterable<SourceSite> Function() _catalogSources;
  final bool Function(HomePanelCard) _isCurrent;

  static const _concurrency = 3;
  final _previews = <_Preview>[];
  final _pagers = <HomePanelAllFeed>{};
  int _running = 0;
  bool _disposed = false;

  HomePanelStatus? _blocked(HomePanelCard card) {
    try {
      if (_disposed || _epoch != _profileEpoch() || !card.visible) {
        return HomePanelStatus.cancelled;
      }
      if (!_canBrowse() ||
          !validSourceId(card.sourceId) ||
          card.sourceId == linkSourceId ||
          !_catalogSources().any(
            (site) =>
                site.id == card.sourceId && site.available && !site.liveOnly,
          )) {
        return HomePanelStatus.unavailable;
      }
      return _isCurrent(card) ? null : HomePanelStatus.cancelled;
    } catch (_) {
      return HomePanelStatus.unavailable;
    }
  }

  bool canRead(HomePanelCard card) => _blocked(card) == null;

  Future<HomePanelResult> preview(HomePanelCard card) {
    refreshEligibility();
    final blocked = _blocked(card);
    if (blocked != null) {
      cancelPreview(card.id);
      return Future.value(HomePanelResult._(blocked));
    }
    final shared = _previews
        .where((job) => job.target.sameTarget(card))
        .firstOrNull;
    final existing = shared?.listeners[card.id];
    if (existing != null && existing.card.direction == card.direction) {
      return existing.result.future;
    }
    final job = shared ?? _Preview(this, card);
    final listener = (card: card, result: Completer<HomePanelResult>());
    if (existing == null) {
      cancelPreview(card.id);
    } else {
      existing.result.complete(
        const HomePanelResult._(HomePanelStatus.cancelled),
      );
    }
    job.listeners[card.id] = listener;
    if (shared == null) {
      _previews.add(job);
      _startPending();
    }
    return listener.result.future;
  }

  void _startPending() {
    while (_running < _concurrency) {
      final job = _previews.where((job) => !job.started).firstOrNull;
      if (job == null) return;
      job.started = true;
      _running++;
      unawaited(_run(job));
    }
  }

  Future<void> _run(_Preview job) async {
    try {
      final result = await _Directory(job.target).load(_repository, job.read);
      job.refresh();
      for (final listener in job.listeners.values) {
        listener.result.complete(
          result._preview(listener.card.direction.previewLimit),
        );
      }
    } finally {
      _previews.remove(job);
      _running--;
      _startPending();
    }
  }

  void cancelPreview(String cardId) {
    final job = _previews
        .where((job) => job.listeners.containsKey(cardId))
        .firstOrNull;
    job?.remove(cardId, HomePanelStatus.cancelled);
  }

  void cancelPreviews() {
    for (final job in _previews.toList()) {
      for (final id in job.listeners.keys.toList()) {
        job.remove(id, HomePanelStatus.cancelled);
      }
    }
  }

  HomePanelAllFeed openAll(HomePanelCard card) {
    final pager = HomePanelAllFeed._(this, card);
    _pagers.add(pager);
    pager._refresh();
    return pager;
  }

  void refreshEligibility() {
    for (final job in _previews.toList()) {
      job.refresh();
    }
    for (final pager in _pagers.toList()) {
      pager._refresh();
    }
  }

  void dispose() {
    _disposed = true;
    refreshEligibility();
  }
}

class _Preview {
  _Preview(this.feed, this.target);

  final HomePanelFeed feed;
  final HomePanelCard target;
  final listeners =
      <String, ({HomePanelCard card, Completer<HomePanelResult> result})>{};
  late final read = _Read(refresh, preview: true);
  bool started = false;

  void refresh() {
    for (final listener in listeners.values.toList()) {
      final blocked = feed._blocked(listener.card);
      if (blocked != null) remove(listener.card.id, blocked);
    }
  }

  void remove(String id, HomePanelStatus status) {
    listeners.remove(id)?.result.complete(HomePanelResult._(status));
    if (listeners.isEmpty) {
      feed._previews.remove(this);
      read.cancel();
    }
  }
}

class HomePanelAllFeed {
  HomePanelAllFeed._(this._feed, this._card) : _directory = _Directory(_card);

  final HomePanelFeed _feed;
  final HomePanelCard _card;
  _Directory? _directory;
  _Read? _read;
  Completer<HomePanelResult>? _pending;
  HomePanelResult? _last;

  Future<HomePanelResult> loadMore() {
    _refresh();
    final pending = _pending;
    if (pending != null) return pending.future;
    final directory = _directory;
    if (directory == null || !directory.hasMore) return Future.value(_last!);
    final read = _read = _Read(_refresh, preview: false);
    final result = _pending = Completer<HomePanelResult>();
    unawaited(_run(directory, read));
    return result.future;
  }

  Future<void> _run(_Directory directory, _Read read) async {
    final result = await directory.load(_feed._repository, read);
    _refresh();
    if (read.cancelled.isCompleted) return;
    _last = result;
    _pending!.complete(result);
    _pending = null;
    _read = null;
  }

  void _refresh() {
    if (_directory == null) return;
    final blocked = _feed._blocked(_card);
    if (blocked != null) _stop(blocked);
  }

  void _stop(HomePanelStatus status) {
    _feed._pagers.remove(this);
    _directory = null;
    _last = HomePanelResult._(status);
    _read?.cancel();
    _pending?.complete(_last);
    _pending = null;
    _read = null;
  }

  void dispose() => _stop(HomePanelStatus.cancelled);
}

class _Read {
  _Read(this.refresh, {required this.preview});

  static final _previewScopes = <String>[];
  static final _pageScopes = <String>[];
  static int _nextScope = 0;
  final bool preview;
  List<String> get _idle => preview ? _previewScopes : _pageScopes;
  late final scope = _idle.isEmpty
      ? 'home-panel-${++_nextScope}'
      : _idle.removeLast();
  final cancelled = Completer<void>();
  final void Function() refresh;

  void release() => _idle.add(scope);

  void cancel() {
    if (!cancelled.isCompleted) cancelled.complete();
  }

  void check() {
    if (!cancelled.isCompleted) refresh();
    if (cancelled.isCompleted) throw const _Cancelled();
  }
}

class _Cancelled implements Exception {
  const _Cancelled();
}

typedef _DramaKey = (String, String);

class _Directory {
  _Directory(this.card) : _pending = [card.categoryIds];

  static const _descendantLimit = 8;
  static final _previewLimit = HomePanelDirection.values
      .map((direction) => direction.previewLimit)
      .reduce(max);
  final HomePanelCard card;
  final List<List<String>> _pending;
  final _visited = <List<String>>[];
  final _items = <Drama>[];
  final _seen = <_DramaKey>{};
  int _page = 1;
  int? _totalPages;
  int _start = 0;
  List<CatalogCategory> _path = const [];

  bool get hasMore => _pending.isNotEmpty;

  Future<HomePanelResult> load(AppRepository repository, _Read read) async {
    try {
      read.check();
      CategoryTree? tree;
      if (!card.wholeSource) {
        final categories = await repository.explorationCategories(
          card.sourceId,
          scope: read.scope,
          cancelled: read.cancelled.future,
          foreground: !read.preview,
        );
        read.check();
        final current = CategoryTree(categories);
        if (_visited.any((path) => !_matches(current, path))) {
          return _discard(HomePanelStatus.invalidCategory);
        }
        tree = current;
        _path = List.unmodifiable(tree.pathTo(card.category));
      }
      while (hasMore) {
        final path = _pending.last;
        if (tree != null && _page == 1 && !_matches(tree, path)) {
          return _discard(HomePanelStatus.invalidCategory);
        }
        read.check();
        final page = await _catalog(repository, read, path);
        read.check();
        if (page.warning.isNotEmpty) return _failed();
        if (_accept(page, tree, read.preview)) break;
      }
      return HomePanelResult._(
        _items.isEmpty ? HomePanelStatus.empty : HomePanelStatus.ready,
        items: List.unmodifiable(_items),
        path: _path,
        hasMore: !read.preview && hasMore,
      );
    } on _Cancelled {
      return const HomePanelResult._(HomePanelStatus.cancelled);
    } on AppFailure catch (error) {
      return switch (error.rawMessage) {
        '内容分类无效' => _discard(HomePanelStatus.invalidCategory),
        '请选择有效站源' => _discard(HomePanelStatus.unavailable),
        _ => _failed(),
      };
    } catch (_) {
      return _failed();
    } finally {
      read.release();
    }
  }

  bool _matches(CategoryTree tree, List<String> path) =>
      path.every((id) => id.isNotEmpty && id.trim() == id) &&
      listEquals(tree.pathTo(path.last).map((node) => node.id).toList(), path);

  Future<CatalogPage> _catalog(
    AppRepository repository,
    _Read read,
    List<String> path,
  ) async {
    try {
      return await repository.explorationCatalog(
        card.sourceId,
        category: path.lastOrNull ?? '',
        page: _page,
        scope: read.scope,
        cancelled: read.cancelled.future,
        foreground: !read.preview,
      );
    } on AppFailure catch (error) {
      if (error.rawMessage == '站源暂未返回剧集，请稍后刷新') return CatalogPage(const []);
      rethrow;
    }
  }

  bool _accept(CatalogPage page, CategoryTree? tree, bool preview) {
    final path = _pending.last;
    final rows = _rows(page, preview);
    if (_page == 1) _visited.add(path);
    final added = _append(rows, page.cumulative);
    final current = max(_page, max(page.page, page.pagination?.page ?? 0));
    final total = _totalPages = page.pagination?.totalPages ?? _totalPages;
    if (added && page.hasMore && (total == null || current < total)) {
      _page = current + 1;
    } else {
      _pending.removeLast();
      if (_page == 1 && rows.isEmpty && tree != null) _expand(tree, path);
      _page = 1;
      _totalPages = null;
      _start = _items.length;
    }
    return added;
  }

  void _expand(CategoryTree tree, List<String> path) {
    final remaining = _descendantLimit + 1 - _visited.length;
    final children = tree.childrenOf(path.last).take(remaining);
    for (final child in children.toList().reversed) {
      _pending.add([...path, child.id]);
    }
    if (_pending.length > remaining) {
      _pending.removeRange(0, _pending.length - remaining);
    }
  }

  Map<_DramaKey, Drama> _rows(CatalogPage page, bool preview) {
    final rows = <_DramaKey, Drama>{};
    for (final drama in page.items) {
      if (drama.source != card.sourceId || drama.id.trim().isEmpty) continue;
      final separator = drama.id.indexOf(':');
      if (separator >= 0 &&
          (drama.id.substring(0, separator) != drama.source ||
              drama.id.substring(separator + 1).trim().isEmpty)) {
        continue;
      }
      rows.putIfAbsent((drama.source, drama.id), () => drama);
      if (preview && rows.length >= _previewLimit) break;
    }
    return rows;
  }

  bool _append(Map<_DramaKey, Drama> rows, bool cumulative) {
    if (rows.keys.every(_seen.contains)) return false;
    if (cumulative && _page > 1) {
      _items.length = _start;
      final prior = {for (final item in _items) (item.source, item.id)};
      for (final row in rows.entries) {
        if (!prior.contains(row.key)) _items.add(row.value);
      }
      _seen.addAll(rows.keys);
    } else {
      for (final row in rows.entries) {
        if (_seen.add(row.key)) _items.add(row.value);
      }
    }
    return true;
  }

  HomePanelResult _discard(HomePanelStatus status) {
    _pending.clear();
    _visited.clear();
    _items.clear();
    _seen.clear();
    _path = const [];
    return HomePanelResult._(status);
  }

  HomePanelResult _failed() => HomePanelResult._(
    HomePanelStatus.failed,
    items: List.unmodifiable(_items),
    path: _path,
  );
}
