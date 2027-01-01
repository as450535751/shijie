import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as path;

import '../../../app_language.dart';
import '../../../download_merge.dart' show safeFileName;
import '../../../media_pipeline.dart';
import '../../../models.dart';
import 'live_recording_models.dart';
import 'live_recording_session.dart';
import 'live_recording_store.dart';

typedef LiveRecordingExecutorFactory = MediaExecutor Function();
typedef LiveRecordingOpen = Future<void> Function(String path);

class LiveRecordingCenter {
  LiveRecordingCenter({
    required this.catalog,
    LiveRecordingPaths? paths,
    LiveRecordingExecutorFactory? executorFactory,
    this.options = const LiveRecordingOptions(),
  }) : paths = paths ?? LiveRecordingPaths.platform(),
       _executorFactory = executorFactory ?? FFmpegExecutor.new;

  final LiveRecordingCatalog catalog;
  final LiveRecordingPaths paths;
  final LiveRecordingExecutorFactory _executorFactory;
  final LiveRecordingOptions options;
  final StreamController<LiveRecordingEntry> _changes =
      StreamController<LiveRecordingEntry>.broadcast(sync: true);
  final StreamController<LiveRecordingProgress> _progress =
      StreamController<LiveRecordingProgress>.broadcast(sync: true);
  LiveRecordingSession? _active;
  StreamSubscription<LiveRecordingEntry>? _activeChanges;
  StreamSubscription<LiveRecordingProgress>? _activeProgress;
  var _starting = false;
  var _closed = false;

  Stream<LiveRecordingEntry> get changes => _changes.stream;
  Stream<LiveRecordingProgress> get progress => _progress.stream;
  LiveRecordingSession? get activeSession => _active;
  LiveRecordingEntry? get activeEntry => _active?.entry;
  List<LiveRecordingEntry> get entries => catalog.entries;

  Future<void> load() => catalog.load();

  Future<LiveRecordingResult> startManual({
    required LiveRecordingTarget target,
    required LiveMedia media,
    LiveRecordingMediaProvider? acquireMedia,
    LiveRecordingExport? exportSegment,
    bool deleteAfterExport = true,
  }) => start(
    target: target,
    media: media,
    acquireMedia: acquireMedia,
    exportSegment: exportSegment,
    deleteAfterExport: deleteAfterExport,
  );

  Future<LiveRecordingResult> startScheduled({
    required LiveRecordingTarget target,
    required LiveMedia media,
    required DateTime stopAt,
    LiveRecordingMediaProvider? acquireMedia,
    LiveRecordingExport? exportSegment,
    bool deleteAfterExport = true,
  }) => start(
    target: target.copyWith(origin: LiveRecordingOrigin.scheduled),
    media: media,
    options: LiveRecordingOptions(
      maxDuration: options.maxDuration,
      maxBytes: options.maxBytes,
      minFreeBytes: options.minFreeBytes,
      retry: options.retry,
      stopAt: stopAt,
    ),
    acquireMedia: acquireMedia,
    exportSegment: exportSegment,
    deleteAfterExport: deleteAfterExport,
  );

  Future<LiveRecordingResult> start({
    required LiveRecordingTarget target,
    required LiveMedia media,
    LiveRecordingOptions? options,
    LiveRecordingMediaProvider? acquireMedia,
    LiveRecordingExport? exportSegment,
    bool deleteAfterExport = true,
  }) async {
    if (_closed) throw const LiveRecordingConflict('录制中心已关闭');
    if (_starting || _active?.active == true) {
      throw const LiveRecordingConflict('已有直播录制任务正在运行');
    }
    if (!catalog.scope.validFor(target.source)) {
      throw const LiveRecordingAccessLost('当前用户没有录制权限');
    }
    _starting = true;
    try {
      final created = await catalog.create(
        target: target,
        createdAt: DateTime.now(),
        stopAt: options?.stopAt ?? this.options.stopAt,
      );
      final session = LiveRecordingSession(
        catalog: catalog,
        entry: created,
        executor: _executorFactory(),
        paths: paths,
        options: options ?? this.options,
        acquireMedia: acquireMedia,
        exportSegment: exportSegment,
        deleteAfterExport: deleteAfterExport,
      );
      _active = session;
      _activeChanges = session.changes.listen(_emit);
      _activeProgress = session.progress.listen(_emitProgress);
      try {
        return await session.start(media);
      } finally {
        await _activeChanges?.cancel();
        _activeChanges = null;
        await _activeProgress?.cancel();
        _activeProgress = null;
        if (identical(_active, session)) _active = null;
      }
    } finally {
      _starting = false;
    }
  }

  Future<void> stop() => _active?.stop() ?? Future<void>.value();

  Future<void> openEntry(String id, LiveRecordingOpen open) async {
    final file = await localPath(id);
    if (file == null) {
      throw const LiveRecordingStorageError('本地片段不存在，无法打开');
    }
    await open(file);
  }

  Future<LiveRecordingStorageAvailability> storageAvailability() async {
    if (!_canUseCatalog) {
      return const LiveRecordingStorageAvailability(
        supported: false,
        reason: '当前用户没有录制权限',
      );
    }
    final directory = await paths.directoryForUser(catalog.scope.userId);
    return paths.storageAvailability(directory);
  }

  Future<String?> localPath(String id) async {
    _ensureCurrent();
    final entry = catalog.find(id);
    if (entry == null || !catalog.scope.allowsSource(entry.source)) return null;
    for (final segment in entry.segments) {
      if (segment.path.isEmpty) continue;
      final file = File(segment.path);
      if (await file.exists() && await _belongsToUser(file)) return file.path;
    }
    return null;
  }

  Future<List<String>> exportEntry(
    String id,
    LiveRecordingExport exporter, {
    bool deleteAfterExport = true,
  }) async {
    _ensureCurrent();
    final entry = catalog.find(id);
    if (entry == null || !catalog.scope.allowsSource(entry.source)) {
      throw const LiveRecordingAccessLost('当前用户无权导出此录制');
    }
    if (entry.state == LiveRecordingState.recording ||
        entry.state == LiveRecordingState.retrying ||
        entry.state == LiveRecordingState.stopping) {
      throw const LiveRecordingConflict('录制尚未结束，暂不能导出');
    }
    final exported = <String>[];
    final segments = <LiveRecordingSegment>[];
    for (final segment in entry.segments) {
      if (segment.exportedPath.isNotEmpty) {
        exported.add(segment.exportedPath);
        segments.add(segment);
        continue;
      }
      if (segment.path.isEmpty) {
        segments.add(segment);
        continue;
      }
      final file = File(segment.path);
      if (!await file.exists() || !await _belongsToUser(file)) {
        segments.add(
          segment.copyWith(
            state: LiveRecordingSegmentState.invalid,
            failure: tr('本地片段不存在，无法导出'),
          ),
        );
        continue;
      }
      try {
        final target = await exporter(
          file,
          '${safeFileName(entry.title)}-${safeFileName(entry.id)}-part${segment.sequence}.mkv',
        );
        if (deleteAfterExport) await file.delete();
        exported.add(target);
        segments.add(
          segment.copyWith(
            state: LiveRecordingSegmentState.exported,
            exportedPath: target,
            failure: '',
          ),
        );
      } catch (_) {
        segments.add(segment.copyWith(failure: tr('导出失败，已保留本地片段')));
      }
    }
    await catalog.replace(entry.copyWith(segments: segments));
    return exported;
  }

  Future<bool> deleteEntry(String id, {required bool confirmed}) async {
    _ensureCurrent();
    if (!confirmed) {
      throw const LiveRecordingConflict('删除录制前需要用户确认');
    }
    final entry = catalog.find(id);
    if (entry == null) return false;
    if (_active?.entry.id == id) {
      throw const LiveRecordingConflict('录制任务正在运行，暂不能删除');
    }
    for (final segment in entry.segments) {
      if (segment.path.isEmpty) continue;
      final file = File(segment.path);
      if (await file.exists() && await _belongsToUser(file)) {
        if (!catalog.scope.validFor(entry.source)) {
          throw const LiveRecordingAccessLost('当前用户没有此操作权限');
        }
        await file.delete();
      }
      final lock = File('${segment.path}.lock');
      if (await lock.exists() && await _belongsToUser(lock)) {
        if (!catalog.scope.validFor(entry.source)) {
          throw const LiveRecordingAccessLost('当前用户没有此操作权限');
        }
        await lock.delete();
      }
    }
    return catalog.delete(id);
  }

  Future<void> dispose() async {
    if (_closed) return;
    _closed = true;
    final active = _active;
    await active?.stop();
    await active?.operation;
    await _activeChanges?.cancel();
    await _activeProgress?.cancel();
    await _changes.close();
    await _progress.close();
  }

  bool get _canUseCatalog =>
      catalog.scope.canRecord &&
      catalog.scope.isCurrent() &&
      catalog.scope.userId.isNotEmpty;

  void _ensureCurrent() {
    if (!_canUseCatalog) {
      throw const LiveRecordingAccessLost('当前用户已变更，请重新操作');
    }
  }

  Future<bool> _belongsToUser(File file) async {
    final directory = await paths.directoryForUser(catalog.scope.userId);
    return path.isWithin(directory.path, file.path);
  }

  void _emit(LiveRecordingEntry entry) {
    if (!_changes.isClosed) _changes.add(entry);
  }

  void _emitProgress(LiveRecordingProgress value) {
    if (!_progress.isClosed) _progress.add(value);
  }
}
