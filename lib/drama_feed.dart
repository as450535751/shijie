import 'package:flutter/foundation.dart';

import 'app_language.dart';
import 'core_bridge.dart' show AppFailure;
import 'models.dart';
import 'native_messages.dart';

typedef PageLoader = Future<CatalogPage> Function(int page, bool force);

class DramaFeed extends ChangeNotifier {
  DramaFeed({
    required this.load,
    this.cached,
    this.cumulative = false,
    this.loadNumberedPage,
    this.numberedPagination = false,
  });
  final PageLoader load;
  final Future<CatalogPage> Function()? cached;
  final bool cumulative;
  final PageLoader? loadNumberedPage;
  final bool numberedPagination;

  CatalogPagination? _pagination;
  bool _numberedView = false;
  final _pageStarts = <int, int>{};

  List<Drama> _items = const [];
  bool _loading = false;
  bool _loadingMore = false;
  bool _hasMore = false;
  String _error = '';
  AppFailure? _failure;
  int _next = 1;
  int _generation = 0;
  bool _disposed = false;

  List<Drama> get items => _items;
  bool get loading => _loading;
  bool get loadingMore => _loadingMore;
  bool get hasMore => _hasMore;
  String get error => localizeNativeMessage(_error);
  AppFailure? get failure => _failure;
  bool get canJumpToSourcePage =>
      loadNumberedPage != null && (numberedPagination || _pagination != null);
  int? get sourceTotalPages => _pagination?.totalPages;

  int sourcePageAt(int index) {
    var page = 1;
    for (final entry in _pageStarts.entries) {
      if (entry.key > index) break;
      page = entry.value;
    }
    return page;
  }

  Future<bool> jumpToSourcePage(
    int page, {
    required bool Function() cancelled,
  }) async {
    final loadPage = loadNumberedPage;
    if (loadPage == null || !canJumpToSourcePage || _loading || _loadingMore) {
      throw AppFailure(tr('列表正在加载，请稍候再试'));
    }
    final generation = _generation;
    final result = await loadPage(page, false);
    if (generation != _generation || cancelled()) return false;
    if (result.warning.isNotEmpty) throw AppFailure(result.warning);
    if (result.items.isEmpty || result.pagination?.page != page) {
      throw AppFailure(tr('没有找到第 {0} 页', [page]));
    }
    _numberedView = true;
    _failure = null;
    _accept(result, more: false, requested: page);
    _notify();
    return true;
  }

  bool get canLoadMore =>
      _hasMore && !_loading && !_loadingMore && _error.isEmpty;

  Future<void> reload({bool force = false}) async {
    final generation = ++_generation;
    _loading = true;
    _loadingMore = false;
    _error = '';
    _failure = null;
    _notify();
    if (!force && !_numberedView && cached != null) {
      try {
        final page = await cached!();
        if (generation != _generation) return;
        if (page.items.isNotEmpty) {
          _accept(page, more: false, requested: page.page);
          if (page.fresh && page.warning.isEmpty) {
            _loading = false;
            _notify();
            return;
          }
          _notify();
        }
      } catch (_) {}
    }
    await _fetch(
      generation,
      page: _numberedView ? sourcePageAt(0) : 1,
      force: force,
      more: false,
    );
  }

  Future<void> loadMore() async {
    if (_loading || _loadingMore || !_hasMore) return;
    final generation = ++_generation;
    _loadingMore = true;
    _error = '';
    _failure = null;
    _notify();
    await _fetch(generation, page: _next, force: false, more: true);
  }

  void update(Drama drama) {
    if (!_items.any((item) => item.id == drama.id)) return;
    _items = [
      for (final item in _items)
        item.id == drama.id ? item.merge(drama, preserveCover: true) : item,
    ];
    _notify();
  }

  Future<void> _fetch(
    int generation, {
    required int page,
    required bool force,
    required bool more,
  }) async {
    try {
      final loader = _numberedView ? loadNumberedPage! : load;
      final result = await loader(page, force);
      if (generation != _generation) return;
      if (_numberedView && result.warning.isNotEmpty) {
        throw AppFailure(result.warning);
      }
      _accept(result, more: more, requested: page);
    } catch (error) {
      if (generation != _generation) return;
      _error = error.toString();
      _failure = error is AppFailure ? error : null;
    }
    _loading = _loadingMore = false;
    _notify();
  }

  void _accept(CatalogPage page, {required bool more, required int requested}) {
    final start = more ? _items.length : 0;
    if (!more) _pageStarts.clear();
    final pagination = page.pagination;
    if ((cumulative && !_numberedView) ||
        page.cumulative ||
        !more ||
        requested == 1) {
      _items = page.items;
    } else {
      final known = {for (final item in _items) item.id};
      _items = [
        ..._items,
        for (final item in page.items)
          if (known.add(item.id)) item,
      ];
    }
    if (pagination != null) {
      _pagination = pagination;
      if (_items.length > start && (!cumulative || _numberedView)) {
        _pageStarts[start] = pagination.page;
      }
    }
    final failed = page.warning.isNotEmpty;
    final current = _numberedView ? pagination?.page ?? requested : page.page;
    _next = failed ? requested : current + 1;
    _hasMore = page.hasMore || failed;
    _error = page.warning;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    super.dispose();
  }
}
