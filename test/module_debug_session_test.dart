import 'dart:async';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/module_debug_session.dart';
import 'package:duanju_app/source_modules.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

const _module = SourceModule(
  id: 'fixture',
  name: 'Test',
  version: '1.2.3',
  token: 'private-value',
);

class _Repository extends FakeRepository {
  final commands = <String>[];
  final released = <String>[];
  final resolved = <(int, int)>[];
  final forced = <bool>[];
  List<List<String>> pages = [
    ['a', 'b'],
    ['b', 'c'],
  ];
  Completer<PlaybackPlan>? pending;
  Completer<Map<String, dynamic>>? pendingRead;
  Completer<List<CatalogCategory>>? pendingCategories;
  bool failResolve = false;
  String? liveRoom;

  @override
  Future<Map<String, dynamic>> moduleDiagnostics(
    String source, {
    String command = '',
  }) async {
    if (command.isNotEmpty) commands.add(command);
    if (command.isEmpty && pendingRead != null) return pendingRead!.future;
    return {
      'saved': ['test'],
      'items': <dynamic>[],
    };
  }

  @override
  Future<List<CatalogCategory>> categories(
    String source, {
    bool force = false,
  }) async {
    forced.add(force);
    if (pendingCategories != null) return pendingCategories!.future;
    return categoryList;
  }

  @override
  CatalogPage pageFor(String source, String category, String query, int page) =>
      CatalogPage(
        [
          for (final id in pages[page - 1])
            Drama(id: id, source: source, title: 'private-title'),
        ],
        page: page,
        hasMore: page == 1,
      );

  @override
  Future<DramaDetail> detail(Drama drama) async {
    detailRequests++;
    if (detailFailure.isNotEmpty) throw AppFailure(detailFailure);
    return DramaDetail(drama, [
      for (var i = 1; i <= 30; i++) Episode({'id': '$i', 'vip': i == 1}, i),
    ]);
  }

  @override
  Future<PlaybackPlan> resolveOnline(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) async {
    resolved.add((episode.number, quality));
    if (failResolve) {
      throw AppFailure('private-error', status: 403, code: 'access_denied');
    }
    if (pending != null) return pending!.future;
    return PlaybackPlan(
      url: 'https://example.test/stream?secret=private-address',
      session: 'session-${resolved.length}',
      quality: quality,
    );
  }

  @override
  Future<void> release(String session) async => released.add(session);

  @override
  Future<List<LiveCategory>> liveCategories(String source) async => const [
    LiveCategory(
      id: 'parent',
      name: 'Parent',
      children: [LiveCategory(id: 'leaf', name: 'Leaf')],
    ),
  ];

  @override
  Future<List<LiveRoom>> liveRooms(String source, String category) async =>
      const [
        LiveRoom(id: 'offline', name: 'Offline', liveStatus: false),
        LiveRoom(id: 'online', name: 'Online', liveStatus: true),
      ];

  @override
  Future<LiveMedia> livePlayback(
    String source,
    String room, {
    String quality = '',
    bool recover = false,
  }) async {
    liveRoom = room;
    return const LiveMedia(url: 'https://example.test/live');
  }
}

void main() {
  late _Repository repo;
  late ModuleDebugSession session;
  setUp(() {
    repo = _Repository();
    session = ModuleDebugSession(repo, _module);
  });
  tearDown(() => session.dispose());

  test('分类、列表、详情、在线取流依次执行，保留分类，优先非会员分集', () async {
    await session.testCategories();
    session.selectCategory('short_play');
    await session.checkAll('');
    expect(repo.forced, [true, true]);
    expect(repo.catalogRequests, ['fixture|short_play||1!']);
    expect(repo.resolved, [(2, 0)]);
    expect(session.results.map((e) => e.step), [
      ModuleStep.categories,
      ModuleStep.catalog,
      ModuleStep.detail,
      ModuleStep.resolve,
    ]);
    expect(
      session.results.every((row) => row.outcome == ModuleOutcome.passed),
      isTrue,
    );
    expect(repo.commands, ['start', 'stop', 'start', 'stop']);
    expect(session.summary, isNot(contains('private')));
    await session.testEpisode(session.detail!.episodes.last, quality: 720);
    expect(repo.resolved.last, (30, 720));
    expect(repo.released, ['session-1']);
    session.selectCategory('');
    expect(repo.released, ['session-1', 'session-2']);
    expect(session.playback, isNull);
    expect(session.detail, isNull);
    expect(session.canRetry, isFalse);
  });

  test('搜索快捷检测遇到失败只重试未通过的步骤，摘要不含查询和原始错误', () async {
    repo.detailFailure = 'private-detail';
    await session.checkAll('  private-query  ');
    expect(repo.catalogRequests, ['fixture||private-query|1!']);
    expect(repo.forced, isEmpty);
    expect(session.canRetry, isTrue);
    expect(repo.resolved, isEmpty);
    repo.detailFailure = '';
    repo.failResolve = true;
    await session.retry();
    expect(session.results.last.httpStatus, 403);
    expect(session.summary, contains('HTTP 403'));
    expect(session.summary, isNot(contains('private')));
    repo.failResolve = false;
    await session.retry();
    expect(repo.detailRequests, 2);
    expect(repo.catalogRequests, hasLength(1));
    expect(session.canRetry, isFalse);
    expect(session.results, hasLength(3));
    expect(session.history, hasLength(5));
  });

  test('空列表停止后续测试，失败不会保留之前的取流地址', () async {
    await session.checkAll('');
    repo.pages = [[], []];
    await session.checkAll('');
    expect(session.results.last.step, ModuleStep.catalog);
    expect(session.canRetry, isTrue);
    expect(repo.detailRequests, 1);
    expect(session.playback, isNull);
    expect(repo.released, ['session-1']);
    await session.testSearch('  ');
    expect(repo.catalogRequests, hasLength(2));
  });

  test('分页按整页 ID 去重，识别顺序变化与部分重复', () async {
    await session.comparePages();
    expect(session.results.single.message, contains('跨页重复 1 条，新增 1 条'));
    repo.pages[1] = ['b', 'a'];
    await session.comparePages();
    expect(session.results.single.message, contains('新增 0 条'));
    expect(session.results.single.outcome, ModuleOutcome.warning);
    expect(repo.catalogRequests.last, 'fixture|||2!');
  });

  test('运行时不能重复触发，停止后不再请求后续步骤', () async {
    repo.pendingCategories = Completer();
    final work = session.checkAll('');
    await pumpEventQueue();
    await session.testCatalog();
    session.stopAfterStep();
    repo.pendingCategories!.complete(repo.categoryList);
    await work;
    expect(repo.catalogRequests, isEmpty);
    expect(repo.commands, ['start', 'stop']);
    expect(session.results, hasLength(1));
    expect(session.busy, isFalse);
  });

  test('退出时立即停止诊断，迟到的会话只释放一次', () async {
    final other = ModuleDebugSession(repo, _module);
    repo.pending = Completer();
    final work = other.checkAll('');
    await pumpEventQueue();
    expect(repo.resolved, hasLength(1));
    other.dispose();
    expect(repo.commands, ['start', 'stop']);
    repo.pending!.complete(
      const PlaybackPlan(url: 'https://example.test', session: 'late'),
    );
    await work;
    expect(repo.commands, ['start', 'stop']);
    expect(repo.released, ['late']);
    expect(other.playback, isNull);
  });

  test('无效地址释放，清空状态后迟到的诊断不能覆盖结果', () async {
    repo.pending = Completer()
      ..complete(const PlaybackPlan(url: '', session: 'empty'));
    await session.checkAll('');
    expect(repo.released, ['empty']);
    expect(session.canRetry, isTrue);
    repo.pendingRead = Completer();
    final read = session.refreshDiagnostics();
    await session.clearState();
    repo.pendingRead!.complete({
      'saved': ['old'],
    });
    await read;
    expect(session.diagnostics['saved'], ['test']);
    expect(session.hasResults, isFalse);
    expect(session.results, isEmpty);
  });

  test('运行日志识别 HTTP 错误和拦截，并按本次时间筛选', () async {
    await session.testCatalog();
    final start = session.started!;
    final failure = ModuleEvent({
      'time': start.toUtc().toIso8601String(),
      'level': 'info',
      'httpStatus': 429,
      'protocol': 'h2',
    });
    expect(session.inCurrentRun(failure), isTrue);
    expect(failure.failed, isTrue);
    expect(failure.detail, contains('HTTP 429'));
    expect(ModuleEvent({'blocked': true}).failed, isTrue);
    final old = start.subtract(const Duration(seconds: 1));
    expect(
      session.inCurrentRun(ModuleEvent({'time': old.toIso8601String()})),
      isFalse,
    );
  });

  test('直播检测走直播分区和房间接口，跳过未开播房间', () async {
    final live = ModuleDebugSession(repo, _module, live: true);
    addTearDown(live.dispose);
    await live.checkAll('');
    expect(live.categoryId, 'leaf');
    expect(repo.liveRoom, 'online');
    expect(live.playback?.url, 'https://example.test/live');
    expect(repo.catalogRequests, isEmpty);
    expect(repo.detailRequests, 0);
  });
}
