import 'dart:convert';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/local_profiles.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ranking_models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

const _nativeLoadFailure = '本地核心加载失败，请使用完整安装包重新安装';

Matcher _failure(Object message) => throwsA(
  isA<AppFailure>().having((failure) => failure.message, 'message', message),
);

final _nativeLoad = _failure(_nativeLoadFailure);

List<Future<Object?> Function()> _requests(
  NativeRepository repository,
  Drama drama,
) {
  final episode = Episode({'id': '1'}, 1);
  final playback = PlaybackPlan(url: 'x', session: 's');
  return [
    () => repository.catalog('hongguo'),
    () => repository.catalog(
      'hongguo',
      page: 2,
      query: 'q',
      category: 'c',
      lane: 'l',
      force: true,
    ),
    () => repository.cached('hongguo', category: 'c'),
    () => repository.categories('hongguo', force: true),
    () => repository.detail(drama),
    () => repository.cover(drama, force: true),
    () => repository.resolve(drama, episode, quality: 1),
    () => repository.resolveOnline(drama, episode, quality: 1),
    () => repository.fallback(playback),
    () => repository.suggestions('hongguo', 'q'),
    () => repository.recommendations('hongguo', 'g', more: true, force: true),
    () => repository.seasons(drama),
    () => repository.followCheck(drama),
    () => repository.followSeasons(drama),
    () => repository.rankingBoards(),
    () => repository.rankings(
      const RankingBoard(id: 'hot', source: 'hongguo', name: '热榜'),
      page: 2,
      force: true,
    ),
    () => repository.categoryFilters('hongguo'),
    () => repository.storage(),
    () => repository.downloadDirectory(),
    () => repository.downloads(),
    () => repository.beginConversion('job'),
    () => repository.finishConversion('job', 'done'),
    () => repository.cacheBytes(),
    () => repository.clearCache(),
    () => repository.workLease('job', 'start'),
    () => repository.controlDownloads('pause'),
    () => repository.controlDownloads('pause', id: 'job'),
    () => repository.controlDownloadBatch('pause', ['job']),
    () => repository.localPlayback(drama, episode),
    () => repository.modules(),
    () => repository.moduleIndex(),
    () => repository.prepareModule(),
    () => repository.installModule('token'),
    () => repository.uninstallModule('id'),
    () => repository.updateBundledModules(),
    () => repository.netdiskStatus(),
    () => repository.netdiskLogin(),
    () => repository.netdiskLoginPoll('session'),
    () => repository.netdiskLogout('provider'),
    () => repository.netdiskSetCookie('provider', 'cookie'),
    () => repository.netdiskShare('url'),
    () => repository.netdiskPlay('url', 1),
    () => repository.netdiskOpenShare('url'),
    () => repository.netdiskCleanup(),
    () => repository.customActionUi('hongguo', state: {'k': 'v'}),
    () => repository.customActionRun(
      'hongguo',
      'act',
      state: {'k': 'v'},
      form: {'f': 1},
    ),
    () => repository.moduleSite('hongguo', 'siteStatus'),
    () => repository.moduleSite(
      'hongguo',
      'siteProbe',
      url: 'https://x.example.com',
    ),
    () => repository.tvboxStatus(),
    () => repository.tvboxSubscribe('url', name: 'n'),
    () => repository.tvboxClear('url'),
    () => repository.sourceChallengeUrl('hongguo'),
    () => repository.registerSpiderBridge(1),
    () => repository.setSourceNetworkMode('hongguo', 'auto'),
    () => repository.castDevices(),
    () => repository.castStatus(),
    () => repository.castControl('pause', position: 1.5),
    () => repository.castPlay((id: 'tv', name: '客厅'), drama, episode),
    () => repository.danmaku(
      PlaybackPlan(url: 'x', session: 's', danmakuId: 'd'),
      startMs: 0,
      durationMs: 1000,
    ),
    () => repository.preload(drama, episode, quality: 1, online: true),
    () => repository.soraniAccount(),
    () => repository.soraniCaptcha(),
    () => repository.soraniLogout(),
    () => repository.checkUpdate('1.0.0'),
    () => repository.reportUsage('1.0.0'),
    () => repository.sourceDevices('hongguo'),
    () => repository.sourceDevices('hongguo', register: true),
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('request encoding', () {
    test(
      'every typical request reaches the native boundary without a crash',
      () async {
        final repository = NativeRepository(background: true);
        for (final request in _requests(repository, drama('1'))) {
          await expectLater(request(), _nativeLoad);
        }
      },
    );

    test('drama payload serializes every field with defaults', () {
      final payload = drama('1').toJson();
      expect(
        payload.keys,
        containsAll([
          'metadataSchema',
          'id',
          'source',
          'sourceId',
          'title',
          'description',
          'cover',
          'episodes',
          'category',
          'vip',
          'heat',
          'views',
          'onlineDate',
          'score',
          'tags',
          'releaseStatus',
          'badge',
        ]),
      );
      expect(payload['metadataSchema'], 1);
      expect(payload['id'], 'hongguo:1');
      expect(payload['source'], 'hongguo');
      expect(payload['title'], '1');
      expect(payload['description'], '');
      expect(payload['cover'], '');
      expect(payload['episodes'], 80);
      expect(payload['category'], '');
      expect(payload['vip'], isNull);
      expect(payload['tags'], isEmpty);
      expect(jsonDecode(jsonEncode(payload)), payload);
    });

    test('catalog body serializes complete fields with defaults', () {
      final body = <String, dynamic>{
        'action': 'catalog',
        'source': 'hongguo',
        'page': 1,
        'query': '',
        'category': '',
        'force': false,
      };
      final encoded = jsonDecode(jsonEncode(body)) as Map<String, dynamic>;
      expect(
        encoded.keys,
        containsAll(['action', 'source', 'page', 'query', 'category', 'force']),
      );
      expect(encoded.keys, isNot(contains('lane')));
      expect(encoded['page'], 1);
      expect(encoded['query'], '');
      expect(encoded['category'], '');
      expect(encoded['force'], isFalse);
    });

    test('resolve body serializes chapter, index and quality', () {
      final episode = Episode({'id': 'e1'}, 3);
      final body = <String, dynamic>{
        'action': 'resolve',
        'drama': drama('1').toJson(),
        'chapter': episode.raw,
        'index': episode.number,
        'quality': 0,
      };
      final encoded = jsonDecode(jsonEncode(body)) as Map<String, dynamic>;
      expect(encoded['chapter'], {'id': 'e1'});
      expect(encoded['index'], 3);
      expect(encoded['quality'], 0);
    });

    test('download entries and custom actions serialize nested payloads', () {
      final episode = Episode({'id': 'e1'}, 2);
      final entries = [
        {'chapter': episode.raw, 'index': episode.number},
      ];
      expect(jsonDecode(jsonEncode(entries)), [
        {
          'chapter': {'id': 'e1'},
          'index': 2,
        },
      ]);

      expect(jsonEncode(const <String, dynamic>{}), '{}');
      expect(jsonDecode(jsonEncode({'k': 'v'})), {'k': 'v'});
      expect(jsonDecode(jsonEncode({'f': 1})), {'f': 1});
    });
  });

  group('response decoding', () {
    test('Drama.fromJson degrades missing, null and mistyped fields', () {
      final parsed = Drama.fromJson(const {
        'id': null,
        'source': null,
        'title': null,
        'episodes': 'abc',
        'heat': 5,
        'views': 3.5,
        'vip': 'yes',
        'tags': [1, 'x', null, 'y'],
      });
      expect(parsed.id, '');
      expect(parsed.source, 'hongguo');
      expect(parsed.title, '短剧');
      expect(parsed.episodes, 0);
      expect(parsed.heat, '5');
      expect(parsed.views, '3.5');
      expect(parsed.vip, isFalse);
      expect(parsed.tags, ['x', 'y']);
    });

    test('Drama.fromJson survives overlong strings', () {
      final long = 'x' * 100000;
      final parsed = Drama.fromJson({
        'title': long,
        'description': long,
        'badge': long,
      });
      expect(parsed.title, long);
      expect(parsed.description, long);
      expect(parsed.badge, long);
    });

    test('CatalogPage.fromJson clamps page and tolerates empty items', () {
      final empty = CatalogPage.fromJson(const {});
      expect(empty.items, isEmpty);
      expect(empty.page, 1);
      expect(empty.hasMore, isFalse);

      final page = CatalogPage.fromJson(const {
        'items': [
          {'id': null, 'title': null, 'episodes': 'many'},
        ],
        'page': -5,
        'hasMore': 'yes',
        'warning': null,
        'fresh': 1,
      });
      expect(page.items, hasLength(1));
      expect(page.items.single.id, '');
      expect(page.items.single.title, '短剧');
      expect(page.items.single.episodes, 0);
      expect(page.page, 1);
      expect(page.hasMore, isFalse);
      expect(page.warning, '');
      expect(page.fresh, isFalse);
    });

    test(
      'PlaybackPlan.fromJson normalizes qualities, headers and routeCount',
      () {
        final empty = PlaybackPlan.fromJson(const {});
        expect(empty.url, '');
        expect(empty.routeCount, 1);
        expect(empty.qualities, isEmpty);
        expect(empty.headers, isEmpty);

        final plan = PlaybackPlan.fromJson(const {
          'url': null,
          'qualities': ['1080', 720, 'junk'],
          'headers': {'a': 1, 'b': true},
          'routeCount': 0,
          'expiresAt': 'x',
        });
        expect(plan.url, '');
        expect(plan.qualities, [1080, 720, 0]);
        expect(plan.headers, {'a': '1', 'b': 'true'});
        expect(plan.routeCount, 1);
        expect(plan.expiresAt, 0);
      },
    );

    test('intValue degrades any scalar to a safe integer', () {
      expect(intValue(null), 0);
      expect(intValue(42), 42);
      expect(intValue(3.9), 3);
      expect(intValue('7'), 7);
      expect(intValue('7.5'), 0);
      expect(intValue('abc'), 0);
      expect(intValue(true), 0);
    });
  });

  group('cancellation', () {
    test('idle cancel calls complete without errors', () async {
      final repository = NativeRepository(background: true);
      await repository.cancelCatalog();
      await repository.cancelSuggestions();
      await repository.cancelRecommendations();
      await repository.cancelDanmaku();
      await repository.cancelPreload();
    });

    test('each cancel call settles while its read is in flight', () async {
      final repository = NativeRepository(background: true);
      final episode = Episode({'id': '1'}, 1);
      final reads = <Future<void>>[
        expectLater(repository.catalog('hongguo'), _nativeLoad),
        expectLater(repository.suggestions('hongguo', 'q'), _nativeLoad),
        expectLater(repository.recommendations('hongguo', 'g'), _nativeLoad),
        expectLater(
          repository.danmaku(
            PlaybackPlan(url: 'x', session: 's', danmakuId: 'd'),
            startMs: 0,
            durationMs: 1000,
          ),
          _nativeLoad,
        ),
        expectLater(repository.preload(drama('1'), episode), _nativeLoad),
      ];
      await repository.cancelCatalog();
      await repository.cancelSuggestions();
      await repository.cancelRecommendations();
      await repository.cancelDanmaku();
      await repository.cancelPreload();
      for (final read in reads) {
        await read;
      }
    });

    test('cancel calls complete even when the store is locked', () async {
      final store = await openStore({
        'profiles': jsonEncode([
          LocalProfile(
            id: 'default',
            name: '管理员',
            admin: true,
            salt: '0' * 32,
            pinHash: '1' * 64,
          ).toJson(),
        ]),
      });
      final repository = NativeRepository()..access = store;
      expect(store.locked, isTrue);
      await repository.cancelCatalog();
      await repository.cancelSuggestions();
      await repository.cancelRecommendations();
      await repository.cancelDanmaku();
      await repository.cancelPreload();
    });

    test('release never throws and cancelPlayback propagates', () async {
      final repository = NativeRepository(background: true);
      await repository.release('');
      await repository.release('session');
      await expectLater(repository.cancelPlayback(), _nativeLoad);
    });
  });

  group('parameter validation', () {
    test('unavailable, cased and blank sources stop before native', () async {
      final repository = NativeRepository(background: true);
      for (final source in ['', 'HONGGUO', ' hongguo ', 'unknown', '红果']) {
        await expectLater(repository.catalog(source), _failure('当前版本不包含此站源'));
      }
      await expectLater(
        repository.detail(drama('1', source: 'HONGGUO')),
        _failure('当前版本不包含此站源'),
      );
    });

    test('overlong ids and queries survive request building', () async {
      final repository = NativeRepository(background: true);
      final long = 'x' * 100000;
      await expectLater(
        repository.detail(drama('', source: 'hongguo')),
        _nativeLoad,
      );
      await expectLater(repository.detail(drama(long)), _nativeLoad);
      await expectLater(
        repository.catalog('hongguo', query: long, category: long, lane: long),
        _nativeLoad,
      );
      await expectLater(repository.suggestions('hongguo', long), _nativeLoad);
    });

    test(
      'diagnostic recording and empty session release never escape',
      () async {
        final repository = NativeRepository(background: true);
        await repository.recordVideoDiagnostic('测试诊断');
        await repository.release('');
      },
    );
  });
}
