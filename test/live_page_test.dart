import 'dart:async';

import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/live/live_library.dart';
import 'package:duanju_app/ui/live/live_page.dart';
import 'package:duanju_app/ui/theme/operation_skin.dart';
import 'package:duanju_app/ui/shell/app_shell.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  testWidgets('live thumbnail scales without crowding channel actions', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final store = await openStore();
    const title = '一段比较长的直播频道名称，用来验证窄屏标题还有展示空间';
    await tester.runAsync(
      () => store.updateLiveLibrary(
        (_) => {
          'imports': [
            const LiveChannel(
              importedLiveSource,
              '导入频道',
              LiveRoom(
                id: 'one',
                name: title,
                cover: 'https://example.test/live-cover.jpg',
              ),
              url: 'https://example.test/live.m3u8',
              guideId: 'one',
            ).toJson(),
          ],
        },
      ),
    );
    await tester.pumpWidget(
      AppScope(
        repository: FakeRepository(),
        formFactor: FormFactor.phone,
        child: MaterialApp(
          theme: ThemeData(
            extensions: const [OperationSkin(skin: InterfaceSkin.classic)],
          ),
          home: LivePage(store: store),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final thumbnail = find.byType(ClipRRect);
    expect(thumbnail, findsOneWidget);
    final small = tester.getSize(thumbnail);
    expect(small.width, greaterThan(80));
    expect(small.aspectRatio, closeTo(16 / 9, .001));
    expect(tester.getSize(find.text(title)).width, greaterThan(90));
    expect(find.byTooltip('长按收藏频道'), findsOneWidget);

    await tester.tap(find.byTooltip('管理频道'));
    await tester.pumpAndSettle();
    expect(find.text('节目单'), findsOneWidget);
    expect(find.text('从导入频道移除'), findsOneWidget);
    await tester.tapAt(const Offset(10, 100));
    await tester.pumpAndSettle();

    await tester.binding.setSurfaceSize(const Size(420, 700));
    await tester.pumpAndSettle();
    expect(tester.getSize(thumbnail).width, greaterThan(small.width + 20));
    expect(tester.takeException(), isNull);
  });

  group('remote live directory', () {
    const alpha = SourceSite('live-a', '站源甲', '', live: true);
    const beta = SourceSite('live-b', '站源乙', '', live: true);

    setUp(() {
      final previous = SourceSite.allValues;
      addTearDown(() => SourceSite.install(previous));
      SourceSite.install([alpha, beta]);
    });

    testWidgets('parent routes and source choices survive navigation', (
      tester,
    ) async {
      final store = await openStore();
      final repository = _LiveRepository();
      Widget page() => AppScope(
        repository: repository,
        formFactor: FormFactor.phone,
        child: MaterialApp(home: LivePage(store: store)),
      );
      Future<void> tap(Finder finder) async {
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await tester.pumpWidget(page());
      await tester.pumpAndSettle();
      expect(repository.requests.single.category, 'parent');
      await tap(find.byTooltip('选择直播分类'));
      await tap(find.text('赛事').last);
      expect(find.byTooltip('返回上一级'), findsOneWidget);
      expect(repository.requests, hasLength(1));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byTooltip('返回上一级'), findsNothing);
      expect(find.text('闲聊'), findsOneWidget);
      await tap(find.text('赛事').last);
      await tap(find.text('足球'));
      expect(repository.requests.last.category, 'football');
      await tap(find.byTooltip('选择直播站源'));
      await tap(find.text(beta.name));
      await tap(find.byTooltip('选择直播站源'));
      await tap(find.text(alpha.name));
      expect(repository.requests.last.category, 'football');
      await tap(find.byTooltip('选择直播分类'));
      expect(find.byTooltip('返回上一级'), findsOneWidget);
      await tap(find.text('全部赛事'));
      expect(repository.requests.last.category, 'parent');
      await tap(find.byTooltip('选择直播站源'));
      await tap(find.text(beta.name));
      await tester.runAsync(() async {
        final reopened = await restartStore(store);
        expect(reopened.liveLibrary['lastSource'], beta.id);
      });
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(page());
      await tester.pumpAndSettle();
      expect(repository.requests.last.source, beta.id);
    });

    testWidgets(
      'desktop live toolbar selects nested categories and refreshes',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1080, 720);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final store = await openStore();
        final repository = _LiveRepository();
        await tester.pumpWidget(
          AppScope(
            repository: repository,
            formFactor: FormFactor.window,
            child: MaterialApp(home: AppShell(store: store)),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> tap(Finder finder) async {
          await tester.tap(finder);
          await tester.pumpAndSettle();
        }

        await tap(find.text('我的').last);
        await tap(find.byTooltip('直播'));
        final sidebar = find.byKey(const ValueKey('side-bar'));
        final category = find.byTooltip('选择直播分类');
        final refresh = find.byTooltip('刷新直播频道');
        expect(sidebar, findsOneWidget);
        final expandedSidebar = tester.getSize(sidebar).width;
        expect(
          find.descendant(of: refresh, matching: find.text('刷新')),
          findsOneWidget,
        );
        expect(
          tester.getCenter(find.widgetWithText(ChoiceChip, '频道')).dy,
          closeTo(tester.getCenter(refresh).dy, 1),
        );
        expect(
          tester.getTopLeft(category).dx,
          greaterThan(tester.getTopRight(sidebar).dx),
        );
        await tap(category);
        expect(find.text('全部赛事'), findsOneWidget);
        await tap(find.text('篮球'));
        expect(repository.requests.single.category, 'parent');
        await tap(find.text('NBA'));
        expect(repository.requests.last.category, 'nba');
        expect(find.text('赛事 / 篮球 / NBA'), findsOneWidget);

        tester.view.physicalSize = const Size(640, 720);
        await tester.pumpAndSettle();
        expect(tester.getSize(sidebar).width, lessThan(expandedSidebar));
        expect(
          tester.getTopLeft(category).dx,
          greaterThan(tester.getTopRight(sidebar).dx),
        );
        await tap(category);
        final selected = find.widgetWithText(ListTile, 'NBA');
        expect(tester.widget<ListTile>(selected).selected, isTrue);
        expect(
          tester.getTopLeft(selected).dx,
          greaterThan(tester.getTopRight(sidebar).dx),
        );
        await tap(selected);
        expect(repository.requests, hasLength(2));

        final updated = Completer<LiveDirectoryPage>();
        repository.onRequest = (_) => updated.future;
        await tester.tap(refresh);
        await tester.pump();
        expect(repository.requests, hasLength(3));
        expect(repository.requests.last, (
          source: alpha.id,
          category: 'nba',
          query: '',
          page: 1,
          cursor: '',
        ));
        expect(
          tester
              .widget<TextButton>(
                find.descendant(
                  of: refresh,
                  matching: find.byWidgetPredicate(
                    (widget) => widget is TextButton,
                  ),
                ),
              )
              .onPressed,
          isNull,
        );
        expect(find.text('频道 ${alpha.id}'), findsOneWidget);
        updated.complete(_rooms('刷新后的频道'));
        await tester.pumpAndSettle();
        expect(find.text('刷新后的频道'), findsOneWidget);
        repository.onRequest = null;
        await tap(category);
        await tap(find.byTooltip('返回上一级'));
        await tap(find.text('全部赛事'));
        expect(repository.requests.last.category, 'parent');
        await tap(find.widgetWithText(ChoiceChip, '收藏'));
        expect(refresh, findsNothing);
        expect(category, findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets('category results do not restart an in-progress search', (
      tester,
    ) async {
      final categories = Completer<List<LiveCategory>>();
      final repository = _LiveRepository()..categoryResult = categories.future;
      final store = await openStore();
      await tester.pumpWidget(
        AppScope(
          repository: repository,
          child: MaterialApp(home: LivePage(store: store)),
        ),
      );
      await tester.tap(find.byTooltip('搜索直播'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), '主播');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      expect(repository.requests.single.query, '主播');
      expect(repository.requests.single.category, isEmpty);

      categories.complete(_LiveRepository.categoryFixture);
      await tester.pumpAndSettle();
      expect(repository.requests, hasLength(1));
      await tester.tap(find.byTooltip('关闭频道搜索'));
      await tester.pumpAndSettle();
      expect(repository.requests.last.category, 'parent');
      expect(repository.requests.last.query, isEmpty);
    });

    testWidgets(
      'refresh leaves existing rooms visible and discards old pages',
      (tester) async {
        final oldPage = Completer<LiveDirectoryPage>();
        final refreshed = Completer<LiveDirectoryPage>();
        var firstPageCount = 0;
        final repository = _LiveRepository()
          ..onRequest = (request) async {
            if (request.page == 2) {
              return request.cursor == 'old' ? oldPage.future : _rooms('新分页');
            }
            if (firstPageCount++ == 0) return _rooms('原列表', cursor: 'old');
            return refreshed.future;
          };
        final store = await openStore();
        await tester.pumpWidget(
          AppScope(
            repository: repository,
            formFactor: FormFactor.phone,
            child: MaterialApp(home: LivePage(store: store)),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('刷新'), findsNothing);
        expect(find.byType(RefreshIndicator), findsOneWidget);
        await tester.tap(find.text('加载更多'));
        await tester.pump();
        await tester.tap(find.byTooltip('刷新直播频道'));
        await tester.pump();
        expect(find.text('原列表'), findsOneWidget);
        expect(repository.requests.last.page, 1);
        expect(repository.requests.last.cursor, isEmpty);

        refreshed.complete(_rooms('新列表', cursor: 'new'));
        await tester.pumpAndSettle();
        oldPage.complete(_rooms('过期结果'));
        await tester.pumpAndSettle();
        expect(find.text('过期结果'), findsNothing);
        expect(find.text('新列表'), findsOneWidget);
        await tester.tap(find.text('加载更多'));
        await tester.pumpAndSettle();
        expect(repository.requests.last.cursor, 'new');
        expect(find.text('新分页'), findsOneWidget);
      },
    );
  });
}

typedef _LiveRequest = ({
  String source,
  String category,
  String query,
  int page,
  String cursor,
});

class _LiveRepository extends FakeRepository {
  static const categoryFixture = [
    LiveCategory(
      id: 'parent',
      name: '赛事',
      children: [
        LiveCategory(id: 'football', name: '足球'),
        LiveCategory(
          id: 'basketball',
          name: '篮球',
          children: [LiveCategory(id: 'nba', name: 'NBA')],
        ),
      ],
    ),
    LiveCategory(id: 'chat', name: '闲聊'),
  ];

  Future<List<LiveCategory>>? categoryResult;
  Future<LiveDirectoryPage> Function(_LiveRequest)? onRequest;
  final requests = <_LiveRequest>[];

  @override
  Future<List<LiveCategory>> liveCategories(String source) async {
    if (categoryResult case final result?) return result;
    return categoryFixture;
  }

  @override
  Future<LiveDirectoryPage> liveDirectory(
    String source, {
    String category = '',
    String query = '',
    String mode = '',
    int page = 1,
    String cursor = '',
  }) async {
    if (mode.isNotEmpty) return const LiveDirectoryPage(supported: false);
    final request = (
      source: source,
      category: category,
      query: query,
      page: page,
      cursor: cursor,
    );
    requests.add(request);
    if (onRequest case final handle?) return handle(request);
    return _rooms('频道 $source');
  }
}

LiveDirectoryPage _rooms(String name, {String cursor = ''}) =>
    LiveDirectoryPage(
      rooms: [LiveRoom(id: name, name: name)],
      hasMore: cursor.isNotEmpty,
      nextCursor: cursor,
    );
