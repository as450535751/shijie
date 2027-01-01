import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../../../app_language.dart';
import '../../../download_merge.dart' show safeFileName;
import '../../../media_pipeline.dart';
import '../../../models.dart';
import 'live_recording_models.dart';
import 'live_recording_store.dart';

typedef LiveRecordingMediaProvider = Future<LiveMedia?> Function();
typedef LiveRecordingExport = Future<String> Function(File file, String name);
typedef LiveRecordingClock = DateTime Function();
typedef LiveRecordingWait = Future<void> Function(Duration duration);
typedef LiveRecordingStorageProbe =
    Future<LiveRecordingStorageAvailability> Function(Directory directory);

class LiveRecordingPaths {
  LiveRecordingPaths({required this.directoryForUser, this.storageProbe});

  final Future<Directory> Function(String userId) directoryForUser;
  final LiveRecordingStorageProbe? storageProbe;

  factory LiveRecordingPaths.platform() => LiveRecordingPaths(
    directoryForUser: (userId) async {
      final base = !Platform.isAndroid && !Platform.isIOS
          ? await getDownloadsDirectory()
          : null;
      final root = base ?? await getApplicationDocumentsDirectory();
      return Directory(
        path.join(root.path, 'Live Recordings', safeFileName(userId)),
      );
    },
  );

  Future<LiveRecordingStorageAvailability> storageAvailability(
    Directory directory,
  ) async {
    final probe = storageProbe;
    if (probe == null) {
      return const LiveRecordingStorageAvailability(
        supported: false,
        reason: '当前平台无法查询可用存储空间',
      );
    }
    return probe(directory);
  }
}

class LiveRecordingSession {
  LiveRecordingSession({
    required this.catalog,
    required this.entry,
    required this.executor,
    required this.paths,
    this.options = const LiveRecordingOptions(),
    this.acquireMedia,
    this.exportSegment,
    this.deleteAfterExport = true,
    LiveRecordingClock? clock,
    LiveRecordingWait? wait,
  }) : _now = clock ?? DateTime.now,
       _wait = wait ?? ((duration) => Future<void>.delayed(duration));

  final LiveRecordingCatalog catalog;
  final MediaExecutor executor;
  final LiveRecordingPaths paths;
  final LiveRecordingOptions options;
  final LiveRecordingMediaProvider? acquireMedia;
  final LiveRecordingExport? exportSegment;
  final bool deleteAfterExport;
  final LiveRecordingClock _now;
  final LiveRecordingWait _wait;
  final StreamController<LiveRecordingEntry> _changes =
      StreamController<LiveRecordingEntry>.broadcast(sync: true);
  final StreamController<LiveRecordingProgress> _progress =
      StreamController<LiveRecordingProgress>.broadcast(sync: true);
  final Completer<void> _stopSignal = Completer<void>();

  LiveRecordingEntry entry;
  var _storage = const LiveRecordingStorageAvailability(supported: false);
  String _currentPath = '';
  Future<LiveRecordingResult>? _run;
  bool _stopRequested = false;
  bool _closed = false;
  MediaExecutor? _activeExecutor;

  Stream<LiveRecordingEntry> get changes => _changes.stream;
  Stream<LiveRecordingProgress> get progress => _progress.stream;
  bool get active => _run != null && !_closed;
  bool get stopRequested => _stopRequested;
  Future<LiveRecordingResult>? get operation => _run;

  Future<LiveRecordingResult> start(LiveMedia media) {
    if (_closed) {
      return Future<LiveRecordingResult>.error(
        const LiveRecordingConflict('录制任务已结束'),
      );
    }
    final existing = _run;
    if (existing != null) return existing;
    return _run = _runRecording(media);
  }

  Future<void> stop() async {
    if (!_stopRequested) {
      _stopRequested = true;
      if (!_stopSignal.isCompleted) _stopSignal.complete();
      if (!entry.terminal) {
        final stopping = entry.copyWith(
          state: LiveRecordingState.stopping,
          failure: tr('用户主动停止录制'),
        );
        try {
          await _save(stopping);
        } on LiveRecordingAccessLost {
          entry = stopping;
        } on LiveRecordingStorageError {
          entry = stopping;
        }
      }
    }
    await _activeExecutor?.cancel();
  }

  Future<LiveRecordingResult> _runRecording(LiveMedia initial) async {
    var media = initial;
    var retryAttempt = 0;
    var totalDuration = Duration.zero;
    var totalBytes = 0;
    var sequence = 0;
    var gapBefore = Duration.zero;
    DateTime? lastEndedAt;

    try {
      await _save(entry.copyWith(state: LiveRecordingState.recording));
      while (true) {
        final stopReason = _stopReason(totalDuration, totalBytes);
        if (stopReason != null) {
          return await _finish(stopReason.state, stopReason.message);
        }
        final directory = await paths.directoryForUser(entry.userId);
        await directory.create(recursive: true);
        final storage = await paths.storageAvailability(directory);
        _storage = storage;
        if (storage.supported &&
            storage.availableBytes != null &&
            storage.availableBytes! < options.minFreeBytes) {
          return await _finish(LiveRecordingState.failed, tr('可用存储空间不足，已停止录制'));
        }
        final remainingDuration = _remainingDuration(totalDuration);
        final remainingBytes = options.maxBytes - totalBytes;
        if (remainingDuration <= Duration.zero || remainingBytes <= 0) {
          return await _finish(LiveRecordingState.completed, tr('已达到录制上限'));
        }
        final reserved = await _reserve(directory, sequence + 1);
        final interrupted = _stopReason(totalDuration, totalBytes);
        if (interrupted != null) {
          await _delete(reserved.lock);
          return await _finish(interrupted.state, interrupted.message);
        }
        _currentPath = reserved.file.path;
        _emitProgress(
          recorded: totalDuration,
          currentSegment: Duration.zero,
          bytes: totalBytes,
          currentSegmentBytes: 0,
          retryAttempt: retryAttempt,
        );
        final startedAt = _now();
        Object? runError;
        try {
          _activeExecutor = executor;
          await executor.run(
            _arguments(
              media,
              reserved.file.path,
              remainingDuration,
              remainingBytes,
            ),
            duration: remainingDuration.inMilliseconds / 1000,
            progress: (value) {
              final current = Duration(
                milliseconds: (remainingDuration.inMilliseconds * value)
                    .round(),
              );
              _emitProgress(
                recorded: totalDuration + current,
                currentSegment: current,
                bytes: totalBytes,
                currentSegmentBytes: 0,
                retryAttempt: retryAttempt,
              );
            },
          );
        } catch (error) {
          runError = error;
        } finally {
          _activeExecutor = null;
          await _delete(reserved.lock);
          _currentPath = '';
        }
        final endedAt = _now();
        final verified = await _verify(reserved.file);
        if (verified == null) {
          await _delete(reserved.file);
        } else {
          sequence++;
          totalDuration += verified.duration;
          totalBytes += verified.bytes;
          var segment = LiveRecordingSegment(
            sequence: sequence,
            path: reserved.file.path,
            startedAt: startedAt,
            endedAt: endedAt,
            duration: verified.duration,
            bytes: verified.bytes,
            state: LiveRecordingSegmentState.verified,
            gapBefore: gapBefore,
          );
          if (_accessValid) segment = await _export(segment, reserved.file);
          final segments = [...entry.segments, segment];
          await _save(
            entry.copyWith(
              segments: segments,
              state: LiveRecordingState.recording,
              failure: '',
            ),
          );
          lastEndedAt = endedAt;
          gapBefore = Duration.zero;
        }

        final limit = _stopReason(totalDuration, totalBytes);
        if (limit != null) {
          return await _finish(limit.state, limit.message);
        }
        if (_stopRequested) {
          return await _finish(LiveRecordingState.cancelled, tr('用户主动停止录制'));
        }
        if (!_accessValid) {
          return await _finish(LiveRecordingState.blocked, tr('录制权限已失效，已停止录制'));
        }
        if (acquireMedia == null) {
          if (verified == null && entry.segments.isEmpty) {
            return await _finish(
              LiveRecordingState.failed,
              tr('录制失败，直播线路未生成可播放的文件'),
            );
          }
          return await _finish(
            LiveRecordingState.completed,
            runError == null ? '' : tr('直播线路中断，已保留已完成片段'),
          );
        }
        retryAttempt++;
        if (retryAttempt > options.retry.maxAttempts) {
          final message = tr('直播线路多次中断，已停止续录');
          return await _finish(
            entry.hasPlayableSegment
                ? LiveRecordingState.completed
                : LiveRecordingState.failed,
            message,
          );
        }
        final delay = options.retry.delayFor(retryAttempt);
        await _save(
          entry.copyWith(
            state: LiveRecordingState.retrying,
            retryAttempt: retryAttempt,
            failure: runError == null
                ? tr('直播线路已结束，正在重新获取')
                : tr('直播线路中断，正在重新获取'),
          ),
        );
        await _waitForRetry(delay);
        if (_stopRequested) {
          return await _finish(LiveRecordingState.cancelled, tr('用户主动停止录制'));
        }
        if (!_accessValid) {
          return await _finish(LiveRecordingState.blocked, tr('录制权限已失效，已停止录制'));
        }
        try {
          final next = await acquireMedia!();
          media = next ?? const LiveMedia(url: '');
        } catch (_) {
          return await _finish(
            entry.hasPlayableSegment
                ? LiveRecordingState.completed
                : LiveRecordingState.failed,
            tr('重新获取直播线路失败'),
          );
        }
        if (media.url.trim().isEmpty) {
          return await _finish(
            entry.hasPlayableSegment
                ? LiveRecordingState.completed
                : LiveRecordingState.failed,
            tr('直播已结束或未返回可录制的线路'),
          );
        }
        gapBefore = lastEndedAt == null
            ? Duration.zero
            : _now().difference(lastEndedAt);
        if (gapBefore.isNegative) gapBefore = Duration.zero;
      }
    } catch (error) {
      final lost = error is LiveRecordingAccessLost;
      return await _finish(
        lost
            ? LiveRecordingState.blocked
            : entry.hasPlayableSegment
            ? LiveRecordingState.completed
            : LiveRecordingState.failed,
        lost ? tr('录制权限已失效，已停止录制') : tr('录制操作失败，请检查文件和权限'),
      );
    } finally {
      _activeExecutor = null;
      _closed = true;
      await _changes.close();
      await _progress.close();
    }
  }

  Future<LiveRecordingSegment> _export(
    LiveRecordingSegment segment,
    File file,
  ) async {
    final exporter = exportSegment;
    if (exporter == null) return segment;
    try {
      final exportedPath = await exporter(
        file,
        '${safeFileName(entry.title)}-${safeFileName(entry.id)}-part${segment.sequence}.mkv',
      );
      if (deleteAfterExport) {
        await _delete(file);
      }
      return segment.copyWith(
        state: LiveRecordingSegmentState.exported,
        exportedPath: exportedPath,
      );
    } catch (_) {
      return segment.copyWith(failure: tr('导出失败，已保留本地片段'));
    }
  }

  Future<_ReservedSegment> _reserve(Directory directory, int sequence) async {
    final stem =
        '${safeFileName(entry.title)}-${safeFileName(entry.id)}-part${sequence.toString().padLeft(3, '0')}';
    for (var suffix = 0; suffix < 10000; suffix++) {
      final name = suffix == 0 ? '$stem.mkv' : '$stem-$suffix.mkv';
      final file = File(path.join(directory.path, name));
      final lock = File('${file.path}.lock');
      try {
        await lock.create(exclusive: true);
        if (await file.exists()) {
          await _delete(lock);
          continue;
        }
        return _ReservedSegment(file, lock);
      } on FileSystemException {
        continue;
      }
    }
    throw const LiveRecordingStorageError('无法创建不重复的录制片段文件');
  }

  Future<_VerifiedSegment?> _verify(File file) async {
    try {
      if (!await file.exists()) return null;
      final bytes = await file.length();
      if (bytes <= 0) return null;
      final probe = await executor.probe(file.path);
      verifyMediaDuration(probe, 0);
      final milliseconds = (probe.duration * 1000).round();
      if (milliseconds <= 0) return null;
      return _VerifiedSegment(
        duration: Duration(milliseconds: milliseconds),
        bytes: bytes,
      );
    } catch (_) {
      return null;
    }
  }

  List<String> _arguments(
    LiveMedia media,
    String output,
    Duration remainingDuration,
    int remainingBytes,
  ) {
    final headers = [
      for (final entry in media.headers.entries)
        if (RegExp(r'^[A-Za-z0-9-]+$').hasMatch(entry.key) &&
            !entry.value.contains(RegExp(r'[\r\n\x00]')))
          '${entry.key}: ${entry.value}\r\n',
    ].join();
    final http = Uri.tryParse(media.url)?.scheme.startsWith('http') == true;
    final seconds = remainingDuration.inMilliseconds / 1000;
    return [
      '-loglevel',
      'quiet',
      '-protocol_whitelist',
      'http,https,tcp,tls,crypto,rtmp,rtmps',
      '-rw_timeout',
      '15000000',
      if (http && headers.isNotEmpty) ...['-headers', headers],
      '-i',
      media.url,
      '-map',
      '0:v:0?',
      '-map',
      '0:a:0?',
      '-c',
      'copy',
      '-t',
      '$seconds',
      '-fs',
      '$remainingBytes',
      output,
    ];
  }

  Duration _remainingDuration(Duration recorded) {
    var remaining = options.maxDuration - recorded;
    final stopAt = options.stopAt;
    if (stopAt != null) {
      final untilStop = stopAt.difference(_now());
      if (untilStop < remaining) remaining = untilStop;
    }
    return remaining;
  }

  ({LiveRecordingState state, String message})? _stopReason(
    Duration totalDuration,
    int totalBytes,
  ) {
    if (_stopRequested) {
      return (state: LiveRecordingState.cancelled, message: tr('用户主动停止录制'));
    }
    if (!_accessValid) {
      return (state: LiveRecordingState.blocked, message: tr('录制权限已失效，已停止录制'));
    }
    final stopAt = options.stopAt;
    if (stopAt != null && _now().compareTo(stopAt) >= 0) {
      return (state: LiveRecordingState.completed, message: tr('已到达预约停止时间'));
    }
    if (totalDuration >= options.maxDuration ||
        totalBytes >= options.maxBytes) {
      return (state: LiveRecordingState.completed, message: tr('已达到录制上限'));
    }
    return null;
  }

  bool get _accessValid =>
      catalog.scope.validFor(entry.source) &&
      entry.userId == catalog.scope.userId &&
      entry.profileEpoch == catalog.scope.profileEpoch;

  Future<void> _waitForRetry(Duration delay) async {
    if (delay <= Duration.zero) return;
    await Future.any([_wait(delay), _stopSignal.future]);
  }

  Future<void> _save(LiveRecordingEntry value) async {
    entry = value;
    await catalog.replace(value);
    if (!_changes.isClosed) _changes.add(value);
    _emitProgress(
      recorded: value.duration,
      currentSegment: Duration.zero,
      bytes: value.bytes,
      currentSegmentBytes: 0,
      retryAttempt: value.retryAttempt,
    );
  }

  void _emitProgress({
    required Duration recorded,
    required Duration currentSegment,
    required int bytes,
    required int currentSegmentBytes,
    required int retryAttempt,
  }) {
    if (_progress.isClosed) return;
    _progress.add(
      LiveRecordingProgress(
        entry: entry,
        recorded: recorded,
        currentSegment: currentSegment,
        bytes: bytes,
        currentSegmentBytes: currentSegmentBytes,
        retryAttempt: retryAttempt,
        currentPath: _currentPath,
        storage: _storage,
        limit: options.maxDuration,
      ),
    );
  }

  Future<void> _delete(File file) async {
    try {
      await file.delete();
    } catch (_) {}
  }

  Future<LiveRecordingResult> _finish(
    LiveRecordingState state,
    String failure,
  ) async {
    final value = entry.copyWith(
      state: state,
      endedAt: _now(),
      failure: failure,
    );
    try {
      await _save(value);
    } on LiveRecordingAccessLost {
      entry = value;
    } on LiveRecordingStorageError {
      entry = value;
    }
    return LiveRecordingResult(entry: value, failure: failure);
  }
}

class _ReservedSegment {
  const _ReservedSegment(this.file, this.lock);

  final File file;
  final File lock;
}

class _VerifiedSegment {
  const _VerifiedSegment({required this.duration, required this.bytes});

  final Duration duration;
  final int bytes;
}
