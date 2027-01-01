import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'app_build.dart';
import 'app_language.dart';
import 'diary_service.dart';
import 'local_store.dart';
import 'webdav_client.dart';
import 'webdav_sync_data.dart';

const _configKey = 'webdav.config';
const _lastSyncKey = 'webdav.lastSyncAt';
const _profileSyncTimesKey = 'webdav.lastSyncByProfile';
const _legacyConfigKeys = [
  'webdavUrl',
  'webdavUser',
  'webdavPassword',
  'webdavPath',
];

class WebDavSyncResult {
  const WebDavSyncResult({
    this.downloaded = false,
    this.uploaded = false,
    this.skipped = false,
  });

  final bool downloaded;
  final bool uploaded;
  final bool skipped;

  String get message {
    if (skipped) return tr('同步已取消，请在当前用户和配置下重试');
    if (downloaded && uploaded) return tr('同步完成，已双向合并云端与本机记录');
    if (downloaded) return tr('同步完成，已拉取云端更新');
    if (uploaded) return tr('同步完成，已上传本机更新');
    return tr('同步完成，本机与云端已是最新');
  }
}

class WebDavPartialSyncException extends WebDavException {
  WebDavPartialSyncException(this.cause)
    : super(
        tr('云端更新已合并到本机，但本机更新未上传。请检查原因后重试同步：{0}', [cause]),
        statusCode: cause is WebDavException ? cause.statusCode : null,
      );

  final Object cause;
}

class WebDavSyncController extends ChangeNotifier {
  WebDavSyncController(
    this.store, {
    WebDavClient Function(WebDavConfig config)? clientFactory,
    DateTime Function()? clock,
    this.startDelay = const Duration(seconds: 2),
    this.debounceDelay = const Duration(seconds: 8),
    this.resumeCooldown = const Duration(seconds: 60),
  }) : _clientFactory =
           clientFactory ??
           ((config) => WebDavClient(config, preferences: store.preferences)),
       _clock = clock ?? DateTime.now,
       _knownEpoch = store.profileEpoch {
    _loadConfig();
    _controllers.add(this);
    store.addListener(_onStoreChanged);
    store.addSyncListener(_onSyncDataChanged);
    store.backupRestoring.addListener(_onBackupRestoreChanged);
    if (_canAutoSync) _schedule(startDelay);
  }

  static final _controllers = <WebDavSyncController>{};
  static bool _exiting = false;

  static Future<void> prepareForExit({
    Duration timeout = const Duration(seconds: 8),
  }) async {
    _exiting = true;
    final active = <Future<void>>[];
    for (final controller in _controllers) {
      controller._cancelTimer();
      if (controller._active case final task?) active.add(task);
    }
    if (active.isEmpty) return;
    try {
      await Future.wait(active).timeout(timeout);
    } on TimeoutException {
      DiaryService.add('[WebDAV] 退出等待同步超时');
    }
  }

  static void cancelExit() {
    if (!_exiting) return;
    _exiting = false;
    for (final controller in _controllers.toList()) {
      controller.onResumed();
    }
  }

  final LocalStore store;
  final WebDavClient Function(WebDavConfig config) _clientFactory;
  final DateTime Function() _clock;
  final Duration startDelay;
  final Duration debounceDelay;
  final Duration resumeCooldown;

  WebDavConfig _config = const WebDavConfig();
  final _lastSyncTimes = <String, int>{};
  Object? _lastFailure;
  bool _syncing = false;
  final _dirtyProfiles = <String>{};
  bool _disposed = false;
  bool _damaged = false;
  WebDavClient? _client;
  int _syncRevision = 0;
  int _knownEpoch;
  int _localMutationSeq = 0;
  String? _etag;
  String? _etagProfile;
  Timer? _timer;
  Future<void>? _active;

  WebDavConfig get config => _config;
  DateTime? get lastSyncAt {
    final milliseconds = _lastSyncTimes[store.profile.id];
    return milliseconds == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(milliseconds);
  }

  String? get lastError => _lastFailure?.toString();
  bool get lastSyncWasPartial => _lastFailure is WebDavPartialSyncException;
  bool get syncing => _syncing;
  bool get configured => _config.configured;
  bool get autoSyncPausedAfterRestore => store.webDavSyncPausedAfterRestore;
  bool get _dirty => _dirtyProfiles.contains(store.profile.id);
  set _dirty(bool value) {
    final profileId = store.profile.id;
    if (value) {
      _dirtyProfiles.add(profileId);
    } else {
      _dirtyProfiles.remove(profileId);
    }
  }

  bool get _canAutoSync =>
      !_disposed &&
      !_exiting &&
      !_damaged &&
      !store.locked &&
      !store.backupRestoring.value &&
      !autoSyncPausedAfterRestore &&
      _config.configured &&
      _config.autoSync;

  WebDavClient _clientFor(WebDavConfig config) {
    if (_client?.config != config) _client = _clientFactory(config);
    return _client!;
  }

  void _loadConfig() {
    final raw = store.preferences.getString(_configKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          _config = WebDavConfig.fromJson(Map<String, dynamic>.from(decoded));
        }
      } catch (_) {
        _config = const WebDavConfig();
      }
    } else {
      _loadLegacyConfig();
    }
    final times = store.preferences.getString(_profileSyncTimesKey);
    if (times == null) return;
    try {
      if (jsonDecode(times) case final Map decoded) {
        for (final profile in store.profiles) {
          if (decoded[profile.id] case final int value
              when value > 0 && value <= 8640000000000000) {
            _lastSyncTimes[profile.id] = value;
          }
        }
      }
    } on FormatException {
      _lastSyncTimes.clear();
    }
  }

  void _loadLegacyConfig() {
    final url = store.preferences.getString('webdavUrl')?.trim() ?? '';
    if (url.isEmpty) return;
    final migrated = WebDavConfig(
      url: url,
      directory: store.preferences.getString('webdavPath') ?? '',
      username: store.preferences.getString('webdavUser') ?? '',
      password: store.preferences.getString('webdavPassword') ?? '',
      autoSync: false,
    );
    _config = migrated;
    unawaited(_persistLegacyConfig(migrated));
  }

  Future<void> _persistLegacyConfig(WebDavConfig config) async {
    await store.preferences.setString(_configKey, jsonEncode(config.toJson()));
    for (final key in _legacyConfigKeys) {
      await store.preferences.remove(key);
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _onStoreChanged() {
    if (_disposed) return;
    if (store.profileEpoch == _knownEpoch) return;
    _knownEpoch = store.profileEpoch;
    _etag = null;
    _etagProfile = null;
    _damaged = false;
    _lastFailure = null;
    _cancelTimer();
    if (_canAutoSync) _schedule(startDelay);
    _notify();
  }

  void _onBackupRestoreChanged() {
    if (store.backupRestoring.value) {
      _syncRevision++;
      _cancelTimer();
    } else if (_canAutoSync && _timer == null) {
      _schedule(startDelay);
    }
    _notify();
  }

  void _onSyncDataChanged(bool immediate) {
    if (_disposed) return;
    _localMutationSeq++;
    _dirty = true;
    if (immediate && _canAutoSync) {
      _schedule(debounceDelay);
    }
  }

  void _schedule(Duration delay) {
    _timer?.cancel();
    _timer = Timer(delay, () {
      _timer = null;
      if (_canAutoSync) unawaited(_autoSync());
    });
  }

  void _cancelTimer() {
    _timer?.cancel();
    _timer = null;
  }

  void onResumed() {
    if (!_canAutoSync) return;
    final last = lastSyncAt;
    if (_dirty || last == null || _clock().difference(last) >= resumeCooldown) {
      unawaited(_autoSync());
    }
  }

  void onPaused() {
    if (!_canAutoSync || !_dirty) return;
    _cancelTimer();
    unawaited(_autoSync());
  }

  Future<void> testConnection(WebDavConfig candidate) async {
    candidate.validate();
    await _clientFactory(candidate).testConnection();
  }

  Future<void> saveConfig(WebDavConfig next) async {
    if (store.locked || !store.profile.admin) {
      throw StateError(tr('仅管理员可以修改 WebDAV 设置'));
    }
    next.validate();
    final cleaned = next.copyWith(
      url: next.url.trim(),
      directory: next.directory.trim(),
    );
    await store.preferences.setString(_configKey, jsonEncode(cleaned.toJson()));
    final changedTarget =
        _config.copyWith(autoSync: cleaned.autoSync) != cleaned;
    _config = cleaned;
    _syncRevision++;
    _client = null;
    _damaged = false;
    _etag = null;
    _etagProfile = null;
    _lastFailure = null;
    _cancelTimer();
    if (changedTarget) {
      _lastSyncTimes.clear();
      await store.preferences.remove(_profileSyncTimesKey);
    }
    _notify();
  }

  Future<void> setAutoSync(bool enabled) async {
    if (store.locked || !store.profile.admin) {
      throw StateError(tr('仅管理员可以修改 WebDAV 设置'));
    }
    final next = _config.copyWith(autoSync: enabled);
    await store.preferences.setString(_configKey, jsonEncode(next.toJson()));
    _config = next;
    _cancelTimer();
    if (_canAutoSync) _schedule(startDelay);
    _notify();
  }

  Future<void> clearConfig() async {
    if (store.locked || !store.profile.admin) {
      throw StateError(tr('仅管理员可以修改 WebDAV 设置'));
    }
    _cancelTimer();
    _config = const WebDavConfig();
    _syncRevision++;
    _client = null;
    _damaged = false;
    _lastSyncTimes.clear();
    _lastFailure = null;
    _etag = null;
    _etagProfile = null;
    _dirtyProfiles.clear();
    await store.preferences.remove(_configKey);
    await store.preferences.remove(_profileSyncTimesKey);
    await store.preferences.remove(_lastSyncKey);
    _notify();
  }

  Future<WebDavSyncResult> syncNow() =>
      _runExclusive(() => _sync(manual: true), onStale: _cancelledSync);

  static WebDavSyncResult _cancelledSync() =>
      const WebDavSyncResult(skipped: true);

  Future<void> pushOverwrite() => _runExclusive(() async {
    _requireReady();
    final config = _config;
    final revision = _syncRevision;
    final epoch = store.profileEpoch;
    final profileId = store.profile.id;
    final fileName = _fileName(profileId);
    final startSeq = _localMutationSeq;
    final snapshot = await store.exportSyncSnapshot();
    if (!_current(revision, epoch)) throw StateError(tr('当前用户已变更，请重试'));
    final client = _clientFor(config);
    final etag = await store.runSyncUpload(
      () => client.upload(fileName, snapshot.encode(), explicitOverwrite: true),
    );
    if (!_current(revision, epoch)) throw StateError(tr('当前用户已变更，请重试'));
    _etag = etag;
    _etagProfile = profileId;
    if (_localMutationSeq == startSeq) _dirty = false;
    if (!await _recordSuccess(profileId, revision, epoch, manual: true)) {
      throw StateError(tr('当前用户已变更，请重试'));
    }
    DiaryService.add('[WebDAV] 已用本机记录覆盖云端（$fileName）');
  });

  Future<void> pullOverwrite() => _runExclusive(() async {
    _requireReady();
    final config = _config;
    final revision = _syncRevision;
    final epoch = store.profileEpoch;
    final profileId = store.profile.id;
    final fileName = _fileName(profileId);
    final downloaded = await _clientFor(config).download(fileName);
    if (!_current(revision, epoch)) throw StateError(tr('当前用户已变更，请重试'));
    if (downloaded.notFound || downloaded.content == null) {
      throw WebDavException(tr('云端暂无当前用户的同步记录'));
    }
    final remote = _decodeSnapshot(downloaded.content!);
    final applied = await store.applySyncSnapshot(
      remote,
      epoch: epoch,
      isCurrent: () => _current(revision, epoch),
    );
    if (!applied || !_current(revision, epoch)) {
      throw StateError(tr('当前用户已变更，请重试'));
    }
    _etag = downloaded.etag;
    _etagProfile = profileId;
    _dirty = false;
    if (!await _recordSuccess(profileId, revision, epoch, manual: true)) {
      throw StateError(tr('当前用户已变更，请重试'));
    }
    DiaryService.add('[WebDAV] 已用云端记录覆盖本机（$fileName）');
  });

  static final _backupRandom = Random.secure();
  static final _backupPattern = RegExp(
    '^${RegExp.escape(appSlug)}-backup-'
    r'(\d{4}-\d{2}-\d{2})(?:T(\d{6}\.\d{6})Z-[0-9a-f]{12})?\.json$',
  );

  static String _backupStamp(DateTime time) {
    final utc = time.toUtc();
    final seconds = utc.toIso8601String().split('.').first.replaceAll(':', '');
    final fraction = utc.millisecond * 1000 + utc.microsecond;
    return '$seconds.${fraction.toString().padLeft(6, '0')}Z';
  }

  static String fullBackupFileName(DateTime time) {
    final suffix = List.generate(
      6,
      (_) => _backupRandom.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    return '$appSlug-backup-${_backupStamp(time)}-$suffix.json';
  }

  static DateTime? fullBackupTime(String name) {
    final match = _backupPattern.firstMatch(name);
    if (match == null) return null;
    final date = match[1]!;
    final clock = match[2];
    final stamp = clock == null ? date : '${date}T${clock}Z';
    final time = DateTime.tryParse(stamp);
    if (time == null) return null;
    final canonical = time.isUtc
        ? _backupStamp(time)
        : time.toIso8601String().substring(0, 10);
    return canonical == stamp ? time : null;
  }

  static List<String> sortFullBackups(Iterable<String> names) {
    final times = {for (final name in names) name: ?fullBackupTime(name)};
    return times.keys.toList()..sort((a, b) {
      final left = times[a]!;
      final right = times[b]!;
      final order = right.compareTo(left);
      if (order != 0) return order;
      if (left.isUtc != right.isUtc) return left.isUtc ? -1 : 1;
      return b.compareTo(a);
    });
  }

  Future<void> uploadFullBackup(String fileName, String content) =>
      _runFullBackup('完整备份', (client, checkCurrent) async {
        try {
          await store.runSyncUpload(
            () => client.upload(
              fileName,
              content,
              createOnly: true,
              maxBytes: webDavMaxBackupBytes,
            ),
          );
        } on WebDavException catch (error) {
          if (error.statusCode != HttpStatus.preconditionFailed) rethrow;
          throw WebDavException(
            tr('云端文件创建冲突（HTTP 412），请重新备份'),
            statusCode: error.statusCode,
          );
        }
        await _verifyFullBackup(client, fileName, content, checkCurrent);
      }, fileName: fileName);

  Future<void> _verifyFullBackup(
    WebDavClient client,
    String fileName,
    String content,
    VoidCallback checkCurrent,
  ) async {
    const retryWindow = Duration(seconds: 3);
    final watch = Stopwatch()..start();
    for (final delay in const [0, 250, 750]) {
      if (delay != 0) {
        final wait = Duration(milliseconds: delay);
        if (watch.elapsed + wait > retryWindow) break;
        await Future<void>.delayed(wait);
        if (watch.elapsed > retryWindow) break;
      }
      final WebDavDownload result;
      try {
        checkCurrent();
        result = await client.download(
          fileName,
          maxBytes: webDavMaxBackupBytes,
        );
        checkCurrent();
      } on WebDavDamagedFile {
        throw WebDavException(tr('云端备份未验证：读回的文件为空或已损坏，请重新备份'));
      } catch (error) {
        throw WebDavException(
          tr('云端备份未验证：无法读回文件，请稍后检查备份或重新备份'),
          statusCode: error is WebDavException ? error.statusCode : null,
        );
      }
      if (result.notFound) continue;
      if (result.notModified || result.content != content) {
        throw WebDavException(tr('云端备份未验证：读回的内容与原文件不一致，请重新备份'));
      }
      return;
    }
    throw WebDavException(tr('云端备份未验证：上传后找不到文件，请稍后检查备份或重新备份'));
  }

  Future<List<String>> listFullBackups() =>
      _runFullBackup('读取完整备份列表', (client, checkCurrent) async {
        final names = await client.listFiles();
        checkCurrent();
        return sortFullBackups(names);
      });

  Future<String> downloadFullBackup(String fileName) =>
      _runFullBackup('读取完整备份', (client, checkCurrent) async {
        final downloaded = await client.download(
          fileName,
          maxBytes: webDavMaxBackupBytes,
        );
        checkCurrent();
        if (downloaded.notFound || downloaded.content == null) {
          throw WebDavException(tr('云端备份文件不存在'));
        }
        return downloaded.content!;
      }, fileName: fileName);

  Future<T> _runFullBackup<T>(
    String operation,
    Future<T> Function(WebDavClient, VoidCallback checkCurrent) action, {
    String? fileName,
  }) async {
    _requireReady();
    if (!store.profile.admin) {
      throw StateError(tr('仅管理员可以备份或恢复完整数据'));
    }
    if (fileName != null && fullBackupTime(fileName) == null) {
      throw WebDavException(tr('无效的备份文件名'));
    }
    final revision = _syncRevision;
    final epoch = store.profileEpoch;
    void checkCurrent() {
      if (!_current(revision, epoch) || !store.profile.admin) {
        throw StateError(tr('当前用户已变更，请重试'));
      }
    }

    return _runExclusive(
      () {
        checkCurrent();
        return action(_clientFor(_config), checkCurrent);
      },
      trackSync: false,
      operation: operation,
    );
  }

  Future<void> _autoSync() async {
    if (_syncing || !_canAutoSync) return;
    try {
      await _runExclusive(
        () => _canAutoSync
            ? _sync(manual: false)
            : Future.value(_cancelledSync()),
        onStale: _cancelledSync,
      );
    } catch (_) {}
  }

  void _requireReady() {
    if (store.backupRestoring.value) throw StateError(tr('正在恢复备份，暂不能同步'));
    if (store.locked) throw StateError(tr('当前用户已锁定，无法同步'));
    if (!_config.configured) throw StateError(tr('请先配置 WebDAV 服务器'));
  }

  bool _current(int revision, int epoch) =>
      !_disposed &&
      !store.locked &&
      !store.backupRestoring.value &&
      _syncRevision == revision &&
      store.profileEpoch == epoch;

  SyncSnapshot _decodeSnapshot(String content) {
    try {
      return SyncSnapshot.decode(content);
    } on UnsupportedSyncSnapshot catch (failure) {
      throw WebDavException(failure.message);
    } on FormatException {
      throw WebDavDamagedFile();
    } on TypeError {
      throw WebDavDamagedFile();
    }
  }

  Future<T> _runExclusive<T>(
    Future<T> Function() action, {
    bool trackSync = true,
    String operation = '同步',
    T Function()? onStale,
  }) async {
    if (store.locked || store.backupRestoring.value) _requireReady();
    final revision = _syncRevision;
    final epoch = store.profileEpoch;
    while (!_disposed && !_exiting && _active != null) {
      await _active;
    }
    if (_disposed || _exiting) throw StateError(tr('同步服务已关闭'));
    if (!_current(revision, epoch)) {
      if (onStale != null) return onStale();
      _requireReady();
      throw StateError(tr('当前用户已变更，请重试'));
    }
    final completer = Completer<void>();
    _active = completer.future;
    _syncing = true;
    _notify();
    try {
      if (!_current(revision, epoch)) {
        if (onStale != null) return onStale();
        throw StateError(tr('当前用户已变更，请重试'));
      }
      final result = await action();
      if (!_current(revision, epoch) && onStale != null) return onStale();
      return result;
    } catch (failure, stack) {
      if (!_current(revision, epoch) && onStale != null) return onStale();
      final error = trackSync && failure is WebDavDamagedFile
          ? WebDavDamagedFile.sync(empty: failure.empty)
          : failure;
      if (trackSync && _current(revision, epoch)) {
        if (error is WebDavDamagedFile ||
            error is WebDavPartialSyncException &&
                error.cause is WebDavDamagedFile) {
          _damaged = true;
          _etag = null;
          _etagProfile = null;
          _cancelTimer();
        }
        _lastFailure = error;
      }
      DiaryService.add('[WebDAV] $operation失败：$error');
      Error.throwWithStackTrace(error, stack);
    } finally {
      _syncing = false;
      _active = null;
      completer.complete();
      if (_disposed) _controllers.remove(this);
      _notify();
      if (_dirty && _canAutoSync && _timer == null && _lastFailure == null) {
        _schedule(debounceDelay);
      }
    }
  }

  Future<WebDavSyncResult> _sync({required bool manual}) async {
    _requireReady();
    final config = _config;
    final revision = _syncRevision;
    final epoch = store.profileEpoch;
    bool isCurrent() => _current(revision, epoch);
    final profileId = store.profile.id;
    final fileName = _fileName(profileId);
    final client = _clientFor(config);
    var downloaded = false;
    var uploadPending = false;
    try {
      for (var attempt = 0; ; attempt++) {
        final startSeq = _localMutationSeq;
        final canConditional =
            attempt == 0 &&
            !manual &&
            !_dirty &&
            WebDavClient.isStrongEtag(_etag) &&
            _etagProfile == profileId;
        final remoteResult = await client.download(
          fileName,
          ifNoneMatch: canConditional ? _etag : null,
        );
        if (!isCurrent()) return _cancelledSync();
        if (remoteResult.notModified) {
          _etag = remoteResult.etag ?? _etag;
          _etagProfile = profileId;
          await _recordSuccess(profileId, revision, epoch, manual: manual);
          return const WebDavSyncResult();
        }

        final remote = remoteResult.notFound
            ? SyncSnapshot.empty()
            : _decodeSnapshot(remoteResult.content!);
        final merged = await store.mergeRemoteSyncSnapshot(
          remote,
          epoch: epoch,
          now: _clock(),
          isCurrent: isCurrent,
        );
        if (merged == null || !isCurrent()) return _cancelledSync();
        downloaded =
            downloaded || (!remoteResult.notFound && merged.localChanged);
        final upload = remoteResult.notFound || merged.remoteChanged;
        var etag = remoteResult.etag;
        if (upload) {
          uploadPending = true;
          _dirty = true;
          try {
            if (!remoteResult.notFound && !WebDavClient.isStrongEtag(etag)) {
              etag = await client.verifiedSyncEtag(
                fileName,
                remoteResult.content!,
              );
              if (!isCurrent()) return _cancelledSync();
              if (!WebDavClient.isStrongEtag(etag)) {
                throw WebDavException(
                  tr('WebDAV 未提供有效的文件版本（强 ETag），已停止上传。可使用完整备份。'),
                );
              }
            }
            etag = await store.runSyncUpload(
              () => client.upload(
                fileName,
                merged.merged.encode(),
                ifMatch: etag,
                onlyIfMissing: remoteResult.notFound,
              ),
            );
          } on WebDavException catch (failure) {
            if (attempt < 2 &&
                (failure.statusCode == HttpStatus.preconditionFailed ||
                    failure.statusCode == HttpStatus.conflict) &&
                isCurrent()) {
              continue;
            }
            rethrow;
          }
        }
        uploadPending = false;
        if (!isCurrent()) return _cancelledSync();
        _etag = etag;
        _etagProfile = profileId;
        if (_localMutationSeq == startSeq) _dirty = false;
        if (!await _recordSuccess(profileId, revision, epoch, manual: manual)) {
          return _cancelledSync();
        }
        if (downloaded || upload) {
          DiaryService.add(
            '[WebDAV] 同步完成（$fileName，拉取：$downloaded，上传：$upload）',
          );
        }
        return WebDavSyncResult(downloaded: downloaded, uploaded: upload);
      }
    } catch (failure, stack) {
      if (downloaded && uploadPending && isCurrent()) {
        final cause = failure is WebDavDamagedFile
            ? WebDavDamagedFile.sync(empty: failure.empty)
            : failure;
        Error.throwWithStackTrace(WebDavPartialSyncException(cause), stack);
      }
      rethrow;
    }
  }

  Future<bool> _recordSuccess(
    String profileId,
    int revision,
    int epoch, {
    required bool manual,
  }) async {
    bool isCurrent() => _current(revision, epoch);
    if (!isCurrent()) return false;
    if (manual && autoSyncPausedAfterRestore) {
      await store.clearWebDavRestorePause(isCurrent: isCurrent);
      if (!isCurrent()) return false;
    }
    _lastSyncTimes[profileId] = _clock().millisecondsSinceEpoch;
    _damaged = false;
    _lastFailure = null;
    await store.preferences.setString(
      _profileSyncTimesKey,
      jsonEncode(_lastSyncTimes),
    );
    return isCurrent();
  }

  static String _fileName(String profileId) => 'sync-$profileId.json';

  @override
  void dispose() {
    _disposed = true;
    _cancelTimer();
    if (_active == null) _controllers.remove(this);
    store.removeListener(_onStoreChanged);
    store.removeSyncListener(_onSyncDataChanged);
    store.backupRestoring.removeListener(_onBackupRestoreChanged);
    super.dispose();
  }
}
