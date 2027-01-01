import 'dart:io';

import '../../../app_device.dart';
import '../../../core_bridge.dart';
import '../../../media_pipeline.dart';
import '../../../models.dart';
import 'recording/live_recording_models.dart';
import 'recording/live_recording_session.dart';
import 'recording/live_recording_store.dart';

export 'recording/live_recording_center.dart';
export 'recording/live_recording_models.dart';
export 'recording/live_recording_session.dart';
export 'recording/live_recording_store.dart';

class LiveRecorder {
  LiveRecorder({
    MediaExecutor? executor,
    LiveRecordingPaths? paths,
    this._acquireMedia,
    this._options = const LiveRecordingOptions(),
  }) : _executor = executor ?? FFmpegExecutor(),
       _paths = paths ?? LiveRecordingPaths.platform();

  final MediaExecutor _executor;
  final LiveRecordingPaths _paths;
  final LiveRecordingMediaProvider? _acquireMedia;
  final LiveRecordingOptions _options;
  LiveRecordingSession? _session;

  Future<void> stop() async {
    await _session?.stop();
  }

  Future<String?> record(LiveMedia media, String title) async {
    final persistence = MemoryLiveRecordingPersistence();
    final scope = LiveRecordingScope(userId: 'legacy', profileEpoch: 0);
    final catalog = LiveRecordingCatalog(
      scope: scope,
      persistence: persistence,
    );
    var canExport = false;
    if (Platform.isAndroid) {
      try {
        canExport = await AppDevice.requestVideoExport();
      } catch (_) {}
    }
    final session = LiveRecordingSession(
      catalog: catalog,
      entry: await catalog.create(
        target: LiveRecordingTarget(
          source: 'live',
          roomId: title,
          title: title,
        ),
        createdAt: DateTime.now(),
        stopAt: _options.stopAt,
      ),
      executor: _executor,
      paths: _paths,
      options: _options,
      acquireMedia: _acquireMedia,
      exportSegment: canExport
          ? (file, name) async {
              await AppDevice.exportVideo(file.path, 'Live Recordings', name);
              return 'Movies/Live Recordings/$name';
            }
          : null,
    );
    _session = session;
    try {
      final result = await session.start(media);
      if (result.primaryPath case final output?) return output;
      if (result.entry.state == LiveRecordingState.cancelled &&
          result.failure.isEmpty) {
        return null;
      }
      if (result.failure.isNotEmpty) {
        throw AppFailure(result.failure);
      }
      return null;
    } finally {
      if (identical(_session, session)) _session = null;
    }
  }
}
