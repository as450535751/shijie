import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';

import 'app_language.dart';
import 'core_bridge.dart';
import 'diary_service.dart';
import 'download_export.dart';
import 'download_overview.dart';
import 'media_pipeline.dart';
import 'models.dart';
import 'native_messages.dart';
import 'platform_capabilities.dart';

class DownloadConverter extends ChangeNotifier {
  DownloadConverter(this.repository, this.downloads, {MediaExecutor? executor})
    : executor = executor ?? FFmpegExecutor() {
    downloads.addListener(_sync);
    if (Platform.isIOS) {
      _lifecycle = AppLifecycleListener(onPause: _suspend, onResume: _resume);
    }
    _sync();
  }

  final AppRepository repository;
  final DownloadOverview downloads;
  final MediaExecutor executor;
  AppLifecycleListener? _lifecycle;
  final _retryAt = <String, DateTime>{};
  final _beginFailures = <String, int>{};
  final _danmakuQueue = <({DownloadJob job, int durationMs})>[];
  final _linkExports = <String, Completer<DownloadJob>?>{};
  Timer? _retryTimer;
  String? _current;
  double? _progress;
  bool _cachingDanmaku = false;
  bool _cancelled = false, _suspended = false, _disposed = false;

  double? progressOf(String id) => id == _current ? _progress : null;

  bool isWaiting(String id) =>
      id != _current &&
      downloads.jobs.any((job) => job.id == id && job.converting);

  Future<void> cacheAndExportLink(
    LinkMediaInfo media, {
    String? directory,
  }) async {
    final store = downloads.store;
    final epoch = store.profileEpoch;
    final dramaId = media.downloadDramaId;
    if (!supportsDownloadExport || media.live) {
      throw AppFailure(tr('当前媒体无法缓存并导出'));
    }
    if (_linkExports.containsKey(dramaId)) {
      throw AppFailure(tr('该链接正在缓存并导出'));
    }
    void checkUser() {
      if (_disposed || epoch != store.profileEpoch) {
        throw AppFailure(tr('用户已切换，请重新操作'));
      }
      if (!downloads.available) throw AppFailure(tr('当前用户没有下载权限'));
    }

    _linkExports[dramaId] = null;
    try {
      checkUser();
      await downloads.refresh();
      checkUser();
      final existing = _linkJob(dramaId);
      if (existing == null || existing.resumable) {
        try {
          await repository.startLinkDownload(media);
        } catch (_) {
          await downloads.refresh();
          if (_linkJob(dramaId)?.completed != true) rethrow;
        }
        await downloads.refresh();
        checkUser();
      }
      final ready = Completer<DownloadJob>();
      _linkExports[dramaId] = ready;
      _syncLinkExports();
      final job = await ready.future;
      checkUser();
      await exportDownload(
        repository,
        job,
        delete: false,
        directory: directory,
      );
    } finally {
      _linkExports.remove(dramaId);
    }
  }

  DownloadJob? _linkJob(String dramaId) =>
      downloads.jobs.where((job) => job.drama.id == dramaId).firstOrNull;

  void _syncLinkExports() {
    for (final MapEntry(key: dramaId, value: ready) in _linkExports.entries) {
      if (ready == null || ready.isCompleted) continue;
      final job = _linkJob(dramaId);
      if (job == null || job.state == 'removing') {
        ready.completeError(AppFailure(tr('找不到该链接的下载任务')));
      } else if (job.completed) {
        ready.complete(job);
      } else if (job.resumable) {
        ready.completeError(
          AppFailure(
            job.error.isEmpty
                ? job.stateLabel
                : localizeNativeMessage(job.error),
          ),
        );
      }
    }
  }

  static List<String> arguments(
    DownloadConversion work, {
    bool transcode = false,
  }) => [
    if (work.key.isNotEmpty) ...['-decryption_key', work.key],
    ...FFmpegExecutor.localInputOptions(work.input),
    '-i',
    work.input,
    '-map',
    '0:v:0?',
    '-map',
    '0:a:0?',
    if (transcode) ...[
      '-c:v',
      'libx264',
      '-preset',
      'veryfast',
      '-crf',
      '23',
      '-c:a',
      'aac',
      '-b:a',
      '128k',
    ] else ...[
      '-c',
      'copy',
    ],
    '-movflags',
    '+faststart',
    work.output,
  ];

  void _sync() {
    _syncLinkExports();
    final converting = {
      for (final job in downloads.jobs)
        if (job.converting) job.id,
    };
    _retryAt.removeWhere((id, _) => !converting.contains(id));
    _beginFailures.removeWhere((id, _) => !converting.contains(id));
    final current = _current;
    if (current != null) {
      if (!downloads.jobs.any((job) => job.id == current && job.converting)) {
        _cancel();
      }
      return;
    }
    if (_suspended || _disposed) return;
    final now = DateTime.now();
    DateTime? nextRetryAt;
    DownloadJob? next;
    for (final job in downloads.jobs) {
      if (!job.converting) continue;
      final retryAt = _retryAt[job.id];
      if (retryAt != null && retryAt.isAfter(now)) {
        if (nextRetryAt == null || retryAt.isBefore(nextRetryAt)) {
          nextRetryAt = retryAt;
        }
        continue;
      }
      if (next == null ||
          job.created < next.created ||
          job.created == next.created &&
              job.episode.number < next.episode.number) {
        next = job;
      }
    }
    if (next != null) {
      _retryTimer?.cancel();
      _retryTimer = null;
      unawaited(_convert(next));
    } else if (nextRetryAt != null) {
      _wakeAt(nextRetryAt);
    }
  }

  Future<void> _convert(DownloadJob job) async {
    _current = job.id;
    _progress = 0;
    _cancelled = false;
    notifyListeners();
    final profileEpoch = downloads.store.profileEpoch;
    var result = 'cancel';
    var durationMs = 0;
    var leased = false;
    var committed = false;
    var requestedLinkExport = false;
    try {
      final DownloadConversion work;
      try {
        work = await repository.beginConversion(job.id);
        leased = true;
        _beginFailures.remove(job.id);
        _retryAt.remove(job.id);
      } catch (error) {
        await _handleBeginFailure(job, error);
        return;
      }
      if (_cancelled) return;
      final duration = await _duration(work.input);
      if (_cancelled) return;
      result = 'failed';
      const copyShare = 0.7;
      try {
        await executor.run(
          arguments(work),
          duration: duration,
          progress: (value) {
            _progress = value * copyShare;
            if (!_disposed) notifyListeners();
          },
        );
      } catch (copyError) {
        if (_cancelled) rethrow;
        DiaryService.add(
          '[下载] ${job.drama.title} 第 ${job.episode.number} 集直接复制失败，改用转码：$copyError',
        );
        await executor.run(
          arguments(work, transcode: true),
          duration: duration,
          progress: (value) {
            _progress = copyShare + value * (1 - copyShare);
            if (!_disposed) notifyListeners();
          },
        );
      }
      final outputProbe = await executor.probe(work.output);
      if (_cancelled) {
        result = 'cancel';
        return;
      }
      verifyMediaDuration(outputProbe, duration);
      final resolvedDuration = outputProbe.duration > 0
          ? outputProbe.duration
          : duration;
      if (resolvedDuration.isFinite && resolvedDuration > 0) {
        durationMs = (resolvedDuration * 1000).round();
      }
      result = 'done';
    } catch (error) {
      if (_cancelled) {
        result = 'cancel';
      } else if (result == 'failed') {
        DiaryService.add(
          '[下载] ${job.drama.title} 第 ${job.episode.number} 集转换失败：${rawFailureMessage(error)}',
        );
      }
    } finally {
      requestedLinkExport = _linkExports.containsKey(job.drama.id);
      if (leased) {
        final completion = await _finishConversion(
          job.id,
          result,
          durationMs: durationMs,
        );
        committed = completion.committed;
        if (!completion.delivered) {
          _scheduleRetry(job.id);
        }
      }
      _current = null;
      _progress = null;
      requestedLinkExport |= _linkExports.containsKey(job.drama.id);
      if (!_disposed) {
        notifyListeners();
        await downloads.refresh();
        _sync();
      }
    }
    final store = downloads.store;
    if (committed &&
        !_disposed &&
        profileEpoch == store.profileEpoch &&
        downloads.jobs.any(
          (current) => current.id == job.id && current.completed,
        )) {
      final exportRequested =
          requestedLinkExport || _linkExports.containsKey(job.drama.id);
      final autoDeletes =
          !exportRequested &&
          PlatformCapabilities.mediaLibraryExport &&
          store.autoExport &&
          store.deleteAfterAutoExport;
      if (!autoDeletes &&
          store.downloadPreferences.downloadDanmaku &&
          SourceSite.byId(job.drama.source).danmaku) {
        _enqueueDanmakuCache(job, durationMs);
      }
      if (!exportRequested) await _export(job);
    }
  }

  Future<void> _handleBeginFailure(DownloadJob job, Object error) async {
    final attempt = (_beginFailures[job.id] ?? 0) + 1;
    _beginFailures[job.id] = attempt;
    if (attempt >= 4) {
      _retryAt.remove(job.id);
      try {
        await repository.finishConversion(job.id, 'failed');
      } catch (finishError) {
        DiaryService.add(
          '[下载] ${job.drama.title} 第 ${job.episode.number} 集无法结束处理：$finishError',
        );
      }
      DiaryService.add(
        '[下载] ${job.drama.title} 第 ${job.episode.number} 集处理启动失败：$error',
      );
      return;
    }
    final delay = switch (attempt) {
      1 => const Duration(seconds: 2),
      2 => const Duration(seconds: 8),
      _ => const Duration(seconds: 30),
    };
    _retryAt[job.id] = DateTime.now().add(delay);
    DiaryService.add(
      '[下载] ${job.drama.title} 第 ${job.episode.number} 集处理启动失败，稍后重试：$error',
    );
  }

  Future<({bool committed, bool delivered})> _finishConversion(
    String id,
    String result, {
    required int durationMs,
  }) async {
    Object? lastError;
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        await repository.finishConversion(id, result, durationMs: durationMs);
        return (committed: result == 'done', delivered: true);
      } catch (error) {
        lastError = error;
        if (attempt < 2) {
          await Future<void>.delayed(Duration(seconds: 1 << attempt));
        }
      }
    }
    final job = downloads.jobs.where((job) => job.id == id).firstOrNull;
    if (job != null) {
      DiaryService.add(
        '[下载] ${job.drama.title} 第 ${job.episode.number} 集处理结果保存失败：$lastError',
      );
    }
    return (committed: false, delivered: false);
  }

  void _scheduleRetry(String id) {
    if (!downloads.jobs.any((job) => job.id == id && job.converting)) return;
    _retryAt[id] = DateTime.now().add(const Duration(seconds: 5));
  }

  void _wakeAt(DateTime at) {
    final delay = at.difference(DateTime.now());
    if (delay <= Duration.zero) {
      _sync();
      return;
    }
    _retryTimer?.cancel();
    _retryTimer = Timer(delay, () {
      _retryTimer = null;
      _sync();
    });
  }

  void _enqueueDanmakuCache(DownloadJob job, int durationMs) {
    if (_disposed || _danmakuQueue.any((entry) => entry.job.id == job.id)) {
      return;
    }
    _danmakuQueue.add((job: job, durationMs: durationMs));
    if (!_cachingDanmaku) unawaited(_drainDanmakuQueue());
  }

  Future<void> _drainDanmakuQueue() async {
    _cachingDanmaku = true;
    var updated = false;
    try {
      while (!_disposed && _danmakuQueue.isNotEmpty) {
        final entry = _danmakuQueue.removeAt(0);
        try {
          await repository.cacheDownloadDanmaku(
            entry.job.id,
            durationMs: entry.durationMs,
          );
          updated = true;
        } catch (error) {
          DiaryService.add(
            '[下载] ${entry.job.drama.title} 第 ${entry.job.episode.number} 集弹幕缓存失败：${rawFailureMessage(error)}',
          );
        }
      }
    } finally {
      _cachingDanmaku = false;
    }
    if (updated && !_disposed) await downloads.refresh();
  }

  Future<void> _export(DownloadJob job) async {
    final store = downloads.store;
    final directory =
        PlatformCapabilities.directoryExport && store.windowsAutoExport
        ? store.windowsAutoExportDirectory
        : null;
    final mediaLibrary =
        PlatformCapabilities.mediaLibraryExport && store.autoExport;
    if (!mediaLibrary && directory == null) return;
    try {
      await exportDownload(
        repository,
        job,
        delete: mediaLibrary && store.deleteAfterAutoExport,
        directory: directory,
      );
    } catch (error) {
      DiaryService.add(
        '[下载] ${job.drama.title} 第 ${job.episode.number} 集导出失败：${rawFailureMessage(error)}',
      );
    }
    if (!_disposed) await downloads.refresh();
  }

  Future<double> _duration(String input) async {
    try {
      return (await executor.probe(input)).duration;
    } catch (_) {
      return 0;
    }
  }

  void _cancel() {
    if (_current == null || _cancelled) return;
    _cancelled = true;
    unawaited(executor.cancel());
  }

  void _suspend() {
    _suspended = true;
    _cancel();
  }

  void _resume() {
    _suspended = false;
    _sync();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final ready in _linkExports.values.nonNulls) {
      if (!ready.isCompleted) {
        ready.completeError(AppFailure(tr('用户已切换，请重新操作')));
      }
    }
    _danmakuQueue.clear();
    _retryTimer?.cancel();
    _retryTimer = null;
    downloads.removeListener(_sync);
    _lifecycle?.dispose();
    _cancel();
    super.dispose();
  }
}
