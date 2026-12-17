import 'category_tree.dart';
import 'core_bridge.dart';
import 'models.dart';
import 'ranking_models.dart';

class SourceCatalog {
  SourceCatalog(this.repository, this.source);
  final AppRepository repository;
  final SourceSite source;
  CategoryTree categoryTree = CategoryTree(const []);
  List<CatalogCategory> _localCategories = const [];
  bool _localCategoriesDirty = true;
  List<RankingBoard> _boards = const [];
  final _library = <String, Drama>{};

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
