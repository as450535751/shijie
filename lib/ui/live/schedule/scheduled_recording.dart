import 'dart:async';

import '../../../core_bridge.dart';
import '../../../models.dart';
import '../live_library.dart';
import 'live_plan.dart';

class LiveScheduleRecorder {
  const LiveScheduleRecorder({required this.allows, required this.start});

  final bool Function(LiveChannel channel) allows;
  final Future<LiveScheduleStart> Function(LiveScheduleRequest request) start;
}

sealed class LiveScheduleStart {}

enum LiveScheduleRefusal implements LiveScheduleStart {
  busy,
  denied,
  unavailable,
}

final class LiveScheduleLease implements LiveScheduleStart {
  const LiveScheduleLease({required this.stop, required this.finished});

  final Future<void> Function() stop;
  final Future<void> finished;
}

class LiveScheduleRequest {
  LiveScheduleRequest._({
    required this.profileId,
    required this.profileEpoch,
    required this.channel,
    required this.programme,
    required this.isCurrent,
    required this.cancelled,
    required this._repository,
  });

  final String profileId;
  final int profileEpoch;
  final LiveChannel channel;
  final LiveProgramme programme;
  final bool Function() isCurrent;
  final Future<void> cancelled;
  final AppRepository _repository;

  DateTime get stopAt => programme.stop.toUtc();

  Future<LiveMedia?> resolveMedia({String quality = ''}) async {
    if (!isCurrent()) return null;
    if (channel.source == importedLiveSource) {
      if (liveHttpUri(channel.url) == null) return null;
      return LiveMedia(url: channel.url, headers: channel.headers);
    }
    final media = await _repository.liveRecordingMedia(
      channel.source,
      channel.room.id,
      quality: quality,
    );
    return isCurrent() ? media : null;
  }
}

class LiveScheduleRun {
  LiveScheduleRun(this.plan, this.channel, this._done);

  final LivePlan plan;
  final LiveChannel channel;
  final void Function(LivePlanState state) _done;
  final _cancelled = Completer<void>();
  LiveScheduleLease? _lease;
  Timer? _startup;
  Timer? _deadline;
  bool _finished = false;
  bool get stopping => _cancelled.isCompleted;

  Future<void> start({
    required LiveScheduleRecorder recorder,
    required String profileId,
    required int profileEpoch,
    required LiveProgramme programme,
    required AppRepository repository,
    required bool Function() valid,
    required DateTime Function() now,
  }) async {
    bool current() => !stopping && !_finished && valid();
    if (!current()) {
      _finish(LivePlanState.denied);
      return;
    }
    final request = LiveScheduleRequest._(
      profileId: profileId,
      profileEpoch: profileEpoch,
      channel: channel,
      programme: programme,
      isCurrent: current,
      cancelled: _cancelled.future,
      repository: repository,
    );
    _deadline = Timer(plan.stop!.difference(now()), stop);
    _startup = Timer(
      const Duration(seconds: 30),
      () => stop(LivePlanState.failed),
    );
    try {
      final result = await recorder.start(request);
      _startup?.cancel();
      switch (result) {
        case LiveScheduleRefusal.busy:
          _finish(LivePlanState.conflict);
        case LiveScheduleRefusal.denied:
          _finish(LivePlanState.denied);
        case LiveScheduleRefusal.unavailable:
          _finish(LivePlanState.failed);
        case LiveScheduleLease():
          _lease = result;
          unawaited(_observe(result));
          if (stopping) {
            await _stopLease(result, LivePlanState.stopped);
          } else if (!current()) {
            stop();
          }
      }
    } catch (_) {
      _finish(LivePlanState.failed);
    }
  }

  Future<void> _observe(LiveScheduleLease lease) async {
    try {
      await lease.finished;
      _finish(LivePlanState.stopped);
    } catch (_) {
      _finish(LivePlanState.failed);
    }
  }

  void stop([LivePlanState reason = LivePlanState.stopped]) {
    if (stopping || _finished) return;
    _cancelled.complete();
    _deadline?.cancel();
    _startup?.cancel();
    final lease = _lease;
    if (lease == null) {
      _finish(reason);
    } else {
      unawaited(_stopLease(lease, reason));
    }
  }

  Future<void> _stopLease(LiveScheduleLease lease, LivePlanState reason) async {
    try {
      await lease.stop().timeout(const Duration(seconds: 15));
      _finish(reason);
    } catch (_) {
      _finish(LivePlanState.stopFailed);
    }
  }

  void _finish(LivePlanState state) {
    if (_finished) return;
    _finished = true;
    _deadline?.cancel();
    _startup?.cancel();
    _done(state);
  }
}
