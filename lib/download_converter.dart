import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as path;

import 'core_bridge.dart';
import 'diary_service.dart';
import 'download_export.dart';
import 'download_overview.dart';
import 'media_pipeline.dart';
import 'models.dart';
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
  final _skipped = <String>{};
  final _danmakuQueue = <({DownloadJob job, int durationMs})>[];
  String? _current;
  double? _progress;
  bool _cachingDanmaku = false;
  bool _cancelled = false, _suspended = false, _disposed = false;

  double? progressOf(String id) => id == _current ? _progress : null;

  static List<String> arguments(
    DownloadConversion work, {
    bool transcode = false,
  }) => [
    if (work.key.isNotEmpty) ...['-decryption_key', work.key],
    if (path.extension(work.input).toLowerCase() == '.m3u8') ...[
      '-allowed_extensions',
      'ALL',
      '-extension_picky',
      '0',
    ],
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
    _skipped.removeWhere(
      (id) => !downloads.jobs.any((job) => job.id == id && job.converting),
    );
    final current = _current;
    if (current != null) {
      if (!downloads.jobs.any((job) => job.id == current && job.converting)) {
        _cancel();
      }
      return;
    }
    if (_suspended || _disposed) return;
    DownloadJob? next;
    for (final job in downloads.jobs) {
      if (!job.converting || _skipped.contains(job.id)) continue;
      if (next == null ||
          job.created < next.created ||
          job.created == next.created &&
              job.episode.number < next.episode.number) {
        next = job;
      }
    }
    if (next != null) unawaited(_convert(next));
  }

  Future<void> _convert(DownloadJob job) async {
    _current = job.id;
    _progress = 0;
    _cancelled = false;
    notifyListeners();
    final profileEpoch = downloads.store.profileEpoch;
    var result = 'cancel';
    var durationMs = 0;
    var committed = false;
    try {
      final DownloadConversion work;
      try {
        work = await repository.beginConversion(job.id);
      } catch (_) {
        _skipped.add(job.id);
        rethrow;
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
          '[下载] ${job.drama.title} 第 ${job.episode.number} 集转换失败：$error',
        );
      }
    } finally {
      try {
        await repository.finishConversion(
          job.id,
          result,
          durationMs: durationMs,
        );
        committed = result == 'done';
      } catch (_) {}
      _current = null;
      _progress = null;
      if (!_disposed) {
        notifyListeners();
        await downloads.refresh();
        _sync();
      }
    }
    final store = downloads.store;
    if (committed && !_disposed && profileEpoch == store.profileEpoch) {
      final autoDeletes =
          PlatformCapabilities.mediaLibraryExport &&
          store.autoExport &&
          store.deleteAfterAutoExport;
      if (!autoDeletes &&
          store.downloadPreferences.downloadDanmaku &&
          SourceSite.byId(job.drama.source).danmaku) {
        _enqueueDanmakuCache(job, durationMs);
      }
      await _export(job);
    }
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
            '[下载] ${entry.job.drama.title} 第 ${entry.job.episode.number} 集弹幕缓存失败：$error',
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
        '[下载] ${job.drama.title} 第 ${job.episode.number} 集导出失败：$error',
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
    _danmakuQueue.clear();
    downloads.removeListener(_sync);
    _lifecycle?.dispose();
    _cancel();
    super.dispose();
  }
}
