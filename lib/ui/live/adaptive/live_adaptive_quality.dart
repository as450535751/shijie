import '../live_playback_watchdog.dart';

class LiveAdaptiveQualityLevel {
  const LiveAdaptiveQualityLevel({
    required this.id,
    required this.label,
    required this.rank,
  });

  final String id;
  final String label;
  final int rank;
}

enum LiveAdaptiveQualityAction { none, downgrade, upgrade }

class LiveAdaptiveQualityDecision {
  const LiveAdaptiveQualityDecision({
    required this.action,
    required this.target,
    required this.reasonKey,
  });

  const LiveAdaptiveQualityDecision.none(String reasonKey)
    : this(
        action: LiveAdaptiveQualityAction.none,
        target: null,
        reasonKey: reasonKey,
      );

  final LiveAdaptiveQualityAction action;
  final LiveAdaptiveQualityLevel? target;
  final String reasonKey;
}

class LiveAdaptiveQualityController {
  LiveAdaptiveQualityController({
    required Iterable<LiveAdaptiveQualityLevel> levels,
    this.qualityCapId,
    this.autoQuality = true,
    this.stallThreshold = 2,
    this.stallWindow = const Duration(minutes: 2),
    this.switchCooldown = const Duration(seconds: 30),
    this.stableWindow = const Duration(minutes: 1),
  }) : _levels = ([...levels]..sort((a, b) => a.rank.compareTo(b.rank)));

  final List<LiveAdaptiveQualityLevel> _levels;
  final String? qualityCapId;
  final bool autoQuality;
  final int stallThreshold;
  final Duration stallWindow;
  final Duration switchCooldown;
  final Duration stableWindow;
  final List<DateTime> _stalls = [];
  DateTime? _lastSwitch;
  DateTime? _stableSince;
  String? _currentId;

  LiveAdaptiveQualityLevel? get current => _find(_currentId);

  LiveAdaptiveQualityLevel? get qualityCap {
    if (_levels.isEmpty) return null;
    if (qualityCapId case final id?) {
      return _find(id);
    }
    return _levels.last;
  }

  void setCurrent(String? id) {
    final changed = _currentId != id;
    _currentId = id;
    _stableSince = null;
    if (changed) {
      _stalls.clear();
      _lastSwitch = null;
    }
  }

  LiveAdaptiveQualityDecision observe(
    LivePlaybackHealth health, {
    DateTime? at,
    LivePlaybackStallReason reason = LivePlaybackStallReason.none,
  }) {
    final now = at ?? DateTime.now();
    final current = _find(_currentId);
    if (current == null || !autoQuality) {
      if (health != LivePlaybackHealth.stable) _stableSince = null;
      return LiveAdaptiveQualityDecision.none('adaptiveQualityDisabled');
    }
    if (health == LivePlaybackHealth.stalled) {
      _stableSince = null;
      _stalls.removeWhere((time) => now.difference(time) > stallWindow);
      _stalls.add(now);
      if (_stalls.length < stallThreshold || _inCooldown(now)) {
        return LiveAdaptiveQualityDecision.none(
          reason == LivePlaybackStallReason.buffering
              ? 'bufferingStallObserved'
              : 'positionStallObserved',
        );
      }
      final lower = _lowerThan(current);
      if (lower == null) {
        return const LiveAdaptiveQualityDecision.none('lowestQualityReached');
      }
      _currentId = lower.id;
      _lastSwitch = now;
      _stalls.clear();
      return LiveAdaptiveQualityDecision(
        action: LiveAdaptiveQualityAction.downgrade,
        target: lower,
        reasonKey: 'repeatedStalls',
      );
    }
    if (health != LivePlaybackHealth.stable) {
      _stableSince = null;
      return const LiveAdaptiveQualityDecision.none('waitingForStablePlayback');
    }
    _stableSince ??= now;
    final cap = qualityCap;
    if (cap == null ||
        current.rank >= cap.rank ||
        now.difference(_stableSince!) < stableWindow ||
        _inCooldown(now)) {
      return const LiveAdaptiveQualityDecision.none('stableWindowPending');
    }
    final higher = _higherThan(current, cap);
    if (higher == null) {
      return const LiveAdaptiveQualityDecision.none('qualityCapReached');
    }
    _currentId = higher.id;
    _lastSwitch = now;
    _stableSince = now;
    return LiveAdaptiveQualityDecision(
      action: LiveAdaptiveQualityAction.upgrade,
      target: higher,
      reasonKey: 'stablePlayback',
    );
  }

  LiveAdaptiveQualityLevel? _find(String? id) {
    if (id == null) return null;
    for (final level in _levels) {
      if (level.id == id) return level;
    }
    return null;
  }

  LiveAdaptiveQualityLevel? _lowerThan(LiveAdaptiveQualityLevel current) {
    LiveAdaptiveQualityLevel? result;
    for (final level in _levels) {
      if (level.rank < current.rank) result = level;
    }
    return result;
  }

  LiveAdaptiveQualityLevel? _higherThan(
    LiveAdaptiveQualityLevel current,
    LiveAdaptiveQualityLevel cap,
  ) {
    for (final level in _levels) {
      if (level.rank > current.rank && level.rank <= cap.rank) return level;
    }
    return null;
  }

  bool _inCooldown(DateTime now) =>
      _lastSwitch != null && now.difference(_lastSwitch!) < switchCooldown;
}
