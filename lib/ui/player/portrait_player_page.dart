import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import '../../app_device.dart';
import '../../app_language.dart';
import '../../episode_download_selection.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';
import '../search/player_search.dart';
import '../../desktop_player_bindings.dart';
import '../app_scope.dart';
import '../downloads/download_actions.dart';
import '../theme/app_theme.dart';
import '../theme/isle_theme.dart';
import '../theme/motion.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../widgets/contained_slider.dart';
import '../widgets/episode_layout_button.dart';
import '../widgets/follow_button.dart';
import 'danmaku_overlay.dart';
import 'episode_grid.dart';
import 'episode_download_marks.dart';
import 'exploration_player_controls.dart';
import 'fade_presence.dart';
import 'isle_mobile_controls.dart';
import 'mini_player.dart';
import 'playback_settings_panel.dart';
import 'pictorial_playback.dart';
import 'playback_sheets.dart';
import 'playback_handle.dart';
import 'player_home_button.dart';
import 'player_lock.dart';
import 'player_surface.dart';
import 'player_input.dart';
import 'player_video.dart';
import 'swipe_controls.dart';

const _maskHeight = 68.0;

String _status(Drama drama) =>
    drama.releaseLabel == tr('状态未知') ? '' : '${drama.releaseLabel} · ';

class PortraitPlayerPage extends StatefulWidget {
  const PortraitPlayerPage({
    super.key,
    required this.store,
    required this.handle,
    this.onFullscreen,
    this.onShortcutFullscreen,
    this.onMiniWindow,
    this.exploration,
  });
  final LocalStore store;
  final PlaybackHandle handle;
  final VoidCallback? onFullscreen;
  final VoidCallback? onShortcutFullscreen;
  final VoidCallback? onMiniWindow;
  final ExplorationPlayerControls? exploration;

  @override
  State<PortraitPlayerPage> createState() => _PortraitPlayerPageState();
}

class _PortraitPlayerPageState extends State<PortraitPlayerPage>
    with WidgetsBindingObserver {
  late final _pages = PageController(initialPage: _currentPage);
  late final _inputs = PlayerInputController(
    session: () => _session,
    scope: PlayerInputScope.portrait,
    onFullscreen:
        widget.exploration != null ||
            widget.onShortcutFullscreen != null ||
            widget.onFullscreen != null
        ? () =>
              (widget.exploration?.onOrientation ??
                      widget.onShortcutFullscreen ??
                      widget.onFullscreen)
                  ?.call()
        : null,
    onHint: _say,
  );
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  Player? _bound;
  Timer? _hintTimer;
  bool _refreshQueued = false;
  String _hint = '';
  bool _scrolling = false;
  bool _edgeHinted = false;
  bool _holding = false;
  int _sheets = 0;
  bool _lockArmed = false;
  int _heldIndex = -1;
  bool _dragging = false;
  double? _seekValue;
  double? _seekTarget;
  SeekDragHaptic? _seekHaptic;
  Timer? _seekTimer;
  Uint8List? _seekPreview;
  Timer? _previewTimer;
  bool _previewBusy = false;
  Timer? _idleTimer;
  bool _idle = false;
  bool _quietSwitch = false;
  bool _episodesSingleColumn = false;
  late bool _lastPaused = _session.paused;
  late int _lastIndex = _session.index;
  bool? _systemBarsHidden;
  EdgeInsets _bars = EdgeInsets.zero;
  final _pointers = <int, Offset>{};
  double? _pinchFrom;
  double _pinchBase = 1;
  double _zoom = 1;
  bool _snapping = false;

  PlaybackSession get _session => widget.handle.session;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _session.addListener(_changed);
    _bind();
    _wake();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _session.removeListener(_changed);
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _hintTimer?.cancel();
    _seekTimer?.cancel();
    _previewTimer?.cancel();
    _idleTimer?.cancel();
    _setSystemBarsHidden(null);
    _pages.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      _session.setForeground(playerVisible(state));

  void _bind() {
    final player = _session.player;
    if (identical(player, _bound)) return;
    _bound = player;
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
    final stream = player.stream;
    _subscriptions.add(
      stream.position.listen((position) {
        final target = _seekTarget;
        if (target != null && (position.inMilliseconds - target).abs() < 1000) {
          _endSeek();
        }
      }),
    );
    for (final changes in [stream.duration, stream.buffering, stream.playing]) {
      _subscriptions.add(changes.listen((_) => _refresh()));
    }
  }

  void _changed() {
    _bind();
    if (_holding && _session.index != _heldIndex) _pressEnd(commit: false);
    if (!_scrolling &&
        _pages.hasClients &&
        _pages.page?.round() != _currentPage) {
      _pages.jumpToPage(_currentPage);
    }
    _refresh();
  }

  void _wake() {
    _idleTimer?.cancel();
    _idle = false;
    _quietSwitch = false;
    _idleTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _idle = true);
    });
  }

  bool get _chromeShown =>
      !_session.locked &&
      (!_session.store.playbackPreferences.autoHideControls ||
          !_idle ||
          _dragging ||
          _session.paused ||
          _session.error != null ||
          _session.loading && !_quietSwitch);

  void _lock() {
    if (_holding) _pressEnd(commit: false);
    unawaited(HapticFeedback.selectionClick());
    _session.setLocked(true);
    _say(tr('已锁定，点屏幕显示锁图标'));
  }

  void _unlock() {
    unawaited(HapticFeedback.selectionClick());
    _session.setLocked(false);
    _wake();
    _say(tr('已解锁'));
  }

  void _setSystemBarsHidden(bool? hidden) {
    final previous = _systemBarsHidden;
    if (previous == hidden) return;
    _systemBarsHidden = hidden;
    if (defaultTargetPlatform == TargetPlatform.android) {
      unawaited(AppDevice.setPortraitSystemBarsHidden(hidden));
    } else if ((previous == true) != (hidden == true)) {
      unawaited(
        SystemChrome.setEnabledSystemUIMode(
          hidden == true
              ? SystemUiMode.immersiveSticky
              : SystemUiMode.edgeToEdge,
        ).catchError((Object _) {}),
      );
    }
  }

  Widget _chrome(Widget child) {
    final shown = _chromeShown;
    return IgnorePointer(
      ignoring: !shown,
      child: AnimatedOpacity(
        opacity: shown ? 1 : 0,
        duration: Motion.of(context, Motion.medium),
        curve: Motion.standard,
        child: child,
      ),
    );
  }

  void _refresh() {
    final switched = _session.index != _lastIndex;
    if (_session.paused != _lastPaused || switched) {
      final quiet = switched && _idle && !_session.paused;
      _lastPaused = _session.paused;
      _lastIndex = _session.index;
      if (quiet) {
        _quietSwitch = true;
      } else {
        _wake();
      }
    }
    if (!mounted || _refreshQueued) return;
    _refreshQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refreshQueued = false;
      if (mounted) setState(() {});
    });
  }

  void _endSeek() {
    _seekTimer?.cancel();
    _seekTarget = null;
    _seekValue = null;
  }

  void _say(String text) {
    _hintTimer?.cancel();
    setState(() => _hint = text);
    _hintTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => _hint = '');
    });
  }

  bool get _scrollEpisodes =>
      widget.exploration == null ? true : !widget.exploration!.following;
  List<int> get _pageIndices => _session.activeEpisodeIndices;
  int get _currentPage => math.max(0, _pageIndices.indexOf(_session.index));

  bool _scrolled(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    final metrics = notification.metrics;
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _edgeHinted = false;
      setState(() => _scrolling = true);
    } else if (notification is ScrollUpdateNotification && _scrolling) {
      if (!_edgeHinted && metrics.pixels < metrics.minScrollExtent - 40) {
        _edgeHinted = true;
        _say(tr('已经是第一集'));
      } else if (!_edgeHinted &&
          metrics.pixels > metrics.maxScrollExtent + 40) {
        _edgeHinted = true;
        _say(tr('已经是最后一集'));
      }
    } else if (notification is ScrollEndNotification) {
      final page = (metrics.pixels / metrics.viewportDimension).round();
      if (_scrolling) setState(() => _scrolling = false);
      final indices = _pageIndices;
      if (_scrollEpisodes &&
          page >= 0 &&
          page < indices.length &&
          indices[page] != _session.index) {
        unawaited(_session.play(indices[page]));
        setState(_wake);
      }
    }
    return false;
  }

  double _fitWidth(VideoFit fit, Size video) => fit
      .size(
        MediaQuery.sizeOf(context),
        video,
        MediaQuery.devicePixelRatioOf(context),
      )
      .width;

  (double, double) get _zoomRange {
    final video = _session.videoSize;
    if (video == null || _session.audio || MediaQuery.sizeOf(context).isEmpty) {
      return (1, 1);
    }
    final width = _fitWidth(_session.videoFit, video);
    return (
      _fitWidth(VideoFit.auto, video) / width,
      _fitWidth(VideoFit.crop, video) / width,
    );
  }

  bool get _pinching => _pinchFrom != null;

  double get _span {
    final [first, second, ...] = _pointers.values.toList();
    return (first - second).distance;
  }

  void _pointerDown(PointerDownEvent event) {
    if (_session.locked) return;
    _pointers[event.pointer] = event.position;
    if (_pointers.length != 2) return;
    if (_holding) _pressEnd(commit: false);
    setState(() {
      _pinchFrom = math.max(_span, 1);
      _pinchBase = _zoom;
    });
  }

  void _pointerMove(PointerMoveEvent event) {
    if (_session.locked) return;
    if (!_pointers.containsKey(event.pointer)) return;
    _pointers[event.pointer] = event.position;
    final from = _pinchFrom;
    if (from == null || _pointers.length != 2) return;
    final (low, high) = _zoomRange;
    setState(() => _zoom = (_pinchBase * _span / from).clamp(low, high));
  }

  void _pointerUp(PointerEvent event) {
    final from = _pinchFrom;
    if (from != null && _pointers.length == 2) _settleZoom();
    _pointers.remove(event.pointer);
    if (_pointers.isEmpty && from != null) setState(() => _pinchFrom = null);
  }

  void _settleZoom() {
    final fit = _session.videoFit;
    final video = _session.videoSize;
    final (low, high) = _zoomRange;
    final threshold = fit == VideoFit.crop
        ? high - (high - low) * .3
        : low + (high - low) * .3;
    final target =
        video == null || high - low <= .01 || (_zoom - _pinchBase).abs() < .05
        ? fit
        : _zoom > threshold
        ? VideoFit.crop
        : VideoFit.auto;
    if (target == fit) return setState(() => _zoom = 1);
    setState(() {
      _snapping = true;
      _zoom *= _fitWidth(fit, video!) / _fitWidth(target, video);
    });
    unawaited(
      _session.setVideoFit(target).catchError((Object _) => _saveFailed()),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() {
        _snapping = false;
        _zoom = 1;
      });
    });
    unawaited(HapticFeedback.selectionClick());
    _say(target == VideoFit.crop ? tr('画面比例：裁切，双指捏合恢复') : tr('画面比例：自动'));
  }

  void _pressStart() {
    if (!_session.boostLocked) _session.holdBoost();
    unawaited(HapticFeedback.selectionClick());
    setState(() {
      _holding = true;
      _heldIndex = _session.index;
      _lockArmed = false;
    });
  }

  void _pressMove(LongPressMoveUpdateDetails details) {
    if (!_holding) return;
    final height = MediaQuery.sizeOf(context).height;
    final armed =
        details.localOffsetFromOrigin.dy >= height / 3 ||
        details.globalPosition.dy >= height - _bars.bottom - _maskHeight;
    if (armed != _lockArmed) {
      unawaited(HapticFeedback.selectionClick());
      setState(() => _lockArmed = armed);
    }
  }

  void _pressEnd({bool commit = true}) {
    if (!_holding) return;
    if (commit && _lockArmed) {
      _session.setBoostLocked(!_session.boostLocked);
    } else if (!_session.boostLocked) {
      _session.endBoost();
    }
    setState(() {
      _holding = false;
      _lockArmed = false;
    });
  }

  Future<void> _sheet(WidgetBuilder builder, {bool fitContent = false}) async {
    setState(() => _sheets++);
    try {
      await showPlayerSheet(
        context,
        builder,
        fitContent: fitContent,
        barrierColor: Colors.transparent,
      );
    } finally {
      if (mounted) setState(() => _sheets--);
    }
  }

  Future<void> _openSettings() {
    if (useTabbedPlaybackSettings(context)) {
      return showPlaybackSettingsPanel(
        context,
        session: _session,
        onFailure: _saveFailed,
        onMiniWindow: widget.onMiniWindow,
      );
    }
    return _sheet(
      (_) => PlaybackSettings(
        session: _session,
        onFailure: _saveFailed,
        onMiniWindow: widget.onMiniWindow,
      ),
    );
  }

  Future<void> _openSynopsis() => _sheet(
    (context) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetHeader(
          children: [
            Expanded(child: Text(tr('简介'), style: sheetTitle)),
            IconButton(
              onPressed: () =>
                  openPlayerSearch(context, _session, alternateSource: true),
              tooltip: tr('全局搜索'),
              icon: const Icon(Icons.search_rounded),
            ),
            IconButton(
              onPressed: () => Navigator.pop(context),
              tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
              icon: const Icon(Icons.close_rounded),
            ),
          ],
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            children: [
              Text(
                _session.detail.drama.title,
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 12),
              Text(
                _session.detail.drama.description.isEmpty
                    ? tr('暂无简介')
                    : _session.detail.drama.description,
              ),
            ],
          ),
        ),
      ],
    ),
  );

  Future<void> _openEpisodes() => _sheet(
    (_) => EpisodeSheet(
      session: _session,
      initialSingleColumn: _episodesSingleColumn,
      onLayoutChanged: (value) => _episodesSingleColumn = value,
      onSeasons: () => unawaited(_openSeasons()),
      canDownload:
          AppScope.of(context).repository.supportsDownloads &&
          widget.store.canDownload,
      onDownload: (indexes) => unawaited(
        downloadEpisodes(context, widget.store, _session.detail, [
          for (final index in indexes) _session.detail.episodes[index],
        ]),
      ),
    ),
  );

  Future<void> _openSeasons() async {
    DramaSeason? picked;
    await _sheet(
      fitContent: true,
      (_) =>
          SeasonSheet(session: _session, onSeason: (season) => picked = season),
    );
    if (!mounted) return;
    if (picked case final season?) {
      await _playSeason(season);
    } else {
      await _openEpisodes();
    }
  }

  Future<void> _playSeason(DramaSeason season) async {
    if (_session.switchingSeason) return;
    if (!await _session.playSeason(season) && mounted) {
      _say(tr('{0}切换失败，请稍后重试', [season.label]));
    }
  }

  void _saveFailed() {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(tr('播放偏好未能保存，请重试'))));
  }

  @override
  Widget build(BuildContext context) {
    _setSystemBarsHidden(
      !desktopPlatform && _session.store.playbackPreferences.hideSystemBars
          ? !_chromeShown
          : null,
    );
    final dark = mobilePlayerTheme(context);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: AppTheme.systemBars(Brightness.dark),
      child: Theme(
        data: dark,
        child: DesktopPlayerShortcuts(
          controller: _inputs,
          repeatSeek: false,
          child: PopScope(
            canPop: !_session.locked,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop && _session.locked) {
                _say(tr('已锁定，点屏幕显示锁图标'));
              }
            },
            child: Scaffold(
              backgroundColor: Colors.black,
              body: Stack(
                fit: StackFit.expand,
                children: [
                  Listener(
                    onPointerDown: _pointerDown,
                    onPointerMove: _pointerMove,
                    onPointerUp: _pointerUp,
                    onPointerCancel: _pointerUp,
                    child: NotificationListener<ScrollNotification>(
                      onNotification: _scrolled,
                      child: PageView.builder(
                        controller: _pages,
                        scrollDirection: Axis.vertical,
                        scrollBehavior: widget.exploration == null
                            ? null
                            : explorationScrollBehavior(context),
                        physics:
                            _pinching || _session.locked || !_scrollEpisodes
                            ? const NeverScrollableScrollPhysics()
                            : const PlayerPagePhysics(),
                        itemCount: _pageIndices.length,
                        itemBuilder: (context, index) =>
                            _page(context, _pageIndices[index]),
                      ),
                    ),
                  ),
                  RepaintBoundary(
                    child: IgnorePointer(
                      ignoring: _scrolling,
                      child: Listener(
                        onPointerSignal: widget.exploration == null
                            ? null
                            : (event) => _inputs.wheel(
                                event,
                                context,
                                volumeOnly: true,
                              ),
                        child: _controls(context),
                      ),
                    ),
                  ),
                  PlayerLockOverlay(
                    locked: _session.locked,
                    alignments: const [Alignment.topRight],
                    padding: EdgeInsets.only(
                      top: _bars.top + 6,
                      right: _bars.right + 12,
                    ),
                    onUnlock: _unlock,
                    onBlocked: () => _say(tr('已锁定，点击锁图标解锁')),
                  ),
                  IgnorePointer(
                    child: AnimatedOpacity(
                      opacity: _sheets > 0 ? 1 : 0,
                      duration: Motion.of(context, Motion.medium),
                      child: const ColoredBox(color: Colors.black54),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _page(BuildContext context, int index) {
    final session = _session;
    final exploration = _scrollEpisodes ? null : widget.exploration;
    final hideVideo = widget.exploration?.hideVideo ?? false;
    final current = index == session.index;
    final loadingCover = current ? exploration?.loadingCover : null;
    final player = current
        ? session.player
        : index == session.standbyIndex
        ? session.standby
        : null;
    final waiting = player == null || current && session.loading;
    return PlayerPointerRegion(
      controller: _inputs,
      enabled: !_session.locked,
      volumeWheel: widget.exploration != null,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (player != null &&
              ((!waiting && !hideVideo) || loadingCover != null))
            Offstage(
              key: const ValueKey('video'),
              offstage: hideVideo && loadingCover == null,
              child: ClipRect(
                child: AnimatedScale(
                  scale: _zoom,
                  duration: _pinching || _snapping
                      ? Duration.zero
                      : Motion.of(context, Motion.medium),
                  curve: Motion.standard,
                  child: PlayerVideo(
                    key: ValueKey(player),
                    handle: widget.handle,
                    player: player,
                    fit: session.videoFit,
                  ),
                ),
              ),
            ),
          if (exploration != null && current)
            FadePresence(
              duration: Motion.medium,
              fadeIn: false,
              child: loadingCover,
            ),
          FadePresence(
            duration: Motion.medium,
            child: waiting && loadingCover == null
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 16,
                      children: [
                        Text(
                          tr('第 {0} 集', [
                            session.detail.episodes[index].number,
                          ]),
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 22,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        if (current) const CircularProgressIndicator(),
                      ],
                    ),
                  )
                : null,
          ),
          if (current) ...[
            if (!hideVideo)
              DanmakuOverlay(
                key: const ValueKey('danmaku'),
                controller: session.danmaku,
                video: session.videoSize,
                fit: session.videoFit,
                style: session.danmakuStyle,
                topLimit: (session.videoSize?.aspectRatio ?? 0) > 1
                    ? math.max(_bars.top, MediaQuery.paddingOf(context).top) +
                          56
                    : null,
              ),
            SwipeControls(
              key: const ValueKey('gestures'),
              session: session,
              enabled: !_pinching && !_session.locked,
              levels: session.store.playbackPreferences.swipeLevels,
              levelsOnSides: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _pinching || _session.locked
                    ? null
                    : session.togglePlayback,
                onLongPressStart: _pinching || _session.locked
                    ? null
                    : (_) => _pressStart(),
                onLongPressMoveUpdate: _session.locked ? null : _pressMove,
                onLongPressEnd: _session.locked ? null : (_) => _pressEnd(),
                onLongPressCancel: _session.locked
                    ? null
                    : () => _pressEnd(commit: false),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _controls(BuildContext context) {
    final session = _session;
    final live = MediaQuery.paddingOf(context);
    final exploration = widget.exploration;
    final view = View.of(context);
    final padding = _bars = EdgeInsets.only(
      left: live.left,
      top: math.max(_bars.top, live.top),
      right: live.right,
      bottom: exploration == null
          ? math.max(_bars.bottom, live.bottom)
          : view.viewPadding.bottom / view.devicePixelRatio,
    );
    final left = padding.left;
    final right = padding.right;
    final bottom = padding.bottom;
    final actionBottom = bottom + (exploration == null ? 16.0 : 8.0);
    final locked = session.boostLocked;
    final isle = isIsleMobileTheme(context);
    final pictorial = OperationSkin.isPictorial(Theme.of(context));
    final header = _header(pictorial: pictorial);
    const minHeaderWidth = 6 * kMinInteractiveDimension + 10;
    final fitHeader =
        pictorial &&
        MediaQuery.sizeOf(context).width - padding.horizontal - 16 <
            minHeaderWidth;
    final onOrientation = exploration?.onOrientation ?? widget.onFullscreen;
    final onFollow = exploration?.onFollow;
    final orientationSpace = onOrientation == null ? 0.0 : 52.0;
    return Stack(
      fit: StackFit.expand,
      children: [
        _chrome(
          const IgnorePointer(
            child: Align(
              alignment: Alignment.topCenter,
              child: _Shade(height: 130, top: true),
            ),
          ),
        ),
        _chrome(
          const IgnorePointer(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: _Shade(height: 220, top: false),
            ),
          ),
        ),
        Center(
          child: IgnorePointer(
            child: AnimatedOpacity(
              opacity: session.ready && session.paused ? 1 : 0,
              duration: Motion.of(context, Motion.short),
              curve: Motion.standard,
              child: AnimatedScale(
                scale: session.ready && session.paused ? 1 : .8,
                duration: Motion.of(context, Motion.short),
                curve: Motion.enter,
                child: Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(
                      alpha: pictorial ? .72 : .35,
                    ),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.play_arrow_rounded,
                    size: 44,
                    color: Colors.white.withValues(alpha: .9),
                  ),
                ),
              ),
            ),
          ),
        ),
        FadePresence(
          duration: Motion.medium,
          child: session.ready && session.stalled
              ? const IgnorePointer(
                  child: Center(child: CircularProgressIndicator()),
                )
              : null,
        ),
        FadePresence(
          duration: Motion.medium,
          child: switch (session.error) {
            final error? => PlaybackFailure(session: session, error: error),
            null => null,
          },
        ),
        if (bottom > 0)
          Positioned(
            key: const ValueKey('system-gesture-guard'),
            left: 0,
            right: 0,
            bottom: 0,
            height: bottom,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: session.locked ? null : session.togglePlayback,
              onVerticalDragStart: session.locked ? null : (_) {},
            ),
          ),
        Positioned(
          key: const ValueKey('header'),
          left: left + 4,
          right: right + 12,
          top: padding.top,
          height: 56,
          child: _chrome(
            fitHeader
                ? FittedBox(
                    fit: BoxFit.scaleDown,
                    child: SizedBox(
                      width: minHeaderWidth,
                      height: 56,
                      child: header,
                    ),
                  )
                : header,
          ),
        ),
        if ((isle || pictorial) &&
            exploration != null &&
            (exploration.onGroup != null || exploration.groupName.isNotEmpty))
          Positioned(
            left: left + 12,
            right: right + 12,
            top: padding.top + 56,
            child: _chrome(
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: ExplorationGroupButton(controls: exploration),
              ),
            ),
          ),
        Positioned(
          left: left,
          right: right,
          bottom: bottom + 140,
          child: FadePresence(
            scaleFrom: .9,
            child: _dragging
                ? IgnorePointer(
                    child: Center(child: _seekBubble(_seekValue ?? 0)),
                  )
                : null,
          ),
        ),
        Positioned(
          key: const ValueKey('progress'),
          left: left + 16,
          right: right + 16,
          bottom: actionBottom + 44,
          height: 44,
          child: _chrome(_progress()),
        ),
        Positioned(
          key: const ValueKey('episodes'),
          left: left + 16,
          right: right + 16 + orientationSpace + (onFollow == null ? 0 : 52),
          bottom: actionBottom,
          height: 44,
          child: _chrome(LayoutBuilder(builder: _episodeActions)),
        ),
        if (onFollow != null)
          Positioned(
            right: right + 16 + orientationSpace,
            bottom: actionBottom,
            width: 44,
            height: 44,
            child: _chrome(
              IconButton(
                onPressed: onFollow,
                icon: Icon(
                  exploration!.following
                      ? Icons.explore_outlined
                      : Icons.playlist_play_rounded,
                ),
                color: Colors.white,
                tooltip: tr(exploration.following ? '继续观看' : '返回探索'),
                style: mobileOverlayIconButtonStyle(
                  context,
                  size: 44,
                  classicBackgroundColor: Colors.white.withValues(alpha: .14),
                  classicRadius: 12,
                ),
              ),
            ),
          ),
        if (onOrientation != null)
          Positioned(
            key: const ValueKey('fullscreen'),
            right: right + 16,
            bottom: actionBottom,
            width: 44,
            height: 44,
            child: _chrome(
              IconButton(
                onPressed: () {
                  setState(_wake);
                  onOrientation();
                },
                icon: Icon(
                  widget.exploration == null
                      ? Icons.fullscreen_rounded
                      : Icons.screen_rotation_alt_rounded,
                ),
                color: Colors.white,
                tooltip: tr(desktopPlatform ? '全屏' : '切换横屏'),
                style: mobileOverlayIconButtonStyle(
                  context,
                  size: 44,
                  classicBackgroundColor: Colors.white.withValues(alpha: .14),
                  classicRadius: 12,
                ),
              ),
            ),
          ),
        Positioned(
          left: left,
          right: right,
          top: padding.top + 76,
          child: FadePresence(
            child: _holding
                ? IgnorePointer(child: Center(child: _boostBadge()))
                : null,
          ),
        ),
        if (_holding) ...[
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: bottom + _maskHeight,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Colors.transparent, Color(0xAB000000)],
                  ),
                ),
                child: Padding(
                  padding: EdgeInsets.only(bottom: bottom),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    spacing: 8,
                    children: [
                      Icon(
                        !_lockArmed
                            ? Icons.fast_forward_rounded
                            : locked
                            ? Icons.lock_open_rounded
                            : Icons.lock_rounded,
                        size: 20,
                        color: Colors.white,
                      ),
                      Text(
                        tr(
                          switch ((_lockArmed, locked)) {
                            (true, true) => '松手取消 {0}',
                            (true, false) => '松手锁定 {0}',
                            (false, true) => '下滑松手取消 {0}',
                            (false, false) => '下滑松手锁定 {0}',
                          },
                          [session.store.playbackPreferences.boostLabel],
                        ),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
        FadePresence(
          child: _hint.isEmpty
              ? null
              : IgnorePointer(
                  child: Align(
                    alignment: const Alignment(0, -.5),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: .72),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        _hint,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                        ),
                      ),
                    ),
                  ),
                ),
        ),
        if (session.saveWarning case final warning?)
          Positioned(
            top: padding.top + 64,
            left: left + 12,
            right: right + 12,
            child: Material(
              color: const Color(0xE6322424),
              borderRadius: BorderRadius.circular(10),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        warning,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: session.saveProgress,
                      child: Text(tr('重试保存')),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _header({required bool pictorial}) {
    final session = _session;
    final exploration = widget.exploration;
    const shadow = [Shadow(color: Color(0x66000000), blurRadius: 2)];
    return Row(
      spacing: 2,
      children: [
        IconButton(
          onPressed:
              exploration?.onBack ??
              () => unawaited(widget.handle.maybePop(context)),
          icon: const Icon(Icons.arrow_back_rounded),
          color: Colors.white,
          tooltip: tr('返回'),
          style: mobileOverlayIconButtonStyle(context, size: 48),
        ),
        if (exploration != null)
          IconButton(
            onPressed: exploration.onHome,
            icon: const Icon(Icons.home_rounded),
            color: Colors.white,
            tooltip: tr('返回主页'),
            style: mobileOverlayIconButtonStyle(context, size: 48),
          )
        else if (PlayerHomeButton.available(context))
          PlayerHomeButton(saveProgress: _session.flushProgressOnExit),
        if (isIsleMobileTheme(context) || pictorial)
          Expanded(
            child: TextButton(
              onPressed: () => unawaited(_openSynopsis()),
              style: TextButton.styleFrom(
                alignment: Alignment.centerLeft,
                minimumSize: const Size(44, 44),
                padding: const EdgeInsets.symmetric(horizontal: 4),
                foregroundColor: Colors.white,
              ),
              child: Text(
                '${session.detail.drama.title} · ${session.episode.label}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  shadows: shadow,
                ),
              ),
            ),
          )
        else
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => unawaited(_openSynopsis()),
                  child: Text(
                    session.detail.drama.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      shadows: shadow,
                    ),
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 8,
                  children: [
                    Flexible(
                      child: Text(
                        session.episode.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: .78),
                          fontSize: 12,
                          shadows: shadow,
                        ),
                      ),
                    ),
                    if (exploration != null &&
                        (exploration.onGroup != null ||
                            exploration.groupName.isNotEmpty))
                      Flexible(
                        child: ExplorationGroupButton(controls: exploration),
                      ),
                  ],
                ),
              ],
            ),
          ),
        FollowIcon(
          store: widget.store,
          drama: session.detail.drama,
          color: Colors.white,
          activeColor: pictorial
              ? playerTheme(context).colorScheme.primary
              : Theme.of(context).colorScheme.primaryFixedDim,
        ),
        if (!desktopPlatform) PlayerLockButton(locked: false, onPressed: _lock),
        IconButton(
          onPressed: () => unawaited(_openSettings()),
          icon: const Icon(Icons.settings_rounded),
          color: Colors.white,
          tooltip: tr('播放设置'),
          style: mobileOverlayIconButtonStyle(context, size: 48),
        ),
      ],
    );
  }

  Widget _seekBubble(double value) {
    final preview = _seekPreview;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: mobileOverlayBadgeDecoration(context, classicOpacity: .55),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (preview != null)
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.memory(
                preview,
                width: 168,
                height: 94,
                fit: BoxFit.cover,
                gaplessPlayback: true,
              ),
            ),
          if (preview != null) const SizedBox(height: 6),
          Text.rich(
            TextSpan(
              text: formatClock(Duration(milliseconds: value.round())),
              children: [
                TextSpan(
                  text: ' / ${formatClock(_session.player.state.duration)}',
                  style: TextStyle(color: Colors.white.withValues(alpha: .6)),
                ),
              ],
            ),
            style: const TextStyle(
              color: Colors.white,
              fontSize: 22,
              fontWeight: FontWeight.w700,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }

  void _startPreview() {
    _stopPreview();
    if (!_session.preferences.thumbnailPreview) return;
    _schedulePreview();
  }

  void _schedulePreview() {
    _previewTimer?.cancel();
    _previewTimer = Timer(const Duration(milliseconds: 300), _capturePreview);
  }

  Future<void> _capturePreview() async {
    if (!mounted || _previewBusy || !_dragging) return;
    _previewBusy = true;
    try {
      final bytes = await _session.captureFrame();
      if (mounted && _dragging && bytes != null) {
        setState(() => _seekPreview = bytes);
      }
    } catch (_) {
    } finally {
      _previewBusy = false;
    }
  }

  void _stopPreview() {
    _previewTimer?.cancel();
    _previewTimer = null;
    _previewBusy = false;
    if (mounted && _seekPreview != null) setState(() => _seekPreview = null);
  }

  Widget _progress() => RepaintBoundary(
    child: PlaybackProgressBuilder(
      player: _session.player,
      active: _chromeShown,
      builder: _progressBar,
    ),
  );

  Widget _progressBar(BuildContext context) {
    final session = _session;
    final state = session.player.state;
    final duration = state.duration;
    final seekable = session.ready && duration > Duration.zero;
    final max = duration.inMilliseconds > 0
        ? duration.inMilliseconds.toDouble()
        : 1.0;
    final position = (_seekValue ?? state.position.inMilliseconds.toDouble())
        .clamp(0.0, max);
    final dragging = _dragging;
    final colors = Theme.of(context).colorScheme;
    final slider = SliderTheme(
      data: SliderTheme.of(context).copyWith(
        trackHeight: dragging ? 6 : 3,
        padding: EdgeInsets.zero,
        activeTrackColor: colors.primary,
        thumbColor: colors.primary,
        inactiveTrackColor: Colors.white.withValues(alpha: .25),
        secondaryActiveTrackColor: Colors.white.withValues(alpha: .6),
        thumbShape: RoundSliderThumbShape(
          enabledThumbRadius: dragging ? 10 : 6,
        ),
        overlayShape: SliderComponentShape.noOverlay,
        trackShape: const RoundedRectSliderTrackShape(),
      ),
      child: ContainedSlider(
        slider: Slider(
          value: position,
          max: max,
          secondaryTrackValue: bufferedTrackEnd(
            state,
            displayedPosition: position,
          ),
          semanticFormatterCallback: (value) =>
              formatClock(Duration(milliseconds: value.round())),
          onChangeStart: seekable
              ? (value) {
                  _seekTimer?.cancel();
                  _seekTarget = null;
                  _seekHaptic = SeekDragHaptic(
                    enabled: _session.store.playbackPreferences.seekDragHaptic,
                  );
                  setState(() {
                    _dragging = true;
                    _seekValue = value;
                  });
                  _startPreview();
                }
              : null,
          onChanged: seekable
              ? (value) {
                  setState(() => _seekValue = value);
                  _seekHaptic?.update(value, max);
                  _schedulePreview();
                }
              : null,
          onChangeEnd: (value) {
            _dragging = false;
            _seekHaptic = null;
            _stopPreview();
            _wake();
            if (seekable) {
              _seekTarget = value;
              _seekTimer?.cancel();
              _seekTimer = Timer(const Duration(seconds: 2), () {
                if (mounted) setState(_endSeek);
              });
              unawaited(session.seekTo(Duration(milliseconds: value.round())));
              setState(() {});
            } else {
              setState(_endSeek);
            }
          },
        ),
      ),
    );
    return IsleTimeTrack(
      current: formatClock(Duration(milliseconds: position.round())),
      total: formatClock(duration),
      dragging: dragging,
      slider: slider,
    );
  }

  Widget _episodeActions(BuildContext context, BoxConstraints constraints) {
    final strip = _episodeStrip(context);
    if (defaultTargetPlatform == TargetPlatform.android ||
        !isIsleMobileTheme(context) ||
        !_session.danmakuSupported) {
      return strip;
    }
    final minStripWidth = 88 + MediaQuery.textScalerOf(context).scale(80);
    final room = constraints.maxWidth - minStripWidth - 8;
    if (room < IsleTheme.touchTarget.width) return strip;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        Expanded(child: strip),
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: room),
          child: MobileDanmakuButton(session: _session, onFailure: _saveFailed),
        ),
      ],
    );
  }

  Widget _episodeStrip(BuildContext context) {
    final drama = _session.detail.drama;
    final count = _session.detail.episodes.length;
    final status = _status(drama);
    final pictorial = OperationSkin.isPictorial(Theme.of(context));
    return Material(
      color: mobileEpisodeSurface(context),
      borderRadius: BorderRadius.circular(
        pictorial
            ? PictorialTheme.controlRadius
            : isIsleMobileTheme(context)
            ? 16
            : 12,
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: _openEpisodes,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 12, 0),
          child: Row(
            spacing: 8,
            children: [
              const Icon(
                Icons.view_list_rounded,
                size: 18,
                color: Colors.white,
              ),
              if (pictorial)
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      text: tr('选集'),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                      children: [
                        TextSpan(
                          text: ' ${tr('· {0}共 {1} 集', [status, count])}',
                          style: TextStyle(
                            color: Theme.of(
                              context,
                            ).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                )
              else ...[
                Text(
                  tr('选集'),
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Expanded(
                  child: Text(
                    tr('· {0}共 {1} 集', [status, count]),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: .72),
                      fontSize: 14,
                    ),
                  ),
                ),
              ],
              const Icon(
                Icons.keyboard_arrow_up_rounded,
                size: 20,
                color: Colors.white,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _boostBadge() => Container(
    height: 32,
    padding: const EdgeInsets.symmetric(horizontal: 14),
    decoration: OperationSkin.isPictorial(Theme.of(context))
        ? mobileOverlayBadgeDecoration(context)
        : BoxDecoration(
            color: Colors.black.withValues(alpha: .5),
            borderRadius: BorderRadius.circular(16),
          ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 6,
      children: [
        const Icon(Icons.fast_forward_rounded, size: 16, color: Colors.white),
        Text(
          tr('{0}播放中', [_session.store.playbackPreferences.boostLabel]),
          style: const TextStyle(
            color: Colors.white,
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    ),
  );
}

class _Shade extends StatelessWidget {
  const _Shade({required this.height, required this.top});
  final double height;
  final bool top;

  @override
  Widget build(BuildContext context) {
    final isle = isIsleMobileTheme(context);
    return SizedBox(
      width: double.infinity,
      height: height,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: OperationSkin.isPictorial(Theme.of(context))
              ? top
                    ? pictorialTopShade
                    : pictorialBottomShade
              : isle
              ? islePlayerShade(top: top)
              : LinearGradient(
                  begin: top ? Alignment.topCenter : Alignment.bottomCenter,
                  end: top ? Alignment.bottomCenter : Alignment.topCenter,
                  colors: [
                    Color(top ? 0x8C000000 : 0xA6000000),
                    const Color(0x00000000),
                  ],
                ),
        ),
      ),
    );
  }
}

class EpisodeSheet extends StatefulWidget {
  const EpisodeSheet({
    super.key,
    required this.session,
    required this.onSeasons,
    required this.canDownload,
    required this.onDownload,
    this.initialSingleColumn = false,
    this.onLayoutChanged,
  });
  final PlaybackSession session;
  final VoidCallback onSeasons;
  final bool canDownload;
  final ValueChanged<List<int>> onDownload;
  final bool initialSingleColumn;
  final ValueChanged<bool>? onLayoutChanged;

  @override
  State<EpisodeSheet> createState() => _EpisodeSheetState();
}

class _EpisodeSheetState extends State<EpisodeSheet> {
  late final int _epoch = widget.session.store.profileEpoch;
  EpisodeDownloadSelection? _downloadSelection;
  late bool _episodesSingleColumn = widget.initialSingleColumn;
  late final EpisodeDownloadMarks _downloadMarks;

  PlaybackSession get _session => widget.session;
  bool get _canDownload =>
      widget.canDownload &&
      _session.usable &&
      _epoch == _session.store.profileEpoch &&
      _session.store.canDownload &&
      _session.store.allowsSource(_session.detail.drama.source) &&
      _session.repository.supportsDownloads;
  EpisodeDownloadSelection? get _selection =>
      identical(_downloadSelection?.episodes, _session.detail.episodes)
      ? _downloadSelection
      : null;

  @override
  void initState() {
    super.initState();
    _downloadMarks = EpisodeDownloadMarks(widget.session.repository)
      ..addListener(_marksChanged);
  }

  @override
  void dispose() {
    _downloadMarks.removeListener(_marksChanged);
    _downloadMarks.dispose();
    super.dispose();
  }

  void _marksChanged() {
    if (!mounted) return;
    setState(() => _selection?.removeLocked());
  }

  void _select(bool selecting) => setState(() {
    _downloadSelection = selecting
        ? EpisodeDownloadSelection(
            _session.detail.episodes,
            routeName: _session.activeEpisodeRoute?.name,
            includeVip: _session.store.downloadPreferences.includeVip,
            locked: _downloadMarks.locked,
          )
        : null;
  });

  void _download() {
    if (!_canDownload || ModalRoute.isCurrentOf(context) != true) return;
    final indexes = _selection?.selectedIndexes;
    if (indexes == null || indexes.isEmpty) return;
    Navigator.pop(context);
    widget.onDownload(indexes);
  }

  @override
  Widget build(BuildContext context) {
    _downloadMarks.watch(_session.detail);
    final selection = _selection;
    return PopScope(
      canPop: selection == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _select(false);
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SheetHeader(
            children:
                selection != null &&
                    OperationSkin.isPictorial(Theme.of(context))
                ? [
                    Expanded(
                      child: PictorialDownloadActions(
                        selectedCount: selection.count,
                        allSelected: selection.allSelected,
                        onCancel: () => _select(false),
                        onToggleAll: () => setState(selection.toggleAll),
                        onDownload: selection.count == 0 ? null : _download,
                      ),
                    ),
                  ]
                : selection != null
                ? [
                    Expanded(
                      child: Text(
                        tr('已选 {0} 集', [selection.count]),
                        style: sheetTitle,
                      ),
                    ),
                    TextButton(
                      onPressed: () => _select(false),
                      child: Text(tr('取消')),
                    ),
                    TextButton(
                      onPressed: () => setState(selection.toggleAll),
                      child: Text(
                        selection.allSelected ? tr('取消全选') : tr('全选'),
                      ),
                    ),
                    FilledButton(
                      onPressed: selection.count == 0 ? null : _download,
                      child: Text(tr('下载')),
                    ),
                  ]
                : [
                    Expanded(child: Text(tr('选集'), style: sheetTitle)),
                    EpisodeLayoutButton(
                      singleColumn: _episodesSingleColumn,
                      onPressed: () {
                        setState(() {
                          _episodesSingleColumn = !_episodesSingleColumn;
                        });
                        widget.onLayoutChanged?.call(_episodesSingleColumn);
                      },
                    ),
                    if (_canDownload)
                      IconButton(
                        onPressed: () => _select(true),
                        icon: const Icon(Icons.download_rounded),
                        tooltip: tr('下载选集'),
                      ),
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close_rounded),
                      tooltip: MaterialLocalizations.of(
                        context,
                      ).closeButtonTooltip,
                    ),
                  ],
          ),
          Expanded(
            child: ListenableBuilder(
              listenable: _session,
              builder: (context, _) => EpisodeGrid(
                playback: _session,
                header: _selection == null && _session.detail.seasons.isNotEmpty
                    ? _seasonBar(context)
                    : null,
                episodes: _session.detail.episodes,
                current: _session.index,
                selection: _selection,
                downloaded: _downloadMarks.downloaded,
                downloading: _downloadMarks.downloading,
                touch: true,
                singleColumn: _episodesSingleColumn,
                onSelectionChanged: () => setState(() {}),
                onPick: (index) {
                  Navigator.pop(context);
                  unawaited(_session.pickEpisode(index));
                },
                onRoutePicked: (route) async {
                  if (await _session.changeEpisodeRoute(route) ||
                      !context.mounted) {
                    return;
                  }
                  ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                    SnackBar(content: Text(tr('这条线路缺少当前分集，可从列表选择其他集'))),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _seasonBar(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final pictorial = OperationSkin.isPictorial(Theme.of(context));
    final seasons = _session.detail.seasons;
    final current = seasons
        .where((season) => season.drama.id == _session.detail.drama.id)
        .firstOrNull;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
      child: Material(
        color: colors.surfaceContainerHighest.withValues(alpha: .55),
        borderRadius: BorderRadius.circular(
          pictorial ? PictorialTheme.controlRadius : 12,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            Navigator.pop(context);
            widget.onSeasons();
          },
          child: SizedBox(
            height: 44,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 8, 0),
              child: Row(
                spacing: 8,
                children: [
                  Icon(Icons.layers_rounded, size: 18, color: colors.primary),
                  if (pictorial)
                    Flexible(
                      child: Text(
                        current?.label ?? tr('系列多季'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    )
                  else
                    Text(
                      current?.label ?? tr('系列多季'),
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  Expanded(
                    child: Text(
                      tr('共 {0} 季', [seasons.length]),
                      maxLines: pictorial ? 1 : null,
                      overflow: pictorial ? TextOverflow.ellipsis : null,
                      style: TextStyle(
                        fontSize: 13,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                  Icon(
                    Icons.chevron_right_rounded,
                    color: colors.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class SeasonSheet extends StatelessWidget {
  const SeasonSheet({super.key, required this.session, required this.onSeason});
  final PlaybackSession session;
  final ValueChanged<DramaSeason> onSeason;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final seasons = session.detail.seasons;
    final playing = session.detail.drama.id;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetHeader(
          children: [
            Expanded(child: Text(tr('选择季'), style: sheetTitle)),
            IconButton(
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.close_rounded),
              tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
            ),
          ],
        ),
        Flexible(
          child: SafeArea(
            top: false,
            child: GridView.builder(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              itemCount: seasons.length,
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 120,
                mainAxisExtent: 48,
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
              ),
              itemBuilder: (context, index) {
                final season = seasons[index];
                final current = season.drama.id == playing;
                return Material(
                  color: current
                      ? colors.primaryContainer
                      : colors.surfaceContainerHighest.withValues(alpha: .55),
                  borderRadius: BorderRadius.circular(14),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: current
                        ? null
                        : () {
                            onSeason(season);
                            Navigator.pop(context);
                          },
                    child: Center(
                      child: Text(
                        season.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: current
                              ? colors.onPrimaryContainer
                              : colors.onSurface,
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}
