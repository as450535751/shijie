import 'dart:math' as math;

import 'live_adaptive_models.dart';

class LiveAdaptiveAttempt {
  const LiveAdaptiveAttempt({
    required this.candidateKey,
    required this.opened,
    this.openDuration,
    this.firstFrameDuration,
    this.bufferingDuration = Duration.zero,
    this.observedDuration,
    this.failedAfterOpen = false,
  });

  final String candidateKey;
  final bool opened;
  final Duration? openDuration;
  final Duration? firstFrameDuration;
  final Duration bufferingDuration;
  final Duration? observedDuration;
  final bool failedAfterOpen;
}

class LiveAdaptiveLineSnapshot {
  const LiveAdaptiveLineSnapshot({
    required this.key,
    required this.samples,
    required this.measured,
    required this.openDuration,
    required this.firstFrameDuration,
    required this.bufferingRatio,
    required this.recentFailures,
    required this.coolingDown,
  });

  final String key;
  final int samples;
  final bool measured;
  final Duration? openDuration;
  final Duration? firstFrameDuration;
  final double? bufferingRatio;
  final int recentFailures;
  final bool coolingDown;
}

class LiveAdaptiveRankedCandidate<T> {
  const LiveAdaptiveRankedCandidate({
    required this.candidate,
    required this.score,
    required this.measured,
    required this.coolingDown,
  });

  final LiveAdaptiveCandidate<T> candidate;
  final double score;
  final bool measured;
  final bool coolingDown;
}

class LiveAdaptiveSelector<T> {
  LiveAdaptiveSelector({
    DateTime Function()? clock,
    this.cooldown = const Duration(seconds: 30),
    this.decayHalfLife = const Duration(minutes: 5),
  }) : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  final Duration cooldown;
  final Duration decayHalfLife;
  final Map<String, _LineMetric> _metrics = {};
  String? _pinnedLineKey;

  String? get pinnedLineKey => _pinnedLineKey;

  void pinLine(String key) {
    if (key.trim().isEmpty || key.contains('://')) {
      throw ArgumentError.value(key, 'key');
    }
    _pinnedLineKey = key.trim();
  }

  void restoreAutomatic() => _pinnedLineKey = null;

  void clearSessionMetrics() => _metrics.clear();

  void record(LiveAdaptiveAttempt attempt, {DateTime? at}) {
    final key = attempt.candidateKey.trim();
    if (key.isEmpty || key.contains('://')) return;
    final now = at ?? _clock();
    final metric = _metrics.putIfAbsent(key, _LineMetric.new);
    metric.samples++;
    if (attempt.opened) {
      if (attempt.openDuration case final duration?) {
        metric.openMs = _ema(metric.openMs, duration.inMicroseconds / 1000);
      }
      if (attempt.firstFrameDuration case final duration?) {
        metric.firstFrameMs = _ema(
          metric.firstFrameMs,
          duration.inMicroseconds / 1000,
        );
      }
      final observed = attempt.observedDuration;
      if (observed != null && observed.inMicroseconds > 0) {
        metric.observedMs = _ema(
          metric.observedMs,
          observed.inMicroseconds / 1000,
        );
        metric.bufferedMs = _ema(
          metric.bufferedMs,
          attempt.bufferingDuration.inMicroseconds / 1000,
        );
      }
      metric.successes++;
    }
    if (!attempt.opened || attempt.failedAfterOpen) {
      metric.failures++;
      metric.lastFailure = now;
    }
    metric.lastSeen = now;
  }

  List<LiveAdaptiveRankedCandidate<T>> rank(
    Iterable<LiveAdaptiveCandidate<T>> input, {
    String? preferredQualityId,
    int? preferredQualityRank,
    int? maxQualityRank,
    bool preferVideo = true,
    DateTime? at,
  }) {
    final now = at ?? _clock();
    final unique = <String, LiveAdaptiveCandidate<T>>{};
    for (final candidate in input) {
      if (candidate.key.isNotEmpty) {
        unique.putIfAbsent(candidate.key, () => candidate);
      }
    }
    final eligible = unique.values.where(
      (candidate) =>
          maxQualityRank == null ||
          candidate.qualityRank != null &&
              candidate.qualityRank! <= maxQualityRank,
    );
    final ranked = [
      for (final candidate in eligible)
        _rank(
          candidate,
          preferredQualityId,
          preferredQualityRank,
          preferVideo,
          now,
        ),
    ];
    ranked.sort(_compare);
    return ranked;
  }

  LiveAdaptiveCandidate<T>? choose(
    Iterable<LiveAdaptiveCandidate<T>> input, {
    String? preferredQualityId,
    int? preferredQualityRank,
    int? maxQualityRank,
    bool preferVideo = true,
    DateTime? at,
  }) {
    final ranked = rank(
      input,
      preferredQualityId: preferredQualityId,
      preferredQualityRank: preferredQualityRank,
      maxQualityRank: maxQualityRank,
      preferVideo: preferVideo,
      at: at,
    );
    return ranked.firstOrNull?.candidate;
  }

  List<LiveAdaptiveLineSnapshot> snapshots({DateTime? at}) {
    final now = at ?? _clock();
    return [
      for (final entry in _metrics.entries)
        _snapshot(entry.key, entry.value, now),
    ];
  }

  LiveAdaptiveRankedCandidate<T> _rank(
    LiveAdaptiveCandidate<T> candidate,
    String? preferredQualityId,
    int? preferredQualityRank,
    bool preferVideo,
    DateTime now,
  ) {
    final metric = _metrics[candidate.key];
    final measured = metric?.measured ?? false;
    final cooling = metric != null && _cooling(metric, now);
    final qualityMatch =
        preferredQualityId != null &&
        preferredQualityId.isNotEmpty &&
        candidate.qualityId == preferredQualityId;
    final rankMatch =
        preferredQualityRank != null &&
        candidate.qualityRank == preferredQualityRank;
    final qualityPenalty = qualityMatch || rankMatch ? 0.0 : 1.0;
    final videoPenalty = preferVideo && !candidate.hasVideo ? 1.0 : 0.0;
    final pinPenalty = _pinnedLineKey == candidate.key ? 0.0 : 1.0;
    var score = _score(metric, now);
    if (cooling && _pinnedLineKey != candidate.key) score += 1000000;
    return LiveAdaptiveRankedCandidate(
      candidate: candidate,
      score: score + qualityPenalty * 10000 + videoPenalty * 1000 + pinPenalty,
      measured: measured,
      coolingDown: cooling,
    );
  }

  int _compare(
    LiveAdaptiveRankedCandidate<T> left,
    LiveAdaptiveRankedCandidate<T> right,
  ) {
    final leftPinned = left.candidate.key == _pinnedLineKey;
    final rightPinned = right.candidate.key == _pinnedLineKey;
    if (leftPinned != rightPinned) return leftPinned ? -1 : 1;
    if (left.coolingDown != right.coolingDown) {
      return left.coolingDown ? 1 : -1;
    }
    return left.score.compareTo(right.score);
  }

  double _score(_LineMetric? metric, DateTime now) {
    if (metric == null || !metric.measured) return 5000;
    final open = metric.openMs ?? 2500;
    final firstFrame = metric.firstFrameMs ?? 2500;
    final bufferingRatio = metric.observedMs == null
        ? .5
        : (metric.bufferedMs! / metric.observedMs!).clamp(0.0, 1.0);
    final buffering = bufferingRatio * 5000;
    final age = _age(now, metric.lastSeen);
    final freshness = math.exp(
      -age.inMilliseconds / decayHalfLife.inMilliseconds,
    );
    final failures = metric.failures * (0.35 + .65 * freshness) * 1800;
    return open * .45 + firstFrame * .35 + buffering * .2 + failures;
  }

  bool _cooling(_LineMetric metric, DateTime now) {
    final failure = metric.lastFailure;
    return failure != null && _age(now, failure) < cooldown;
  }

  LiveAdaptiveLineSnapshot _snapshot(
    String key,
    _LineMetric metric,
    DateTime now,
  ) {
    final observed = metric.observedMs;
    final buffered = metric.bufferedMs;
    return LiveAdaptiveLineSnapshot(
      key: key,
      samples: metric.samples,
      measured: metric.measured,
      openDuration: metric.openMs == null
          ? null
          : Duration(milliseconds: metric.openMs!.round()),
      firstFrameDuration: metric.firstFrameMs == null
          ? null
          : Duration(milliseconds: metric.firstFrameMs!.round()),
      bufferingRatio: observed == null || observed == 0 || buffered == null
          ? null
          : buffered / observed,
      recentFailures: metric.failures,
      coolingDown: _cooling(metric, now),
    );
  }

  Duration _age(DateTime now, DateTime? then) {
    if (then == null || now.isBefore(then)) return Duration.zero;
    return now.difference(then);
  }

  double _ema(double? previous, double value) =>
      previous == null ? value : previous * .65 + value * .35;
}

class _LineMetric {
  int samples = 0;
  int successes = 0;
  int failures = 0;
  double? openMs;
  double? firstFrameMs;
  double? observedMs;
  double? bufferedMs;
  DateTime? lastFailure;
  DateTime? lastSeen;

  bool get measured =>
      successes > 0 && (openMs != null || firstFrameMs != null);
}
