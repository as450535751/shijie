import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show FileImage;
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import 'app_language.dart';
import 'native_messages.dart';
import 'app_device.dart';
import 'models.dart';
import 'danmaku_models.dart';
import 'background_downloads.dart';
import 'local_store.dart';
import 'ranking_models.dart';
import 'cover_decoder.dart';
import 'catalog_updates.dart';
import 'download_collections.dart';
import 'resource_settings.dart';
import 'diary_service.dart';
import 'sorani_account.dart';
import 'source_modules.dart';
import 'webview_bridge.dart';

typedef _NativeRequest = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _DartRequest = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _NativeFree = Void Function(Pointer<Utf8>);
typedef _DartFree = void Function(Pointer<Utf8>);
typedef _CoreRequest =
    Future<Map<String, dynamic>> Function(
      String body, {
      VoidCallback? beforeSend,
    });
typedef _NativeSymbols = ({
  DynamicLibrary library,
  _DartRequest request,
  _DartFree free,
});

_NativeSymbols? _nativeSymbols;

DynamicLibrary _openNativeLibrary() {
  if (Platform.isAndroid) {
    return DynamicLibrary.open('libduanju_core.so');
  }
  if (Platform.isLinux) {
    final bundled = path.join(
      path.dirname(Platform.resolvedExecutable),
      'lib',
      'libduanju_core.so',
    );
    return DynamicLibrary.open(
      File(bundled).existsSync() ? bundled : 'libduanju_core.so',
    );
  }
  if (Platform.isWindows) {
    return DynamicLibrary.open(
      path.join(path.dirname(Platform.resolvedExecutable), 'duanju_core.dll'),
    );
  }
  if (Platform.isIOS || Platform.isMacOS) {
    return DynamicLibrary.process();
  }
  throw UnsupportedError(tr('当前支持 Android、iOS、Windows、macOS 和 Linux'));
}

_NativeSymbols _resolveNativeSymbols() {
  final cached = _nativeSymbols;
  if (cached != null) return cached;
  final library = _openNativeLibrary();
  final request = library.lookupFunction<_NativeRequest, _DartRequest>(
    'DuanjuRequest',
  );
  final free = library.lookupFunction<_NativeFree, _DartFree>('DuanjuFree');
  return _nativeSymbols = (library: library, request: request, free: free);
}

String _nativeRequest(String body) {
  final symbols = _resolveNativeSymbols();
  final input = body.toNativeUtf8();
  Pointer<Utf8> output = nullptr;
  try {
    output = symbols.request(input);
    if (output == nullptr) {
      throw StateError(tr('本地核心没有返回结果'));
    }
    return output.toDartString();
  } finally {
    malloc.free(input);
    if (output != nullptr) {
      symbols.free(output);
    }
  }
}

abstract final class _NativeWorkers {
  static const _maxIdle = 8;
  static final _idle = <SendPort>[];

  static Future<Map<String, dynamic>> request(
    String body, {
    VoidCallback? beforeSend,
  }) async {
    final worker = _idle.isNotEmpty ? _idle.removeLast() : await _spawn();
    try {
      beforeSend?.call();
      final reply = ReceivePort();
      worker.send((body, reply.sendPort));
      final (result, error, stack) =
          await reply.first as (Map<String, dynamic>?, Object?, StackTrace?);
      if (error != null) Error.throwWithStackTrace(error, stack!);
      return result!;
    } finally {
      if (_idle.length < _maxIdle) {
        _idle.add(worker);
      } else {
        worker.send(null);
      }
    }
  }

  static Future<SendPort> _spawn() async {
    final ready = ReceivePort();
    await Isolate.spawn(_serve, ready.sendPort);
    return await ready.first as SendPort;
  }

  static void _serve(SendPort ready) {
    final requests = ReceivePort();
    ready.send(requests.sendPort);
    requests.listen((message) {
      if (message == null) return requests.close();
      final (body, reply) = message as (String, SendPort);
      try {
        reply.send((
          jsonDecode(_nativeRequest(body)) as Map<String, dynamic>,
          null,
          null,
        ));
      } catch (error, stack) {
        try {
          reply.send((null, error, stack));
        } catch (_) {
          reply.send((null, RemoteError('$error', '$stack'), stack));
        }
      }
    });
  }
}

class AppFailure implements Exception {
  AppFailure(
    String message, {
    this.code = '',
    this.origin = '',
    this.status,
    this.retryAt,
  }) : rawMessage = message,
       _native = false;

  factory AppFailure.fromNative(Map<String, dynamic> response) {
    final message = response['error'] as String? ?? tr('读取失败，请重试');
    final deadline = message.contains('context deadline exceeded');
    final retryAt = response['retryAt'];
    return AppFailure._native(
      deadline ? '站源响应超时，请重试' : message,
      code: deadline ? 'source_timeout' : (response['code'] as String? ?? ''),
      origin: response['origin'] as String? ?? '',
      status: response['status'] as int?,
      retryAt: retryAt is String ? DateTime.tryParse(retryAt)?.toUtc() : null,
    );
  }

  AppFailure._native(
    this.rawMessage, {
    this.code = '',
    this.origin = '',
    this.status,
    this.retryAt,
  }) : _native = true;

  final String rawMessage;
  final bool _native;
  final String code;
  final String origin;
  final int? status;
  final DateTime? retryAt;
  String get message =>
      _native ? localizeNativeMessage(rawMessage) : rawMessage;
  @override
  String toString() => message;
}

String rawFailureMessage(Object failure) =>
    failure is AppFailure ? failure.rawMessage : failure.toString();

Object? moduleAdminKey(LocalStore? store) =>
    store == null || store.locked || !store.profile.admin
    ? null
    : (store, store.profile.id, store.profileEpoch);

abstract class AppRepository {
  Future<void> resetNetwork() async {}
  Future<void> recordVideoDiagnostic(String message) async {
    DiaryService.add('[Video] $message');
  }

  Future<ResourceSettings> resourceSettings() async => const ResourceSettings();
  Future<ResourceSettings> saveResourceSettings(
    ResourceSettings settings,
  ) async => throw AppFailure(tr('当前环境不支持资源设置'));
  final catalogUpdates = CatalogUpdates();
  final _downloadListeners = <VoidCallback>[];
  void addDownloadListener(VoidCallback listener) =>
      _downloadListeners.add(listener);
  void removeDownloadListener(VoidCallback listener) =>
      _downloadListeners.remove(listener);
  void notifyDownloadsChanged() {
    for (final listener in List.of(_downloadListeners)) {
      listener();
    }
  }

  Future<void> cancelPreload() async {}
  Future<PlaybackPlan?> preload(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
  }) async => null;
  Future<PlaybackPlan?> preloadScoped(
    Drama drama,
    Episode episode, {
    required String scope,
    required Future<void> cancelled,
    int quality = 0,
    bool online = false,
  }) => preload(drama, episode, quality: quality, online: online);
  Future<PlaybackPlan?> preparePlayback(
    Drama drama,
    Episode episode, {
    required String scope,
    required Future<void> cancelled,
    int quality = 0,
    bool online = false,
  }) => preloadScoped(
    drama,
    episode,
    scope: scope,
    cancelled: cancelled,
    quality: quality,
    online: online,
  );
  Future<PlaybackPlan?> prepareExplorationPlayback(
    Drama drama,
    Episode episode, {
    required String scope,
    required Future<void> cancelled,
  }) => preparePlayback(drama, episode, scope: scope, cancelled: cancelled);

  Future<PlaybackPlan?> prepareForegroundPlayback(
    Drama drama,
    Episode episode, {
    required String scope,
    required Future<void> cancelled,
    int quality = 0,
    bool online = false,
  }) => preparePlayback(
    drama,
    episode,
    scope: scope,
    cancelled: cancelled,
    quality: quality,
    online: online,
  );

  Future<({int bytes, double seconds})> warmPlayback(
    PlaybackPlan plan, {
    required int targetSeconds,
    required String scope,
    required Future<void> cancelled,
  }) async => (bytes: 0, seconds: 0.0);
  Future<void> pinPlayback(PlaybackPlan plan) async {}
  Future<CatalogPage> explorationCatalog(
    String source, {
    String category = '',
    int page = 1,
    required String scope,
    required Future<void> cancelled,
    bool foreground = false,
  }) => catalog(source, category: category, page: page);
  Future<List<CatalogCategory>> explorationCategories(
    String source, {
    required String scope,
    required Future<void> cancelled,
    bool foreground = false,
  }) => categories(source);
  Future<DramaDetail> explorationDetail(
    Drama drama, {
    required String scope,
    required Future<void> cancelled,
    bool foreground = false,
  }) => detail(drama);
  Future<List<CastDevice>> castDevices() async =>
      throw AppFailure(tr('当前环境不支持投屏'));
  Future<void> castPlay(
    CastDevice device,
    Drama drama,
    Episode episode, {
    int quality = 0,
    double position = 0,
  }) async => throw AppFailure(tr('当前环境不支持投屏'));
  Future<CastStatus> castStatus() async => throw AppFailure(tr('当前环境不支持投屏'));
  Future<void> castControl(String command, {double position = 0}) async {}
  Future<void> cancelDanmaku() async {}
  Future<DanmakuPage> danmaku(
    PlaybackPlan plan, {
    required int startMs,
    required int durationMs,
  }) async => throw AppFailure(tr('当前环境不支持弹幕'));
  Future<void> cancelCatalog() async {}
  Future<void> cancelSuggestions() async {}
  Future<void> cancelRecommendations() async {}
  Future<Drama?> supplementMetadata(Drama drama) async => null;
  Future<List<DramaSeason>> seasons(Drama drama) async => const [];
  Future<Drama> followCheck(Drama drama, {bool force = false}) async =>
      (await detail(drama)).drama;
  Future<List<DramaSeason>> followSeasons(
    Drama drama, {
    bool force = false,
  }) async => seasons(drama);
  Future<CatalogPage> recommendations(
    String source,
    String genre, {
    bool more = false,
    bool force = false,
  }) async => throw AppFailure(tr('当前环境不支持推荐'));
  Future<List<RankingBoard>> rankingBoards() async => const [];
  Future<RankingPage> rankings(
    RankingBoard board, {
    int page = 1,
    bool force = false,
  }) async => throw AppFailure(tr('当前环境不支持榜单'));
  Future<List<CatalogCategory>> categories(
    String source, {
    bool force = false,
  }) async => [CatalogCategory.all];
  bool get supportsSourceManagement => false;
  Future<List<SourceModule>> modules() async => const [];
  Future<Map<String, ModuleHealth>> moduleHealth(List<String> sources) async =>
      const {};
  Future<ModuleHealth?> probeModule(String source) async => null;
  Future<void> probeModules(List<String> sources) async {}
  Future<Map<String, dynamic>> moduleDiagnostics(
    String source, {
    String command = '',
  }) async => {};
  Future<Map<String, String>> moduleRead(String id) async =>
      throw AppFailure('当前环境不支持编辑模块');
  Future<void> moduleRestore(String id) async => throw AppFailure('模块没有可恢复版本');
  Future<void> moduleWrite(
    String id, {
    required String code,
    required String manifest,
  }) async => throw AppFailure('当前环境不支持编辑模块');
  Future<ModuleStore> moduleIndex({
    String mirror = '',
    bool separate = false,
  }) async => throw AppFailure('当前环境不支持模块商店');
  Future<List<SourceModule>> prepareModule({
    String file = '',
    String url = '',
    String indexed = '',
    bool bundled = false,
    String? mirror,
  }) async => throw AppFailure('当前环境不支持安装模块');
  Future<String> installModule(String token) async =>
      throw AppFailure(tr('当前环境不支持安装模块'));
  Future<void> uninstallModule(String id) async =>
      throw AppFailure(tr('当前环境不支持卸载模块'));
  Future<Map<String, dynamic>> netdiskStatus() async => const {};
  Future<Map<String, dynamic>> netdiskLogin() async =>
      throw AppFailure('当前环境不支持网盘登录');
  Future<Map<String, dynamic>> netdiskLoginPoll(String session) async =>
      throw AppFailure('当前环境不支持网盘登录');
  Future<void> netdiskLogout(String provider) async {}

  /// 用网页端 Cookie 登录网盘（目前用于 UC）。
  Future<void> netdiskSetCookie(String provider, String cookie) async {}
  Future<Map<String, dynamic>> netdiskShare(String url) async =>
      throw AppFailure('当前环境不支持网盘分享');
  Future<Map<String, dynamic>> netdiskPlay(String url, int index) async =>
      throw AppFailure('当前环境不支持网盘播放');
  Future<Drama> netdiskOpenShare(String url) async =>
      throw AppFailure('当前环境不支持网盘分享');
  Future<Map<String, dynamic>> netdiskCleanup() async => const {};
  Future<Map<String, dynamic>> sourceAccount(
    String source,
    String command, {
    Map<String, dynamic>? payload,
  }) async => throw AppFailure('该站源没有账号功能');
  Future<Map<String, dynamic>> customActionUi(
    String source, {
    Map<String, dynamic>? state,
  }) async => throw AppFailure('该站源没有定制功能');
  Future<Map<String, dynamic>> customActionRun(
    String source,
    String action, {
    Map<String, dynamic>? state,
    Map<String, dynamic>? form,
  }) async => throw AppFailure('该站源没有定制功能');
  Future<Map<String, dynamic>> moduleSite(
    String source,
    String command, {
    String url = '',
  }) async => throw AppFailure('该站源未开启换源授权');
  Object? get siteRecoveryAdminKey => null;
  Future<Map<String, dynamic>> setModuleSiteRecovery(
    String source, {
    required bool enabled,
    required String policyId,
  }) async => throw AppFailure(tr('当前环境不支持自动换址'));
  Future<Map<String, dynamic>> tvboxStatus() async => const {};
  Future<Map<String, dynamic>> tvboxSubscribe(
    String url, {
    String name = '',
  }) async => throw AppFailure('当前环境不支持订阅接口');
  Future<Map<String, dynamic>> tvboxClear([String url = '']) async => const {};
  Future<String> sourceChallengeUrl(
    String source, {
    String origin = '',
  }) async => '';
  Future<void> registerSpiderBridge(int port) async {}
  Future<void> registerRenderBridge(int port, String token) async {}
  Future<void> setSourceNetworkMode(String source, String mode) async {}
  Future<Map<String, List<CatalogFilter>>> categoryFilters(
    String source,
  ) async => const {};
  Map<String, int> missingSourceDownloads() => const {};
  Future<List<String>> suggestions(String source, String query) async =>
      const [];
  Future<Map<String, dynamic>> storage() async => {};
  Future<String> downloadDirectory() async =>
      (await storage())['directory'] as String? ?? '';
  Future<({String path, String reason})> moveDownloads(
    String directory,
  ) async => throw AppFailure(tr('当前环境不支持迁移'));
  Future<int> workLease(String id, String command) async => 0;
  Future<int> cacheBytes() async => 0;
  Future<({int bytes, int capacity})?> videoCache() async => null;
  Future<void> setVideoCacheCapacity(int bytes) async =>
      throw AppFailure(tr('当前环境不支持资源设置'));
  Future<void> clearCache() async => throw AppFailure(tr('当前环境不支持清理缓存'));
  Future<List<String>> deleteAllData() async =>
      throw AppFailure(tr('当前环境不支持删除数据'));
  bool get supportsDownloads => false;
  Future<List<DownloadJob>> downloads() async => [];
  Future<void> syncAutomaticDownloadConditions() async {}
  Future<bool> startPlaybackCache(
    Drama drama,
    Episode episode,
    PlaybackPlan plan,
    String owner,
  ) async => false;
  Future<String> controlPlaybackCache(
    Drama drama,
    Episode episode,
    String owner,
    String command,
  ) async => '';
  Future<int> enqueueAutomaticDownloads(
    DramaDetail detail,
    List<Episode> episodes, {
    int quality = 0,
    bool followUpdate = false,
  }) => enqueueDownloads(detail, episodes, quality: quality);

  Future<int> enqueueDownloads(
    DramaDetail detail,
    List<Episode> episodes, {
    int quality = 0,
  }) async => throw AppFailure(tr('当前环境不支持下载'));
  Future<void> controlDownloads(String command, {String id = ''}) async {}
  Future<List<LinkMediaInfo>> probeLink(String url) async =>
      throw AppFailure(tr('当前环境不支持链接下载'));
  Future<int> startLinkDownload(LinkMediaInfo media) async => 0;
  Future<PlaybackPlan?> playLink(LinkMediaInfo media) async => null;
  Future<DownloadConversion> beginConversion(String id) async =>
      throw AppFailure(tr('当前环境不支持处理下载'));
  Future<void> finishConversion(
    String id,
    String result, {
    int durationMs = 0,
  }) async {}
  Future<int> cacheDownloadDanmaku(String id, {int durationMs = 0}) async =>
      throw AppFailure(tr('当前环境不支持缓存弹幕'));
  Future<DownloadBatchResult> controlDownloadBatch(
    String command,
    List<String> ids,
  ) async {
    final completed = <String>[], failures = <String, String>{};
    for (final id in ids.toSet()) {
      try {
        await controlDownloads(command, id: id);
        completed.add(id);
      } catch (error) {
        failures[id] = error.toString();
      }
    }
    return DownloadBatchResult(completed: completed, failures: failures);
  }

  Future<int> updateDownloadCollection(
    DramaDetail detail,
    List<Episode> episodes, {
    int quality = 0,
  }) => enqueueDownloads(detail, episodes, quality: quality);
  Future<PlaybackPlan?> localPlayback(Drama drama, Episode episode) async =>
      null;
  Future<PlaybackPlan> resolveOnline(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) => resolve(drama, episode, quality: quality);
  Future<bool> sourceDevices(String source, {bool register = false}) async =>
      true;
  Future<SoraniAccount> soraniAccount() async => const SoraniAccount();
  Future<SoraniCaptcha> soraniCaptcha() async =>
      throw AppFailure(tr('当前版本不支持登录青空次元'));
  Future<SoraniAccount> soraniLogin({
    required String identifier,
    required String password,
    required String captchaId,
    required SoraniCaptchaTrack track,
  }) async => throw AppFailure(tr('当前版本不支持登录青空次元'));
  Future<SoraniAccount> soraniLogout() async => const SoraniAccount();
  Future<void> initialize();
  Future<void> prewarmNetwork(List<String> sources) async {}
  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String category = '',
    String lane = '',
    bool force = false,
  });
  Future<CatalogPage> catalogNumberedPage(
    String source, {
    required String category,
    required int page,
    Map<String, String> extend = const {},
    bool force = false,
    String? readScope,
  }) async => throw AppFailure(tr('此分类不支持跳页'));
  Future<CatalogPage> searchCatalogPage(
    String source,
    String query,
    int page,
    Future<void> cancelled,
  ) => catalog(source, query: query, page: page);
  Future<CatalogPage> cached(String source, {String category = ''});
  Future<CatalogPage> cachedForTagSearch(String source) => cached(source);
  Future<String> cover(Drama drama, {bool force = false});
  Future<String> coverCancelable(
    Drama drama,
    Future<void> cancelled, {
    bool force = false,
    bool thumbnail = false,
  }) => cover(drama, force: force);
  bool coverCached(Drama drama, {bool thumbnail = false}) => false;
  String? knownCover(Drama drama, {bool thumbnail = false}) => null;
  Future<DramaDetail> detail(Drama drama);
  Future<DramaDetail?> searchElsewhere(Drama drama) async => null;
  Future<CommentPage> comments(Drama drama, {String cursor = ''}) async =>
      throw AppFailure('当前站源不支持评论');
  Future<String> liveImage(String source, String kind, String url) async => '';
  Future<List<LiveCategory>> liveCategories(String source) async =>
      throw AppFailure('当前站源不支持直播');
  Future<List<LiveRoom>> liveRooms(String source, String category) async =>
      throw AppFailure('当前站源不支持直播');
  Future<LiveDirectoryPage> liveDirectory(
    String source, {
    String category = '',
    String query = '',
    String mode = '',
    int page = 1,
    String cursor = '',
  }) async => query.isNotEmpty || mode.isNotEmpty
      ? const LiveDirectoryPage(supported: false)
      : LiveDirectoryPage(
          rooms: page == 1 ? await liveRooms(source, category) : const [],
        );
  Future<List<LiveSuperChat>?> liveSuperChats(
    String source,
    String room,
  ) async => null;
  Future<LiveMedia?> liveRecordingMedia(
    String source,
    String room, {
    String quality = '',
  }) async => null;
  Future<bool?> liveStatus(String source, String room) async => null;
  Future<List<LiveQuality>> liveQualities(String source, String room) async =>
      const [];
  Future<LiveMedia> livePlayback(
    String source,
    String room, {
    String quality = '',
    bool recover = false,
  }) {
    if (quality.isNotEmpty || recover) {
      throw UnsupportedError('当前播放接口不支持按清晰度取流或断流恢复');
    }
    return liveMedia(source, room);
  }

  Future<LiveMedia> liveMedia(String source, String room) async =>
      throw AppFailure('当前站源不支持直播');
  Future<PlaybackPlan> resolve(Drama drama, Episode episode, {int quality = 0});
  Future<PlaybackPlan> fallback(PlaybackPlan current);
  Future<void> cancelPlayback();
  Future<void> release(String session);
}

class NativeRepository extends AppRepository {
  static final _coverDecoder = CoverDecoder();
  static final _coverPaths =
      <String, ({String path, DateTime checked, DateTime modified})>{};
  static const _coverCheckInterval = Duration(minutes: 5);
  final _coverReadSlots = List.generate(8, (i) => i);
  NativeRepository({this.background = false})
    : _request = _NativeWorkers.request;
  @visibleForTesting
  NativeRepository.withRequest(this._request, {this.background = false});
  final _CoreRequest _request;
  final bool background;
  LocalStore? access;
  final _readOwner = DateTime.now().microsecondsSinceEpoch.toString();
  int _readSequence = 0;
  final _activeReads = <String, int>{};
  bool _initialized = false;

  void _adminPermission() {
    if (access != null && (access!.locked || !access!.profile.admin)) {
      throw AppFailure(tr('仅管理员可修改本机资源设置'));
    }
  }

  @override
  Future<ResourceSettings> resourceSettings() async {
    _adminPermission();
    return ResourceSettings.fromJson(
      await _call({'action': 'resourceSettings'}),
    );
  }

  @override
  Future<ResourceSettings> saveResourceSettings(
    ResourceSettings settings,
  ) async {
    _adminPermission();
    return ResourceSettings.fromJson(
      await _call({
        'action': 'saveResourceSettings',
        'settings': settings.toJson(),
      }),
    );
  }

  Future<Map<String, dynamic>> _read(
    String scope,
    Map<String, dynamic> input, {
    Future<void>? cancelled,
  }) async {
    final sequence = ++_readSequence;
    _activeReads[scope] = sequence;
    if (cancelled != null) {
      unawaited(
        cancelled.then((_) async {
          if (_activeReads[scope] != sequence) return;
          try {
            await _call({
              'action': 'cancelRead',
              'session': '$_readOwner:$scope',
              'sequence': sequence,
            });
          } catch (_) {}
        }),
      );
    }
    try {
      return await _call({
        ...input,
        'session': '$_readOwner:$scope',
        'sequence': sequence,
      });
    } finally {
      if (_activeReads[scope] == sequence) _activeReads.remove(scope);
    }
  }

  Future<void> _cancelReads(String prefix) async {
    final reads = _activeReads.entries
        .where((entry) => entry.key.startsWith(prefix))
        .toList();
    await Future.wait(
      reads.map((entry) async {
        try {
          await _call({
            'action': 'cancelRead',
            'session': '$_readOwner:${entry.key}',
            'sequence': entry.value,
          });
        } catch (_) {}
      }),
    );
  }

  @override
  Future<void> cancelDanmaku() => _cancelReads('danmaku');

  @override
  Future<void> cancelPreload() => _cancelReads('preload');

  @override
  Future<PlaybackPlan?> preload(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
  }) => _preload(drama, episode, 'preload', quality, online);

  @override
  Future<PlaybackPlan?> preloadScoped(
    Drama drama,
    Episode episode, {
    required String scope,
    required Future<void> cancelled,
    int quality = 0,
    bool online = false,
  }) => _preload(drama, episode, 'preload:$scope', quality, online, cancelled);

  @override
  Future<PlaybackPlan?> preparePlayback(
    Drama drama,
    Episode episode, {
    required String scope,
    required Future<void> cancelled,
    int quality = 0,
    bool online = false,
  }) => _preload(
    drama,
    episode,
    'prepare:$scope',
    quality,
    online,
    cancelled,
    true,
  );

  @override
  Future<PlaybackPlan?> prepareExplorationPlayback(
    Drama drama,
    Episode episode, {
    required String scope,
    required Future<void> cancelled,
  }) => _preload(
    drama,
    episode,
    'prepare:$scope',
    0,
    false,
    cancelled,
    true,
    false,
    true,
  );

  @override
  Future<PlaybackPlan?> prepareForegroundPlayback(
    Drama drama,
    Episode episode, {
    required String scope,
    required Future<void> cancelled,
    int quality = 0,
    bool online = false,
  }) => _preload(
    drama,
    episode,
    'prepare-foreground:$scope',
    quality,
    online,
    cancelled,
    true,
    true,
  );

  @override
  Future<({int bytes, double seconds})> warmPlayback(
    PlaybackPlan plan, {
    required int targetSeconds,
    required String scope,
    required Future<void> cancelled,
  }) async {
    if (targetSeconds <= 0 || plan.local || plan.session.isEmpty) {
      return (bytes: 0, seconds: 0.0);
    }
    final result = await _read('warm:$scope', {
      'action': 'warmPlayback',
      'playbackSession': plan.session,
      'targetSeconds': targetSeconds,
    }, cancelled: cancelled);
    return (
      bytes: intValue(result['prefetchedBytes']),
      seconds: (result['prefetchedSeconds'] as num?)?.toDouble() ?? 0,
    );
  }

  @override
  Future<void> pinPlayback(PlaybackPlan plan) async {
    if (plan.session.isEmpty) return;
    await _call({'action': 'pinPlayback', 'playbackSession': plan.session});
  }

  Future<PlaybackPlan> _preload(
    Drama drama,
    Episode episode,
    String scope,
    int quality,
    bool online, [
    Future<void>? cancelled,
    bool resolveOnly = false,
    bool foreground = false,
    bool explorationPrefetch = false,
  ]) async => PlaybackPlan.fromJson(
    await _read(scope, {
      'action': 'preload',
      if (resolveOnly) 'resolveOnly': true,
      if (foreground) 'foreground': true,
      if (explorationPrefetch) 'background': true,
      'drama': drama.toJson(),
      'chapter': episode.raw,
      'index': episode.number,
      'quality': quality,
      'force': online || access?.canDownload == false,
    }, cancelled: cancelled),
  );

  @override
  Future<DanmakuPage> danmaku(
    PlaybackPlan plan, {
    required int startMs,
    required int durationMs,
  }) async {
    if (plan.session.isEmpty || plan.danmakuId.isEmpty) {
      throw AppFailure(tr('本集暂不支持弹幕'));
    }
    return DanmakuPage.fromJson(
      await _read('danmaku', {
        'action': 'danmaku',
        'playbackSession': plan.session,
        'startMs': startMs,
        'durationMs': durationMs,
      }),
      episodeId: plan.danmakuId,
      startMs: startMs,
      durationMs: durationMs,
    );
  }

  @override
  Future<List<CastDevice>> castDevices() async {
    final result = await _call({'action': 'cast', 'command': 'discover'});
    return [
      for (final row in (result['items'] as List? ?? []).whereType<Map>())
        (id: row['id'] as String? ?? '', name: row['name'] as String? ?? ''),
    ];
  }

  @override
  Future<void> castPlay(
    CastDevice device,
    Drama drama,
    Episode episode, {
    int quality = 0,
    double position = 0,
  }) async {
    await _call({
      'action': 'cast',
      'command': 'play',
      'device': device.id,
      'drama': drama.toJson(),
      'chapter': episode.raw,
      'index': episode.number,
      'quality': quality,
      'startMs': (position * 1000).round(),
    });
  }

  @override
  Future<CastStatus> castStatus() async {
    final result = await _call({'action': 'cast', 'command': 'status'});
    return (
      state: result['state'] as String? ?? 'stopped',
      position: intValue(result['positionMs']) / 1000,
      duration: intValue(result['durationMs']) / 1000,
    );
  }

  @override
  Future<void> castControl(String command, {double position = 0}) async {
    await _call({
      'action': 'cast',
      'command': command,
      'startMs': (position * 1000).round(),
    });
  }

  @override
  Future<void> cancelCatalog() => _cancelReads('catalog-');
  @override
  Future<void> cancelSuggestions() => _cancelReads('suggestions');
  @override
  Future<void> cancelRecommendations() => _cancelReads('recommendations-');

  @override
  Future<CatalogPage> recommendations(
    String source,
    String genre, {
    bool more = false,
    bool force = false,
  }) async {
    _authorize(source, browse: true);
    return CatalogPage.fromJson(
      await _read('recommendations-$source-$genre', {
        'action': 'recommendations',
        'source': source,
        'category': genre,
        'command': more ? 'more' : '',
        'force': force,
      }),
    );
  }

  @override
  Future<Drama?> supplementMetadata(Drama drama) async {
    if (!SourceSite.byId(drama.source).metadata) return null;
    final result = await _read('metadata', {
      'action': 'metadata',
      'drama': drama.toJson(),
    });
    return Drama.fromJson(Map<String, dynamic>.from(result['drama'] as Map));
  }

  @override
  Future<Drama> followCheck(Drama drama, {bool force = false}) async {
    _authorize(drama.source);
    final result = await _call({
      'action': 'followCheck',
      'drama': drama.toJson(),
      if (force) 'force': true,
    });
    return Drama.fromJson(Map<String, dynamic>.from(result['drama'] as Map));
  }

  @override
  Future<List<DramaSeason>> followSeasons(
    Drama drama, {
    bool force = false,
  }) async {
    _authorize(drama.source);
    final result = await _call({
      'action': 'followSeasons',
      'drama': drama.toJson(),
      if (force) 'force': true,
    });
    return [
      for (final row in result['items'] as List? ?? const [])
        DramaSeason.fromJson(Map<String, dynamic>.from(row as Map)),
    ];
  }

  @override
  bool get supportsSourceManagement => true;

  @override
  Future<List<RankingBoard>> rankingBoards() async {
    if (access != null && !access!.locked && !access!.canBrowse) {
      return const [];
    }
    final result = await _call({'action': 'rankingBoards'});
    return [
          for (final row in result['items'] as List? ?? [])
            RankingBoard.fromJson(Map<String, dynamic>.from(row as Map)),
        ]
        .where(
          (board) =>
              SourceSite.isAvailable(board.source) &&
              (access?.allowsSource(board.source) ?? true),
        )
        .toList();
  }

  @override
  Future<RankingPage> rankings(
    RankingBoard board, {
    int page = 1,
    bool force = false,
  }) async {
    _authorize(board.source, browse: true);
    return RankingPage.fromJson(
      await _call({
        'action': 'rankings',
        'board': board.id,
        'page': page,
        'force': force,
      }),
    );
  }

  void _authorize(String source, {bool download = false, bool browse = false}) {
    if (!SourceSite.isAvailable(source)) {
      throw AppFailure(tr('当前版本不包含此站源'));
    }
    if (access == null) return;
    if (access!.locked ||
        !access!.allowsSource(source) ||
        download && !access!.canDownload ||
        browse && !access!.canBrowse) {
      throw AppFailure(tr('当前用户没有此操作权限'));
    }
  }

  void _downloadPermission() {
    if (access != null && (access!.locked || !access!.canDownload)) {
      throw AppFailure(tr('当前用户仅支持在线观看'));
    }
  }

  @override
  Future<List<String>> suggestions(String source, String query) async {
    _authorize(source, browse: true);
    final result = await _read('suggestions', {
      'action': 'suggestions',
      'source': source,
      'query': query,
    });
    return (result['items'] as List? ?? []).whereType<String>().toList();
  }

  @override
  Future<String> downloadDirectory() async {
    _downloadPermission();
    return (await _call({'action': 'downloadDirectory'}))['directory']
            as String? ??
        '';
  }

  @override
  Future<Map<String, dynamic>> storage() async {
    _downloadPermission();
    return _call({'action': 'storage'});
  }

  @override
  Future<({String path, String reason})> moveDownloads(String directory) async {
    _downloadPermission();
    if (access != null && !access!.profile.admin) {
      throw AppFailure(tr('仅管理员可更改下载目录'));
    }
    await BackgroundDownloads.ensureStarted();
    await workLease('storage', 'start');
    try {
      final result = await _call({
        'action': 'moveDownloads',
        'directory': directory,
      });
      notifyDownloadsChanged();
      return (
        path: result['leftover'] as String? ?? '',
        reason: result['leftoverReason'] as String? ?? '',
      );
    } finally {
      await workLease('storage', 'end');
    }
  }

  @override
  Future<int> workLease(String id, String command) async => intValue(
    (await _call({
      'action': 'workLease',
      'jobId': id,
      'command': command,
    }))['count'],
  );

  @override
  Future<int> cacheBytes() async =>
      intValue((await _call({'action': 'cache'}))['bytes']);

  @override
  Future<({int bytes, int capacity})> videoCache() async {
    final status = await _call({'action': 'videoCache'});
    return (
      bytes: intValue(status['bytes']),
      capacity: intValue(status['capacity']),
    );
  }

  @override
  Future<void> setVideoCacheCapacity(int bytes) async {
    _adminPermission();
    await _call({'action': 'videoCache', 'videoCacheBytes': bytes});
  }

  @override
  Future<void> clearCache() async {
    await _call({'action': 'clearCache'});
    _coverPaths.clear();
    catalogUpdates.invalidateDetails();
  }

  @override
  Future<void> resetNetwork() => _resetNetwork(null);

  Future<void> _resetNetwork(String? reason) async {
    if (!_initialized) return;
    await _call({'action': 'resetNetwork', 'reason': ?reason});
  }

  @override
  Future<List<String>> deleteAllData() async {
    if (access != null && !access!.profile.admin) {
      throw AppFailure(tr('仅管理员可删除全部数据'));
    }
    await workLease('storage', 'start');
    try {
      final result = await _call({'action': 'deleteAllData'});
      notifyDownloadsChanged();
      return [
        for (final item in result['leftover'] as List? ?? const []) '$item',
      ];
    } catch (_) {
      await workLease('storage', 'end');
      rethrow;
    }
  }

  int _playbackSequence = DateTime.now().microsecondsSinceEpoch;
  (String, List<DownloadJob>) _downloadCache = ('', const []);
  List<DownloadJob> _visibleDownloads = const [];

  @override
  Future<bool> sourceDevices(String source, {bool register = false}) async =>
      (await _call({
        'action': 'sourceDevices',
        'source': source,
        if (register) 'command': 'register',
      }))['ready'] ==
      true;

  void _soraniPermission() {
    if (access != null && (access!.locked || !access!.profile.admin)) {
      throw AppFailure(tr('仅管理员可登录或退出青空次元账号'));
    }
  }

  @override
  Future<SoraniAccount> soraniAccount() async =>
      SoraniAccount.fromJson(await _call({'action': 'soraniAccount'}));

  @override
  Future<SoraniCaptcha> soraniCaptcha() async {
    _soraniPermission();
    return SoraniCaptcha.fromJson(
      await _call({'action': 'soraniAccount', 'command': 'captcha'}),
    );
  }

  @override
  Future<SoraniAccount> soraniLogin({
    required String identifier,
    required String password,
    required String captchaId,
    required SoraniCaptchaTrack track,
  }) async {
    _soraniPermission();
    return SoraniAccount.fromJson(
      await _call({
        'action': 'soraniAccount',
        'command': 'login',
        'account': {
          'identifier': identifier,
          'password': password,
          'captchaId': captchaId,
          'track': track.toJson(),
        },
      }),
    );
  }

  @override
  Future<SoraniAccount> soraniLogout() async {
    _soraniPermission();
    return SoraniAccount.fromJson(
      await _call({'action': 'soraniAccount', 'command': 'logout'}),
    );
  }

  Future<Map<String, dynamic>> _call(
    Map<String, dynamic> input, {
    VoidCallback? beforeSend,
  }) async {
    try {
      final action = input['action'] as String;
      final unrestricted =
          {
            'initialize',
            'release',
            'cancelPlayback',
            'cancelRead',
            'playbackCache',
            'updateSystemProxy',
            'networkChanged',
            'resetNetwork',
            'recordVideoDiagnostic',
          }.contains(action) ||
          action == 'workLease' && input['command'] == 'end' ||
          action == 'finishConversion' ||
          action == 'cast' && {'stop', 'active'}.contains(input['command']) ||
          action == 'lan' &&
              {
                'stop',
                'respond',
                'cancel',
                'disconnect',
              }.contains(input['command']);
      final epoch = access?.profileEpoch;
      if (!unrestricted && access?.locked == true) {
        throw AppFailure(tr('请先解锁当前用户'));
      }
      if ({
        'catalog',
        'catalogNumberedPage',
        'cached',
        'categories',
        'recommendations',
        'cachedRecommendations',
        'suggestions',
        'liveImage',
        'liveCategories',
        'liveRooms',
        'liveDirectory',
        'liveRoomOptions',
        'liveMedia',
      }.contains(action)) {
        _authorize(input['source'] as String, browse: true);
      }
      if ({
            'cover',
            'prepareCover',
            'detail',
            'seasons',
            'metadata',
            'resolve',
            'preload',
            'enqueueDownloads',
            'localPlayback',
          }.contains(action) ||
          action == 'cast' && input['command'] == 'play') {
        _authorize(
          (input['drama'] as Map)['source'] as String,
          download: action == 'enqueueDownloads' || action == 'localPlayback',
        );
      }
      if (!unrestricted &&
          {
            'downloads',
            'automaticDownloadConditions',
            'controlDownloads',
            'controlDownloadBatch',
            'beginConversion',
            'cacheDownloadDanmaku',
            'storage',
            'downloadDirectory',
            'moveDownloads',
            'workLease',
          }.contains(action)) {
        _downloadPermission();
      }
      if (action == 'resolve' && access != null && !access!.canDownload) {
        input['force'] = true;
      }
      final body = jsonEncode(input);
      final response = await _request(body, beforeSend: beforeSend).timeout(
        Duration(
          seconds: action == 'moveDownloads' || action == 'deleteAllData'
              ? 620
              : action == 'cacheDownloadDanmaku'
              ? 130
              : action == 'danmaku'
              ? 15
              : action == 'preload'
              ? (input['foreground'] == true ? 35 : 20)
              : 70,
        ),
      );
      if (response['ok'] != true) {
        throw AppFailure.fromNative(response);
      }
      final data = response['data'];
      if (!unrestricted && epoch != access?.profileEpoch) {
        if (data is Map && data['session'] is String) {
          await release(data['session'] as String);
        }
        if (action == 'workLease' && input['command'] == 'start') {
          await workLease(input['jobId'] as String, 'end');
        }
        throw AppFailure(tr('用户已切换，请重新操作'));
      }
      return data is Map ? Map<String, dynamic>.from(data) : {};
    } on AppFailure {
      rethrow;
    } on TimeoutException {
      if (input['session'] is String &&
          input['sequence'] is int &&
          {
            'catalog',
            'catalogNumberedPage',
            'categories',
            'suggestions',
            'recommendations',
            'metadata',
            'danmaku',
            'preload',
            'cover',
            'warmPlayback',
            'detail',
          }.contains(input['action'])) {
        unawaited(
          _call({
            'action': 'cancelRead',
            'session': input['session'],
            'sequence': input['sequence'],
          }).catchError((Object _) => <String, dynamic>{}),
        );
      }
      DiaryService.add('[Core] ${input['action']} 超时');
      throw AppFailure(
        const {
              'catalog',
              'catalogNumberedPage',
              'categories',
              'suggestions',
              'recommendations',
              'rankings',
              'rankingBoards',
              'metadata',
              'danmaku',
              'preload',
              'detail',
              'seasons',
              'followCheck',
              'followSeasons',
              'resolve',
              'fallback',
            }.contains(input['action'])
            ? tr('站源响应超时，请重试')
            : tr('操作超时，请重试'),
      );
    } catch (error) {
      DiaryService.add('[Core] ${input['action']} 调用异常：${error.runtimeType}');
      final text = '$error';
      throw AppFailure(
        error is UnsupportedError ||
                text.contains('Failed to load dynamic library') ||
                text.contains('Failed to lookup symbol')
            ? tr('本地核心加载失败，请使用完整安装包重新安装')
            : tr('应用内部出错，请重试；反复出现时请带上日记反馈'),
      );
    }
  }

  void _installSources(Object? rows) {
    SourceSite.install([
      for (final row in rows as List? ?? const [])
        SourceSite.fromJson(Map<String, dynamic>.from(row as Map)),
    ]);
    access?.sourcesChanged();
  }

  @override
  Future<Map<String, dynamic>> moduleDiagnostics(
    String source, {
    String command = '',
  }) async {
    if (access case final store? when !store.profile.admin) {
      throw AppFailure(tr('需要管理员权限'));
    }
    return _call({
      'action': 'moduleDiagnostics',
      'source': source,
      'command': command,
    });
  }

  @override
  Future<Map<String, ModuleHealth>> moduleHealth(List<String> sources) async {
    final data = await _call({
      'action': 'moduleHealth',
      'allowedSources': sources,
    });
    return {
      for (final item
          in (data['items'] as List? ?? const [])
              .whereType<Map<String, dynamic>>())
        if (item['source'] case final String id)
          id: ModuleHealth.fromJson(item),
    };
  }

  @override
  Future<ModuleHealth?> probeModule(String source) async {
    _adminPermission();
    final data = await _call({'action': 'probeModule', 'source': source});
    return data.containsKey('source') ? ModuleHealth.fromJson(data) : null;
  }

  @override
  Future<void> probeModules(List<String> sources) async {
    await _call({'action': 'probeModules', 'allowedSources': sources});
  }

  @override
  Future<List<SourceModule>> modules() async {
    _adminPermission();
    final result = await _call({'action': 'modules'});
    return [
      for (final row in result['items'] as List? ?? const [])
        SourceModule.fromJson(Map<String, dynamic>.from(row as Map)),
    ];
  }

  @override
  Future<Map<String, String>> moduleRead(String id) async {
    _adminPermission();
    final result = await _call({'action': 'moduleRead', 'source': id});
    return {
      'manifest': result['manifest'] as String? ?? '',
      'code': result['code'] as String? ?? '',
      'hasPrevious': result['hasPrevious'] == true ? 'true' : 'false',
    };
  }

  @override
  Future<void> moduleRestore(String id) async {
    _adminPermission();
    final result = await _call({'action': 'moduleRestore', 'source': id});
    _installSources(result['sources']);
  }

  @override
  Future<void> moduleWrite(
    String id, {
    required String code,
    required String manifest,
  }) async {
    _adminPermission();
    final result = await _call({
      'action': 'moduleWrite',
      'source': id,
      'code': code,
      'manifest': manifest,
    });
    _installSources(result['sources']);
  }

  @override
  Future<ModuleStore> moduleIndex({
    String mirror = '',
    bool separate = false,
  }) async {
    _adminPermission();
    final result = await _call({
      'action': 'moduleIndex',
      if (separate) 'command': 'repository',
      if (mirror.trim().isNotEmpty) 'url': mirror.trim(),
    });
    return ModuleStore.fromJson(result);
  }

  @override
  Future<List<SourceModule>> prepareModule({
    String file = '',
    String url = '',
    String indexed = '',
    bool bundled = false,
    String? mirror,
  }) async {
    _adminPermission();
    final result = await _call({
      'action': 'prepareModule',
      'file': file,
      'url': url,
      'mirror': ?mirror,
      'source': indexed,
      'bundled': bundled,
    });
    return [
      for (final row in result['modules'] as List? ?? const [])
        SourceModule.fromJson(
          Map<String, dynamic>.from(row as Map),
          preview: true,
        ),
    ];
  }

  @override
  Future<String> installModule(String token) async {
    _adminPermission();
    final result = await _call({'action': 'installModule', 'token': token});
    _installSources(result['sources']);
    return result['source'] as String;
  }

  @override
  Future<void> uninstallModule(String id) async {
    _adminPermission();
    final result = await _call({'action': 'uninstallModule', 'source': id});
    _installSources(result['sources']);
  }

  @override
  Future<Map<String, dynamic>> netdiskStatus() async =>
      await _call({'action': 'netdiskStatus'});

  @override
  Future<Map<String, dynamic>> netdiskLogin() async =>
      await _call({'action': 'netdiskLogin'});

  @override
  Future<Map<String, dynamic>> netdiskLoginPoll(String session) async =>
      await _call({'action': 'netdiskLoginPoll', 'session': session});

  @override
  Future<void> netdiskLogout(String provider) async {
    await _call({'action': 'netdiskLogout', 'source': provider});
  }

  @override
  Future<void> netdiskSetCookie(String provider, String cookie) async {
    await _call({
      'action': 'netdiskSetCookie',
      'source': provider,
      'token': cookie,
    });
  }

  @override
  Future<Map<String, dynamic>> netdiskShare(String url) async =>
      await _call({'action': 'netdiskShare', 'url': url});

  @override
  Future<Map<String, dynamic>> netdiskPlay(String url, int index) async =>
      await _call({'action': 'netdiskPlay', 'url': url, 'index': index});

  @override
  Future<Drama> netdiskOpenShare(String url) async {
    final result = await _call({'action': 'netdiskOpenShare', 'url': url});
    return Drama.fromJson(Map<String, dynamic>.from(result['drama'] as Map));
  }

  @override
  Future<Map<String, dynamic>> netdiskCleanup() async =>
      await _call({'action': 'netdiskCleanup'});

  @override
  Future<Map<String, dynamic>> sourceAccount(
    String source,
    String command, {
    Map<String, dynamic>? payload,
  }) async {
    if (command != 'status' &&
        access != null &&
        (access!.locked || !access!.profile.admin)) {
      throw AppFailure(tr('仅管理员可登录或退出站源账号'));
    }
    final result = await _call({
      'action': 'sourceAccount',
      'source': source,
      'command': command,
      'account': ?payload,
    });
    if (command != 'status' && result['error'] == null) {
      catalogUpdates.invalidateDetails();
    }
    return result;
  }

  @override
  Future<Map<String, dynamic>> customActionUi(
    String source, {
    Map<String, dynamic>? state,
  }) async => await _call({
    'action': 'customAction',
    'source': source,
    'message': jsonEncode(state ?? const <String, dynamic>{}),
  });

  @override
  Future<Map<String, dynamic>> customActionRun(
    String source,
    String action, {
    Map<String, dynamic>? state,
    Map<String, dynamic>? form,
  }) async {
    final result = await _call({
      'action': 'customAction',
      'source': source,
      'url': action,
      'message': jsonEncode(state ?? const <String, dynamic>{}),
      'command': jsonEncode(form ?? const <String, dynamic>{}),
    });
    if (result['error'] == null) catalogUpdates.invalidateDetails();
    return result;
  }

  @override
  Future<Map<String, dynamic>> moduleSite(
    String source,
    String command, {
    String url = '',
  }) async {
    if (access != null && (access!.locked || !access!.profile.admin)) {
      throw AppFailure(tr('仅管理员可确认换源'));
    }
    final result = await _call({
      'action': 'customAction',
      'source': source,
      'command': command,
      if (url.isNotEmpty) 'url': url,
    });
    if (result['error'] == null) catalogUpdates.invalidateDetails();
    return result;
  }

  @override
  Object? get siteRecoveryAdminKey =>
      background ? null : moduleAdminKey(access);

  @override
  Future<Map<String, dynamic>> setModuleSiteRecovery(
    String source, {
    required bool enabled,
    required String policyId,
  }) async {
    final admin = siteRecoveryAdminKey;
    void checkAdmin() {
      _adminPermission();
      if (admin == null) throw AppFailure(tr('仅管理员可确认换源'));
      if (admin != siteRecoveryAdminKey) {
        throw AppFailure(tr('用户已切换，请重新操作'));
      }
    }

    checkAdmin();
    if (!validSourceId(source) || policyId.trim().isEmpty) {
      throw AppFailure(tr('换址策略已变更，请重新打开换源面板'));
    }
    final result = await _call({
      'action': 'moduleSiteRecovery',
      'source': source,
      'command': enabled ? 'enable' : 'disable',
      'message': policyId,
    }, beforeSend: checkAdmin);
    checkAdmin();
    final recovery = ModuleSiteStatus.fromJson(result).autoSiteRecovery;
    if (recovery == null ||
        recovery.policyId != policyId ||
        recovery.enabled != enabled ||
        (enabled && recovery.pinned)) {
      throw AppFailure(tr('无法确认自动换址设置，请重新打开换源面板'));
    }
    catalogUpdates.invalidateDetails();
    return result;
  }

  @override
  Future<Map<String, dynamic>> tvboxStatus() async =>
      await _call({'action': 'tvboxStatus'});

  @override
  Future<Map<String, dynamic>> tvboxSubscribe(
    String url, {
    String name = '',
  }) async {
    final result = await _call({
      'action': 'tvboxSubscribe',
      'url': url,
      'command': name,
    });
    if (result['sources'] != null) _installSources(result['sources']);
    return result;
  }

  @override
  Future<Map<String, dynamic>> tvboxClear([String url = '']) async {
    final result = await _call({'action': 'tvboxClear', 'url': url});
    if (result['sources'] != null) _installSources(result['sources']);
    return result;
  }

  @override
  Future<String> sourceChallengeUrl(String source, {String origin = ''}) async {
    final result = await _call({
      'action': 'sourceChallengeUrl',
      'source': source,
      'url': origin,
    });
    return result['url'] as String? ?? '';
  }

  @override
  Future<void> registerSpiderBridge(int port) async {
    await _call({'action': 'spiderBridge', 'index': port});
  }

  @override
  Future<void> registerRenderBridge(int port, String token) async {
    await _call({'action': 'renderBridge', 'index': port, 'token': token});
  }

  @override
  Future<void> setSourceNetworkMode(String source, String mode) async {
    await _call({
      'action': 'setSourceNetworkMode',
      'source': source,
      'url': mode,
    });
  }

  @override
  Future<Map<String, List<CatalogFilter>>> categoryFilters(
    String source,
  ) async {
    final result = await _call({'action': 'filters', 'source': source});
    final raw = result['items'] as Map? ?? const {};
    return {
      for (final entry in raw.entries)
        '${entry.key}': [
          for (final row in (entry.value as List? ?? const []))
            CatalogFilter.fromJson(Map<String, dynamic>.from(row as Map)),
        ],
    };
  }

  @override
  Map<String, int> missingSourceDownloads() {
    final counts = <String, int>{};
    for (final job in _downloadCache.$2) {
      final source = job.drama.source;
      if (!SourceSite.isAvailable(source)) {
        counts[source] = (counts[source] ?? 0) + 1;
      }
    }
    return counts;
  }

  @override
  Future<void> recordVideoDiagnostic(String message) async {
    debugPrint('[Diary] [Video] $message');
    try {
      await _call({'action': 'recordVideoDiagnostic', 'message': message});
    } catch (_) {
      DiaryService.add('[Video] $message');
      DiaryService.add('[Video] 写入诊断文件失败');
    }
  }

  List<String> _warmSources = const [];

  @override
  Future<void> prewarmNetwork(List<String> sources) async {
    _warmSources = List.unmodifiable(sources);
    await _call({'action': 'prewarmNetwork', 'allowedSources': sources});
  }

  Future<void> _networkChanged({required bool background}) async {
    unawaited(syncAutomaticDownloadConditions().catchError((Object _) {}));
    if (background || access?.locked == true || _warmSources.isEmpty) return;
    await prewarmNetwork([
      for (final source in _warmSources)
        if (access?.allowsSource(source) != false) source,
    ]);
  }

  @override
  Future<void> initialize() async {
    final directory = await getApplicationSupportDirectory();
    if (!background) {
      DiaryService.nativeLogPath = path.join(directory.path, 'logs', 'app.log');
    }
    final external = Platform.isAndroid
        ? await getExternalStorageDirectory()
        : null;
    final build = await _call({
      'action': 'initialize',
      'directory': directory.path,
      'cache': (await getApplicationCacheDirectory()).path,
      if (external != null) 'downloads': path.join(external.path, 'downloads'),
    });
    _initialized = true;
    _installSources(build['sources']);
    if (!background) {
      await SystemProxyMonitor.start(
        (value) async {
          final result = await _call({
            'action': 'updateSystemProxy',
            'systemProxy': value,
          });
          return result['changed'] == true;
        },
        resetNetwork: _resetNetwork,
        networkChanged: _networkChanged,
      );
    }
    if (!background && WebViewBridge.renderSupported) {
      try {
        await WebViewBridge.ensureRenderBridge(this);
      } on AppFailure catch (error) {
        debugPrint('模块网页渲染桥接初始化失败: ${error.message}');
      } on SocketException catch (error) {
        debugPrint('模块网页渲染桥接初始化失败: ${error.message}');
      }
    }
    if (!background) await BackgroundDownloads.prepare();
  }

  @override
  Future<List<CatalogCategory>> categories(
    String source, {
    bool force = false,
  }) async {
    final result = await _read('categories-$source', {
      'action': 'categories',
      'source': source,
      'force': force,
    });
    return [
      for (final row in result['items'] as List? ?? const [])
        CatalogCategory.fromJson(Map<String, dynamic>.from(row as Map)),
    ];
  }

  @override
  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String category = '',
    String lane = '',
    bool force = false,
  }) async {
    final categoryTag = category.isEmpty
        ? ''
        : '-c${(category.hashCode & 0x7fffffff).toRadixString(36)}';
    final scope = query.isNotEmpty
        ? 'catalog-$source-search'
        : 'catalog-$source$categoryTag${lane.isEmpty ? '' : '-$lane'}';
    return CatalogPage.fromJson(
      await _read(scope, {
        'action': 'catalog',
        'source': source,
        'page': page,
        'query': query,
        'category': category,
        'force': force,
      }),
    );
  }

  @override
  Future<CatalogPage> catalogNumberedPage(
    String source, {
    required String category,
    required int page,
    Map<String, String> extend = const {},
    bool force = false,
    String? readScope,
  }) async => CatalogPage.fromJson(
    await _read('catalog-numbered-${readScope ?? source}', {
      'action': 'catalogNumberedPage',
      'source': source,
      'category': category,
      'page': page,
      'extend': extend,
      'force': force,
    }),
  );

  @override
  Future<CatalogPage> explorationCatalog(
    String source, {
    String category = '',
    int page = 1,
    required String scope,
    required Future<void> cancelled,
    bool foreground = false,
  }) async => CatalogPage.fromJson(
    await _read('exploration-catalog:$scope', {
      'action': 'catalog',
      'source': source,
      'category': category,
      'page': page,
      'background': !foreground,
    }, cancelled: cancelled),
  );

  @override
  Future<List<CatalogCategory>> explorationCategories(
    String source, {
    required String scope,
    required Future<void> cancelled,
    bool foreground = false,
  }) async {
    final result = await _read('exploration-categories:$scope', {
      'action': 'categories',
      'source': source,
      'background': !foreground,
    }, cancelled: cancelled);
    return [
      for (final row in result['items'] as List? ?? const [])
        CatalogCategory.fromJson(Map<String, dynamic>.from(row as Map)),
    ];
  }

  @override
  Future<DramaDetail> explorationDetail(
    Drama drama, {
    required String scope,
    required Future<void> cancelled,
    bool foreground = false,
  }) async => DramaDetail.fromJson(
    await _read('exploration-detail:$scope', {
      'action': 'detail',
      'drama': drama.toJson(),
      'background': !foreground,
    }, cancelled: cancelled),
  );

  @override
  Future<CatalogPage> searchCatalogPage(
    String source,
    String query,
    int page,
    Future<void> cancelled,
  ) async => CatalogPage.fromJson(
    await _read('catalog-$source-aggregate', {
      'action': 'catalog',
      'source': source,
      'query': query,
      'page': page,
    }, cancelled: cancelled),
  );

  @override
  Future<CatalogPage> cached(String source, {String category = ''}) =>
      _cached(source, category: category);

  @override
  Future<CatalogPage> cachedForTagSearch(String source) =>
      _cached(source, allCategories: true);

  Future<CatalogPage> _cached(
    String source, {
    String category = '',
    bool allCategories = false,
  }) async => CatalogPage.fromJson(
    await _call({
      'action': 'cached',
      'source': source,
      'category': category,
      if (allCategories) 'allCategories': true,
    }),
  );

  @override
  bool coverCached(Drama drama, {bool thumbnail = false}) {
    final cover = _coverPaths[_coverKey(drama, thumbnail)];
    return cover != null &&
        DateTime.now().difference(cover.checked) < _coverCheckInterval;
  }

  static String _coverKey(Drama drama, bool thumbnail) =>
      '${drama.id}\u0000${drama.cover}\u0000$thumbnail';

  @override
  String? knownCover(Drama drama, {bool thumbnail = false}) =>
      _coverPaths[_coverKey(drama, thumbnail)]?.path;

  @override
  Future<String> cover(Drama drama, {bool force = false}) =>
      _loadCover(drama, force: force);

  @override
  Future<String> coverCancelable(
    Drama drama,
    Future<void> cancelled, {
    bool force = false,
    bool thumbnail = false,
  }) => _loadCover(
    drama,
    force: force,
    cancelled: cancelled,
    thumbnail: thumbnail,
  );

  Future<String> _loadCover(
    Drama drama, {
    required bool force,
    Future<void>? cancelled,
    bool thumbnail = false,
  }) async {
    final key = _coverKey(drama, thumbnail);
    final known = _coverPaths[key];
    final epoch = access?.profileEpoch;
    if (!force && known != null && coverCached(drama, thumbnail: thumbnail)) {
      _authorize(drama.source);
      if (await File(known.path).exists() && epoch == access?.profileEpoch) {
        return known.path;
      }
    }
    final input = {
      'action': 'cover',
      'drama': drama.toJson(),
      'force': force,
      if (thumbnail) 'thumbnail': true,
    };
    final slot = cancelled != null && _coverReadSlots.isNotEmpty
        ? _coverReadSlots.removeLast()
        : null;
    final Map<String, dynamic> result;
    try {
      result = slot == null
          ? await _call(input)
          : await _read('cover-$slot', input, cancelled: cancelled);
    } finally {
      if (slot != null) _coverReadSlots.add(slot);
    }
    final file = result['path'] as String? ?? '';
    if (file.isEmpty) throw AppFailure(tr('海报暂不可用'));
    final output = result['heic'] != true
        ? file
        : await _coverDecoder.convert(
            file,
            () => _call({'action': 'prepareCover', 'drama': drama.toJson()}),
            force: force,
          );
    final modified = (await File(output).stat()).modified;
    _authorize(drama.source);
    if (epoch != access?.profileEpoch) throw AppFailure(tr('用户已切换，请重新操作'));
    if (known?.path == output && known?.modified != modified) {
      await FileImage(File(output)).evict();
    }
    _coverPaths.remove(key);
    _coverPaths[key] = (
      path: output,
      checked: DateTime.now(),
      modified: modified,
    );
    if (_coverPaths.length > 2000) _coverPaths.remove(_coverPaths.keys.first);
    return output;
  }

  @override
  Future<DramaDetail?> searchElsewhere(Drama drama) async {
    final store = access;
    if (store == null || !store.allowsSource(drama.source)) return null;
    final epoch = store.profileEpoch;
    final result = await _call({
      'action': 'searchElsewhere',
      'query': drama.title,
      'source': drama.source,
      'allowedSources': [
        for (final source in store.sources)
          if (source.id != drama.source && !source.live) source.id,
      ],
    });
    final items = (result['items'] as List? ?? const [])
        .whereType<Map<String, dynamic>>();
    if (epoch != store.profileEpoch || items.isEmpty) return null;
    final found = DramaDetail.fromJson(items.first);
    return store.allowsSource(found.drama.source) ? found : null;
  }

  @override
  Future<DramaDetail> detail(Drama drama) async => DramaDetail.fromJson(
    await _call({'action': 'detail', 'drama': drama.toJson()}),
  );

  @override
  Future<CommentPage> comments(Drama drama, {String cursor = ''}) async =>
      CommentPage.fromJson(
        await _call({
          'action': 'comments',
          'drama': drama.toJson(),
          if (cursor.isNotEmpty) 'cursor': cursor,
        }),
      );

  @override
  Future<String> liveImage(String source, String kind, String url) async {
    final response = await _call({
      'action': 'liveImage',
      'source': source,
      'command': kind,
      'url': url,
    });
    return response['path'] as String? ?? '';
  }

  @override
  Future<List<LiveCategory>> liveCategories(String source) async {
    final result = await _call({'action': 'liveCategories', 'source': source});
    return [
      for (final row in result['items'] as List? ?? const [])
        LiveCategory.fromJson(Map<String, dynamic>.from(row as Map)),
    ];
  }

  @override
  Future<List<LiveRoom>> liveRooms(String source, String category) async {
    final result = await _call({
      'action': 'liveRooms',
      'source': source,
      'category': category,
    });
    return [
      for (final row in result['items'] as List? ?? const [])
        LiveRoom.fromJson(Map<String, dynamic>.from(row as Map)),
    ];
  }

  @override
  Future<LiveDirectoryPage> liveDirectory(
    String source, {
    String category = '',
    String query = '',
    String mode = '',
    int page = 1,
    String cursor = '',
  }) async => LiveDirectoryPage.fromJson(
    await _call({
      'action': 'liveDirectory',
      'source': source,
      'category': category,
      'query': query,
      'command': mode,
      'page': page,
      'pageSize': 40,
      'cursor': cursor,
    }),
  );

  @override
  Future<List<LiveSuperChat>?> liveSuperChats(
    String source,
    String room,
  ) async {
    final response = await _call({
      'action': 'liveRoomOptions',
      'source': source,
      'room': room,
      'command': 'superChats',
    });
    if (response['supported'] != true) return null;
    return [
      for (final item
          in (response['items'] as List? ?? const []).whereType<Map>())
        if (item case {
          'id': final String id,
          'text': final String text,
        } when id.isNotEmpty && text.trim().isNotEmpty)
          (
            id: id,
            text: text,
            user: stringValue(item['user']),
            amount: stringValue(item['amount']),
          ),
    ];
  }

  @override
  Future<LiveMedia?> liveRecordingMedia(
    String source,
    String room, {
    String quality = '',
  }) async {
    final response = await _call({
      'action': 'liveMedia',
      'source': source,
      'room': room,
      'command': 'recording',
      'liveQuality': quality,
    });
    return switch (response['media']) {
      final Map<String, dynamic> media => LiveMedia.fromJson(media),
      _ => null,
    };
  }

  @override
  Future<bool?> liveStatus(String source, String room) async =>
      (await _call({
            'action': 'liveRoomOptions',
            'source': source,
            'room': room,
            'command': 'status',
          }))['liveStatus']
          as bool?;

  @override
  Future<List<LiveQuality>> liveQualities(String source, String room) async {
    final data = await _call({
      'action': 'liveRoomOptions',
      'source': source,
      'room': room,
      'command': 'qualities',
    });
    return [
      for (final option
          in (data['qualities'] as List? ?? const [])
              .whereType<Map<String, dynamic>>())
        if (option['id'] case final String id when id.isNotEmpty)
          (
            id: id,
            label: option['label'] as String? ?? id,
            rank: intValue(option['rank']),
          ),
    ]..sort((a, b) => b.rank.compareTo(a.rank));
  }

  @override
  Future<LiveMedia> livePlayback(
    String source,
    String room, {
    String quality = '',
    bool recover = false,
  }) async => LiveMedia.fromJson(
    await _call({
      'action': 'liveMedia',
      'source': source,
      'room': room,
      if (quality.isNotEmpty) 'liveQuality': quality,
      if (recover) 'command': 'recover',
    }),
  );

  @override
  Future<LiveMedia> liveMedia(String source, String room) async =>
      LiveMedia.fromJson(
        await _call({'action': 'liveMedia', 'source': source, 'room': room}),
      );

  @override
  Future<List<DramaSeason>> seasons(Drama drama) async {
    final result = await _call({'action': 'seasons', 'drama': drama.toJson()});
    return [
      for (final row in result['items'] as List? ?? const [])
        DramaSeason.fromJson(Map<String, dynamic>.from(row as Map)),
    ];
  }

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) async => PlaybackPlan.fromJson(
    await _call({
      'action': 'resolve',
      'drama': drama.toJson(),
      'chapter': episode.raw,
      'index': episode.number,
      'quality': quality,
      'sequence': ++_playbackSequence,
    }),
  );
  @override
  Future<PlaybackPlan> fallback(PlaybackPlan current) async =>
      PlaybackPlan.fromJson(
        await _call({
          'action': 'fallback',
          'session': current.session,
          'sequence': ++_playbackSequence,
        }),
      );
  @override
  Future<void> cancelPlayback() async {
    await _call({'action': 'cancelPlayback', 'sequence': ++_playbackSequence});
  }

  @override
  bool get supportsDownloads => access?.canDownload ?? true;

  @override
  Future<List<DownloadJob>> downloads() async {
    final result = await _call({
      'action': 'downloads',
      'since': _downloadCache.$1,
    });
    if (result['jobs'] case final List jobs) {
      _downloadCache = (
        result['fingerprint'] as String? ?? '',
        jobs
            .whereType<Map>()
            .map(
              (value) => DownloadJob.fromJson(Map<String, dynamic>.from(value)),
            )
            .toList(),
      );
    }
    final visible = _downloadCache.$2
        .where(
          (job) =>
              SourceSite.isAvailable(job.drama.source) &&
              (access == null || access!.allowsSource(job.drama.source)),
        )
        .toList();
    final previous = _visibleDownloads;
    if (visible.length == previous.length &&
        visible.indexed.every(
          (entry) => identical(entry.$2, previous[entry.$1]),
        )) {
      return previous;
    }
    return _visibleDownloads = List.unmodifiable(visible);
  }

  @override
  Future<bool> startPlaybackCache(
    Drama drama,
    Episode episode,
    PlaybackPlan plan,
    String owner,
  ) async {
    _authorize(drama.source, download: true);
    final result = await _call({
      'action': 'playbackCache',
      'command': 'start',
      'drama': drama.toJson(),
      'chapter': episode.raw,
      'index': episode.number,
      'quality': plan.quality,
      'playbackSession': plan.session,
      'cacheOwner': owner,
    });
    return stringValue(result['id']).isNotEmpty;
  }

  @override
  Future<String> controlPlaybackCache(
    Drama drama,
    Episode episode,
    String owner,
    String command,
  ) async {
    if (command == 'keep') {
      _authorize(drama.source, download: true);
      final epoch = access?.profileEpoch;
      await BackgroundDownloads.ensureStarted();
      if (epoch != access?.profileEpoch) throw AppFailure(tr('用户已切换，请重新操作'));
      _authorize(drama.source, download: true);
    }
    final result = await _call({
      'action': 'playbackCache',
      'command': command,
      'drama': {'id': drama.id},
      'index': episode.number,
      'cacheOwner': owner,
    });
    return stringValue(result['state']);
  }

  @override
  Future<int> enqueueDownloads(
    DramaDetail detail,
    List<Episode> episodes, {
    int quality = 0,
  }) => _enqueueDownloads(detail, episodes, quality: quality);

  @override
  Future<int> enqueueAutomaticDownloads(
    DramaDetail detail,
    List<Episode> episodes, {
    int quality = 0,
    bool followUpdate = false,
  }) => _enqueueDownloads(
    detail,
    episodes,
    quality: quality,
    origin: followUpdate ? 'follow' : 'watch',
  );

  @override
  Future<void> syncAutomaticDownloadConditions() async {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    if (access?.canDownload == false) return;
    final epoch = access?.profileEpoch;
    final wifi = AppDevice.usingWifi();
    final battery = AppDevice.battery();
    final onWifi = await wifi;
    final charging = (await battery)?.charging == true;
    if (epoch != access?.profileEpoch) return;
    await _call({
      'action': 'automaticDownloadConditions',
      'onWifi': onWifi,
      'charging': charging,
    });
  }

  Future<int> _enqueueDownloads(
    DramaDetail detail,
    List<Episode> episodes, {
    required int quality,
    String origin = '',
  }) async {
    _authorize(detail.drama.source, download: true);
    final epoch = access?.profileEpoch;
    final automatic = origin.isEmpty ? null : access?.downloadPreferences;
    if (automatic != null) await syncAutomaticDownloadConditions();
    await BackgroundDownloads.ensureStarted();
    if (epoch != access?.profileEpoch) throw AppFailure(tr('用户已切换，请重新操作'));
    final result = await _call({
      'action': 'enqueueDownloads',
      'drama': detail.drama.toJson(),
      'quality': quality,
      if (origin.isNotEmpty) 'downloadOrigin': origin,
      if (automatic != null) ...{
        'autoWifiOnly': automatic.wifiOnly,
        'autoWindow': automatic.window.name,
      },
      'entries': episodes
          .map((episode) => {'chapter': episode.raw, 'index': episode.number})
          .toList(),
    });
    notifyDownloadsChanged();
    return intValue(result['added']);
  }

  @override
  Future<int> updateDownloadCollection(
    DramaDetail detail,
    List<Episode> episodes, {
    int quality = 0,
  }) async {
    _authorize(detail.drama.source, download: true);
    final epoch = access?.profileEpoch;
    await BackgroundDownloads.ensureStarted();
    if (epoch != access?.profileEpoch) throw AppFailure(tr('用户已切换，请重新操作'));
    final result = await _call({
      'action': 'enqueueDownloads',
      'force': true,
      'drama': detail.drama.toJson(),
      'quality': quality,
      'entries': episodes
          .map((episode) => {'chapter': episode.raw, 'index': episode.number})
          .toList(),
    });
    notifyDownloadsChanged();
    return intValue(result['added']);
  }

  @override
  Future<DownloadBatchResult> controlDownloadBatch(
    String command,
    List<String> ids,
  ) async {
    _downloadPermission();
    final epoch = access?.profileEpoch;
    if (ids.isEmpty || ids.length > 500) {
      throw AppFailure(tr('每批请选择 1 至 500 个任务'));
    }
    final visible = (await downloads()).map((job) => job.id).toSet();
    if (ids.any((id) => !visible.contains(id))) {
      throw AppFailure(tr('部分任务已删除或当前用户无权操作，请刷新'));
    }
    if (command == 'resume' || command == 'restart') {
      await BackgroundDownloads.ensureStarted();
    }
    if (epoch != access?.profileEpoch) throw AppFailure(tr('用户已切换，请重新操作'));
    final result = DownloadBatchResult.fromJson(
      await _call({
        'action': 'controlDownloadBatch',
        'command': command,
        'jobIds': ids,
      }),
    );
    notifyDownloadsChanged();
    return result;
  }

  @override
  Future<void> controlDownloads(String command, {String id = ''}) async {
    _downloadPermission();
    if (const {'resume', 'resumeAll', 'restart'}.contains(command)) {
      await BackgroundDownloads.ensureStarted();
    }
    if (access != null && !access!.profile.admin) {
      final visible = await downloads();
      if (command == 'pauseAll' || command == 'resumeAll') {
        var changed = false;
        try {
          for (final job in visible.where(
            (job) => command == 'pauseAll' ? job.active : job.resumable,
          )) {
            await _call({
              'action': 'controlDownloads',
              'command': command == 'pauseAll' ? 'pause' : 'resume',
              'jobId': job.id,
            });
            changed = true;
          }
        } finally {
          if (changed) notifyDownloadsChanged();
        }
        return;
      }
      if (!visible.any((job) => job.id == id)) {
        throw AppFailure(tr('当前用户没有此下载任务权限'));
      }
    }
    await _call({
      'action': 'controlDownloads',
      'command': command,
      'jobId': id,
    });
    notifyDownloadsChanged();
  }

  @override
  Future<List<LinkMediaInfo>> probeLink(String url) async {
    final result = await _call({
      'action': 'linkDownload',
      'command': 'probe',
      'url': url,
    });
    return [
      for (final raw in result['candidates'] as List? ?? const [])
        if (raw is Map) LinkMediaInfo.fromJson(Map<String, dynamic>.from(raw)),
    ].where((media) => media.url.isNotEmpty).toList();
  }

  @override
  Future<PlaybackPlan?> playLink(LinkMediaInfo media) async {
    try {
      final result = await _call({
        'action': 'linkDownload',
        'command': 'play',
        'url': media.url,
        'referer': media.referer,
        'title': media.title,
        'fileName': media.fileName,
        'kind': media.kind,
      });
      final plan = PlaybackPlan.fromJson(result);
      return plan.url.isEmpty ? null : plan;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<int> startLinkDownload(LinkMediaInfo media) async {
    _downloadPermission();
    await BackgroundDownloads.ensureStarted();
    final result = await _call({
      'action': 'linkDownload',
      'command': 'start',
      'url': media.url,
      'referer': media.referer,
      'title': media.title,
      'fileName': media.fileName,
      'kind': media.kind,
    });
    notifyDownloadsChanged();
    return intValue(result['added']);
  }

  @override
  Future<DownloadConversion> beginConversion(String id) async {
    final result = await _call({'action': 'beginConversion', 'jobId': id});
    return (
      input: result['input'] as String? ?? '',
      key: result['key'] as String? ?? '',
      output: result['output'] as String? ?? '',
    );
  }

  @override
  Future<void> finishConversion(
    String id,
    String result, {
    int durationMs = 0,
  }) async {
    await _call({
      'action': 'finishConversion',
      'jobId': id,
      'command': result,
      if (durationMs > 0) 'durationMs': durationMs,
    });
    notifyDownloadsChanged();
  }

  @override
  Future<int> cacheDownloadDanmaku(String id, {int durationMs = 0}) async {
    final result = await _call({
      'action': 'cacheDownloadDanmaku',
      'jobId': id,
      if (durationMs > 0) 'durationMs': durationMs,
    });
    notifyDownloadsChanged();
    return intValue(result['count']);
  }

  @override
  Future<PlaybackPlan?> localPlayback(Drama drama, Episode episode) async {
    final result = await _call({
      'action': 'localPlayback',
      'drama': drama.toJson(),
      'index': episode.number,
    });
    if ((result['url'] as String? ?? '').isEmpty) return null;
    return PlaybackPlan.fromJson(result);
  }

  @override
  Future<PlaybackPlan> resolveOnline(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) async => PlaybackPlan.fromJson(
    await _call({
      'action': 'resolve',
      'drama': drama.toJson(),
      'chapter': episode.raw,
      'index': episode.number,
      'quality': quality,
      'force': true,
      'sequence': ++_playbackSequence,
    }),
  );

  @override
  Future<void> release(String session) async {
    if (session.isEmpty) {
      return;
    }
    try {
      await _call({'action': 'release', 'session': session});
    } catch (_) {}
  }
}
