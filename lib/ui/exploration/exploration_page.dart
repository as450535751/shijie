import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import '../../android_exo_player.dart';
import '../../app_device.dart';
import '../../app_language.dart';
import '../../diary_service.dart';
import '../../exploration_feed.dart';
import '../../exploration_preferences.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../playback_session.dart';
import '../app_scope.dart';
import '../player/exploration_player_controls.dart';
import '../player/landscape_player_page.dart';
import '../player/mini_player.dart' show playerVisible;
import '../player/playback_handle.dart';
import '../player/portrait_player_page.dart';
import '../settings/exploration_settings_page.dart';
import '../shell/app_shell.dart' show ShellForeground;
import '../theme/isle_theme.dart';
import '../theme/motion.dart';
import '../theme/operation_skin.dart';
import '../widgets/cover_image.dart';
import '../widgets/status_view.dart';

class ExplorationPage extends StatefulWidget {
  const ExplorationPage({
    super.key,
    required this.store,
    required this.onBack,
    required this.onHome,
  });

  final LocalStore store;
  final VoidCallback onBack;
  final VoidCallback onHome;

  @override
  State<ExplorationPage> createState() => ExplorationPageState();
}

class ExplorationPageState extends State<ExplorationPage>
    with WidgetsBindingObserver {
  final _pages = PageController(initialPage: 1, keepPage: false);
  bool _draggingPage = false;
  bool _swipePrefetched = false;
  bool _pageCommitPending = false;
  ExplorationFeedController? _feed;
  PlaybackHandle? _handle;
  Player? _positionPlayer;
  AndroidExoPlayer? _framePlayer;
  StreamSubscription<Duration>? _positions;
  StreamSubscription<bool>? _buffering;
  StreamSubscription<Duration>? _buffer;
  Completer<double?>? _probe;
  Timer? _progressTimer;
  Duration? _incomingPosition;
  bool _maskVideo = false;
  bool _showProgress = false;
  static const _moveTimeout = Duration(seconds: 16);
  static const _orientationProbeTimeout = Duration(seconds: 4);
  final _backClock = Stopwatch()..start();
  Duration? _lastFollowBack;
  Drama? _transitionDrama;
  String _groupKey = '';
  String _error = '';
  int _generation = 0;
  bool _busy = false;
  bool _probing = false;
  bool _following = false;
  bool _resumedExploration = false;
  bool _shellVisible = false;
  bool _otherTabSelected = false;
  bool _entryPrefetchRequested = false;
  bool _routeVisible = false;
  bool _settingsOpen = false;
  bool _scheduled = false;
  bool _ended = false;
  Duration? _lastPosition;
  ExplorationOrientation? _orientation;
  ExplorationOrientation? _manualOrientation;
  late final _profileEpoch = widget.store.profileEpoch;
  ExplorationPreferences? _lastPreferences;

  PlaybackSession? get _session => _handle?.session;
  bool get _visible =>
      _shellVisible &&
      _routeVisible &&
      !_settingsOpen &&
      playerVisible(WidgetsBinding.instance.lifecycleState);
  bool get _canPrefetchEntry =>
      _otherTabSelected &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
      _handle == null &&
      !_busy;
  ExplorationPreferences get _preferences =>
      widget.store.explorationPreferences;
  ExplorationOrientation get _playDirection =>
      _manualOrientation ?? _preferences.orientation;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.store.addListener(_scheduleConfiguration);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _routeVisible = ModalRoute.isCurrentOf(context) ?? true;
    _shellVisible = ShellForeground.of(context);
    _otherTabSelected = ShellForeground.otherTabSelectedOf(context);
    if (!_visible && !_otherTabSelected) _suspend();
    _scheduleConfiguration();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _session?.setFollowingPreopenForeground(state == AppLifecycleState.resumed);
    if (state != AppLifecycleState.resumed) _cancelEntryPrefetch();
    if (_visible || _canPrefetchEntry) {
      _scheduleConfiguration();
    } else if (!_otherTabSelected) {
      _suspend();
    }
  }

  void leaveTab() {
    _saveResumeFollow();
    _shellVisible = false;
    _manualOrientation = null;
    _lastFollowBack = null;
    _feed?.clearVisitPlans();
    _suspend();
    _releaseOrientation();
  }

  static const _resumeFollowKey = 'exploration.resumeFollow';

  void _saveResumeFollow() {
    if (!_following) {
      widget.store.preferences.remove(_resumeFollowKey);
      return;
    }
    final session = _session;
    if (session == null || !session.ready) return;
    final drama = session.detail.drama;
    widget.store.preferences.setString(
      _resumeFollowKey,
      jsonEncode({
        'drama': drama.toJson(),
        'episode': session.episode.number,
        'position': session.currentPosition,
      }),
    );
  }

  Set<String> _eligibleSourceIds(ExplorationGroup group) {
    final ids = <String>{};
    for (final rule in group.rules) {
      for (final site in widget.store.sourcesForExplorationRule(rule)) {
        if (!site.available || site.liveOnly || site.id.isEmpty) continue;
        ids.add(site.id);
      }
    }
    return ids;
  }

  List<ExplorationSeed> _entrySeeds(ExplorationGroup group) {
    final eligible = _eligibleSourceIds(group);
    final raw = widget.store.preferences.getString(_resumeFollowKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          final drama = Drama.fromJson(
            Map<String, dynamic>.from(decoded['drama'] as Map),
          );
          if (eligible.contains(drama.source) &&
              widget.store.allowsSource(drama.source)) {
            return [
              ExplorationSeed(
                drama,
                episode: int.tryParse('${decoded['episode']}'),
                position: Duration(
                  milliseconds:
                      (((decoded['position'] as num?)?.toDouble() ?? 0) * 1000)
                          .round(),
                ),
              ),
            ];
          }
        }
      } catch (_) {}
    }
    final favorites = widget.store.favorites
        .where((drama) => eligible.contains(drama.source))
        .toList();
    if (favorites.isEmpty) return const [];
    final drama = favorites[Random().nextInt(favorites.length)];
    final entry = widget.store.watched(drama.id);
    return [
      ExplorationSeed(
        drama,
        episode: entry?.episode,
        position: entry == null
            ? Duration.zero
            : Duration(milliseconds: (entry.position * 1000).round()),
      ),
    ];
  }

  void _suspend() {
    final session = _session;
    session?.suspendExploration();
    _lastFollowBack = null;
    _entryPrefetchRequested = false;
    _feed?.cancelPrefetch();
    _draggingPage = false;
    if (!_busy && (session == null || session.ready || session.error != null)) {
      return;
    }
    _generation++;
    _feed?.cancelNavigation();
    _completeProbe();
    _resetVideoTransition();
    _releasePlayer();
    _busy = _probing = _following = _resumedExploration = false;
    _transitionDrama = null;
  }

  void _scheduleConfiguration() {
    if (!mounted || _scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (mounted) _configure();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _cancelEntryPrefetch() {
    if (!_entryPrefetchRequested) return;
    _entryPrefetchRequested = false;
    _feed?.cancelPrefetch();
  }

  void _configure() {
    final prefs = _preferences;
    final group = widget.store.eligibleExplorationGroup;
    final profileChanged = _profileEpoch != widget.store.profileEpoch;
    if (profileChanged || !prefs.enabled || group == null) {
      if (_feed != null || _orientation != null) {
        _reset();
        _releaseOrientation();
        setState(() {});
      }
      return;
    }
    final prefetchEntry = prefs.prefetchBeforeEntry && _canPrefetchEntry;
    if (!prefs.prefetchBeforeEntry || (!_visible && !prefetchEntry)) {
      _cancelEntryPrefetch();
    }
    if (!_visible && !prefetchEntry && _feed == null) return;
    final groupKey = jsonEncode(group.toJson());
    final activeSource = _session?.detail.drama.source;
    if (_groupKey != groupKey ||
        _feed?.refreshEligibility() == true ||
        (activeSource != null && !widget.store.allowsSource(activeSource))) {
      _reset();
      if (!_visible && !prefetchEntry) {
        setState(() {});
        return;
      }
      _groupKey = groupKey;
      _feed = ExplorationFeedController(
        repository: AppScope.of(context).repository,
        group: group,
        preferences: prefs,
        sourcesForRule: widget.store.sourcesForExplorationRule,
        seeds: _entrySeeds(group),
      );
      setState(() {});
    }
    final before = _lastPreferences;
    if (before != null && before.orientation != prefs.orientation) {
      _manualOrientation = null;
      _completeProbe();
    }
    if (!identical(before, prefs)) {
      _lastPreferences = prefs;
      _feed?.updatePreferences(prefs);
    }
    if (!_visible) {
      final feed = _feed;
      if (prefetchEntry &&
          !_entryPrefetchRequested &&
          feed != null &&
          feed.current == null) {
        _entryPrefetchRequested = true;
        unawaited(feed.prefetchEntry());
      }
      return;
    }
    _entryPrefetchRequested = false;
    if (!_draggingPage && !_pageCommitPending) _centerPager();
    _session?.setForeground(true);
    _checkIncomingFrame();
    if (_playDirection != _orientation) {
      _applyOrientation(_playDirection);
      setState(() {});
    }
    if (_handle == null && !_busy && _error.isEmpty) unawaited(_move(1));
  }

  void _applyOrientation(ExplorationOrientation orientation) {
    _orientation = orientation;
    unawaited(
      AppDevice.setPlayerOrientation(
        orientation == ExplorationOrientation.landscape
            ? PlayerOrientation.autoLandscape
            : PlayerOrientation.lockedPortrait,
      ),
    );
  }

  void _releaseOrientation() {
    if (_orientation == null) return;
    _orientation = null;
    unawaited(AppDevice.releaseOrientation());
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
  }

  void _completeProbe() {
    final probe = _probe;
    if (probe != null && !probe.isCompleted) probe.complete(null);
  }

  void _resetVideoTransition() {
    _progressTimer?.cancel();
    _progressTimer = null;
    _incomingPosition = null;
    _transitionDrama = null;
    _maskVideo = false;
    _showProgress = false;
  }

  void _startProgressTimer() {
    _progressTimer?.cancel();
    _progressTimer = Timer(Motion.long, () {
      if (mounted && (_busy || _maskVideo)) {
        setState(() => _showProgress = true);
      }
    });
  }

  void _beginVideoTransition(ExplorationSelection selection) {
    setState(() {
      _incomingPosition = null;
      _maskVideo = true;
      _transitionDrama = selection.drama.cover.isEmpty ? null : selection.drama;
      _showProgress = false;
      _startProgressTimer();
    });
  }

  bool _scrolled(ScrollNotification notification) {
    if (notification.depth != 0 || _following || !_pages.hasClients) {
      return false;
    }
    switch (notification) {
      case ScrollStartNotification(:final dragDetails) when dragDetails != null:
        _draggingPage = true;
        _swipePrefetched = false;
      case ScrollUpdateNotification(:final dragDetails)
          when _draggingPage && dragDetails != null:
        final page = _pages.page ?? 1;
        if (!_swipePrefetched && page > 1.025 && !_busy && !_maskVideo) {
          _swipePrefetched = true;
          _prefetchSwipe(1);
        }
      case ScrollEndNotification() when _draggingPage:
        _draggingPage = false;
        final step = (_pages.page ?? 1).round() - 1;
        if (step == 0 || _pageCommitPending) break;
        _pageCommitPending = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          _pageCommitPending = false;
          if (_busy ||
              _maskVideo ||
              !_visible ||
              _following ||
              _session?.ready != true ||
              step < 0 && _feed?.canGoBack != true) {
            _centerPager();
            return;
          }
          unawaited(_move(step, fromPager: true));
        });
      default:
        break;
    }
    return false;
  }

  void _centerPager() {
    if (_pages.hasClients && _pages.page != 1) _pages.jumpToPage(1);
  }

  void _prefetchSwipe(int step) {
    final feed = _feed;
    if (_visible && step > 0 && feed != null && !feed.canGoForward) {
      unawaited(feed.prefetch(swipeIntent: true));
    }
  }

  void _reset() {
    _generation++;
    _completeProbe();
    _resetVideoTransition();
    _feed?.dispose();
    _feed = null;
    _entryPrefetchRequested = false;
    _releasePlayer();
    _groupKey = '';
    _lastPreferences = null;
    _error = '';
    _following = false;
    _resumedExploration = false;
    _lastFollowBack = null;
    _transitionDrama = null;
    _busy = false;
    _probing = false;
    _ended = false;
  }

  void _releasePlayer() {
    unawaited(_positions?.cancel());
    unawaited(_buffering?.cancel());
    unawaited(_buffer?.cancel());
    _positions = null;
    _buffering = null;
    _buffer = null;
    _positionPlayer = null;
    _framePlayer?.firstFrameTag.removeListener(_checkIncomingFrame);
    _framePlayer = null;
    _handle?.session.removeListener(_sessionChanged);
    _handle?.dispose();
    _handle = null;
    _lastPosition = null;
  }

  @override
  void dispose() {
    _saveResumeFollow();
    WidgetsBinding.instance.removeObserver(this);
    widget.store.removeListener(_scheduleConfiguration);
    _reset();
    _pages.dispose();
    _releaseOrientation();
    unawaited(AppDevice.resetBrightness());
    super.dispose();
  }

  bool _valid(int ticket) => mounted && ticket == _generation;

  ExplorationVisit? _recordVisit() {
    final session = _session;
    final feed = _feed;
    final current = feed?.current;
    if (session == null ||
        !session.ready ||
        feed == null ||
        current == null ||
        _following ||
        _probing ||
        current.drama.source != session.detail.drama.source ||
        current.drama.id != session.detail.drama.id) {
      return null;
    }
    feed.recordPosition(
      episodeId: session.episode.id,
      position: Duration(
        milliseconds: (session.currentPosition * 1000).round(),
      ),
    );
    final recorded = feed.current;
    return recorded?.episodeId == session.episode.id ? recorded : null;
  }

  Future<void> _move(
    int step, {
    bool retry = false,
    bool skipHistory = false,
    bool fromPager = false,
  }) async {
    final feed = _feed;
    if (_busy || !_visible || feed == null) return;
    if (step < 0 && !feed.canGoBack) return;
    final outgoing = skipHistory ? null : _recordVisit();
    final ticket = ++_generation;
    setState(() {
      _resetVideoTransition();
      _busy = true;
      _error = '';
      _ended = false;
      _maskVideo = fromPager;
      _transitionDrama = fromPager ? feed.previewWork(step) : null;
      _startProgressTimer();
    });
    if (fromPager) _centerPager();
    final clock = Stopwatch()..start();
    Duration selectionBudget() =>
        _moveTimeout - _orientationProbeTimeout - clock.elapsed;
    var rejected = false;
    var timedOut = false;
    try {
      final budget = selectionBudget();
      var selected = retry
          ? await feed.retry(timeout: budget)
          : step < 0
          ? await feed.previous(timeout: budget)
          : await feed.next(skipHistory: skipHistory, timeout: budget);
      for (var attempts = 0; attempts < 8 && selected != null; attempts++) {
        if (!_valid(ticket) || !_visible) {
          await feed.repository
              .release(selected.plan.session)
              .catchError((Object _) {});
          return;
        }
        final candidate = selected;
        _beginVideoTransition(candidate);
        final accepted = await _open(
          candidate,
          ticket,
          feed,
          outgoing: attempts == 0 ? outgoing : null,
        );
        if (!_valid(ticket) || !_visible) return;
        if (accepted) {
          _incomingPosition = candidate.position;
          _checkIncomingFrame();
          _resumedExploration = false;
          _error = '';
          return;
        }
        rejected = true;
        setState(() {
          _transitionDrama = null;
          _showProgress = false;
          _startProgressTimer();
        });
        feed.discardCurrent();
        final remaining = selectionBudget();
        if (remaining <= Duration.zero) {
          timedOut = true;
          break;
        }
        if (attempts == 7) break;
        selected = step < 0
            ? await feed.previous(timeout: remaining)
            : await feed.next(skipHistory: true, timeout: remaining);
      }
      if (!_valid(ticket)) return;
      if (rejected && _probing) _releasePlayer();
      _error = timedOut
          ? tr('操作超时，请重试')
          : feed.error.isNotEmpty
          ? tr(feed.error)
          : rejected
          ? tr('当前组暂未找到符合播放方向的视频')
          : tr('当前组没有更多可播放作品');
    } catch (_) {
      if (_valid(ticket)) _error = tr('获取探索作品失败，请重试');
    } finally {
      if (_valid(ticket)) {
        setState(() {
          _busy = false;
          _probing = false;
          if (_incomingPosition == null) _resetVideoTransition();
        });
        _prefetchIfReady();
      }
    }
  }

  Future<bool> _open(
    ExplorationSelection selection,
    int ticket,
    ExplorationFeedController feed, {
    ExplorationVisit? outgoing,
  }) async {
    final clock = Stopwatch()..start();
    void log(String phase) {
      final seconds = (clock.elapsedMilliseconds / 1000).toStringAsFixed(1);
      DiaryService.add('[Explore] open $phase elapsed=${seconds}s');
    }

    final episodes = selection.detail.episodes;
    final index = episodes.indexWhere(
      (episode) => episode.id == selection.episode.id,
    );
    if (index < 0 || !widget.store.allowsSource(selection.drama.source)) {
      await feed.repository
          .release(selection.plan.session)
          .catchError((Object _) {});
      log('selection_rejected');
      return false;
    }
    final position = selection.position.inMilliseconds / 1000;
    final direction = _playDirection;
    final filter =
        !selection.isHistory &&
        (direction == ExplorationOrientation.portrait
            ? _preferences.skipLandscapeInPortrait
            : _preferences.skipPortraitInLandscape);
    _lastPosition = null;
    setState(() => _probing = filter);
    final session = _session;
    log(session == null ? 'create_player' : 'switch_work');
    if (session == null) {
      _handle = PlaybackHandle(
        repository: AppScope.of(context).repository,
        store: widget.store,
        detail: selection.detail,
        index: index,
        position: position,
        autoplay: !filter,
        exploration: true,
        preopenWhileFollowing: true,
        initialPlan: selection.plan,
        onEpisodeCompleted: _completed,
      );
      _handle!.session
        ..setFollowingPreopenForeground(
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
        )
        ..addListener(_sessionChanged);
      _sessionChanged();
      setState(() {});
    } else {
      await session.playWork(
        selection.detail,
        index,
        position: position,
        plan: selection.plan,
        playWhenReady: !filter,
        retainPreviousPlan: outgoing == null
            ? null
            : (plan) {
                if (_valid(ticket) && _visible && identical(_feed, feed)) {
                  feed.retainVisitPlan(outgoing, plan);
                } else {
                  unawaited(
                    feed.repository
                        .release(plan.session)
                        .catchError((Object _) {}),
                  );
                }
              },
      );
    }
    if (!_valid(ticket)) {
      log('cancelled');
      return false;
    }
    if (!filter) {
      log('playback_requested');
      return true;
    }
    log('orientation_probe');
    final playing = _session!;
    final probe = _probe = Completer<double?>();
    _sessionChanged();
    final aspect = await probe.future.timeout(
      _orientationProbeTimeout,
      onTimeout: () {
        log('orientation_timeout');
        return null;
      },
    );
    if (identical(_probe, probe)) _probe = null;
    if (!_valid(ticket) || !_visible) {
      log('cancelled');
      return false;
    }
    final accept =
        _playDirection != direction ||
        (aspect != null &&
            (direction == ExplorationOrientation.portrait
                ? aspect <= 1.05
                : aspect >= 1 / 1.05));
    if (!accept) {
      log(aspect == null ? 'orientation_unknown' : 'orientation_mismatch');
      return false;
    }
    setState(() => _probing = false);
    playing.start(index, position: position);
    log('playback_requested');
    return true;
  }

  void _checkIncomingFrame() {
    final start = _incomingPosition;
    final session = _session;
    if (!mounted || !_visible || start == null || session == null) return;
    final active = session.player;
    final state = active.state;
    final backend = active.platform;
    final canReveal = session.audio
        ? !state.buffering
        : backend is AndroidExoPlayer
        ? backend.hasCurrentVideoFrame
        : !state.buffering &&
              (session.videoSize ?? videoDisplaySize(state.videoParams)) !=
                  null &&
              state.position > start;
    if (session.error == null && !(session.ready && canReveal)) {
      return;
    }
    setState(_resetVideoTransition);
  }

  void _sessionChanged() {
    final session = _session;
    if (session == null) return;
    final player = session.player;
    if (!identical(_positionPlayer, player)) {
      unawaited(_positions?.cancel());
      unawaited(_buffering?.cancel());
      unawaited(_buffer?.cancel());
      _positionPlayer = player;
      _framePlayer?.firstFrameTag.removeListener(_checkIncomingFrame);
      final backend = player.platform;
      _framePlayer = backend is AndroidExoPlayer ? backend : null;
      _framePlayer?.firstFrameTag.addListener(_checkIncomingFrame);
      _positions = player.stream.position.listen(_onPosition);
      _buffering = player.stream.buffering.listen((buffering) {
        if (buffering) _feed?.pausePrefetchWarming();
        _checkIncomingFrame();
        _prefetchIfReady();
      });
      _buffer = player.stream.buffer.listen((_) => _prefetchIfReady());
    }
    final probe = _probe;
    if (probe != null &&
        !probe.isCompleted &&
        (session.ready || session.error != null)) {
      if (session.error != null || session.audio) {
        probe.complete(null);
      } else if (session.videoSize case final size?) {
        probe.complete(size.aspectRatio);
      }
    }
    _checkIncomingFrame();
  }

  void _onPosition(Duration position) {
    _checkIncomingFrame();
    final previous = _lastPosition;
    _lastPosition = position;
    final session = _session;
    if (!_visible ||
        _busy ||
        _probing ||
        _following ||
        session == null ||
        !session.ready ||
        !session.player.state.playing ||
        session.paused) {
      return;
    }
    final state = session.player.state;
    final remaining = state.duration - position;
    _prefetchIfReady();
    if (_resumedExploration ||
        previous == null ||
        position <= previous ||
        position - previous > const Duration(seconds: 3) ||
        session.settlingSeek ||
        session.inLoop ||
        session.sleepAtEpisodeEnd) {
      return;
    }
    if (session.hasNext &&
        state.duration > Duration.zero &&
        remaining >= Duration.zero &&
        remaining <= const Duration(seconds: 5)) {
      _follow(advance: false);
    }
  }

  void _prefetchIfReady() {
    final session = _session;
    if (!_visible ||
        _busy ||
        _probing ||
        _following ||
        session == null ||
        !session.ready ||
        session.paused ||
        session.error != null) {
      return;
    }
    final state = session.player.state;
    if (!state.playing) return;
    final fullyBuffered =
        session.local ||
        (state.duration > Duration.zero && state.buffer >= state.duration);
    if (state.buffering && !fullyBuffered) return;
    final warmMedia =
        !state.buffering &&
        (fullyBuffered ||
            state.buffer - state.position >= const Duration(seconds: 3));
    unawaited(
      _feed?.prefetch(fullyBuffered: fullyBuffered, warmMedia: warmMedia),
    );
  }

  void _completed() {
    final session = _session;
    if (!mounted || !_visible || _busy || _following || session == null) return;
    if (session.hasNext && !_resumedExploration) {
      _follow(advance: true);
    } else {
      setState(() => _ended = true);
      unawaited(_move(1));
    }
  }

  void _follow({required bool advance}) {
    final session = _session;
    if (!mounted ||
        _following ||
        _busy ||
        session == null ||
        !session.hasNext) {
      return;
    }
    _recordVisit();
    setState(() {
      _following = true;
      _resumedExploration = false;
    });
    _feed?.pausePrefetch();
    session.setExploration(false, forceNext: true);
    if (advance) unawaited(session.next());
  }

  void _step(int step) {
    final session = _session;
    if (!_visible ||
        _busy ||
        _maskVideo ||
        _draggingPage ||
        _pageCommitPending ||
        session == null ||
        !session.ready ||
        session.locked) {
      return;
    }
    if (_following) {
      unawaited(step > 0 ? session.next() : session.previous());
    } else if (step > 0 || _feed?.canGoBack == true) {
      _prefetchSwipe(step);
      if (_pages.hasClients && !Motion.reduced(context)) {
        _draggingPage = true;
        unawaited(
          _pages.animateToPage(
            1 + step,
            duration: Motion.medium,
            curve: Motion.standard,
          ),
        );
      } else {
        unawaited(_move(step));
      }
    }
  }

  void back() {
    if (!_visible || _session?.locked == true) return;
    if (_manualOrientation != null) {
      _toggleOrientation();
      return;
    }
    _generation++;
    _feed?.cancelNavigation();
    _completeProbe();
    final previous = _lastFollowBack;
    final now = _backClock.elapsed;
    if (previous != null && now - previous < const Duration(seconds: 1)) {
      widget.onBack();
    } else if (_following) {
      _lastFollowBack = now;
      _resumeExploration();
      unawaited(_move(1, skipHistory: true));
    } else {
      widget.onBack();
    }
  }

  void _resumeExploration() {
    final session = _session;
    if (!_following || session == null || !_visible) return;
    setState(() {
      _following = false;
      _resumedExploration = true;
    });
    session.setExploration(true);
    _recordVisit();
    _prefetchIfReady();
  }

  void _toggleOrientation() {
    final next = _playDirection == ExplorationOrientation.portrait
        ? ExplorationOrientation.landscape
        : ExplorationOrientation.portrait;
    setState(() {
      _manualOrientation = next == _preferences.orientation ? null : next;
      _applyOrientation(next);
    });
    _completeProbe();
  }

  Future<void> _chooseGroup() async {
    final selected = await showOperationSheet<ExplorationGroup>(
      context: context,
      showDragHandle: true,
      builder: (context) {
        final theme = Theme.of(context);
        final isle = OperationSkin.isIsle(theme);
        final pictorial = OperationSkin.isPictorial(theme);
        final adaptive = isle || pictorial;
        final colors = theme.colorScheme;
        final current = widget.store.eligibleExplorationGroup;
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            padding: adaptive ? const EdgeInsets.fromLTRB(12, 0, 12, 12) : null,
            children: [
              if (adaptive)
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
                  child: Semantics(
                    header: true,
                    child: Text(
                      tr('探索组'),
                      style: pictorial
                          ? theme.appBarTheme.titleTextStyle
                          : theme.textTheme.titleLarge,
                    ),
                  ),
                ),
              for (final group in widget.store.eligibleExplorationGroups)
                ListTile(
                  selected: adaptive && current?.id == group.id,
                  selectedTileColor: isle ? colors.primaryContainer : null,
                  selectedColor: isle ? colors.onPrimaryContainer : null,
                  shape: isle
                      ? RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(
                            IsleTheme.groupRadius,
                          ),
                        )
                      : null,
                  title: Text(
                    group.name,
                    style: adaptive && current?.id == group.id
                        ? const TextStyle(fontWeight: FontWeight.w700)
                        : null,
                  ),
                  trailing: current?.id == group.id
                      ? const Icon(Icons.check_rounded)
                      : null,
                  onTap: () => Navigator.pop(context, group),
                ),
              if (adaptive) const Divider(height: 16),
              ListTile(
                leading: const Icon(Icons.settings_outlined),
                iconColor: adaptive ? colors.primary : null,
                title: Text(tr('探索设置')),
                onTap: () => Navigator.pop(
                  context,
                  const ExplorationGroup(id: '', name: '', rules: []),
                ),
              ),
            ],
          ),
        );
      },
    );
    if (!mounted ||
        selected == null ||
        widget.store.profileEpoch != _profileEpoch ||
        !widget.store.canBrowse) {
      return;
    }
    if (selected.id.isEmpty) {
      await _openSettings();
    } else if (widget.store.eligibleExplorationGroups.any(
      (group) => group.id == selected.id,
    )) {
      await widget.store
          .updateExplorationPreferences(
            (prefs) => prefs.copyWith(selectedGroupId: selected.id),
          )
          .catchError(_saveError);
    }
  }

  Future<void> _openSettings() async {
    _settingsOpen = true;
    _suspend();
    _releaseOrientation();
    try {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => ExplorationSettingsPage(store: widget.store),
        ),
      );
    } finally {
      _settingsOpen = false;
      if (mounted) {
        if (_handle == null) _error = '';
        _scheduleConfiguration();
      }
    }
  }

  void _saveError(Object error) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(tr('探索设置保存失败，请重试'))));
  }

  void reselect() => refresh();

  Future<void> refresh() => _move(1, retry: true);

  @override
  Widget build(BuildContext context) {
    final handle = _handle;
    final group = widget.store.eligibleExplorationGroup;
    final orientation = _playDirection;
    final chrome = ExplorationPlayerControls(
      onBack: back,
      onHome: widget.onHome,
      onOrientation: _toggleOrientation,
      onStep: _step,
      onGroup: () => unawaited(_chooseGroup()),
      onFollow: _following
          ? _resumeExploration
          : handle?.session.hasNext == true
          ? () => _follow(advance: false)
          : null,
      following: !_following,
      hideVideo: _probing || _maskVideo,
      loadingCover: _maskVideo
          ? _cover(_transitionDrama, showProgress: _showProgress)
          : null,
      canGoBack: _feed?.canGoBack ?? false,
      groupName: group?.name ?? '',
    );
    if (handle == null) return _empty(group);
    final player = orientation == ExplorationOrientation.landscape
        ? LandscapePlayerPage(
            store: widget.store,
            handle: handle,
            followSensor: false,
            exploration: chrome,
          )
        : PortraitPlayerPage(
            store: widget.store,
            handle: handle,
            exploration: chrome,
          );
    return ColoredBox(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          NotificationListener<ScrollNotification>(
            onNotification: _scrolled,
            child: PageView.builder(
              controller: _pages,
              scrollDirection: Axis.vertical,
              scrollBehavior: explorationScrollBehavior(context),
              physics:
                  _busy || _maskVideo || _following || handle.session.locked
                  ? const NeverScrollableScrollPhysics()
                  : PlayerPagePhysics(firstPage: chrome.canGoBack ? 0 : 1),
              itemCount: 3,
              itemBuilder: (context, index) => index == 1
                  ? _KeepPlaying(child: player)
                  : _cover(_feed?.previewWork(index - 1)),
            ),
          ),
          if (_busy && !_maskVideo && _showProgress && !handle.session.locked)
            const IgnorePointer(
              child: Center(child: CircularProgressIndicator()),
            ),
          if (_error.isNotEmpty)
            Align(
              alignment: Alignment.center,
              child: Builder(builder: _errorPanel),
            )
          else if (_ended)
            Center(
              child: FilledButton(onPressed: refresh, child: Text(tr('下一部'))),
            ),
        ],
      ),
    );
  }

  Widget _errorPanel(BuildContext context) {
    final theme = Theme.of(context);
    final adaptive =
        OperationSkin.isIsle(theme) || OperationSkin.isPictorial(theme);
    final content = Padding(
      padding: EdgeInsets.all(adaptive ? IsleTheme.pageInset : 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            _error,
            textAlign: adaptive ? TextAlign.center : null,
            style: adaptive ? theme.textTheme.bodyLarge : null,
          ),
          if (adaptive) const SizedBox(height: 8),
          TextButton(onPressed: refresh, child: Text(tr('重试'))),
        ],
      ),
    );
    if (!adaptive) return Card(child: content);
    return SafeArea(
      minimum: const EdgeInsets.all(IsleTheme.pageInset),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Card(
          child: SingleChildScrollView(primary: false, child: content),
        ),
      ),
    );
  }

  Widget _cover(Drama? work, {bool showProgress = false}) => IgnorePointer(
    child: ColoredBox(
      color: Colors.black,
      child: work != null && work.cover.isNotEmpty
          ? DramaCover(
              key: ValueKey((work.source, work.id, work.cover)),
              drama: work,
              radius: 0,
              details: false,
            )
          : showProgress
          ? const Center(child: CircularProgressIndicator())
          : const SizedBox.expand(),
    ),
  );

  Widget _empty(ExplorationGroup? group) => Builder(
    builder: (context) {
      final theme = Theme.of(context);
      final adaptive =
          OperationSkin.isIsle(theme) || OperationSkin.isPictorial(theme);
      final message = _error.isNotEmpty ? _error : tr('请选择探索组和站源');
      final action = group == null ? tr('探索设置') : tr('重试');
      final onAction = group == null ? _openSettings : refresh;
      return Scaffold(
        appBar: AppBar(
          actionsIconTheme: adaptive
              ? IconThemeData(color: theme.colorScheme.primary)
              : null,
          leading: IconButton(
            onPressed: back,
            tooltip: tr('返回'),
            icon: const Icon(Icons.arrow_back_rounded),
          ),
          title: Text(
            group?.name ?? tr('探索'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          actions: [
            IconButton(
              onPressed: widget.onHome,
              tooltip: tr('返回主页'),
              icon: const Icon(Icons.home_outlined),
            ),
            IconButton(
              onPressed: _openSettings,
              tooltip: tr('探索设置'),
              icon: const Icon(Icons.settings_outlined),
            ),
          ],
        ),
        body: SafeArea(
          child: Center(
            child: _busy
                ? const CircularProgressIndicator()
                : adaptive
                ? StatusView(
                    title: message,
                    icon: Icons.explore_outlined,
                    action: action,
                    onAction: onAction,
                  )
                : Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(message, textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        FilledButton(onPressed: onAction, child: Text(action)),
                      ],
                    ),
                  ),
          ),
        ),
      );
    },
  );
}

class _KeepPlaying extends StatefulWidget {
  const _KeepPlaying({required this.child});

  final Widget child;

  @override
  State<_KeepPlaying> createState() => _KeepPlayingState();
}

class _KeepPlayingState extends State<_KeepPlaying>
    with AutomaticKeepAliveClientMixin<_KeepPlaying> {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}
