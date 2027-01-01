import 'dart:async';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/live/live_library.dart';
import 'package:duanju_app/ui/live/search/live_search.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fakes.dart';

void main() {
  test(
    'empty query does not call sources and local matching keeps source ids',
    () async {
      final repository = _SearchRepository();
      final controller = _controller(
        repository,
        sources: const [
          LiveSearchSource(id: 'alpha', name: '站源甲'),
          LiveSearchSource(id: 'blocked', name: '站源乙'),
        ],
        allowed: {'alpha': true, 'blocked': false},
        locals: [
          _channel('local-news', '本地新闻', liveStatus: true),
          _channel('local-news-2', '本地新闻', liveStatus: false),
        ],
      );

      await controller.searchNow();
      expect(repository.calls, isEmpty);

      repository.pages['alpha'] = const LiveDirectoryPage(
        rooms: [
          LiveRoom(id: 'same', name: '远端新闻', liveStatus: true),
          LiveRoom(id: 'off', name: '远端新闻回放', liveStatus: false),
        ],
      );
      controller.setLiveOnly(true);
      controller.setQuery('新闻');
      await controller.searchNow();

      expect(repository.calls.map((call) => call.source), ['alpha']);
      expect(controller.state.localResults, hasLength(1));
      expect(controller.state.sources['alpha']!.results, hasLength(1));
      expect(controller.state.results.map((item) => item.channel.source), [
        importedLiveSource,
        'alpha',
      ]);
      expect(controller.state.results.map((item) => item.key), [
        'local:iptv:local-news',
        'alpha:same',
      ]);
      final selection = controller.select(controller.state.results.last);
      expect(selection!.channel.source, 'alpha');
      expect(selection.sourceName, '站源甲');
      expect(selection.switchableChannels, hasLength(2));
    },
  );

  test(
    'aggregate search is bounded and keeps partial source failures',
    () async {
      final repository = _SearchRepository()
        ..delay = const Duration(milliseconds: 3)
        ..failureSources.add('charlie');
      final sources = [
        for (final id in ['alpha', 'bravo', 'charlie', 'delta'])
          LiveSearchSource(id: id, name: id),
      ];
      final controller = _controller(
        repository,
        sources: sources,
        maxConcurrent: 2,
        allowed: {for (final source in sources) source.id: true},
      );
      var sawPartialState = false;
      controller.addListener(() {
        if (controller.state.loading &&
            controller.state.sources.values.any(
              (source) =>
                  source.status == LiveSearchSourceStatus.ready ||
                  source.status == LiveSearchSourceStatus.failed,
            )) {
          sawPartialState = true;
        }
      });

      controller.setQuery('节目');
      await controller.searchNow();

      expect(repository.maxActive, lessThanOrEqualTo(2));
      expect(sawPartialState, isTrue);
      expect(
        controller.state.sources['charlie']!.status,
        LiveSearchSourceStatus.failed,
      );
      expect(controller.state.sources['charlie']!.error, '隐藏的测试错误');
      expect(
        controller.state.sources.values
            .where((source) => source.source.id != 'charlie')
            .every((source) => source.results.isNotEmpty),
        isTrue,
      );
    },
  );

  test('new query and cancellation discard an older response', () async {
    final repository = _SearchRepository();
    final old = Completer<LiveDirectoryPage>();
    repository.queryResults['旧词'] = old.future;
    repository.queryResults['新词'] = Future.value(
      const LiveDirectoryPage(
        rooms: [LiveRoom(id: 'new', name: '新词结果')],
      ),
    );
    final controller = _controller(
      repository,
      sources: const [LiveSearchSource(id: 'alpha', name: '站源甲')],
      allowed: {'alpha': true},
    );

    controller.setQuery('旧词');
    final oldSearch = controller.searchNow();
    await Future<void>.delayed(Duration.zero);
    controller.setQuery('新词');
    await controller.searchNow();
    old.complete(
      const LiveDirectoryPage(
        rooms: [LiveRoom(id: 'old', name: '旧词结果')],
      ),
    );
    await oldSearch;

    expect(controller.state.results.map((item) => item.room.name), ['新词结果']);
  });

  test(
    'each source owns its cursor and repeated pages stop pagination',
    () async {
      final repository = _SearchRepository();
      repository.pagesByRequest['alpha|1|'] = const LiveDirectoryPage(
        rooms: [LiveRoom(id: 'a', name: '甲')],
        hasMore: true,
        nextCursor: 'a-next',
      );
      repository.pagesByRequest['bravo|1|'] = const LiveDirectoryPage(
        rooms: [LiveRoom(id: 'b', name: '乙')],
        hasMore: true,
        nextCursor: 'b-next',
      );
      repository.pagesByRequest['alpha|2|a-next'] = const LiveDirectoryPage(
        rooms: [LiveRoom(id: 'a', name: '甲')],
        hasMore: true,
        nextCursor: 'a-next',
      );
      repository.pagesByRequest['bravo|2|b-next'] = const LiveDirectoryPage(
        rooms: [LiveRoom(id: 'b2', name: '乙二')],
      );
      final controller = _controller(
        repository,
        sources: const [
          LiveSearchSource(id: 'alpha', name: '甲站'),
          LiveSearchSource(id: 'bravo', name: '乙站'),
        ],
        allowed: {'alpha': true, 'bravo': true},
      );

      controller.setQuery('节目');
      await controller.searchNow();
      await controller.loadMore('alpha');

      expect(repository.calls.last, (
        source: 'alpha',
        query: '节目',
        page: 2,
        cursor: 'a-next',
      ));
      expect(controller.state.sources['alpha']!.hasMore, isFalse);
      expect(controller.state.sources['bravo']!.hasMore, isTrue);

      await controller.loadMore('bravo');
      expect(controller.state.sources['bravo']!.results, hasLength(2));
      expect(controller.state.sources['bravo']!.hasMore, isFalse);
    },
  );

  test(
    'profile and permission changes reject an in-flight result and selection',
    () async {
      final repository = _SearchRepository();
      final pending = Completer<LiveDirectoryPage>();
      repository.queryResults['节目'] = pending.future;
      var epoch = 1;
      final allowed = {'alpha': true};
      final controller = LiveSearchController(
        repository: repository,
        sources: () => const [LiveSearchSource(id: 'alpha', name: '站源甲')],
        localChannels: () => const [],
        allowsSource: (source) => allowed[source] == true,
        profileEpoch: () => epoch,
        canSearch: () => true,
      );

      controller.setQuery('节目');
      final search = controller.searchNow();
      await Future<void>.delayed(Duration.zero);
      epoch = 2;
      allowed['alpha'] = false;
      pending.complete(
        const LiveDirectoryPage(
          rooms: [LiveRoom(id: 'late', name: '过期结果')],
        ),
      );
      await search;

      expect(controller.state.results, isEmpty);
      expect(controller.state.error, '当前用户已变更，请重试');
      expect(
        controller.select(
          const LiveSearchResult(
            channel: LiveChannel(
              'alpha',
              '站源甲',
              LiveRoom(id: 'late', name: '过期结果'),
            ),
            sourceName: '站源甲',
          ),
        ),
        isNull,
      );
    },
  );

  test(
    'cancel drops a pending response without leaving source results',
    () async {
      final repository = _SearchRepository();
      final pending = Completer<LiveDirectoryPage>();
      repository.queryResults['节目'] = pending.future;
      final controller = _controller(
        repository,
        sources: const [LiveSearchSource(id: 'alpha', name: '站源甲')],
        allowed: {'alpha': true},
      );

      controller.setQuery('节目');
      final search = controller.searchNow();
      await Future<void>.delayed(Duration.zero);
      controller.cancel();
      pending.complete(
        const LiveDirectoryPage(
          rooms: [LiveRoom(id: 'cancelled', name: '取消后的结果')],
        ),
      );
      await search;

      expect(controller.state.results, isEmpty);
      expect(controller.state.sources, isEmpty);
    },
  );
}

LiveSearchController _controller(
  _SearchRepository repository, {
  required Iterable<LiveSearchSource> sources,
  required Map<String, bool> allowed,
  Iterable<LiveChannel> locals = const [],
  int maxConcurrent = 3,
}) {
  var epoch = 1;
  return LiveSearchController(
    repository: repository,
    sources: () => sources,
    localChannels: () => locals,
    allowsSource: (source) => allowed[source] == true,
    profileEpoch: () => epoch,
    canSearch: () => true,
    maxConcurrent: maxConcurrent,
    debounce: Duration.zero,
  );
}

LiveChannel _channel(String id, String name, {bool? liveStatus}) => LiveChannel(
  importedLiveSource,
  '导入频道',
  LiveRoom(id: id, name: name, liveStatus: liveStatus),
);

class _SearchRepository extends FakeRepository {
  final calls = <({String source, String query, int page, String cursor})>[];
  final pages = <String, LiveDirectoryPage>{};
  final pagesByRequest = <String, LiveDirectoryPage>{};
  final queryResults = <String, Future<LiveDirectoryPage>>{};
  final failureSources = <String>{};
  Duration delay = Duration.zero;
  int active = 0;
  int maxActive = 0;

  @override
  Future<LiveDirectoryPage> liveDirectory(
    String source, {
    String category = '',
    String query = '',
    String mode = '',
    int page = 1,
    String cursor = '',
  }) async {
    calls.add((source: source, query: query, page: page, cursor: cursor));
    active++;
    if (active > maxActive) maxActive = active;
    try {
      if (failureSources.contains(source)) throw AppFailure('隐藏的测试错误');
      if (queryResults[query] case final result?) return await result;
      if (delay > Duration.zero) await Future<void>.delayed(delay);
      return pagesByRequest['$source|$page|$cursor'] ??
          pages[source] ??
          LiveDirectoryPage(
            rooms: [LiveRoom(id: '$source-room', name: '$source 结果')],
          );
    } finally {
      active--;
    }
  }
}
