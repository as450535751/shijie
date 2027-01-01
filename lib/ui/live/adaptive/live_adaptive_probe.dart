import 'live_adaptive_models.dart';

enum LiveAdaptiveProbeEventType {
  started,
  candidateStarted,
  candidateFinished,
  cancelled,
  finished,
}

class LiveAdaptiveProbeToken {
  LiveAdaptiveProbeToken(this._isCancelled);

  final bool Function() _isCancelled;

  bool get cancelled => _isCancelled();
}

class LiveAdaptiveProbeResult<T> {
  const LiveAdaptiveProbeResult({
    required this.candidate,
    required this.opened,
    this.openDuration,
    this.firstFrameDuration,
    this.bufferingDuration = Duration.zero,
    this.observedDuration,
    this.failedAfterOpen = false,
    this.failureKey,
  });

  final LiveAdaptiveCandidate<T> candidate;
  final bool opened;
  final Duration? openDuration;
  final Duration? firstFrameDuration;
  final Duration bufferingDuration;
  final Duration? observedDuration;
  final bool failedAfterOpen;
  final String? failureKey;
}

class LiveAdaptiveProbeEvent<T> {
  const LiveAdaptiveProbeEvent({
    required this.type,
    required this.channelKey,
    this.candidate,
    this.result,
  });

  final LiveAdaptiveProbeEventType type;
  final String channelKey;
  final LiveAdaptiveCandidate<T>? candidate;
  final LiveAdaptiveProbeResult<T>? result;
}

class LiveAdaptiveProbeReport<T> {
  const LiveAdaptiveProbeReport({
    required this.channelKey,
    required this.results,
    required this.skipped,
    required this.cancelled,
  });

  final String channelKey;
  final List<LiveAdaptiveProbeResult<T>> results;
  final int skipped;
  final bool cancelled;
}

typedef LiveAdaptiveProbeCallback<T> =
    Future<LiveAdaptiveProbeResult<T>> Function(
      LiveAdaptiveCandidate<T> candidate,
      LiveAdaptiveProbeToken token,
    );

typedef LiveAdaptiveProbeEventCallback<T> =
    void Function(LiveAdaptiveProbeEvent<T> event);

class LiveAdaptiveProbeController<T> {
  LiveAdaptiveProbeController({this.maxCandidates = 4});

  final int maxCandidates;
  int _generation = 0;
  String? _channelKey;

  bool get running => _channelKey != null;
  String? get channelKey => _channelKey;

  void cancel() {
    _generation++;
    _channelKey = null;
  }

  Future<LiveAdaptiveProbeReport<T>> run({
    required String channelKey,
    required Iterable<LiveAdaptiveCandidate<T>> candidates,
    required LiveAdaptiveProbeCallback<T> probe,
    required bool Function(LiveAdaptiveCandidate<T>) isAllowed,
    LiveAdaptiveProbeEventCallback<T>? onEvent,
    int? limit,
  }) async {
    cancel();
    final generation = _generation;
    _channelKey = channelKey;
    final allowed = <LiveAdaptiveCandidate<T>>[];
    var skipped = 0;
    final count = (limit ?? maxCandidates).clamp(1, maxCandidates);
    for (final candidate in candidates) {
      if (allowed.length >= count) {
        skipped++;
        continue;
      }
      if (!isAllowed(candidate)) {
        skipped++;
        continue;
      }
      allowed.add(candidate);
    }
    onEvent?.call(
      LiveAdaptiveProbeEvent(
        type: LiveAdaptiveProbeEventType.started,
        channelKey: channelKey,
      ),
    );
    final results = <LiveAdaptiveProbeResult<T>>[];
    var cancelled = false;
    for (final candidate in allowed) {
      if (!_current(generation, channelKey)) {
        cancelled = true;
        break;
      }
      onEvent?.call(
        LiveAdaptiveProbeEvent(
          type: LiveAdaptiveProbeEventType.candidateStarted,
          channelKey: channelKey,
          candidate: candidate,
        ),
      );
      try {
        final token = LiveAdaptiveProbeToken(
          () => !_current(generation, channelKey),
        );
        final result = await probe(candidate, token);
        if (!_current(generation, channelKey)) {
          cancelled = true;
          break;
        }
        results.add(result);
        onEvent?.call(
          LiveAdaptiveProbeEvent(
            type: LiveAdaptiveProbeEventType.candidateFinished,
            channelKey: channelKey,
            candidate: candidate,
            result: result,
          ),
        );
      } catch (_) {
        if (!_current(generation, channelKey)) {
          cancelled = true;
          break;
        }
        final result = LiveAdaptiveProbeResult<T>(
          candidate: candidate,
          opened: false,
          failureKey: 'probeFailed',
        );
        results.add(result);
        onEvent?.call(
          LiveAdaptiveProbeEvent(
            type: LiveAdaptiveProbeEventType.candidateFinished,
            channelKey: channelKey,
            candidate: candidate,
            result: result,
          ),
        );
      }
    }
    final report = LiveAdaptiveProbeReport<T>(
      channelKey: channelKey,
      results: List.unmodifiable(results),
      skipped: skipped,
      cancelled: cancelled,
    );
    if (cancelled) {
      onEvent?.call(
        LiveAdaptiveProbeEvent(
          type: LiveAdaptiveProbeEventType.cancelled,
          channelKey: channelKey,
        ),
      );
    } else {
      onEvent?.call(
        LiveAdaptiveProbeEvent(
          type: LiveAdaptiveProbeEventType.finished,
          channelKey: channelKey,
        ),
      );
    }
    if (_generation == generation) _channelKey = null;
    return report;
  }

  bool _current(int generation, String channelKey) =>
      _generation == generation && _channelKey == channelKey;
}
