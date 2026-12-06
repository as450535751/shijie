enum LivePlaybackHealth { monitoring, stable, stalled }

class LivePlaybackWatchdog {
  static const stallLimit = Duration(seconds: 20);
  static const stableLimit = Duration(minutes: 1);

  Duration? _position;
  Duration? _lastProgress;
  Duration? _stableSince;

  LivePlaybackHealth sample(
    Duration elapsed,
    Duration position, {
    required bool active,
    bool buffering = false,
  }) {
    if (buffering) {
      _position = position;
      _lastProgress = elapsed;
      _stableSince = null;
      return LivePlaybackHealth.monitoring;
    }
    if (!active || _position == null) {
      _position = position;
      _lastProgress = elapsed;
      _stableSince = null;
      return LivePlaybackHealth.monitoring;
    }
    if (position != _position) {
      if (elapsed - _lastProgress! > const Duration(seconds: 6)) {
        _stableSince = null;
      }
      _position = position;
      _lastProgress = elapsed;
      _stableSince ??= elapsed;
      if (elapsed - _stableSince! >= stableLimit) {
        return LivePlaybackHealth.stable;
      }
    } else if (elapsed - _lastProgress! >= stallLimit) {
      return LivePlaybackHealth.stalled;
    }
    return LivePlaybackHealth.monitoring;
  }
}
