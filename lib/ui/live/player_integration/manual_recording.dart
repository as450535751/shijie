import 'dart:async';

import 'package:flutter/foundation.dart';

import '../directory_integration/live_directory_service.dart';
import '../schedule/scheduled_recording.dart';

enum ManualRecordingEvent {
  busy,
  denied,
  unavailable,
  finished,
  failed,
  stopFailed,
}

class LiveManualRecording {
  LiveManualRecording({
    required this.allowed,
    required this.changed,
    required this.report,
  });

  final bool Function() allowed;
  final VoidCallback changed;
  final ValueChanged<ManualRecordingEvent> report;
  LiveScheduleLease? _lease;
  LiveManualRecordingRequest? _request;
  bool _starting = false;
  bool _cancelled = false;
  bool _closed = false;
  Future<void>? _stopping;

  bool get busy => _starting || _lease != null;
  bool get recording => _lease != null && !_cancelled;
  bool get stopping => _cancelled && busy;

  void _change() {
    if (!_closed) changed();
  }

  void _report(ManualRecordingEvent event) {
    if (!_closed) report(event);
  }

  Future<void> start(
    Future<LiveScheduleStart> Function(LiveManualRecordingRequest) acquire,
  ) async {
    if (_closed) return;
    if (busy) return _report(ManualRecordingEvent.busy);
    if (!allowed()) return _report(ManualRecordingEvent.denied);
    _starting = true;
    _cancelled = false;
    final request = _request = LiveManualRecordingRequest();
    _change();
    try {
      if (_cancelled || _closed) return;
      final result = await acquire(request);
      if (result is LiveScheduleLease) {
        _lease = result;
        unawaited(_observe(result));
        if (_closed || _cancelled || !allowed()) await stop();
      } else if (!_cancelled) {
        _report(switch (result as LiveScheduleRefusal) {
          LiveScheduleRefusal.busy => ManualRecordingEvent.busy,
          LiveScheduleRefusal.denied => ManualRecordingEvent.denied,
          LiveScheduleRefusal.unavailable => ManualRecordingEvent.unavailable,
        });
      }
    } catch (_) {
      if (!_cancelled) _report(ManualRecordingEvent.failed);
    } finally {
      _request = null;
      _starting = false;
      _change();
    }
  }

  Future<void> _observe(LiveScheduleLease lease) async {
    var event = ManualRecordingEvent.finished;
    try {
      await lease.finished;
    } catch (_) {
      event = ManualRecordingEvent.failed;
    }
    if (!identical(_lease, lease)) return;
    _lease = null;
    _stopping = null;
    _change();
    _report(event);
  }

  Future<void> stop() {
    if (!busy) return Future.value();
    if (!_cancelled) {
      _cancelled = true;
      _change();
    }
    final lease = _lease;
    if (lease == null) return _cancelRequest();
    return _stopping ??= _stop(lease);
  }

  Future<void> _cancelRequest() async {
    try {
      await _request?.cancel().timeout(const Duration(seconds: 15));
    } catch (_) {
      if (_starting) _report(ManualRecordingEvent.stopFailed);
    }
  }

  Future<void> _stop(LiveScheduleLease lease) async {
    try {
      await Future.sync(lease.stop).timeout(const Duration(seconds: 15));
    } catch (_) {
      if (!identical(_lease, lease)) return;
      _stopping = null;
      _cancelled = false;
      _change();
      _report(ManualRecordingEvent.stopFailed);
    }
  }

  void close() {
    _closed = true;
    unawaited(stop());
  }
}
