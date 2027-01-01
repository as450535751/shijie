import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import '../../../app_language.dart';
import '../../../core_bridge.dart';
import '../../../local_store.dart';
import '../../../media_pipeline.dart';
import '../../../models.dart';
import '../live_library.dart';
import '../live_recorder.dart';
import '../schedule/live_schedule.dart';
import 'directory_access.dart';

final class LiveManualRecordingRequest {
  Future<void> Function()? _stop;
  bool _used = false;
  bool _cancelled = false;

  Future<void> cancel() {
    _cancelled = true;
    return _stop?.call() ?? Future.value();
  }
}

class LiveDirectoryService extends ChangeNotifier {
  LiveDirectoryService({
    required LocalStore store,
    required this.repository,
    required this.termsVersion,
    this.conflictReason,
    LiveRecordingPaths? paths,
    LiveRecordingExecutorFactory? executorFactory,
    bool? recordingSupported,
  }) : access = LiveDirectoryAccess(store),
       profileId = store.profile.id,
       recordingSupported =
           recordingSupported ??
           (Platform.isAndroid ||
               Platform.isIOS ||
               Platform.isMacOS ||
               Platform.isWindows ||
               Platform.isLinux) {
    final scope = LiveRecordingScope(
      userId: profileId,
      profileEpoch: access.epoch,
      isCurrent: () => canRecord,
      allowsSource: access.allowsSource,
    );
    _center = LiveRecordingCenter(
      catalog: LiveRecordingCatalog(
        scope: scope,
        persistence: CallbackLiveRecordingPersistence(
          readIndex: _read,
          writeIndex: _write,
        ),
      ),
      paths: paths,
      executorFactory: () => _AuthorizedExecutor(
        (executorFactory ?? FFmpegExecutor.new)(),
        _task!.valid,
      ),
      options: LiveRecordingPreferences.fromJson(
        store.liveLibrary[LiveRecordingPreferences.storageKey],
      ).toOptions(),
    );
    _changes = _center.changes.listen((entry) {
      final task = _task;
      if (task != null && !task.started.isCompleted) {
        task.started.complete(task.valid() && !entry.terminal);
        if (!task.valid() && !entry.terminal) {
          unawaited(_center.activeSession?.stop().catchError((Object _) {}));
        }
      }
      _notify();
    });
    _progress = _center.progress.listen((value) {
      _latest = value;
      _notify();
    });
    store.addListener(_environmentChanged);
  }

  final LiveDirectoryAccess access;
  final AppRepository repository;
  final int termsVersion;
  final String profileId;
  final bool recordingSupported;
  final String? Function()? conflictReason;
  late final LiveRecordingCenter _center;
  late final StreamSubscription<LiveRecordingEntry> _changes;
  late final StreamSubscription<LiveRecordingProgress> _progress;
  LiveRecordingProgress? _latest;
  _RecordingTask? _task;
  bool _multiview = false;
  bool _closed = false;
  bool _editing = false;
  final _replayConflicts = <bool Function()>{};

  void addReplayGuard(bool Function() conflicts) =>
      _replayConflicts.add(conflicts);

  void removeReplayGuard(bool Function() conflicts) =>
      _replayConflicts.remove(conflicts);

  late final recorder = LiveScheduleRecorder(
    allows: allowsRecording,
    start: _scheduled,
  );

  bool get current =>
      !_closed &&
      access.current &&
      access.store.profile.id == profileId &&
      access.store.acceptedTerms >= termsVersion;

  bool get canRecord =>
      current && recordingSupported && access.store.canDownload;
  bool get busy => _task != null;
  bool get multiview => _multiview;
  bool get editing => _editing;
  LiveRecordingProgress? get progress {
    final value = _latest;
    return value != null && active?.id == value.entry.id ? value : null;
  }

  double? get progressFraction {
    final value = progress;
    if (value == null) return null;
    final deadline = value.entry.stopAt;
    final duration = deadline?.difference(value.entry.createdAt);
    if (duration == null ||
        duration <= Duration.zero ||
        duration > value.limit) {
      return value.fraction;
    }
    return (value.recorded.inMicroseconds / duration.inMicroseconds).clamp(
      0,
      1,
    );
  }

  LiveRecordingEntry? get active {
    final entry = _center.activeEntry;
    return entry != null && canRecord && access.allowsSource(entry.source)
        ? entry
        : null;
  }

  List<LiveRecordingEntry> get entries => canRecord
      ? _center.entries
            .where((entry) => access.allowsSource(entry.source))
            .toList()
      : const [];

  bool allowsRecording(LiveChannel channel) =>
      canRecord && access.playable(channel);

  String? get multiviewConflict {
    if (!current) return tr('当前用户已变更，请重试');
    if (busy) return tr('录制中暂不能开启多画面');
    return conflictReason?.call();
  }

  Future<bool> withMultiview(Future<void> Function() open) async {
    if (_multiview || multiviewConflict != null) return false;
    _multiview = true;
    try {
      await open();
      return true;
    } finally {
      _multiview = false;
    }
  }

  Future<Object?> _read(String key, String userId) async {
    _checkOwner(key, userId);
    final raw = await access.store.readLiveRecordingIndex(userId, access.epoch);
    _checkOwner(key, userId);
    if (raw == null) return null;
    if (raw is! Map || raw['version'] != 1 || raw['entries'] is! List) {
      throw const LiveRecordingStorageError('无法读取录制索引');
    }
    final entries = <Map<String, dynamic>>[];
    final ids = <String>{};
    for (final row in (raw['entries'] as List).whereType<Map>()) {
      if (row['userId'] != userId || row['id'] is! String) continue;
      final entry = LiveRecordingEntry.fromJson({
        ...Map<String, dynamic>.from(row),
        'profileEpoch': access.epoch,
      });
      if (entry.id.isEmpty || !ids.add(entry.id)) continue;
      entries.add(
        (entry.terminal
                ? entry
                : entry.copyWith(
                    state: LiveRecordingState.failed,
                    failure: tr('上次录制中断'),
                  ))
            .toJson(),
      );
    }
    return entries;
  }

  void _checkOwner(String key, String userId) {
    if (key != LiveRecordingPersistence.indexKey ||
        !canRecord ||
        userId != profileId) {
      throw const LiveRecordingAccessLost('当前用户已变更，请重试');
    }
  }

  Future<void> _write(String key, String userId, Object? value) async {
    _checkOwner(key, userId);
    try {
      await access.store.writeLiveRecordingIndex(userId, access.epoch, value);
    } catch (_) {
      throw const LiveRecordingStorageError('无法保存录制索引');
    }
    _checkOwner(key, userId);
  }

  Future<LiveRecordingStorageAvailability> load() async {
    if (!canRecord) throw const LiveRecordingAccessLost('当前用户没有录制权限');
    await _center.load();
    _notify();
    return _center.storageAvailability();
  }

  Future<LiveScheduleStart> startManual(
    LiveChannel channel, {
    String quality = '',
    DateTime? stopAt,
    LiveManualRecordingRequest? request,
  }) => _start(
    channel,
    manual: request,
    title: channel.room.name,
    stopAt: stopAt,
    resolve: () async {
      if (channel.source == importedLiveSource) {
        return LiveMedia(url: channel.url, headers: channel.headers);
      }
      return repository.liveRecordingMedia(
        channel.source,
        channel.room.id,
        quality: quality,
      );
    },
  );

  Future<LiveScheduleStart> _scheduled(LiveScheduleRequest request) async {
    if (request.profileEpoch != access.epoch ||
        request.profileId != profileId) {
      return LiveScheduleRefusal.denied;
    }
    return _start(
      request.channel,
      title: '${request.channel.room.name} · ${request.programme.title}',
      stopAt: request.stopAt,
      resolve: request.resolveMedia,
      request: request,
    );
  }

  Future<LiveScheduleStart> _start(
    LiveChannel channel, {
    required String title,
    required DateTime? stopAt,
    required LiveRecordingMediaProvider resolve,
    LiveScheduleRequest? request,
    LiveManualRecordingRequest? manual,
  }) async {
    bool allowed() =>
        allowsRecording(channel) &&
        manual?._cancelled != true &&
        (request?.isCurrent() ?? true) &&
        (stopAt == null || stopAt.isAfter(DateTime.now()));
    if (!allowed() || manual?._used == true) return LiveScheduleRefusal.denied;
    if (busy || _multiview || _replayConflicts.any((guard) => guard())) {
      return LiveScheduleRefusal.busy;
    }
    final task = _task = _RecordingTask(allowed, manual);
    if (manual != null) {
      manual._used = true;
      manual._stop = () => _stop(task);
    }
    if (stopAt != null) {
      task.deadline = Timer(
        stopAt.difference(DateTime.now()),
        () => unawaited(_stop(task).catchError((Object _) {})),
      );
    }
    if (request != null) {
      unawaited(
        request.cancelled.then((_) => _stop(task)).catchError((Object _) {}),
      );
    }
    _notify();
    Future<LiveMedia?> acquire() async {
      if (!task.valid()) return null;
      try {
        final media = await Future.any([
          resolve().timeout(const Duration(seconds: 20)),
          task.cancelled.future.then<LiveMedia?>((_) => null),
        ]);
        if (media == null || !task.valid()) return null;
        return [media, ...media.variants].where((item) {
          final uri = Uri.tryParse(item.url);
          return uri != null &&
              uri.host.isNotEmpty &&
              uri.userInfo.isEmpty &&
              const {'http', 'https', 'rtmp', 'rtmps'}.contains(uri.scheme);
        }).firstOrNull;
      } catch (_) {
        return null;
      }
    }

    final media = await acquire();
    if (media == null || !task.valid()) {
      final refusal = task.valid()
          ? LiveScheduleRefusal.unavailable
          : LiveScheduleRefusal.denied;
      _finish(task, false);
      return refusal;
    }
    final target = LiveRecordingTarget(
      source: channel.source,
      roomId: channel.room.id,
      title: title,
    );
    task.admitted = true;
    final operation = request != null
        ? _center.startScheduled(
            target: target,
            media: media,
            stopAt: request.stopAt,
            acquireMedia: acquire,
          )
        : stopAt == null
        ? _center.startManual(
            target: target,
            media: media,
            acquireMedia: acquire,
          )
        : _center.start(
            target: target,
            media: media,
            options: LiveRecordingPreferences.fromJson(
              access.store.liveLibrary[LiveRecordingPreferences.storageKey],
            ).toOptions(stopAt: stopAt),
            acquireMedia: acquire,
          );
    unawaited(
      operation.then(
        (result) => _finish(task, result.hasPlayableSegment || task.stopping),
        onError: (Object _) => _finish(task, false),
      ),
    );
    if (!await task.started.future) return LiveScheduleRefusal.unavailable;
    return LiveScheduleLease(
      stop: () => _stop(task),
      finished: task.done.future.then((ok) {
        if (!ok) throw const LiveRecordingStorageError('录制请求失败，请检查录制中心');
      }),
    );
  }

  Future<void> stop() async {
    if (_task case final task?) await _stop(task);
  }

  Future<void> _stop(_RecordingTask task) async {
    if (!identical(_task, task)) return;
    if (!task.stopping) {
      task.cancelled.complete();
      if (!task.admitted) {
        _finish(task, false);
        return;
      }
      final session = _center.activeSession;
      if (session != null) await session.stop();
    }
    await task.done.future;
  }

  void _finish(_RecordingTask task, bool ok) {
    task.deadline?.cancel();
    task.manual?._stop = null;
    if (!task.started.isCompleted) task.started.complete(false);
    if (!task.done.isCompleted) task.done.complete(ok);
    if (identical(_task, task)) {
      _task = null;
      _latest = null;
      _notify();
    }
  }

  void _environmentChanged() {
    if (_task case final task? when !task.valid() && !task.stopping) {
      unawaited(_stop(task).catchError((Object _) {}));
    }
    _notify();
  }

  void _notify() {
    if (!_closed) notifyListeners();
  }

  bool _accessible(LiveRecordingEntry entry) =>
      canRecord &&
      entry.userId == profileId &&
      entry.profileEpoch == access.epoch &&
      access.allowsSource(entry.source) &&
      entry.terminal &&
      active?.id != entry.id &&
      identical(_center.catalog.find(entry.id), entry);

  Future<bool> _owned(File file) async {
    final dir = await _center.paths.directoryForUser(profileId);
    return path.isAbsolute(file.path) &&
        path.equals(path.dirname(path.normalize(file.path)), dir.path) &&
        path.extension(file.path) == '.mkv' &&
        !await FileSystemEntity.isLink(dir.path) &&
        !await FileSystemEntity.isLink(file.path);
  }

  Future<T> _edit<T>(
    LiveRecordingEntry entry,
    Future<T> Function() action,
  ) async {
    if (_editing || !_accessible(entry)) {
      throw const LiveRecordingAccessLost('当前用户已变更，请重试');
    }
    _editing = true;
    _notify();
    try {
      for (final segment in entry.segments) {
        if (!await _owned(File(segment.path))) {
          throw const LiveRecordingAccessLost('当前用户没有此操作权限');
        }
      }
      if (!_accessible(entry)) {
        throw const LiveRecordingAccessLost('当前用户已变更，请重试');
      }
      return await action();
    } finally {
      _editing = false;
      _notify();
    }
  }

  Future<void> openSegment(
    LiveRecordingEntry entry,
    LiveRecordingSegment segment,
    LiveRecordingOpen open,
  ) => _edit(entry, () async {
    if (!entry.segments.contains(segment) ||
        !await File(segment.path).exists() ||
        !_accessible(entry)) {
      throw const LiveRecordingStorageError('本地片段不存在，无法打开');
    }
    await open(segment.path);
  });

  Future<bool> export(LiveRecordingEntry entry, LiveRecordingExport exporter) =>
      _edit(entry, () async {
        final results = await _center.exportEntry(entry.id, (file, name) async {
          if (!await _owned(file) || !_accessible(entry)) {
            throw const LiveRecordingAccessLost('当前用户没有此操作权限');
          }
          try {
            return await exporter(file, name);
          } catch (_) {
            throw const LiveRecordingStorageError('导出失败');
          }
        }, deleteAfterExport: false);
        return results.isNotEmpty && results.length == entry.segments.length;
      });

  Future<bool> delete(LiveRecordingEntry entry, {required bool confirmed}) =>
      _edit(entry, () => _center.deleteEntry(entry.id, confirmed: confirmed));

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _replayConflicts.clear();
    access.store.removeListener(_environmentChanged);
    await _changes.cancel();
    await _progress.cancel();
    try {
      await stop();
    } finally {
      await _center.dispose();
      super.dispose();
    }
  }
}

class _RecordingTask {
  _RecordingTask(this.allowed, this.manual);

  final bool Function() allowed;
  final LiveManualRecordingRequest? manual;
  bool admitted = false;
  final started = Completer<bool>();
  final done = Completer<bool>();
  final cancelled = Completer<void>();
  Timer? deadline;

  bool get stopping => cancelled.isCompleted;
  bool valid() => !stopping && allowed();
}

class _AuthorizedExecutor implements MediaExecutor {
  _AuthorizedExecutor(this.delegate, this.valid);

  final MediaExecutor delegate;
  final bool Function() valid;

  @override
  Future<void> cancel() => delegate.cancel();

  @override
  Future<MediaProbe> probe(String file) => delegate.probe(file);

  @override
  Future<void> run(
    List<String> arguments, {
    double duration = 0,
    void Function(double)? progress,
  }) async {
    if (!valid()) throw const LiveRecordingAccessLost('当前用户没有录制权限');
    await delegate.run(arguments, duration: duration, progress: progress);
  }
}
