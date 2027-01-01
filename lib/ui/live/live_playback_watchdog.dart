enum LivePlaybackHealth { monitoring, stable, stalled }

enum LivePlaybackStallReason { none, position, buffering }

class LivePlaybackWatchdog {
  static const stallLimit = Duration(seconds: 20);
  static const bufferingLimit = Duration(seconds: 20);
  static const stableLimit = Duration(minutes: 1);

  LivePlaybackWatchdog({
    Duration stallLimit = LivePlaybackWatchdog.stallLimit,
    Duration bufferingLimit = LivePlaybackWatchdog.bufferingLimit,
    Duration stableLimit = LivePlaybackWatchdog.stableLimit,
    this.progressGapLimit = const Duration(seconds: 6),
  }) : _limits = _WatchdogLimits(stallLimit, bufferingLimit, stableLimit);

  final _WatchdogLimits _limits;
  final Duration progressGapLimit;
  Duration? _position;
  Duration? _lastProgress;
  Duration? _stableSince;
  Duration? _bufferingSince;
  Duration? _lastElapsed;
  LivePlaybackStallReason _lastStallReason = LivePlaybackStallReason.none;

  LivePlaybackStallReason get lastStallReason => _lastStallReason;

  void reset() {
    _position = null;
    _lastProgress = null;
    _stableSince = null;
    _bufferingSince = null;
    _lastElapsed = null;
    _lastStallReason = LivePlaybackStallReason.none;
  }

  LivePlaybackHealth sample(
    Duration elapsed,
    Duration position, {
    required bool active,
    bool buffering = false,
  }) {
    if (_lastElapsed != null && elapsed < _lastElapsed!) reset();
    _lastElapsed = elapsed;
    _lastStallReason = LivePlaybackStallReason.none;
    if (!active) {
      _position = position;
      _lastProgress = elapsed;
      _stableSince = null;
      _bufferingSince = null;
      return LivePlaybackHealth.monitoring;
    }
    if (_position == null) {
      _position = position;
      _lastProgress = elapsed;
      _stableSince = null;
      _bufferingSince = buffering ? elapsed : null;
      return LivePlaybackHealth.monitoring;
    }
    if (buffering) {
      _position = position;
      _stableSince = null;
      _bufferingSince ??= elapsed;
      if (elapsed - _bufferingSince! >= _limits.buffering) {
        _lastStallReason = LivePlaybackStallReason.buffering;
        return LivePlaybackHealth.stalled;
      }
      return LivePlaybackHealth.monitoring;
    }
    if (_bufferingSince != null) {
      _bufferingSince = null;
      _position = position;
      _lastProgress = elapsed;
      _stableSince = null;
      return LivePlaybackHealth.monitoring;
    }
    if (position != _position) {
      if (elapsed - _lastProgress! > progressGapLimit) {
        _stableSince = null;
      }
      _position = position;
      _lastProgress = elapsed;
      _stableSince ??= elapsed;
      if (elapsed - _stableSince! >= _limits.stable) {
        return LivePlaybackHealth.stable;
      }
    } else if (elapsed - _lastProgress! >= _limits.stall) {
      _lastStallReason = LivePlaybackStallReason.position;
      return LivePlaybackHealth.stalled;
    }
    return LivePlaybackHealth.monitoring;
  }
}

class _WatchdogLimits {
  const _WatchdogLimits(this.stall, this.buffering, this.stable);

  final Duration stall;
  final Duration buffering;
  final Duration stable;
}
