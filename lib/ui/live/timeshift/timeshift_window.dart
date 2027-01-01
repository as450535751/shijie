import 'dart:convert';

enum TimeshiftBuffer {
  off(0, 0),
  five(5, 48),
  fifteen(15, 80),
  thirty(30, 96);

  const TimeshiftBuffer(this.minutes, int mib) : backBytes = mib * 1024 * 1024;

  final int minutes;
  final int backBytes;
  Duration get duration => Duration(minutes: minutes);
  static const maxForwardBytes = 32 * 1024 * 1024;
  static const reserveBytes = 64 * 1024 * 1024;
}

enum TimeshiftStep {
  ten(Duration(seconds: 10)),
  thirty(Duration(seconds: 30));

  const TimeshiftStep(this.amount);
  final Duration amount;
}

typedef TimeshiftRange = ({Duration start, Duration end});

class TimeshiftWindow {
  const TimeshiftWindow._(this.range, this.position);

  final TimeshiftRange range;
  final Duration position;

  Duration get behind => range.end - position;

  bool contains(Duration time) => time >= range.start && time <= range.end;

  Duration? target(TimeshiftStep step) {
    final time = position - step.amount;
    return contains(time) ? time : null;
  }
}

class TimeshiftSample {
  const TimeshiftSample._({
    required this.latest,
    required this.position,
    required this.totalBytes,
    required this.forwardBytes,
  });

  final TimeshiftRange latest;
  final Duration position;
  final int? totalBytes;
  final int? forwardBytes;

  TimeshiftWindow? window({Duration floor = Duration.zero}) {
    final start = floor > latest.start ? floor : latest.start;
    if (start >= latest.end || position < start || position > latest.end) {
      return null;
    }
    return TimeshiftWindow._((start: start, end: latest.end), position);
  }

  static Duration? _time(Object? seconds) {
    if (seconds is! num || !seconds.isFinite || seconds < 0 || seconds > 1e11) {
      return null;
    }
    return Duration(
      microseconds: (seconds * Duration.microsecondsPerSecond).round(),
    );
  }

  static TimeshiftSample? fromMpv(String raw, Duration position) {
    if (position.isNegative || raw.isEmpty || raw.length > 65536) return null;
    final Object? state;
    try {
      state = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    if (state is! Map || state['eof'] != false || state['eof-cached'] == true) {
      return null;
    }
    final ranges = state['seekable-ranges'];
    if (ranges is! List || ranges.isEmpty || ranges.length > 256) return null;
    final sorted = <TimeshiftRange>[];
    for (final segment in ranges) {
      if (segment is! Map) return null;
      final start = _time(segment['start']);
      final end = _time(segment['end']);
      if (start == null || end == null || start >= end) return null;
      sorted.add((start: start, end: end));
    }
    sorted.sort((a, b) => a.start.compareTo(b.start));
    var latest = sorted.first;
    for (final next in sorted.skip(1)) {
      if (next.start > latest.end) {
        latest = next;
      } else if (next.end > latest.end) {
        latest = (start: latest.start, end: next.end);
      }
    }
    final total = state['total-bytes'];
    final forward = state['fw-bytes'];
    return TimeshiftSample._(
      latest: latest,
      position: position,
      totalBytes:
          total is int && total > 0 && !state.containsKey('file-cache-bytes')
          ? total
          : null,
      forwardBytes: forward is int && forward >= 0 ? forward : null,
    );
  }
}

class TimeshiftLimit {
  TimeshiftLimit(this.buffer, TimeshiftSample initial, Duration now)
    : _lastEnd = initial.latest.end,
      _advancedAt = now,
      _floor = initial.latest.start;

  final TimeshiftBuffer buffer;
  Duration _lastEnd;
  Duration _advancedAt;
  Duration _floor;

  Duration get floor => _floor;

  int? update(TimeshiftSample sample, Duration now) {
    final range = sample.latest;
    final total = sample.totalBytes;
    final forward = sample.forwardBytes;
    if (buffer == TimeshiftBuffer.off ||
        total == null ||
        forward == null ||
        forward > total ||
        total > buffer.backBytes + TimeshiftBuffer.maxForwardBytes ||
        now < _advancedAt ||
        range.end < _lastEnd ||
        range.start > _lastEnd) {
      return null;
    }
    final oldest = _lastEnd + (now - _advancedAt) - buffer.duration;
    if (oldest > _floor) _floor = oldest < _lastEnd ? oldest : _lastEnd;
    if (_floor >= range.end) return null;
    if (range.end > _lastEnd) {
      _lastEnd = range.end;
      _advancedAt = now;
    }
    final cutoff = range.end - buffer.duration;
    if (cutoff > _floor) _floor = cutoff;
    if (range.start > _floor) _floor = range.start;
    if (_floor == range.start) return buffer.backBytes;
    final history = sample.position - range.start;
    final keep = sample.position - _floor;
    if (keep <= Duration.zero || history <= Duration.zero) return 0;
    final bytes =
        ((total - forward) * (keep.inMicroseconds / history.inMicroseconds))
            .floor();
    return bytes.clamp(0, buffer.backBytes);
  }
}
