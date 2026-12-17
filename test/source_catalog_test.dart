import 'package:duanju_app/category_tree.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/source_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _TopicRepository extends FakeRepository {
  _TopicRepository() {
    categoryList = const [CatalogCategory.all];
  }

  @override
  CatalogPage pageFor(String source, String category, String query, int page) =>
      CatalogPage(
        [drama('p$page', source: source, category: '都市')],
        hasMore: true,
        page: page,
      );
}

void main() {
  test('categories normalize remote names and add cached topics', () async {
    final repository = FakeRepository()
      ..categoryList = const [
        CatalogCategory.all,
        CatalogCategory('short_play', '真人剧'),
        CatalogCategory('comic', 'AI成人漫剧'),
        CatalogCategory('comic_again', 'AI漫剧'),
      ]
      ..cachedPages['hongguo|'] = CatalogPage([
        drama('1', category: '都市'),
        drama('2', category: '成长'),
        drama('3', category: 'AI 漫剧'),
        drama('4', source: 'huangdou', category: '甜宠'),
      ]);
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    await catalog.loadCategories();
    expect(
      [for (final category in catalog.categories) category.id],
      ['', 'short_play', 'comic'],
    );
    expect(catalog.categories[2].name, 'AI 漫剧');
  });

  test('server topics replace the cached topics', () async {
    final repository = FakeRepository()
      ..categoryList = const [
        CatalogCategory.all,
        CatalogCategory('short_play', '真人剧'),
        CatalogCategory('tag:cate_96', '甜宠'),
        CatalogCategory('tag:cate_1', '都市'),
      ]
      ..cachedPages['hongguo|'] = CatalogPage([
        drama('1', category: '都市'),
        drama('2', category: '成长'),
      ]);
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    await catalog.loadCategories();
    expect(
      [for (final category in catalog.categories) category.id],
      ['', 'short_play', 'tag:cate_96', 'tag:cate_1'],
    );
  });

  test('a cached topic lists every remembered drama in it', () async {
    final repository = _TopicRepository()
      ..cachedPages['hongguo|'] = CatalogPage([
        drama('1', category: '都市'),
        drama('2', category: '成长'),
      ]);
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    await catalog.loadCategories();
    final topic = catalog.categories.last;
    expect(topic.local, isTrue);

    final page = await catalog.fetch(topic);
    expect(repository.catalogRequests, ['hongguo|||1']);
    expect(
      [for (final item in page.items) item.id],
      ['hongguo:1', 'hongguo:p1'],
    );
    expect(page.hasMore, isTrue);
  });

  test('categories keep same-named entries from different parents', () async {
    final repository = FakeRepository()
      ..categoryList = const [
        CatalogCategory.all,
        CatalogCategory('1', '电影', group: '影视'),
        CatalogCategory('2', '电视剧', group: '影视'),
        CatalogCategory('c1-cl01', '惊悚', group: '影视', parent: '1'),
        CatalogCategory('c2-cl01', '惊悚', group: '影视', parent: '2'),
      ];
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    await catalog.loadCategories();
    expect(
      [for (final category in catalog.categories) category.id],
      ['', '1', '2', 'c1-cl01', 'c2-cl01'],
    );
    expect(catalog.categoryTree.hasBranches, isTrue);
    expect(
      [for (final category in catalog.categoryTree.roots) category.id],
      ['1', '2'],
    );
    expect(
      [
        for (final category in catalog.categoryTree.childrenOf('1'))
          category.id,
      ],
      ['c1-cl01'],
    );
  });

  test('a flat source is not treated as hierarchical', () async {
    final repository = FakeRepository()
      ..categoryList = const [
        CatalogCategory.all,
        CatalogCategory('movie', '热门', group: '电影', parent: 'old-group'),
        CatalogCategory('tv', '热门', group: '电视剧'),
      ];
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    await catalog.loadCategories();
    expect(catalog.categoryTree.hasBranches, isFalse);
    expect(
      [for (final category in catalog.categoryTree.roots) category.id],
      ['movie', 'tv'],
    );
  });

  test('legacy groups preserve distinct IDs that have the same label', () {
    final tree = CategoryTree(const [
      CatalogCategory('first', '同名', group: 'A'),
      CatalogCategory('second', '同名', group: 'A'),
      CatalogCategory('first', '重复 ID', group: 'B'),
    ]);
    expect(tree.hasBranches, isFalse);
    expect(tree.roots.map((item) => item.id), ['first', 'second']);
    expect(tree.byId('first')?.group, 'A');
  });

  test('tree keeps same-name parents and repairs invalid branches', () {
    final tree = CategoryTree(const [
      CatalogCategory('a', '热门'),
      CatalogCategory('b', '热门'),
      CatalogCategory('child', '子类', parent: 'b'),
      CatalogCategory('cycle-a', 'A', parent: 'cycle-b'),
      CatalogCategory('cycle-b', 'B', parent: 'cycle-a'),
      CatalogCategory('descendant', 'C', parent: 'cycle-b'),
      CatalogCategory('self', '自引用', parent: 'self'),
      CatalogCategory('missing', '缺父级', parent: 'gone'),
    ]);
    expect(tree.roots.map((item) => item.id), [
      'a',
      'b',
      'cycle-a',
      'cycle-b',
      'self',
      'missing',
    ]);
    expect(tree.pathTo('child').map((item) => item.id), ['b', 'child']);
    expect(tree.rootIdOf('descendant'), 'cycle-b');
    expect(tree.categories, hasLength(8));
  });

  test('leaf descendants collect selectable leaves at every depth', () {
    final tree = CategoryTree(const [
      CatalogCategory('root', '全部影片'),
      CatalogCategory('movie', '电影', parent: 'root'),
      CatalogCategory('romance', '爱情', parent: 'movie'),
      CatalogCategory('action', '动作', parent: 'movie'),
      CatalogCategory('tv', '电视剧', parent: 'root'),
      CatalogCategory('costume', '古装', parent: 'tv'),
      CatalogCategory('anime', '动漫'),
      CatalogCategory('detective', '悬疑'),
    ]);
    expect(tree.leafDescendantsOf(null).map((item) => item.id), [
      'romance',
      'action',
      'costume',
    ]);
    expect(tree.leafDescendantsOf('root').map((item) => item.id), [
      'romance',
      'action',
      'costume',
    ]);
    expect(tree.leafDescendantsOf('movie').map((item) => item.id), [
      'romance',
      'action',
    ]);
    expect(tree.leafDescendantsOf('anime'), isEmpty);
  });

  test('large category trees keep deep entries and parents declared last', () {
    final tree = CategoryTree([
      for (var i = 0; i < 550; i++)
        CatalogCategory('id-$i', '分类 $i', parent: 'id-${i + 1}'),
      const CatalogCategory('id-550', '顶层'),
    ]);
    expect(tree.categories, hasLength(551));
    expect(tree.roots.single.id, 'id-550');
    expect(tree.rootIdOf('id-0'), 'id-550');
    expect(tree.pathTo('id-0'), hasLength(551));
  });

  test('search pages only where the source searches by page', () async {
    final repository = _TopicRepository();
    final huangdou = await SourceCatalog(
      repository,
      const SourceSite('huangdou', '黄豆', '精选短剧'),
    ).search('剧名');
    final hongguo = await SourceCatalog(
      repository,
      SourceSite.byId('hongguo'),
    ).search('剧名', page: 2);
    expect(huangdou.hasMore, isFalse);
    expect(hongguo.hasMore, isTrue);
    expect(repository.catalogRequests, ['huangdou||剧名|1', 'hongguo||剧名|2']);
  });

  test('search forwards selected search category and parses source metadata', () async {
    final site = SourceSite.fromJson({
      'id': 'hongguo',
      'name': '红果',
      'description': '短剧',
      'available': true,
      'search': true,
      'searchCategories': [
        {'id': 'short_play', 'name': '短剧'},
        {'id': 'listen', 'name': '听书'},
        {'id': 'novel', 'name': '小说'},
        {'id': '', 'name': '忽略'},
      ],
    });
    expect(
      [for (final item in site.searchCategories) '${item.id}:${item.name}'],
      ['short_play:短剧', 'listen:听书', 'novel:小说'],
    );
    final repository = _TopicRepository();
    await SourceCatalog(
      repository,
      site,
    ).search('斗破', page: 2, category: 'novel');
    expect(repository.catalogRequests, ['hongguo|novel|斗破|2']);
  });
}
