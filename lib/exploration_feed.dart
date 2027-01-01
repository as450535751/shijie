import 'dart:async';
import 'dart:collection';
import 'dart:math';

import 'category_tree.dart';
import 'core_bridge.dart';
import 'diary_service.dart';
import 'episode_routes.dart';
import 'exploration_preferences.dart';
import 'models.dart';

class ExplorationVisit {
  const ExplorationVisit(this.detail, this.episode, this.position);

  final DramaDetail detail;
  final Episode episode;
  final Duration position;
  Drama get drama => detail.drama;
  String get episodeId => episode.id;
}

/// Ownership of [plan] passes to the caller, which must consume or release it.
class ExplorationSelection extends ExplorationVisit {
  ExplorationSelection(
    ExplorationVisit visit,
    this.plan, {
    required this.isHistory,
    this.hasWarmMedia = false,
    this.reusesVisitPlan = false,
  }) : super(visit.detail, visit.episode, visit.position);

  final PlaybackPlan plan;
  final bool isHistory;
  final bool hasWarmMedia;
  final bool reusesVisitPlan;
}

class ExplorationSeed {
  const ExplorationSeed(
    this.drama, {
    this.episode,
    this.position = Duration.zero,
  });
  final Drama drama;
  final int? episode;
  final Duration position;
}

class ExplorationFeedController {
  ExplorationFeedController({
    required this.repository,
    required this._group,
    required this._preferences,
    required this.sourcesForRule,
    Iterable<ExplorationSeed> seeds = const [],
    Random? random,
    DateTime Function()? now,
    this.planTtl = const Duration(minutes: 2),
    this.prefetchHandoff = const Duration(milliseconds: 450),
    this.candidateTimeout = const Duration(seconds: 5),
    int readyCapacity = 3,
    int historyCapacity = 64,
  }) : _random = random ?? Random(),
       _now = now ?? DateTime.now,
       _readyCapacity = readyCapacity.clamp(0, 3),
       _historyCapacity = max(1, historyCapacity),
       _seeds = List.of(seeds) {
    _rules = _eligibleRules();
    _resetDirectory();
  }

  final AppRepository repository;
  final Iterable<SourceSite> Function(ExplorationRule rule) sourcesForRule;
  final Random _random;
  final DateTime Function() _now;
  final Duration planTtl;
  final Duration prefetchHandoff;
  final Duration candidateTimeout;
  final int _readyCapacity;
  final int _historyCapacity;
  final List<ExplorationSeed> _seeds;
  static int _nextScope = 0;
  final String _scope = 'exploration-${++_nextScope}';

  static const _pageLimit = 12;
  static const _rowsPerPage = 48;
  static const _descendantLimit = 8;
  static const _directoryTurns = 24;
  static const _candidateAttempts = 12;
  static const _episodeAttempts = 8;
  static const _recentLimit = 12;
  static const _memoryLimit = 256;
  static const _cooldown = Duration(seconds: 3);

  ExplorationGroup _group;
  ExplorationPreferences _preferences;
  late Map<String, List<ExplorationRule>> _rules;
  late List<_SourceCursor> _sources;
  int _sourceIndex = 0;
  final _queue = <_Candidate>[];
  final _known = <_DramaKey, Drama>{};
  final _recent = <_DramaKey>{};
  final _failed = <_DramaKey>{};
  final _history = <ExplorationVisit>[];
  final _visitPlans = <(_DramaKey, String), PlaybackPlan>{};
  static const _visitPlanCapacity = 3;
  static const _warmCapacity = 2;
  int _historyIndex = -1;
  _Work? _navigation;
  _Work? _prefetch;
  Future<void>? _prefetchRun;
  Completer<void>? _prefetchReady;
  bool _allowMediaWarm = false;
  DateTime? _nextPrefetchAttempt;
  _Work? _warming;
  _ReadyPlan? _warmingPlan;
  Timer? _expiryTimer;
  int _generation = 0;
  bool _disposed = false;
  String _failure = '';
  String _error = '';
  bool _exhausted = false;

  ExplorationVisit? get current =>
      _historyIndex < 0 ? null : _history[_historyIndex];
  bool get canGoBack => _historyIndex > 0;
  bool get canGoForward => _historyIndex + 1 < _history.length;
  bool get loading => _navigation != null;
  bool get exhausted => _exhausted;
  String get error => _error;
  bool get hasEligibleSources => _rules.isNotEmpty;

  Drama? previewWork(int step) {
    if (_disposed || step.abs() != 1) return null;
    final index = _historyIndex + step;
    if (index >= 0 && index < _history.length) return _history[index].drama;
    if (step < 0) return null;
    return _queue.firstOrNull?.drama;
  }

  Future<ExplorationSelection?> next({
    bool skipHistory = false,
    Duration? timeout,
  }) => _navigate(back: false, skipHistory: skipHistory, timeout: timeout);

  Future<ExplorationSelection?> previous({Duration? timeout}) =>
      _navigate(back: true, timeout: timeout);

  Future<ExplorationSelection?> retry({Duration? timeout}) {
    if (_disposed || loading) return Future.value();
    cancelPrefetch();
    if (_sources.any((source) => !source.exhausted)) {
      _failed.clear();
      for (final source in _sources) {
        source.cooldownUntil = null;
      }
    } else {
      _resetDirectory();
    }
    return next(timeout: timeout);
  }

  void recordPosition({required String episodeId, required Duration position}) {
    final visit = current;
    if (visit == null) return;
    final episode = visit.episode.id == episodeId
        ? visit.episode
        : visit.detail.episodes
              .where((episode) => episode.id == episodeId)
              .firstOrNull;
    if (episode != null) {
      _history[_historyIndex] = ExplorationVisit(
        visit.detail,
        episode,
        position.isNegative ? Duration.zero : position,
      );
    }
  }

  void retainVisitPlan(ExplorationVisit visit, PlaybackPlan plan) {
    if (_disposed ||
        !_history.any((entry) => _visitKey(entry) == _visitKey(visit)) ||
        !_visitPlanUsable(plan)) {
      _release(plan);
      return;
    }
    final key = _visitKey(visit);
    final previous = _visitPlans.remove(key);
    if (previous != null && previous.session != plan.session) {
      _release(previous);
    }
    _visitPlans[key] = plan;
    if (_visitPlans.length > _visitPlanCapacity) {
      _release(_visitPlans.remove(_visitPlans.keys.first)!);
    }
    _scheduleExpiry();
  }

  void clearVisitPlans() {
    for (final plan in _visitPlans.values) {
      _release(plan);
    }
    _visitPlans.clear();
    _scheduleExpiry();
  }

  DateTime? _visitExpiry(PlaybackPlan plan) => plan.expiresAt <= 0
      ? null
      : DateTime.fromMillisecondsSinceEpoch(
          plan.expiresAt,
        ).subtract(const Duration(seconds: 5));

  bool _visitPlanUsable(PlaybackPlan plan) =>
      plan.decryptedOrRawUrl.isNotEmpty &&
      (_visitExpiry(plan)?.isAfter(_now()) ?? true);

  (_DramaKey, String) _visitKey(ExplorationVisit visit) =>
      (_key(visit.drama), visit.episode.id);

  void _pruneVisitPlans() {
    final historyKeys = _history.map(_visitKey).toSet();
    _visitPlans.removeWhere((key, plan) {
      if (historyKeys.contains(key) && _visitPlanUsable(plan)) return false;
      _release(plan);
      return true;
    });
  }

  /// Removes a selection that the player rejected before it became visible.
  void discardCurrent() {
    final visit = current;
    if (visit == null) return;
    pausePrefetch();
    final key = _key(visit.drama);
    _rememberFailure(key);
    _recent.remove(key);
    _history.removeAt(_historyIndex--);
    _pruneVisitPlans();
    final duplicate = _queue
        .where((candidate) => _key(candidate.drama) == key)
        .firstOrNull;
    if (duplicate != null) {
      _queue.remove(duplicate);
      _releaseReady(duplicate);
    }
  }

  void updatePreferences(ExplorationPreferences preferences) {
    final previous = _preferences;
    _preferences = preferences;
    final filterChanged =
        previous.orientation != preferences.orientation ||
        previous.skipLandscapeInPortrait !=
            preferences.skipLandscapeInPortrait ||
        previous.skipPortraitInLandscape != preferences.skipPortraitInLandscape;
    if (filterChanged) {
      cancelNavigation();
      _failed.clear();
    }
    if (filterChanged ||
        previous.enabled != preferences.enabled ||
        previous.preloadCount != preferences.preloadCount ||
        previous.prefetchTiming != preferences.prefetchTiming) {
      cancelPrefetch();
      final depth = _preloadDepth;
      if (_queue.length > depth) _queue.removeRange(depth, _queue.length);
    } else if (previous.cacheSeconds != preferences.cacheSeconds) {
      _cancelWarm();
    }
  }

  void replaceGroup(ExplorationGroup group) {
    if (_disposed) return;
    final previous = _group;
    _group = group;
    final rules = _eligibleRules();
    if (previous.id == group.id && _sameRules(rules)) return;
    _rules = rules;
    _resetSession();
  }

  /// Call when source availability or permissions change while the page is open.
  bool refreshEligibility() {
    if (_disposed) return false;
    final rules = _eligibleRules();
    if (_sameRules(rules)) return false;
    _rules = rules;
    _resetSession();
    return true;
  }

  /// Stops active work during buffering or a gesture cancellation, retaining
  /// resolved plans until their expiry or until a settings change clears them.
  void pausePrefetch() {
    _stopPrefetchReads();
    pausePrefetchWarming();
  }

  void pausePrefetchWarming() {
    _allowMediaWarm = false;
    _cancelWarm();
  }

  void cancelPrefetch() {
    pausePrefetch();
    _nextPrefetchAttempt = null;
    for (final candidate in _queue) {
      _releaseReady(candidate);
    }
    _scheduleExpiry();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _resetSession();
  }

  Map<String, List<ExplorationRule>> _eligibleRules() {
    final sources = <String, List<ExplorationRule>>{};
    for (final rule in _group.rules) {
      for (final source in sourcesForRule(rule)) {
        if (!source.available || source.liveOnly || source.id.isEmpty) continue;
        final rules = sources.putIfAbsent(source.id, () => []);
        if (rule.kind == ExplorationRuleKind.category) {
          if (rule.categoryIds.isNotEmpty &&
              !rules.any((rule) => rule.kind != ExplorationRuleKind.category) &&
              !rules.any(rule.hasSameTarget)) {
            rules.add(rule);
          }
        } else {
          rules
            ..clear()
            ..add(rule);
        }
      }
    }
    sources.removeWhere((source, rules) => rules.isEmpty);
    return sources;
  }

  bool _sameRules(Map<String, List<ExplorationRule>> rules) {
    if (rules.length != _rules.length) return false;
    return rules.entries.every((entry) {
      final previous = _rules[entry.key];
      if (previous == null || previous.length != entry.value.length) {
        return false;
      }
      if (previous.first.kind != ExplorationRuleKind.category &&
          entry.value.first.kind != ExplorationRuleKind.category) {
        return true;
      }
      return entry.value.every((rule) => previous.any(rule.hasSameTarget));
    });
  }

  void _resetSession() {
    _generation++;
    cancelNavigation();
    cancelPrefetch();
    clearVisitPlans();
    _history.clear();
    _historyIndex = -1;
    _recent.clear();
    _resetDirectory();
  }

  void _resetDirectory() {
    _sources = [
      for (final entry in _rules.entries) _SourceCursor(entry.key, entry.value),
    ];
    _sourceIndex = 0;
    _queue.clear();
    _known.clear();
    _failed.clear();
    _failure = _error = '';
    _exhausted = false;
  }

  void cancelNavigation() {
    _navigation?.cancel();
    _navigation = null;
  }

  void _stopPrefetchReads() {
    _prefetch?.cancel();
    _prefetch = null;
    _prefetchRun = null;
    _prefetchReady = null;
  }

  void _cancelWarm() {
    _warming?.cancel();
    _warmingPlan?.warmTarget = 0;
  }

  Future<ExplorationSelection?> _navigate({
    required bool back,
    bool skipHistory = false,
    Duration? timeout,
  }) async {
    if (_disposed || loading) return null;
    refreshEligibility();
    if (back && !canGoBack) return null;
    final work = _navigation = _Work(_generation);
    _failure = _error = '';
    _exhausted = false;
    pausePrefetchWarming();
    final elapsed = Stopwatch()..start();
    var timedOut = false;
    final deadline = Timer(timeout ?? const Duration(seconds: 12), () {
      if (!identical(_navigation, work)) return;
      timedOut = true;
      _stopPrefetchReads();
      work.cancel();
    });
    try {
      if (back || !skipHistory && canGoForward) {
        _stopPrefetchReads();
        final index = _historyIndex + (back ? -1 : 1);
        final visit = _history[index];
        _pruneVisitPlans();
        final retained = _visitPlans.remove(_visitKey(visit));
        if (retained != null) {
          _historyIndex = index;
          _scheduleExpiry();
          _touch(visit.drama);
          DiaryService.add(
            '[Explore] history_ms=${elapsed.elapsedMilliseconds} retained=true',
          );
          return ExplorationSelection(
            visit,
            retained,
            isHistory: true,
            reusesVisitPlan: true,
          );
        }
        final ready = await _resolveEpisode(
          visit.detail,
          visit.episode,
          work,
          foreground: true,
        );
        _checkResolved(work, ready);
        if (ready == null) {
          _error = _failure;
          return null;
        }
        _historyIndex = index;
        _touch(visit.drama);
        DiaryService.add('[Explore] history_ms=${elapsed.elapsedMilliseconds}');
        return ExplorationSelection(visit, ready.plan, isHistory: true);
      }

      final prefetchReady = _prefetchReady;
      if (prefetchReady != null &&
          !prefetchReady.isCompleted &&
          _queue.firstOrNull?.ready?.expires.isAfter(_now()) != true) {
        try {
          await _wait(
            work,
            prefetchReady.future.timeout(prefetchHandoff, onTimeout: () {}),
          );
        } on _Cancelled {
          _check(work);
        }
      }
      _stopPrefetchReads();
      if (current case final visit? when skipHistory) {
        final key = _key(visit.drama);
        _queue.removeWhere((candidate) {
          if (_key(candidate.drama) != key) return false;
          _releaseReady(candidate);
          return true;
        });
      }
      _pruneExpired();
      final budget = _DirectoryBudget();
      for (var attempt = 0; attempt < _candidateAttempts; attempt++) {
        final candidate =
            _queue.firstOrNull ??
            _nextSeedCandidate() ??
            await _findCandidate(work, budget, foreground: true);
        _check(work);
        if (candidate == null) break;
        if (_queue.isEmpty) _queue.add(candidate);
        final retained = candidate.ready;
        candidate.ready = null;
        final ready = retained ?? await _prepareForeground(candidate, work);
        _checkResolved(work, ready);
        _queue.remove(candidate);
        _scheduleExpiry();
        if (ready == null) continue;
        final visit = ExplorationVisit(
          _detailForEpisode(candidate.detail!, ready.episode),
          ready.episode,
          candidate.position,
        );
        if (canGoForward) {
          _history.removeRange(_historyIndex + 1, _history.length);
        }
        _history.add(visit);
        if (_history.length > _historyCapacity) _history.removeAt(0);
        _pruneVisitPlans();
        _historyIndex = _history.length - 1;
        _touch(visit.drama);
        _scheduleExpiry();
        DiaryService.add(
          '[Explore] select_ms=${elapsed.elapsedMilliseconds} '
          'source=${visit.drama.source} prepared=${retained != null} '
          'warm_bytes=${ready.warmBytes} warm_seconds=${ready.warmSeconds}',
        );
        return ExplorationSelection(
          visit,
          ready.plan,
          isHistory: false,
          hasWarmMedia: ready.hasWarmMedia || ready.plan.local,
        );
      }
      _error = _failure;
      _exhausted = true;
      return null;
    } on _Cancelled {
      if (timedOut && identical(_navigation, work)) {
        _error = '站源响应超时，请重试';
        DiaryService.add(
          '[Explore] selection_timeout_ms=${elapsed.elapsedMilliseconds}',
        );
      }
      return null;
    } finally {
      deadline.cancel();
      work.cancel();
      if (identical(_navigation, work)) _navigation = null;
    }
  }

  Future<void> prefetchEntry() {
    if (_disposed || loading || current != null) return Future.value();
    refreshEligibility();
    if (!hasEligibleSources ||
        _queue.firstOrNull?.detail != null ||
        _nextPrefetchAttempt?.isAfter(_now()) == true) {
      return Future.value();
    }
    final active = _prefetchRun;
    if (active != null) return active;
    final work = _prefetch = _Work(_generation);
    return _prefetchRun = _fillQueue(work, 1, resolve: false);
  }

  Future<void> prefetch({
    bool swipeIntent = false,
    bool fullyBuffered = false,
    bool warmMedia = true,
  }) {
    if (_disposed || loading) return Future.value();
    refreshEligibility();
    final depth = _preloadDepth;
    final triggered = switch (_preferences.prefetchTiming) {
      ExplorationPrefetchTiming.duringPlayback => true,
      ExplorationPrefetchTiming.afterBuffered => fullyBuffered,
      ExplorationPrefetchTiming.onSwipe => swipeIntent,
    };
    if (!hasEligibleSources || depth == 0 || !triggered || canGoForward) {
      return Future.value();
    }
    if (warmMedia) {
      _allowMediaWarm = true;
      _warmReady();
    } else {
      pausePrefetchWarming();
    }
    final active = _prefetchRun;
    if (active != null) return active;
    if (_queue.length >= depth &&
        _queue
            .take(depth)
            .indexed
            .every(
              (row) =>
                  row.$2.detail != null &&
                  (row.$1 >= _readyCapacity ||
                      row.$2.ready?.expires.isAfter(_now()) == true),
            )) {
      return Future.value();
    }
    if (_nextPrefetchAttempt?.isAfter(_now()) == true && !swipeIntent) {
      return Future.value();
    }
    final work = _prefetch = _Work(_generation);
    return _prefetchRun = _fillQueue(work, depth);
  }

  int get _preloadDepth => _preferences.preloadCount.clamp(
    0,
    _preferences.prefetchTiming == ExplorationPrefetchTiming.onSwipe
        ? 1
        : ExplorationPreferences.maxPreloadCount,
  );

  Future<void> _fillQueue(_Work work, int depth, {bool resolve = true}) async {
    final useful = _prefetchReady = Completer<void>();
    try {
      _pruneExpired();
      final budget = _DirectoryBudget();
      var index = 0;
      var attempts = 0;
      while (attempts < _candidateAttempts && index < depth && !loading) {
        final pending = <_Candidate, Future<bool>>{};
        for (
          var lane = 0;
          lane < 2 &&
              index + lane < depth &&
              attempts < _candidateAttempts &&
              !loading;
          lane++
        ) {
          final position = index + lane;
          if (_queue.length <= position) {
            final candidate = await _findCandidate(work, budget);
            _check(work);
            if (candidate == null) break;
            _queue.add(candidate);
          }
          attempts++;
          final candidate = _queue[position];
          pending[candidate] = _prepareQueuedCandidate(
            candidate,
            work,
            useful,
            scope: '$_scope:lane$lane',
            resolve: resolve && position < _readyCapacity,
          );
        }
        if (pending.isEmpty) break;
        final results = await Future.wait(pending.values);
        _check(work);
        for (final (offset, candidate) in pending.keys.indexed) {
          if (results[offset]) {
            index++;
          } else {
            _queue.remove(candidate);
          }
        }
        final head = _queue.firstOrNull;
        if (!useful.isCompleted &&
            (head?.ready != null || !resolve && head?.detail != null)) {
          useful.complete();
        }
        _warmReady();
      }
      if (index < depth && !loading) {
        _nextPrefetchAttempt = _now().add(_cooldown);
      }
    } on _Cancelled {
      // A cancelled step leaves its unconsumed candidate available for retry.
    } finally {
      if (!useful.isCompleted) useful.complete();
      work.cancel();
      if (identical(_prefetch, work)) _stopPrefetchReads();
    }
  }

  Future<bool> _prepareQueuedCandidate(
    _Candidate candidate,
    _Work work,
    Completer<void> useful, {
    required String scope,
    required bool resolve,
  }) async {
    try {
      final ready =
          candidate.ready ??
          await _prepare(candidate, work, resolve: resolve, scope: scope);
      _checkResolved(work, identical(candidate.ready, ready) ? null : ready);
      candidate.ready = ready;
      if (ready != null) {
        _scheduleExpiry();
        _warmReady();
      }
      if (identical(_queue.firstOrNull, candidate) &&
          (ready != null || !resolve && candidate.detail != null) &&
          !useful.isCompleted) {
        useful.complete();
      }
      if (candidate.retryInForeground ||
          (candidate.detail != null && resolve && ready == null)) {
        _nextPrefetchAttempt = _now().add(_cooldown);
      }
      return candidate.retryInForeground || candidate.detail != null;
    } on _Cancelled {
      return false;
    }
  }

  Future<_ReadyPlan?> _prepareForeground(
    _Candidate candidate,
    _Work navigation,
  ) async {
    final source = candidate.drama.source;
    final hasAlternative = _sources.any(
      (cursor) =>
          cursor.id != source &&
          (!cursor.exhausted || cursor.pending.isNotEmpty) &&
          cursor.cooldownUntil?.isAfter(_now()) != true,
    );
    if (!hasAlternative) {
      return _prepare(candidate, navigation, resolve: true, foreground: true);
    }
    final work = _Work(navigation.generation);
    unawaited(navigation.cancelled.future.then((_) => work.cancel()));
    final deadline = Timer(candidateTimeout, work.cancel);
    try {
      return await _prepare(candidate, work, resolve: true, foreground: true);
    } on _Cancelled {
      _check(navigation);
      _failure = '站源响应超时，请重试';
      _coolSource(source);
      DiaryService.add('[Explore] candidate_timeout source=$source');
      return null;
    } finally {
      deadline.cancel();
      work.cancel();
    }
  }

  Future<_ReadyPlan?> _prepare(
    _Candidate candidate,
    _Work work, {
    required bool resolve,
    bool foreground = false,
    String? scope,
  }) async {
    final key = _key(candidate.drama);
    candidate.retryInForeground = false;
    try {
      final lookup = Stopwatch()..start();
      final cached = candidate.detail;
      final detail =
          cached ??
          await _wait<DramaDetail>(
            work,
            repository.explorationDetail(
              candidate.drama,
              scope: scope ?? _scope,
              cancelled: work.cancelled.future,
              foreground: foreground,
            ),
          );
      _check(work);
      if (cached == null) {
        DiaryService.add(
          '[Explore] detail_ms=${lookup.elapsedMilliseconds} '
          'source=${candidate.drama.source} foreground=$foreground',
        );
      }
      if (_key(detail.drama) != key) throw AppFailure('剧集信息已变更');
      final episodes = detail.episodes.indexed
          .where((row) => !row.$2.audio)
          .toList();
      if (episodes.isNotEmpty) {
        candidate.detail = detail;
        if (!resolve) return null;
        final preferred = candidate.preferredEpisode;
        episodes.sort((a, b) {
          final number = a.$2.number.compareTo(b.$2.number);
          return number == 0 ? a.$1.compareTo(b.$1) : number;
        });
        if (preferred != null) {
          final index = episodes.indexWhere(
            (row) => row.$2.number == preferred,
          );
          if (index > 0) {
            final row = episodes.removeAt(index);
            episodes.insert(0, row);
          }
        }
        for (final (_, episode) in episodes.take(_episodeAttempts)) {
          final result = await _resolveEpisode(
            detail,
            episode,
            work,
            foreground: foreground,
            scope: scope,
          );
          _checkResolved(work, result);
          if (result != null) return result;
        }
      }
      if (detail.warning.isNotEmpty) _failure = detail.warning;
    } on _Cancelled {
      rethrow;
    } catch (error) {
      _failure = error.toString();
      if (!foreground) {
        candidate.retryInForeground = true;
        return null;
      }
    }
    if (foreground || candidate.detail == null) _rememberFailure(key);
    return null;
  }

  DramaDetail _detailForEpisode(DramaDetail detail, Episode episode) {
    final route = extractDetailRoutes(detail.episodes)
        .where(
          (route) =>
              route.entries.any((entry) => identical(entry.episode, episode)),
        )
        .firstOrNull;
    if (route == null) return detail;
    final entries = [...route.entries]
      ..sort((a, b) {
        final number = a.episode.number.compareTo(b.episode.number);
        return number == 0 ? a.index.compareTo(b.index) : number;
      });
    return DramaDetail(
      detail.drama,
      [for (final entry in entries) entry.episode],
      warning: detail.warning,
      seasons: detail.seasons,
    );
  }

  void _checkResolved(_Work work, _ReadyPlan? ready) {
    _check(
      work,
      onCancel: () {
        if (ready != null) _release(ready.plan);
      },
    );
  }

  Future<_ReadyPlan?> _resolveEpisode(
    DramaDetail detail,
    Episode episode,
    _Work work, {
    bool foreground = false,
    String? scope,
  }) async {
    final elapsed = Stopwatch()..start();
    try {
      final request = foreground
          ? repository.prepareForegroundPlayback(
              detail.drama,
              episode,
              scope: _scope,
              cancelled: work.cancelled.future,
            )
          : repository.prepareExplorationPlayback(
              detail.drama,
              episode,
              scope: scope ?? _scope,
              cancelled: work.cancelled.future,
            );
      final plan = await _wait(
        work,
        request,
        onDiscard: (plan) {
          if (plan != null) _release(plan);
        },
      );
      _check(
        work,
        onCancel: () {
          if (plan != null) _release(plan);
        },
      );
      if (plan == null) return null;
      final now = _now();
      var expires = now.add(planTtl);
      if (plan.expiresAt > 0) {
        final credentialExpiry = DateTime.fromMillisecondsSinceEpoch(
          plan.expiresAt,
        ).subtract(const Duration(seconds: 5));
        if (credentialExpiry.isBefore(expires)) expires = credentialExpiry;
      }
      if (plan.decryptedOrRawUrl.isEmpty || !expires.isAfter(now)) {
        _release(plan);
        return null;
      }
      DiaryService.add(
        '[Explore] resolve_ms=${elapsed.elapsedMilliseconds} '
        'source=${detail.drama.source} foreground=$foreground',
      );
      return _ReadyPlan(plan, episode, expires);
    } on _Cancelled {
      rethrow;
    } catch (error) {
      _failure = error.toString();
      return null;
    }
  }

  void _warmReady() {
    if (!_allowMediaWarm || loading || _warming != null) return;
    final target = _preferences.cacheSeconds.clamp(
      0,
      ExplorationPreferences.maxCacheSeconds,
    );
    if (target == 0) return;
    final now = _now();
    for (final candidate in _queue.take(_warmCapacity)) {
      final ready = candidate.ready;
      if (ready == null || !ready.expires.isAfter(now)) return;
      if (ready.warmTarget == target || ready.plan.local) continue;
      final work = _warming = _Work(_generation);
      _warmingPlan = ready;
      ready.warmTarget = target;
      unawaited(_warm(work, ready, target, candidate.drama.source));
      return;
    }
  }

  Future<void> _warm(
    _Work work,
    _ReadyPlan ready,
    int target,
    String source,
  ) async {
    final elapsed = Stopwatch()..start();
    final cancelled = work.cancelled.future;
    try {
      final result = await Future.any<({int bytes, double seconds})?>([
        repository.warmPlayback(
          ready.plan,
          targetSeconds: target,
          scope: _scope,
          cancelled: cancelled,
        ),
        cancelled.then((_) => null),
      ]);
      if (result != null && !work.cancelled.isCompleted) {
        ready.warmBytes = result.bytes;
        ready.warmSeconds = result.seconds;
        DiaryService.add(
          '[Explore] warm_ms=${elapsed.elapsedMilliseconds} source=$source '
          'target=$target bytes=${result.bytes} seconds=${result.seconds}',
        );
      }
    } catch (_) {
      if (!work.cancelled.isCompleted) {
        DiaryService.add(
          '[Explore] warm_failed_ms=${elapsed.elapsedMilliseconds} source=$source',
        );
      }
    } finally {
      work.cancel();
      _warming = null;
      _warmingPlan = null;
      _warmReady();
    }
  }

  void _releaseReady(_Candidate candidate) {
    final ready = candidate.ready;
    candidate.ready = null;
    if (ready == null) return;
    if (identical(ready, _warmingPlan)) _cancelWarm();
    _release(ready.plan);
  }

  void _release(PlaybackPlan plan) {
    if (plan.session.isNotEmpty) {
      unawaited(repository.release(plan.session).catchError((Object _) {}));
    }
  }

  void _pruneExpired() {
    _pruneVisitPlans();
    for (final candidate in _queue) {
      final ready = candidate.ready;
      if (ready != null && !ready.expires.isAfter(_now())) {
        _releaseReady(candidate);
      }
    }
    _scheduleExpiry();
  }

  void _scheduleExpiry() {
    _expiryTimer?.cancel();
    _expiryTimer = null;
    DateTime? expiry;
    for (final candidateExpiry in [
      for (final candidate in _queue) candidate.ready?.expires,
      for (final plan in _visitPlans.values) _visitExpiry(plan),
    ].nonNulls) {
      if (expiry == null || candidateExpiry.isBefore(expiry)) {
        expiry = candidateExpiry;
      }
    }
    if (expiry != null) {
      _expiryTimer = Timer(expiry.difference(_now()), _pruneExpired);
    }
  }

  Future<_Candidate?> _findCandidate(
    _Work work,
    _DirectoryBudget budget, {
    bool foreground = false,
  }) async {
    var idle = 0;
    while (budget.turns > 0 && idle < _sources.length) {
      budget.turns--;
      final source = _sources[_sourceIndex];
      _sourceIndex = (_sourceIndex + 1) % _sources.length;
      if (source.cooldownUntil?.isAfter(_now()) ?? false) {
        idle++;
        continue;
      }
      var next = _candidateFrom(source);
      if (next != null) return next;
      if (await _loadDirectory(source, work, foreground: foreground)) {
        _check(work);
        next = _candidateFrom(source);
        if (next != null) return next;
        idle = 0;
      } else {
        idle++;
      }
    }
    if (!_sources.every(
      (source) =>
          source.exhausted || (source.cooldownUntil?.isAfter(_now()) ?? false),
    )) {
      return null;
    }
    final blocked = {
      _keyOrNull(current?.drama),
      ..._queue.map((entry) => _key(entry.drama)),
    };
    final available = _known.entries.where(
      (entry) => !blocked.contains(entry.key) && !_failed.contains(entry.key),
    );
    for (final entry in available) {
      if (!_recent.contains(entry.key)) return _Candidate(entry.value);
    }
    for (final key in _recent) {
      final drama = _known[key];
      if (drama != null && !blocked.contains(key) && !_failed.contains(key)) {
        return _Candidate(drama);
      }
    }
    return null;
  }

  _Candidate? _nextSeedCandidate() {
    while (_seeds.isNotEmpty) {
      final seed = _seeds.removeAt(0);
      final key = _key(seed.drama);
      if (_failed.contains(key) || key == _keyOrNull(current?.drama)) continue;
      _known[key] = seed.drama;
      return _Candidate(
        seed.drama,
        preferredEpisode: seed.episode,
        position: seed.position,
      );
    }
    return null;
  }

  _Candidate? _candidateFrom(_SourceCursor source) {
    while (source.pending.isNotEmpty) {
      final drama = source.pending.removeFirst();
      final key = _key(drama);
      if (_known.containsKey(key) ||
          _failed.contains(key) ||
          key == _keyOrNull(current?.drama)) {
        continue;
      }
      _known[key] = drama;
      if (_known.length > _memoryLimit) _known.remove(_known.keys.first);
      if (!_recent.contains(key) &&
          !_queue.any((queued) => _key(queued.drama) == key)) {
        return _Candidate(drama);
      }
    }
    return null;
  }

  Future<bool> _loadDirectory(
    _SourceCursor source,
    _Work work, {
    required bool foreground,
  }) async {
    final pages = source.pages ??= await _openSource(
      source,
      work,
      foreground: foreground,
    );
    _check(work);
    final page = pages.where((page) => !page.done).firstOrNull;
    if (page == null) return false;
    if (!page.cacheRead) {
      try {
        final cache = await _wait(
          work,
          repository.cached(source.id, category: page.category),
        );
        _check(work);
        page.cacheRead = true;
        _buffer(source, cache.items);
        if (cache.fresh && cache.items.isNotEmpty) {
          page.nextPage = cache.page + 1;
          page.done = !cache.hasMore;
        }
      } on _Cancelled {
        rethrow;
      } catch (error) {
        page.cacheRead = true;
        _failure = error.toString();
      }
      return true;
    }
    try {
      final elapsed = Stopwatch()..start();
      final result = await _wait(
        work,
        repository.explorationCatalog(
          source.id,
          category: page.category,
          page: page.nextPage,
          scope: _scope,
          cancelled: work.cancelled.future,
          foreground: foreground,
        ),
      );
      _check(work);
      DiaryService.add(
        '[Explore] catalog_ms=${elapsed.elapsedMilliseconds} '
        'source=${source.id} foreground=$foreground',
      );
      final keys = result.items
          .where((item) => item.source == source.id && item.id.isNotEmpty)
          .map(_key)
          .toSet();
      final lastKeys = page.lastKeys;
      final repeated =
          lastKeys != null &&
          keys.length == lastKeys.length &&
          lastKeys.containsAll(keys);
      page.lastKeys = keys.take(_rowsPerPage).toSet();
      page.nextPage = max(page.nextPage, result.page) + 1;
      page.pagesRead++;
      page.done = !result.hasMore || repeated || page.pagesRead >= _pageLimit;
      page.hasRows |= keys.isNotEmpty;
      if (result.warning.isNotEmpty) _failure = result.warning;
      _buffer(source, result.items);
      if (!page.hasRows && page.done) _expand(source, page);
    } on _Cancelled {
      rethrow;
    } catch (error) {
      _failure = error.toString();
      if (!_expand(source, page)) _coolSource(source.id);
    }
    if (!page.done) {
      pages.remove(page);
      pages.add(page);
    }
    return true;
  }

  Future<List<_PageCursor>> _openSource(
    _SourceCursor source,
    _Work work, {
    required bool foreground,
  }) async {
    if (source.rules.first.kind != ExplorationRuleKind.category) {
      return [_PageCursor('')];
    }
    try {
      final categories = await _wait(
        work,
        repository.explorationCategories(
          source.id,
          scope: _scope,
          cancelled: work.cancelled.future,
          foreground: foreground,
        ),
      );
      source.tree = CategoryTree(categories);
    } on _Cancelled {
      rethrow;
    } catch (error) {
      // The exact saved category can still have a usable offline catalog.
      _failure = error.toString();
    }
    final tree = source.tree;
    final valid = source.rules
        .where((rule) => tree == null || rule.matchesCategoryTree(tree))
        .toList();
    final targets = valid.map((rule) => rule.categoryIds.last).toSet();
    return [
      for (final rule in valid)
        if (!rule.categoryIds
            .take(rule.categoryIds.length - 1)
            .any(targets.contains))
          _PageCursor(rule.categoryIds.last),
    ];
  }

  bool _expand(_SourceCursor source, _PageCursor page) {
    final tree = source.tree;
    if (tree == null || source.expanded >= _descendantLimit) return false;
    final children = tree.childrenOf(page.category);
    if (children.isEmpty) return false;
    final known = source.pages!.map((page) => page.category).toSet();
    for (final child in children) {
      if (source.expanded >= _descendantLimit) break;
      if (known.add(child.id)) {
        source.pages!.add(_PageCursor(child.id));
        source.expanded++;
      }
    }
    page.done = true;
    return true;
  }

  void _buffer(_SourceCursor source, List<Drama> items) {
    final candidates =
        items
            .where((item) => item.source == source.id && item.id.isNotEmpty)
            .toList()
          ..shuffle(_random);
    source.pending.addAll(candidates.take(_rowsPerPage));
  }

  void _coolSource(String source) {
    final cursor = _sources.where((entry) => entry.id == source).firstOrNull;
    if (cursor != null) cursor.cooldownUntil = _now().add(_cooldown);
  }

  void _touch(Drama drama) {
    final key = _key(drama);
    _recent.remove(key);
    _recent.add(key);
    if (_recent.length > _recentLimit) _recent.remove(_recent.first);
  }

  void _rememberFailure(_DramaKey key) {
    _failed.add(key);
    if (_failed.length > _memoryLimit) _failed.remove(_failed.first);
  }

  void _check(_Work work, {void Function()? onCancel}) {
    if (!work.cancelled.isCompleted &&
        !_disposed &&
        work.generation == _generation) {
      refreshEligibility();
    }
    if (_disposed ||
        work.cancelled.isCompleted ||
        work.generation != _generation) {
      onCancel?.call();
      throw const _Cancelled();
    }
  }

  Future<T> _wait<T>(
    _Work work,
    Future<T> request, {
    void Function(T)? onDiscard,
  }) => Future.any<T>([
    request.then((value) {
      _check(work, onCancel: () => onDiscard?.call(value));
      return value;
    }),
    work.cancelled.future.then<T>((_) => throw const _Cancelled()),
  ]);
}

typedef _DramaKey = (String, String);
_DramaKey _key(Drama drama) => (drama.source, drama.id);
_DramaKey? _keyOrNull(Drama? drama) => drama == null ? null : _key(drama);

class _Candidate {
  _Candidate(
    this.drama, {
    this.preferredEpisode,
    this.position = Duration.zero,
  });
  final Drama drama;
  final int? preferredEpisode;
  final Duration position;
  DramaDetail? detail;
  _ReadyPlan? ready;
  bool retryInForeground = false;
}

class _ReadyPlan {
  _ReadyPlan(this.plan, this.episode, this.expires);
  final PlaybackPlan plan;
  final Episode episode;
  final DateTime expires;
  int warmTarget = 0;
  int warmBytes = 0;
  double warmSeconds = 0;
  bool get hasWarmMedia => warmSeconds > 0;
}

class _SourceCursor {
  _SourceCursor(this.id, this.rules);
  final String id;
  final List<ExplorationRule> rules;
  final pending = Queue<Drama>();
  CategoryTree? tree;
  List<_PageCursor>? pages;
  DateTime? cooldownUntil;
  int expanded = 0;

  bool get exhausted =>
      pending.isEmpty && (pages?.every((page) => page.done) ?? false);
}

class _PageCursor {
  _PageCursor(this.category);
  final String category;
  int nextPage = 1;
  int pagesRead = 0;
  Set<_DramaKey>? lastKeys;
  bool cacheRead = false;
  bool hasRows = false;
  bool done = false;
}

class _DirectoryBudget {
  int turns = ExplorationFeedController._directoryTurns;
}

class _Work {
  _Work(this.generation);
  final int generation;
  final cancelled = Completer<void>();

  void cancel() {
    if (!cancelled.isCompleted) cancelled.complete();
  }
}

class _Cancelled implements Exception {
  const _Cancelled();
}
