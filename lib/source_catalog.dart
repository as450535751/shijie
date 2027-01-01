import 'app_language.dart';
import 'catalog_sort.dart';
import 'category_tree.dart';
import 'core_bridge.dart';
import 'models.dart';
import 'ranking_models.dart';

bool matchesDramaTag(Drama drama, String tag) {
  final key = normalizedTagText(tag);
  if (key.isEmpty) return false;
  return _matchesTagKey(drama, key);
}

bool _matchesTagKey(Drama drama, String key) {
  var hasTags = false;
  for (final tag in drama.tags) {
    final value = normalizedTagText(tag);
    if (value == key) return true;
    if (value.isNotEmpty) hasTags = true;
  }
  return !hasTags && normalizedTagText(drama.category) == key;
}

class SourceCatalog {
  SourceCatalog(this.repository, this.source);
  final AppRepository repository;
  final SourceSite source;
  CategoryTree categoryTree = CategoryTree(const []);
  List<CatalogCategory> _localCategories = const [];
  bool _localCategoriesDirty = true;
  List<RankingBoard> _boards = const [];
  final _library = <String, Drama>{};
  final _tagCategories = <String, CatalogCategory?>{};
  bool tagSearchLimited = false;

  final _filters = <String, List<CatalogFilter>>{};

  static const recommendGenre = 'find_drama';
  static const topicPrefix = 'tag:';

  bool get recommends => source.recommends;

  List<RankingBoard> get boards => _boards;

  List<CatalogCategory> get categories => [
    CatalogCategory.all,
    ...categoryTree.categories,
    ...localCategories,
  ];

  List<CatalogCategory> get localCategories {
    if (categoryTree.categories.isNotEmpty) return const [];
    if (_localCategoriesDirty) {
      final names = <String>[];
      for (final drama in _library.values) {
        final name = categoryName(drama.category);
        if (name == '未分类' || _looksLikeMetadata(name)) continue;
        if (names.contains(name)) continue;
        names.add(name);
        if (names.length >= 48) break;
      }
      names.sort();
      _localCategories = [
        for (final name in names)
          if (categoryTree.byId('local:$name') == null)
            CatalogCategory('local:$name', name, local: true),
      ];
      _localCategoriesDirty = false;
    }
    return _localCategories;
  }

  static final _metadataCategory = RegExp(
    r'UP主|up主|作者|时长|分钟|视频|用户',
    caseSensitive: false,
  );

  static bool _looksLikeMetadata(String name) =>
      _metadataCategory.hasMatch(name) || name.contains('：');

  Future<void> loadCategories({bool force = false}) async {
    try {
      remember((await repository.cached(source.id)).items);
    } catch (_) {}
    try {
      _boards = [
        for (final board in await repository.rankingBoards())
          if (board.source == source.id) board,
      ];
    } catch (_) {}
    final remote = await repository.categories(source.id, force: force);
    categoryTree = CategoryTree(remote);
    _localCategoriesDirty = true;
  }

  Future<RankingPage> ranking(
    RankingBoard board, {
    int page = 1,
    bool force = false,
  }) => repository.rankings(board, page: page, force: force);

  void remember(Iterable<Drama> items, {bool preserveCover = false}) {
    for (final drama in items) {
      if (drama.source != source.id) continue;
      final previous = _library[drama.id];
      final merged =
          previous?.merge(drama, preserveCover: preserveCover) ?? drama;
      _library[drama.id] = merged;
      if (previous?.category != merged.category) _localCategoriesDirty = true;
    }
  }

  Future<CatalogPage> cached(CatalogCategory category) async => _within(
    category,
    await repository.cached(source.id, category: _request(category)),
  );

  Future<CatalogPage> fetch(
    CatalogCategory category, {
    int page = 1,
    String lane = '',
    bool force = false,

    Map<String, String> extend = const {},
  }) async {
    final result = await repository.catalog(
      source.id,
      category: _request(category),
      page: page,
      lane: lane,
      force: force,
    );
    return _within(category, result);
  }

  Future<CatalogPage> numberedPage(
    CatalogCategory category, {
    required int page,
    Map<String, String> extend = const {},
    bool force = false,
    String? readScope,
  }) async {
    if (category.local) throw AppFailure('此分类不支持跳页');
    return repository.catalogNumberedPage(
      source.id,
      category: category.id,
      page: page,
      extend: extend,
      force: force,
      readScope: readScope,
    );
  }

  /// 该分类的二级筛选项（只有 TVBox 订阅源会给）。
  Future<List<CatalogFilter>> filters(CatalogCategory category) async {
    final id = _request(category);
    if (id.isEmpty) return const [];
    if (_filters.containsKey(id)) return _filters[id]!;
    List<CatalogFilter> list = const [];
    try {
      list = (await repository.categoryFilters(source.id))[id] ?? const [];
    } catch (_) {}
    _filters[id] = list;
    return list;
  }

  Future<CatalogPage> recommendations({
    bool more = false,
    bool force = false,
  }) => repository.recommendations(
    source.id,
    recommendGenre,
    more: more,
    force: force,
  );

  Future<CatalogPage> search(
    String query, {
    int page = 1,
    String category = '',
  }) async {
    final result = await repository.catalog(
      source.id,
      query: query,
      category: category,
      page: page,
    );
    return CatalogPage(
      result.items,
      hasMore: source.pagedSearch && result.hasMore,
      warning: result.warning,
      page: result.page,
      fresh: result.fresh,
    );
  }

  Future<CatalogPage> searchTag(
    String tag, {
    Drama? seed,
    int page = 1,
    bool Function()? isCurrent,
  }) async {
    final query = tag.trim();
    final key = normalizedTagText(query);
    bool stale() => isCurrent?.call() == false;
    if (key.isEmpty || stale()) return CatalogPage(const [], page: page);
    if (page == 1 || !_tagCategories.containsKey(key)) {
      CatalogCategory? topic;
      try {
        final options = await repository.categories(source.id);
        topic = options
            .where(
              (option) =>
                  !option.local &&
                  option.id.startsWith(topicPrefix) &&
                  normalizedTagText(option.name) == key,
            )
            .firstOrNull;
      } catch (_) {}
      if (stale()) return CatalogPage(const [], page: page);
      _tagCategories[key] = topic;
    }
    final topic = _tagCategories[key];
    tagSearchLimited = topic == null;
    final detail =
        seed != null && seed.source == source.id && _matchesTagKey(seed, key)
        ? seed
        : null;
    List<Drama> matching() => [
      ?detail,
      for (final drama in _library.values)
        if (drama.id != detail?.id && _matchesTagKey(drama, key)) drama,
    ];
    try {
      if (topic != null) {
        final result = await fetch(topic, page: page);
        if (stale()) return CatalogPage(const [], page: page);
        if (detail == null || (page != 1 && !result.cumulative)) return result;
        return CatalogPage(
          [
            detail,
            for (final drama in result.items)
              if (drama.id != detail.id) drama,
          ],
          cumulative: result.cumulative,
          hasMore: result.hasMore,
          warning: result.warning,
          page: result.page,
          fresh: result.fresh,
          pagination: result.pagination,
        );
      }
      if (page == 1) await _rememberCached();
      if (stale()) return CatalogPage(const [], page: page);
      final result = await search(query, page: page);
      if (stale()) return CatalogPage(const [], page: page);
      remember(result.items);
      return CatalogPage(
        matching(),
        cumulative: true,
        hasMore: result.hasMore,
        warning: result.warning,
        page: result.page,
        fresh: result.fresh,
      );
    } catch (_) {
      if (stale() || topic != null && page > 1) rethrow;
      if (topic != null) await _rememberCached();
      if (stale()) return CatalogPage(const [], page: page);
      final items = matching();
      if (items.isEmpty) rethrow;
      return CatalogPage(
        items,
        cumulative: true,
        warning: tr('标签检索暂不可用，已显示本地同标签剧集'),
        page: page,
      );
    }
  }

  Future<void> _rememberCached() async {
    try {
      remember((await repository.cachedForTagSearch(source.id)).items);
    } catch (_) {}
  }

  String _request(CatalogCategory category) =>
      category.local ? '' : category.id;

  CatalogPage _within(CatalogCategory category, CatalogPage page) {
    remember(page.items);
    if (!category.local) return page;
    return CatalogPage(
      [
        for (final drama in _library.values)
          if (categoryName(drama.category) == category.name) drama,
      ],
      hasMore: page.hasMore,
      warning: page.warning,
      page: page.page,
      fresh: page.fresh,
    );
  }
}
