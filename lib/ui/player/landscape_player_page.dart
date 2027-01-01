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
import '../../desktop_player_bindings.dart';
import '../app_scope.dart';
import '../detail/season_strip.dart';
import '../downloads/download_actions.dart';
import '../search/player_search.dart';
import '../theme/app_theme.dart';
import '../theme/isle_theme.dart';
import '../theme/motion.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../widgets/contained_slider.dart';
import '../widgets/episode_layout_button.dart';
import '../widgets/motion/motion_widgets.dart';
import 'cast_page.dart';
import 'danmaku_overlay.dart';
import '../widgets/follow_button.dart';
import 'episode_grid.dart';
import 'episode_download_marks.dart';
import 'exploration_player_controls.dart';
import 'isle_mobile_controls.dart';
import 'isle_playback_options.dart';
import 'mini_player.dart';
import 'playback_handle.dart';
import 'playback_settings_panel.dart';
import 'pictorial_playback.dart';
import 'playback_sheets.dart';
import 'player_home_button.dart';
import 'player_lock.dart';
import 'player_status.dart';
import 'fade_presence.dart';
import 'player_surface.dart';
import 'player_video.dart';
import 'swipe_controls.dart';
import 'window_fullscreen.dart';
import 'player_input.dart';

enum _Panel { episodes, settings, speed, quality, fit }

class LandscapePlayerPage extends StatefulWidget {
  const LandscapePlayerPage({
    super.key,
    required this.store,
    required this.handle,
    this.onFullscreen,
    this.onMiniWindow,
    this.followSensor = true,
    this.exploration,
    this.onExitLandscape,
  });
  final LocalStore store;
  final PlaybackHandle handle;
  final VoidCallback? onFullscreen;
  final bool followSensor;
  final VoidCallback? onMiniWindow;
  final ExplorationPlayerControls? exploration;
  final VoidCallback? onExitLandscape;

  @override
  State<LandscapePlayerPage> createState() => _LandscapePlayerPageState();
}

class _LandscapePlayerPageState extends State<LandscapePlayerPage>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  late final _tabs = TabController(length: 2, initialIndex: 1, vsync: this);
  EpisodeDownloadSelection? _downloadSelection;
  final _links = {
    _Panel.speed: LayerLink(),
    _Panel.quality: LayerLink(),
    _Panel.fit: LayerLink(),
  };
  Player? _bound;
  Timer? _hideTimer;
  bool _refreshQueued = false;
  Timer? _tapTimer;
  Timer? _streakTimer;
  Timer? _seekTimer;
  Timer? _hintTimer;
  Timer? _previewTimer;
  bool _previewBusy = false;
  Uint8List? _seekPreview;
  String _hint = '';
  bool? _full;
  bool _visible = true;
  bool _episodesSingleColumn = false;
  bool _holding = false;
  bool _dragging = false;
  double? _seekValue;
  double? _seekTarget;
  SeekDragHaptic? _seekHaptic;
  int _streak = 0;
  int _streakTaps = 0;
  _Panel? _panel;
  int _sidePanelMount = 0;
  int _sheets = 0;
  bool _sidePanelShown = false;
  late final EpisodeDownloadMarks _downloadMarks;

  PlaybackSession get _session => widget.handle.session;
  EpisodeDownloadSelection? get _selection =>
      identical(_downloadSelection?.episodes, _session.detail.episodes)
      ? _downloadSelection
      : null;
  bool get _selecting => _selection != null;

  bool get _isFull =>
      widget.exploration != null ||
      MediaQuery.orientationOf(context) == Orientation.landscape;

  @override
  void initState() {
    super.initState();
    _downloadMarks = EpisodeDownloadMarks(_session.repository)
      ..addListener(_marksChanged);
    WidgetsBinding.instance.addObserver(this);
    if (widget.exploration == null &&
        widget.onFullscreen == null &&
        widget.followSensor) {
      // 自动横屏已经把方向锁成横屏时不要覆盖成 auto ——
      // 这个页面在锁屏后会立刻被创建，此时设 auto 会把刚锁好的横屏
      // 撤销，表现为「进入横屏后又弹回非全屏」。
      if (!AppDevice.playerOrientationIsLockedLandscape) {
        unawaited(AppDevice.setPlayerOrientation(PlayerOrientation.auto));
      }
    }
    _session.addListener(_bind);
    _tabs.addListener(_tabChanged);
    _bind();
    _scheduleHide();
  }

  void _tabChanged() => _select(false);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final full = _isFull;
    if (full == _full) return;
    _full = full;
    _panel = null;
    _visible = true;
    _scheduleHide();
    unawaited(
      SystemChrome.setEnabledSystemUIMode(
        full ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      ).catchError((Object _) {}),
    );
  }

  @override
  void dispose() {
    _downloadMarks.removeListener(_marksChanged);
    _downloadMarks.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _session.removeListener(_bind);
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _hideTimer?.cancel();
    _tapTimer?.cancel();
    _streakTimer?.cancel();
    _seekTimer?.cancel();
    _hintTimer?.cancel();
    _previewTimer?.cancel();
    _tabs.dispose();
    if (_holding) _session.endBoost();
    if (widget.exploration == null && widget.onFullscreen == null) {
      if (_full == true && desktopPlatform) {
        unawaited(setWindowFullScreen(false));
      }
      unawaited(AppDevice.releaseOrientation());
      unawaited(
        SystemChrome.setEnabledSystemUIMode(
          SystemUiMode.edgeToEdge,
        ).catchError((Object _) {}),
      );
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      _session.setForeground(playerVisible(state));

  void _bind() {
    final player = _session.player;
    if (identical(player, _bound)) {
      _refresh();
      return;
    }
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
    _subscriptions.add(
      stream.playing.listen((playing) {
        if (playing) _scheduleHide();
        _refresh();
      }),
    );
    for (final changes in [stream.duration, stream.buffering]) {
      _subscriptions.add(changes.listen((_) => _refresh()));
    }
    _refresh();
  }

  void _refresh() {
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

  bool get _pinned =>
      _session.paused ||
      !_session.ready ||
      _dragging ||
      _panel != null ||
      _sheets > 0;

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted || _pinned || !_visible) return;
      setState(() => _visible = false);
    });
  }

  void _show() {
    if (!_visible) setState(() => _visible = true);
    _scheduleHide();
  }

  void _toggleControls() {
    if (_visible && !_pinned) {
      _hideTimer?.cancel();
      setState(() => _visible = false);
    } else {
      _show();
    }
  }

  void _say(String text) {
    _hintTimer?.cancel();
    setState(() => _hint = text);
    _hintTimer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _hint = '');
    });
  }

  void _lock() {
    if (_holding) _pressEnd();
    _hideTimer?.cancel();
    _tapTimer?.cancel();
    _streakTimer?.cancel();
    _streak = 0;
    unawaited(HapticFeedback.selectionClick());
    setState(() => _panel = null);
    _session.setLocked(true);
    _say(tr('已锁定，点屏幕显示锁图标'));
  }

  void _unlock() {
    unawaited(HapticFeedback.selectionClick());
    _session.setLocked(false);
    _show();
    _say(tr('已解锁'));
  }

  void _tapUp(TapUpDetails details, double width, bool full) {
    if (_session.locked) {
      _say(tr('已锁定，点屏幕显示锁图标'));
      return;
    }
    final x = details.localPosition.dx;
    // 横屏非全屏（onFullscreen == null）也要能双击快退快进，
    // 只有用户自己在设置里关掉 doubleTapSeek 时才禁用。
    final side = !_session.store.playbackPreferences.doubleTapSeek
        ? 0
        : x < width / 4
        ? -1
        : x > width * 3 / 4
        ? 1
        : 0;
    if (_streak != 0) {
      if (side == _streak.sign) return _streakTap(side);
      setState(_commitStreak);
    }
    if (_tapTimer?.isActive ?? false) {
      _tapTimer!.cancel();
      if (side == 0) {
        _session.togglePlayback();
      } else {
        _startStreak(side);
      }
      return;
    }
    _tapTimer = Timer(const Duration(milliseconds: 300), _toggleControls);
  }

  void _startStreak(int side) {
    final duration = _session.player.state.duration;
    if (!_session.ready || duration <= Duration.zero) return;
    _streak = side;
    _streakTaps = 0;
    unawaited(HapticFeedback.selectionClick());
    _armStreak();
  }

  void _streakTap(int side) {
    _streakTaps++;
    if (_streakTaps.isEven) {
      _streak += side;
      unawaited(HapticFeedback.selectionClick());
    }
    _armStreak();
  }

  void _armStreak() {
    _streakTimer?.cancel();
    _streakTimer = Timer(const Duration(milliseconds: 700), () {
      if (mounted) setState(_commitStreak);
    });
    setState(() {});
  }

  void _commitStreak() {
    _streakTimer?.cancel();
    final steps = _streak;
    _streak = 0;
    final state = _session.player.state;
    if (steps == 0 || !_session.ready || state.duration <= Duration.zero) {
      return;
    }
    final step = _session.store.playbackPreferences.seekStep;
    final target = (state.position.inMilliseconds + steps * step * 1000).clamp(
      0,
      state.duration.inMilliseconds,
    );
    unawaited(_session.seekTo(Duration(milliseconds: target)));
  }

  void _pressStart() {
    if (!_session.ready || _session.locked) return;
    _session.holdBoost();
    unawaited(HapticFeedback.selectionClick());
    setState(() => _holding = true);
  }

  void _pressEnd() {
    if (!_holding) return;
    _session.endBoost();
    setState(() => _holding = false);
  }

  void _rotate(bool full) {
    if (widget.onExitLandscape case final exit? when full) {
      exit();
      return;
    }
    unawaited(
      desktopPlatform
          ? setWindowFullScreen(!full)
          : AppDevice.setPlayerOrientation(
              full ? PlayerOrientation.portrait : PlayerOrientation.landscape,
            ),
    );
  }

  void _back(bool full) {
    if (_session.locked) {
      _say(tr('已锁定，点屏幕显示锁图标'));
      return;
    }
    if (_panel != null) {
      setState(() => _panel = null);
      _scheduleHide();
    } else if (full && widget.exploration == null) {
      _rotate(true);
    } else if (_selecting) {
      _select(false);
    }
  }

  void _openPanel(_Panel panel) {
    _hideTimer?.cancel();
    setState(() => _panel = panel);
  }

  void _closePanel() {
    setState(() => _panel = null);
    _scheduleHide();
  }

  void _select(bool selecting) => setState(() {
    _downloadSelection = selecting
        ? EpisodeDownloadSelection(
            _session.detail.episodes,
            routeName: _session.activeEpisodeRoute?.name,
            includeVip: widget.store.downloadPreferences.includeVip,
            locked: _downloadMarks.locked,
          )
        : null;
  });

  void _marksChanged() {
    if (!mounted) return;
    setState(() => _selection?.removeLocked());
  }

  void _saveFailed() {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(tr('播放偏好未能保存，请重试'))));
  }

  Future<void> _change(Future<void> Function() change) async {
    try {
      await change();
    } catch (_) {
      _saveFailed();
    }
  }

  Future<void> _openSettings() async {
    final tabbed = useTabbedPlaybackSettings(context);
    if (!tabbed && _isFull) {
      _openPanel(_Panel.settings);
      return;
    }
    _hideTimer?.cancel();
    setState(() => _sheets++);
    try {
      if (tabbed) {
        await showPlaybackSettingsPanel(
          context,
          session: _session,
          onFailure: _saveFailed,
          onMiniWindow: widget.onMiniWindow,
        );
      } else {
        await showPlayerSheet(
          context,
          (_) => PlaybackSettings(
            session: _session,
            onFailure: _saveFailed,
            onMiniWindow: widget.onMiniWindow,
          ),
          dark: false,
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _sheets--;
          _visible = true;
        });
        _scheduleHide();
      }
    }
  }

  bool get _canDownload =>
      AppScope.of(context).repository.supportsDownloads &&
      widget.store.canDownload;

  void _download() {
    final selection = _selection;
    if (selection == null || !_session.usable || !_canDownload) return;
    final detail = _session.detail;
    final episodes = [
      for (final index in selection.selectedIndexes) detail.episodes[index],
    ];
    _select(false);
    unawaited(downloadEpisodes(context, widget.store, detail, episodes));
  }

  @override
  Widget build(BuildContext context) {
    _downloadMarks.watch(_session.detail);
    final full = _isFull;
    final theme = Theme.of(context);
    final dark = mobilePlayerTheme(context);
    final video = Theme(
      data: dark,
      child: Builder(builder: (context) => _video(context, full)),
    );
    return DesktopPlayerShortcuts(
      controller: _inputs,
      repeatSeek: false,
      child: PopScope(
        canPop:
            (!full || widget.exploration != null) &&
            !_selecting &&
            _panel == null &&
            !_session.locked,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _back(full);
        },
        child: AnnotatedRegion<SystemUiOverlayStyle>(
          value: full
              ? AppTheme.systemBars(Brightness.dark)
              : AppTheme.systemBars(theme.brightness).copyWith(
                  statusBarIconBrightness: Brightness.light,
                  statusBarBrightness: Brightness.dark,
                ),
          child: full
              ? Scaffold(backgroundColor: Colors.black, body: video)
              : Scaffold(
                  backgroundColor: theme.colorScheme.surface,
                  body: Column(
                    children: [
                      ColoredBox(
                        color: Colors.black,
                        child: SizedBox(
                          width: double.infinity,
                          height: MediaQuery.paddingOf(context).top,
                        ),
                      ),
                      AspectRatio(aspectRatio: 16 / 9, child: video),
                      Expanded(child: _details(context)),
                    ],
                  ),
                ),
        ),
      ),
    );
  }

  Widget _video(BuildContext context, bool full) {
    return PlayerPointerRegion(
      controller: _inputs,
      enabled: _panel == null,
      volumeWheel: widget.exploration != null,
      child: _videoBody(context, full),
    );
  }

  late final _inputs = PlayerInputController(
    session: () => _session,
    scope: PlayerInputScope.video,
    onHint: _say,
    onFullscreen: () {
      final onFullscreen =
          widget.exploration?.onOrientation ?? widget.onFullscreen;
      if (onFullscreen != null) {
        onFullscreen();
      } else {
        _rotate(_isFull);
      }
    },
  );

  Widget _videoBody(BuildContext context, bool full) {
    final session = _session;
    final exploration = widget.exploration;
    final loadingCover = exploration?.loadingCover;
    final hideVideo = exploration?.hideVideo == true;
    final locked = session.locked;
    final visible = !locked && (_visible || _pinned);
    final sidePanel = switch (_panel) {
      final panel? when full && _sidePanel(panel) => _panelBody(context, panel),
      _ => null,
    };
    if (sidePanel != null && !_sidePanelShown) _sidePanelMount++;
    _sidePanelShown = sidePanel != null;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (!hideVideo || loadingCover != null)
          Offstage(
            key: const ValueKey('video'),
            offstage: hideVideo && loadingCover == null,
            child: Stack(
              fit: StackFit.expand,
              children: [
                RepaintBoundary(
                  child: PlayerVideo(
                    key: ValueKey(session.player),
                    handle: widget.handle,
                    player: session.player,
                    fit: session.videoFit,
                  ),
                ),
                if (!hideVideo)
                  DanmakuOverlay(
                    controller: session.danmaku,
                    video: session.videoSize,
                    fit: session.videoFit,
                    style: session.danmakuStyle,
                  ),
              ],
            ),
          ),
        if (exploration != null)
          FadePresence(
            duration: Motion.medium,
            fadeIn: false,
            child: loadingCover,
          ),
        SwipeControls(
          session: session,
          enabled: full && !locked,
          levels:
              exploration == null &&
              session.store.playbackPreferences.swipeLevels,
          episodes: exploration == null
              ? session.store.playbackPreferences.swipeEpisodes
              : !exploration.following,
          mouseEpisodes:
              desktopPlatform &&
              exploration != null &&
              _panel == null &&
              session.ready,
          child: LayoutBuilder(
            builder: (context, constraints) => GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: locked
                  ? null
                  : (details) => _tapUp(details, constraints.maxWidth, full),
              onLongPressStart: locked ? null : (_) => _pressStart(),
              onLongPressEnd: locked ? null : (_) => _pressEnd(),
              onLongPressCancel: locked ? null : _pressEnd,
            ),
          ),
        ),
        FadePresence(
          duration: Motion.medium,
          child: loadingCover == null && session.ready && session.stalled
              ? const IgnorePointer(
                  child: Center(child: CircularProgressIndicator()),
                )
              : null,
        ),
        FadePresence(
          duration: Motion.medium,
          child: loadingCover == null && session.loading
              ? PlaybackLoading(session: session)
              : null,
        ),
        FadePresence(
          duration: Motion.medium,
          child: switch (session.error) {
            final error? => PlaybackFailure(session: session, error: error),
            null => null,
          },
        ),
        FadePresence(
          scaleFrom: .9,
          child: _streak != 0 ? _streakBadge(full) : null,
        ),
        RepaintBoundary(
          child: IgnorePointer(
            ignoring: !visible,
            child: AnimatedOpacity(
              opacity: visible ? 1 : 0,
              duration: const Duration(milliseconds: 180),
              child: Listener(
                onPointerDown: (_) => _scheduleHide(),
                child: full
                    ? _fullControls(context, visible)
                    : _miniControls(context, visible),
              ),
            ),
          ),
        ),
        if (full && !visible && session.store.playbackPreferences.progressLine)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: 2,
            child: RepaintBoundary(
              child: IgnorePointer(child: _thinProgress(context)),
            ),
          ),
        if (session.boostLocked && !locked)
          Align(
            alignment: const Alignment(0, -.25),
            child: BoostUnlockButton(
              onPressed: () => session.setBoostLocked(false),
            ),
          )
        else
          Positioned(
            left: 0,
            right: 0,
            top: full ? 24 : 12,
            child: FadePresence(
              child: session.boosting
                  ? IgnorePointer(child: Center(child: _boostBadge()))
                  : null,
            ),
          ),
        if (session.saveWarning case final warning?)
          Positioned(
            left: 12,
            right: 12,
            bottom: full ? 120 : 64,
            child: _saveWarning(warning),
          ),
        Positioned.fill(
          child: FadePresence(
            child: switch (_panel) {
              final panel? when full => GestureDetector(
                onTap: _closePanel,
                child: ColoredBox(
                  color: _sidePanel(panel)
                      ? const Color(0x4D000000)
                      : Colors.transparent,
                ),
              ),
              _ => null,
            },
          ),
        ),
        Positioned(
          top: 0,
          right: 0,
          bottom: 0,
          width:
              isIsleMobileTheme(context) ||
                  OperationSkin.isPictorial(Theme.of(context))
              ? math.min(
                  MediaQuery.sizeOf(context).width,
                  (MediaQuery.sizeOf(context).width * .5).clamp(320.0, 416.0),
                )
              : exploration == null
              ? 360
              : math.min(360.0, MediaQuery.sizeOf(context).width),
          child: FadePresence(
            // A fresh key on every show keeps reopen-during-fade from reusing
            // the closing panel's state, matching the old unmount behavior.
            key: ValueKey(_sidePanelMount),
            duration: Motion.long,
            slideFrom: const Offset(1, 0),
            child: sidePanel,
          ),
        ),
        if (_panel case final panel? when full)
          if (!_sidePanel(panel))
            Positioned(
              left: 0,
              top: 0,
              child: CompositedTransformFollower(
                link: _links[panel]!,
                showWhenUnlinked: false,
                targetAnchor: _popupAnchor(context, panel, -1),
                followerAnchor: _popupAnchor(context, panel, 1),
                offset: const Offset(0, -6),
                child: _popup(context, panel),
              ),
            ),
        FadePresence(
          duration: Motion.medium,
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
        PlayerLockOverlay(
          locked: locked,
          alignments: [Alignment.centerLeft, Alignment.centerRight],
          padding: EdgeInsets.only(
            left: full
                ? math.max(MediaQuery.viewPaddingOf(context).left, 20)
                : 6,
            right: full
                ? math.max(MediaQuery.viewPaddingOf(context).right, 20)
                : 6,
          ),
          onUnlock: _unlock,
          onBlocked: () => _say(tr('已锁定，点击锁图标解锁')),
        ),
      ],
    );
  }

  bool _sidePanel(_Panel panel) =>
      panel == _Panel.episodes || panel == _Panel.settings;

  Widget _danmakuButton({double size = 40}) => MobileDanmakuButton(
    session: _session,
    onFailure: _saveFailed,
    size: size,
  );

  Widget _miniControls(BuildContext context, bool visible) {
    final session = _session;
    final showDanmaku =
        defaultTargetPlatform != TargetPlatform.android &&
        session.danmakuSupported;
    final padding = MediaQuery.paddingOf(context);
    final left = padding.left + 4;
    final right = padding.right + 4;
    final isle = isIsleMobileTheme(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        const IgnorePointer(
          child: Align(
            alignment: Alignment.topCenter,
            child: _Shade(height: 64, top: true),
          ),
        ),
        const IgnorePointer(
          child: Align(
            alignment: Alignment.bottomCenter,
            child: _Shade(height: 96, top: false),
          ),
        ),
        Positioned(
          left: left,
          right: right,
          top: 0,
          height: 48,
          child: Row(
            children: [
              _icon(
                Icons.arrow_back_rounded,
                tr('返回'),
                () => unawaited(widget.handle.maybePop(context)),
              ),
              if (PlayerHomeButton.available(context))
                PlayerHomeButton(
                  size: 44,
                  saveProgress: _session.flushProgressOnExit,
                ),
              if (isle)
                Expanded(
                  child: Text(
                    session.detail.drama.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                )
              else
                const Spacer(),
              if (widget.onMiniWindow case final onMiniWindow?)
                _icon(
                  Icons.picture_in_picture_alt_rounded,
                  tr('小窗'),
                  onMiniWindow,
                ),
              _icon(Icons.settings_rounded, tr('播放设置'), _openSettings),
            ],
          ),
        ),
        Positioned(
          left: left,
          right: right,
          bottom: 4,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: SizedBox(
                  height: 44,
                  child: _progress(thumb: isle ? 6.5 : 6, active: visible),
                ),
              ),
              SizedBox(
                height: mobileControlSize(context, 36),
                child: Row(
                  children: [
                    _playButton(size: 36, iconSize: 22),
                    const SizedBox(width: 4),
                    if (isle && showDanmaku)
                      Expanded(child: _danmakuButton(size: 36))
                    else ...[
                      const Spacer(),
                      if (showDanmaku) _danmakuButton(size: 36),
                    ],
                    _icon(
                      Icons.fullscreen_rounded,
                      tr('全屏'),
                      widget.onFullscreen ?? () => _rotate(false),
                      size: 36,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _fullControls(BuildContext context, bool visible) {
    final session = _session;
    final showDanmaku = session.danmakuSupported;
    final isle = isIsleMobileTheme(context);
    final pictorial = OperationSkin.isPictorial(Theme.of(context));
    final adaptive = isle || pictorial;
    final exploration = widget.exploration;
    final exploreSwipe = exploration?.following == true ? exploration : null;
    final preferences = session.store.playbackPreferences;
    final padding = MediaQuery.viewPaddingOf(context);
    final left = math.max(padding.left, 20.0);
    final right = math.max(padding.right, 20.0);
    final top = math.max(padding.top, 8.0);
    final bottom = math.max(padding.bottom, 8.0);
    final width = MediaQuery.sizeOf(context).width - left - right;
    final compact = width < 560;
    final rowHeight = mobileControlSize(context, 40);
    final episodeLabel = isle && width >= 420;
    final hasEpisodes = session.detail.episodes.length > 1;
    final hasQuality = session.qualities.length > 1;
    final fixedButtons =
        2 +
        (exploration?.onFollow == null ? 0 : 1) +
        (hasEpisodes && !episodeLabel ? 1 : 0) +
        (compact ? 0 : 4);
    final textButtons =
        1 + (hasQuality ? 1 : 0) + (hasEpisodes && episodeLabel ? 1 : 0);
    final labelWidth = math.max(
      pictorial ? 0.0 : 50.0,
      (width - fixedButtons * rowHeight - (compact ? 0 : 4)) / textButtons,
    );
    Widget status(Widget child) => pictorial
        ? ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: math.max(
                0,
                math.min(width * .22, width - 5 * rowHeight - 16),
              ),
            ),
            child: FittedBox(fit: BoxFit.scaleDown, child: child),
          )
        : child;
    const shadow = [Shadow(color: Color(0x66000000), blurRadius: 2)];
    final ready = session.ready;
    final transport = [
      _playButton(size: 40, iconSize: 26),
      const SizedBox(width: 4),
      _icon(
        Icons.skip_previous_rounded,
        tr(exploreSwipe == null ? '上一集' : '上一部'),
        exploreSwipe != null
            ? exploreSwipe.canGoBack
                  ? () => exploreSwipe.onStep(-1)
                  : null
            : session.hasPrevious
            ? () => unawaited(session.previous())
            : null,
        iconSize: 28,
        size: 40,
      ),
      _icon(
        Icons.skip_next_rounded,
        tr(exploreSwipe == null ? '下一集' : '下一部'),
        exploreSwipe != null
            ? () => exploreSwipe.onStep(1)
            : session.hasNext
            ? () => unawaited(session.next())
            : null,
        iconSize: 28,
        size: 40,
      ),
      _icon(
        session.muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
        session.muted ? '取消静音' : '静音',
        session.toggleMute,
        size: 40,
      ),
    ];
    return Stack(
      fit: StackFit.expand,
      children: [
        const IgnorePointer(
          child: Align(
            alignment: Alignment.topCenter,
            child: _Shade(height: 110, top: true),
          ),
        ),
        const IgnorePointer(
          child: Align(
            alignment: Alignment.bottomCenter,
            child: _Shade(height: 150, top: false),
          ),
        ),
        if (!desktopPlatform)
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: EdgeInsets.only(left: left),
              child: PlayerLockButton(locked: false, onPressed: _lock),
            ),
          ),
        Positioned(
          left: left,
          right: right,
          top: top,
          height: 56,
          child: Row(
            children: [
              if (exploration == null)
                _icon(Icons.arrow_back_rounded, tr('退出全屏'), () => _rotate(true))
              else ...[
                _icon(Icons.arrow_back_rounded, tr('返回'), exploration.onBack),
                _icon(Icons.home_rounded, tr('返回主页'), exploration.onHome),
              ],
              if (exploration == null && PlayerHomeButton.available(context))
                PlayerHomeButton(
                  size: 44,
                  saveProgress: _session.flushProgressOnExit,
                ),
              const SizedBox(width: 4),
              if (adaptive) ...[
                Expanded(
                  child: Text(
                    '${session.detail.drama.title} · ${session.episode.label}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      shadows: shadow,
                    ),
                  ),
                ),
                if (!compact &&
                    exploration != null &&
                    (exploration.onGroup != null ||
                        exploration.groupName.isNotEmpty))
                  Flexible(
                    child: ExplorationGroupButton(controls: exploration),
                  ),
              ] else
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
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
                          if (!compact &&
                              exploration != null &&
                              (exploration.onGroup != null ||
                                  exploration.groupName.isNotEmpty))
                            Flexible(
                              child: ExplorationGroupButton(
                                controls: exploration,
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              if (!compact && preferences.showNetworkSpeed) ...[
                status(
                  NetworkSpeedText(
                    session: session,
                    active: visible,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: .78),
                      fontSize: 12,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                const SizedBox(width: 12),
              ],
              status(
                _FullSystemStatus(
                  active: visible,
                  showClock: preferences.showClock,
                ),
              ),
              const SizedBox(width: 4),
              FollowIcon(
                store: widget.store,
                drama: session.detail.drama,
                color: Colors.white,
                activeColor: pictorial
                    ? Theme.of(context).colorScheme.primary
                    : Theme.of(context).colorScheme.primaryFixedDim,
                size: 22,
                extent: 44,
              ),
              const SizedBox(width: 4),
              if (showDanmaku && (!adaptive || !compact)) _danmakuButton(),
              if (widget.onMiniWindow case final onMiniWindow?)
                _icon(
                  Icons.picture_in_picture_alt_rounded,
                  tr('小窗'),
                  onMiniWindow,
                ),
              _icon(Icons.settings_rounded, tr('播放设置'), _openSettings),
            ],
          ),
        ),
        Positioned(
          left: left + 8,
          right: right + 8,
          bottom: bottom + rowHeight * (compact ? 2 : 1),
          height: 44,
          child: _progress(thumb: isle ? 6.5 : 8, active: visible),
        ),
        if (compact &&
            exploration != null &&
            (exploration.onGroup != null || exploration.groupName.isNotEmpty))
          Positioned(
            left: left + 8,
            right: right,
            top: top + (adaptive ? 56 : 50),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: ExplorationGroupButton(controls: exploration),
            ),
          ),
        if (compact)
          Positioned(
            left: left,
            right: right,
            bottom: bottom + rowHeight,
            height: rowHeight,
            child: Row(
              children: [
                ...transport,
                if (adaptive && showDanmaku) Expanded(child: _danmakuButton()),
              ],
            ),
          ),
        Positioned(
          left: left,
          right: right,
          bottom: bottom,
          height: rowHeight,
          child: Row(
            mainAxisAlignment: compact
                ? MainAxisAlignment.spaceBetween
                : MainAxisAlignment.start,
            children: [
              if (!compact) ...[...transport, const Spacer()],
              if (exploration?.onFollow case final onFollow?)
                _icon(
                  exploration!.following
                      ? Icons.explore_outlined
                      : Icons.queue_play_next_rounded,
                  tr(exploration.following ? '继续观看' : '返回探索'),
                  onFollow,
                  size: 40,
                ),
              if (hasEpisodes)
                if (episodeLabel)
                  _textButton(
                    tr('选集'),
                    tr('选集'),
                    () => _openPanel(_Panel.episodes),
                    maxWidth: labelWidth,
                  )
                else
                  _icon(
                    Icons.playlist_play_rounded,
                    tr('选集'),
                    () => _openPanel(_Panel.episodes),
                    iconSize: 28,
                    size: 40,
                  ),
              if (hasQuality)
                CompositedTransformTarget(
                  link: _links[_Panel.quality]!,
                  child: _textButton(
                    playbackQualityLabel(session),
                    tr('清晰度'),
                    ready && !session.local
                        ? () => _openPanel(_Panel.quality)
                        : null,
                    maxWidth: labelWidth,
                  ),
                ),
              CompositedTransformTarget(
                link: _links[_Panel.speed]!,
                child: _textButton(
                  '${session.speed}${isle ? '×' : 'x'}',
                  tr('倍速'),
                  ready ? () => _openPanel(_Panel.speed) : null,
                  bold: true,
                  maxWidth: labelWidth,
                ),
              ),
              CompositedTransformTarget(
                link: _links[_Panel.fit]!,
                child: _icon(
                  Icons.aspect_ratio_rounded,
                  tr('画面比例 · {0}', [session.videoFit.label]),
                  () => _openPanel(_Panel.fit),
                  color: session.videoFit == VideoFit.auto
                      ? null
                      : Theme.of(context).colorScheme.primary,
                  size: 40,
                ),
              ),
              _icon(
                exploration == null
                    ? Icons.fullscreen_exit_rounded
                    : Icons.screen_rotation_alt_rounded,
                tr(exploration == null ? '退出全屏' : '切换竖屏'),
                exploration?.onOrientation ?? () => _rotate(true),
                size: 40,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _playButton({required double size, required double iconSize}) {
    final playing = !_session.paused;
    return _icon(
      playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
      playing ? tr('暂停') : tr('播放'),
      _session.ready ? _session.togglePlayback : null,
      size: size,
      iconSize: iconSize,
    );
  }

  Widget _icon(
    IconData icon,
    String label,
    VoidCallback? onPressed, {
    double size = 44,
    double iconSize = 24,
    Color? color,
  }) => IconButton(
    onPressed: onPressed,
    icon: ToggleIconSwitcher(child: Icon(icon, key: ValueKey(icon))),
    iconSize: iconSize,
    tooltip: label,
    color: color ?? Colors.white,
    disabledColor: Colors.white.withValues(alpha: .36),
    style: mobileOverlayIconButtonStyle(context, size: size),
  );

  Widget _textButton(
    String text,
    String label,
    VoidCallback? onPressed, {
    required double maxWidth,
    bool bold = false,
  }) => Semantics(
    label: label,
    button: true,
    child: ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth:
            isIsleMobileTheme(context) ||
                OperationSkin.isPictorial(Theme.of(context))
            ? maxWidth
            : double.infinity,
      ),
      child: TextButton(
        onPressed: onPressed,
        style: mobileOverlayTextButtonStyle(context, bold: bold),
        child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
    ),
  );

  Widget _progress({required double thumb, required bool active}) =>
      RepaintBoundary(
        child: PlaybackProgressBuilder(
          player: _session.player,
          active: active,
          builder: (context) => Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.topCenter,
            children: [
              _timeline(context, thumb),
              if (_dragging) Positioned(bottom: 32, child: _seekBubble()),
            ],
          ),
        ),
      );

  Widget _timeline(BuildContext context, double thumb) {
    final state = _session.player.state;
    final current = _seekValue == null
        ? state.position
        : Duration(milliseconds: _seekValue!.round());
    return IsleTimeTrack(
      current: formatClock(current),
      total: formatClock(state.duration),
      dragging: _dragging,
      slider: _progressBar(context, thumb: thumb),
    );
  }

  Widget _seekBubble() {
    final preview = _seekPreview;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: mobileOverlayBadgeDecoration(
        context,
        classicOpacity: .55,
        radius: 10,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (preview != null)
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: Image.memory(
                preview,
                width: 144,
                height: 81,
                fit: BoxFit.cover,
                gaplessPlayback: true,
              ),
            ),
          if (preview != null) const SizedBox(height: 5),
          Text(
            formatClock(Duration(milliseconds: (_seekValue ?? 0).round())),
            style: const TextStyle(
              color: Colors.white,
              fontSize: 14,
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

  Widget _progressBar(BuildContext context, {required double thumb}) {
    final session = _session;
    final state = session.player.state;
    final duration = state.duration;
    final seekable = session.ready && duration > Duration.zero;
    final max = duration.inMilliseconds > 0
        ? duration.inMilliseconds.toDouble()
        : 1.0;
    final position = (_seekValue ?? state.position.inMilliseconds.toDouble())
        .clamp(0.0, max);
    final colors = Theme.of(context).colorScheme;
    return SliderTheme(
      data: SliderTheme.of(context).copyWith(
        trackHeight: isIsleMobileTheme(context) && _dragging ? 5 : 3,
        padding: EdgeInsets.zero,
        activeTrackColor: colors.primary,
        thumbColor: colors.primary,
        inactiveTrackColor: Colors.white.withValues(alpha: .25),
        secondaryActiveTrackColor: Colors.white.withValues(alpha: .6),
        thumbShape: RoundSliderThumbShape(enabledThumbRadius: thumb),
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
                  _hideTimer?.cancel();
                  _seekHaptic = SeekDragHaptic(
                    enabled: session.store.playbackPreferences.seekDragHaptic,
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
            _scheduleHide();
          },
        ),
      ),
    );
  }

  Widget _thinProgress(BuildContext context) => PlaybackProgressBuilder(
    player: _session.player,
    listenBuffer: false,
    minInterval: const Duration(seconds: 1),
    builder: (context) {
      final state = _session.player.state;
      final duration = state.duration.inMilliseconds;
      final played = duration > 0
          ? (state.position.inMilliseconds / duration).clamp(0.0, 1.0)
          : 0.0;
      final bufferedEnd = bufferedTrackEnd(state);
      return Stack(
        fit: StackFit.expand,
        alignment: Alignment.centerLeft,
        children: [
          ColoredBox(color: Colors.white.withValues(alpha: .2)),
          if (bufferedEnd != null)
            FractionallySizedBox(
              alignment: Alignment.centerLeft,
              widthFactor: bufferedEnd / duration,
              child: ColoredBox(color: Colors.white.withValues(alpha: .6)),
            ),
          FractionallySizedBox(
            alignment: Alignment.centerLeft,
            widthFactor: played,
            child: ColoredBox(color: Theme.of(context).colorScheme.primary),
          ),
        ],
      );
    },
  );

  /// 双击快进/快退角标：小胶囊 + `+Ns` / `-Ns`，贴在对应一侧。
  Widget _streakBadge(bool full) {
    final forward = _streak > 0;
    final step = _session.store.playbackPreferences.seekStep;
    final amount = _streak.abs() * step;
    return IgnorePointer(
      child: Align(
        // 贴在对应一侧、垂直居中
        alignment: Alignment(forward ? .86 : -.86, 0),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: mobileOverlayBadgeDecoration(
            context,
            classicOpacity: .42,
            radius: 999,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 6,
            children: [
              Icon(
                forward
                    ? Icons.fast_forward_rounded
                    : Icons.fast_rewind_rounded,
                size: 20,
                color: Colors.white,
              ),
              Text(
                tr('{0} {1} 秒', [forward ? tr('快进') : tr('快退'), amount]),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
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
    decoration: mobileOverlayBadgeDecoration(
      context,
      classicOpacity: .5,
      radius: 16,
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

  Widget _saveWarning(String warning) => Material(
    color: const Color(0xE6322424),
    borderRadius: BorderRadius.circular(10),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              warning,
              style: const TextStyle(color: Colors.white, fontSize: 13),
            ),
          ),
          TextButton(onPressed: _session.saveProgress, child: Text(tr('重试保存'))),
        ],
      ),
    ),
  );

  Widget _panelBody(BuildContext context, _Panel panel) {
    final colors = Theme.of(context).colorScheme;
    final pictorial = OperationSkin.isPictorial(Theme.of(context));
    final safe = MediaQuery.viewPaddingOf(context);
    final session = _session;
    final episodes = panel == _Panel.episodes;
    _downloadMarks.watch(session.detail);
    return OperationSurface(
      overVideo: true,
      clipBehavior: Clip.none,
      frostedRadius: FrostedTheme.drawerRadius,
      color: isIsleMobileTheme(context) || pictorial
          ? episodes
                ? colors.surfaceContainerLow
                : colors.surfaceDim
          : colors.surfaceContainerLow.withValues(alpha: .94),
      child: Padding(
        padding: EdgeInsets.only(
          right: safe.right,
          top: pictorial ? math.max(8, safe.top) : 8,
          bottom: pictorial ? safe.bottom : 0,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SheetHeader(
              children: [
                if (pictorial)
                  Flexible(
                    flex: 2,
                    child: Text(
                      tr(episodes ? '选集' : '播放设置'),
                      style: sheetTitle,
                    ),
                  )
                else
                  Text(tr(episodes ? '选集' : '播放设置'), style: sheetTitle),
                Expanded(
                  child: Text(
                    episodes
                        ? tr('共 {0} 集', [session.detail.episodes.length])
                        : '',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
                if (episodes) _episodeLayoutButton(),
                IconButton(
                  onPressed: _closePanel,
                  icon: const Icon(Icons.close_rounded),
                  tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                ),
              ],
            ),
            Expanded(
              child: episodes
                  ? EpisodeGrid(
                      episodes: session.detail.episodes,
                      playback: session,
                      current: session.index,
                      touch: true,
                      singleColumn: _episodesSingleColumn,
                      downloaded: _downloadMarks.downloaded,
                      downloading: _downloadMarks.downloading,
                      onPick: (index) {
                        _closePanel();
                        if (index != session.index) {
                          unawaited(session.pickEpisode(index));
                        }
                      },
                    )
                  : PlaybackSettingsList(
                      session: session,
                      onFailure: _saveFailed,
                      onMiniWindow: widget.onMiniWindow,
                      onCast: () {
                        _closePanel();
                        unawaited(startCast(context, session));
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Alignment _popupAnchor(BuildContext context, _Panel panel, double y) {
    if (!isIsleMobileTheme(context) &&
        !OperationSkin.isPictorial(Theme.of(context))) {
      return Alignment(0, y);
    }
    if (panel == _Panel.fit) return Alignment(.4, y);
    final first = _session.qualities.length > 1 ? _Panel.quality : _Panel.speed;
    final atStart =
        panel == first &&
        widget.exploration?.onFollow == null &&
        _session.detail.episodes.length <= 1;
    return Alignment(atStart ? -1 : 0, y);
  }

  Widget _popup(BuildContext context, _Panel panel) {
    final session = _session;
    final isle = isIsleMobileTheme(context);
    final pictorial = OperationSkin.isPictorial(Theme.of(context));
    final viewport = MediaQuery.sizeOf(context);
    final padding = MediaQuery.viewPaddingOf(context);
    final compact =
        viewport.width -
            math.max(20, padding.left) -
            math.max(20, padding.right) <
        560;
    final budget = viewport.height - padding.vertical - (compact ? 114 : 70);
    final preferred = panel == _Panel.speed
        ? 112.0
        : panel == _Panel.quality
        ? 124.0
        : 156.0;
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final menu = switch (panel) {
      _Panel.speed => _options<double>(
        values: (isle ? playbackSpeedOptions(session.speed) : playbackSpeeds)
            .reversed
            .toList(),
        selected: session.speed,
        label: (value) => '$value${isle ? '×' : 'x'}',
        onSelected: (value) {
          if (session.ready) _change(() => session.setSpeed(value));
        },
      ),
      _Panel.fit => _options<VideoFit>(
        values: VideoFit.values,
        selected: session.videoFit,
        label: (value) => value.label,
        onSelected: (value) => _change(() => session.setVideoFit(value)),
      ),
      _ => _options<int>(
        values: [...session.qualities, 0],
        selected: session.effectiveQuality,
        label: (value) => value == 0 ? tr('自动') : '${value}P',
        onSelected: (value) {
          if (session.ready &&
              !session.local &&
              (value == 0 || session.qualities.contains(value))) {
            _change(() => session.setQuality(value));
          }
        },
      ),
    };
    return OperationSurface(
      color: isle || pictorial
          ? Theme.of(context).colorScheme.surfaceContainer
          : const Color(0xE0141414),
      borderRadius: BorderRadius.circular(
        pictorial
            ? PictorialTheme.groupRadius
            : isle
            ? IsleTheme.groupRadius
            : 12,
      ),
      overVideo: true,
      clipBehavior: isle || pictorial ? Clip.antiAlias : Clip.none,
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: !isle && !pictorial
            ? menu
            : ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: budget.clamp(44.0, 378.0),
                  maxWidth:
                      math.min(156, preferred * scale.clamp(1.0, 1.35)) - 12,
                ),
                child: menu,
              ),
      ),
    );
  }

  Widget _options<T>({
    required List<T> values,
    required T selected,
    required String Function(T) label,
    required void Function(T) onSelected,
  }) {
    if (OperationSkin.isPictorial(Theme.of(context))) {
      return PictorialPlaybackOptions<T>(
        values: values,
        selected: selected,
        label: label,
        onSelected: (value) {
          _closePanel();
          onSelected(value);
        },
      );
    }
    if (isIsleMobileTheme(context)) {
      return IslePlaybackOptions<T>(
        values: values,
        selected: selected,
        label: label,
        onSelected: (value) {
          _closePanel();
          onSelected(value);
        },
      );
    }
    final colors = Theme.of(context).colorScheme;
    return IntrinsicWidth(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final value in values)
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () {
                _closePanel();
                onSelected(value);
              },
              child: Container(
                height: 36,
                constraints: const BoxConstraints(minWidth: 72),
                padding: const EdgeInsets.symmetric(horizontal: 14),
                alignment: Alignment.center,
                child: Text(
                  label(value),
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: value == selected
                        ? FontWeight.w700
                        : FontWeight.w500,
                    color: value == selected ? colors.primary : Colors.white,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _details(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SafeArea(
      top: false,
      child: Column(
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: colors.outlineVariant)),
            ),
            child: SizedBox(
              height: 48,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final (index, label) in [tr('简介'), tr('选集')].indexed)
                        Expanded(child: _tabButton(context, index, label)),
                    ],
                  ),
                  IgnorePointer(
                    child: AnimatedBuilder(
                      animation: _tabs.animation!,
                      builder: (context, child) => Align(
                        alignment: Alignment(_tabs.animation!.value * 2 - 1, 1),
                        child: child,
                      ),
                      child: FractionallySizedBox(
                        widthFactor: .5,
                        child: Center(
                          heightFactor: 1,
                          child: Container(
                            width: 32,
                            height: 3,
                            decoration: BoxDecoration(
                              color: colors.primary,
                              borderRadius: const BorderRadius.vertical(
                                top: Radius.circular(3),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            child: TabBarView(
              controller: _tabs,
              physics: _selecting ? const NeverScrollableScrollPhysics() : null,
              children: [_intro(context), _episodes(context)],
            ),
          ),
        ],
      ),
    );
  }

  Widget _tabButton(BuildContext context, int index, String label) {
    final colors = Theme.of(context).colorScheme;
    final selected = _tabs.index == index;
    return Semantics(
      selected: selected,
      child: InkWell(
        onTap: () {
          if (_selecting) _select(false);
          _tabs.animateTo(
            index,
            duration: Motion.of(context, Motion.long),
            curve: Motion.standard,
          );
        },
        child: Center(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 15,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? colors.primary : colors.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }

  Widget _intro(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final session = _session;
    final drama = session.detail.drama;
    final meta = [
      SourceSite.byId(drama.source).name,
      tr('共 {0} 集', [session.detail.episodes.length]),
      if (drama.releaseLabel != tr('状态未知')) drama.releaseLabel,
      if (drama.category.isNotEmpty) drama.category,
    ];
    final description = drama.description.trim();
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  drama.title,
                  style: const TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ),
            IconButton(
              tooltip: tr('搜索'),
              color: colors.onSurfaceVariant,
              onPressed: () =>
                  openPlayerSearch(context, session, alternateSource: true),
              icon: const Icon(Icons.search_rounded),
            ),
            Transform.translate(
              offset: const Offset(8, 0),
              child: FollowIcon(
                store: widget.store,
                drama: drama,
                color: colors.onSurfaceVariant,
                activeColor: colors.primary,
                extent: 44,
              ),
            ),
          ],
        ),
        Text(
          meta.join(' · '),
          style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
        ),
        const SizedBox(height: 10),
        Text(
          description.isEmpty ? tr('暂无简介') : description,
          style: TextStyle(
            fontSize: 14,
            height: 1.6,
            color: description.isEmpty
                ? colors.onSurfaceVariant
                : colors.onSurface,
          ),
        ),
        if (session.detail.seasons.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: SeasonStrip(
              seasons: session.detail.seasons,
              current: drama.id,
              store: widget.store,
              metaSize: 13,
              tagSize: 12,
              sectionSize: 15,
              collapsed: false,
              currentStatus: tr('正在播放'),
              onSelected: (season) => unawaited(_playSeason(season)),
            ),
          ),
      ],
    );
  }

  Future<void> _playSeason(DramaSeason season) async {
    if (_session.switchingSeason) return;
    if (!await _session.playSeason(season) && mounted) {
      _say(tr('{0}切换失败，请稍后重试', [season.label]));
    }
  }

  Widget _episodeLayoutButton() => EpisodeLayoutButton(
    singleColumn: _episodesSingleColumn,
    onPressed: () => setState(() {
      _episodesSingleColumn = !_episodesSingleColumn;
    }),
  );

  Widget _episodes(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final session = _session;
    final episodes = session.detail.episodes;
    final drama = session.detail.drama;
    _downloadMarks.watch(session.detail);
    final selection = _selection;
    final status = drama.releaseLabel == tr('状态未知')
        ? ''
        : '${drama.releaseLabel} · ';
    final header = SizedBox(
      height: 48,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 4, 0),
        child: Row(
          children: [
            Expanded(
              child: Text(
                selection != null
                    ? tr('已选 {0} 集', [selection.count])
                    : tr('{0}共 {1} 集', [status, episodes.length]),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
              ),
            ),
            if (selection == null) _episodeLayoutButton(),
            if (_canDownload && selection == null)
              IconButton(
                onPressed: () => _select(true),
                icon: const Icon(Icons.download_rounded),
                tooltip: tr('下载选集'),
              ),
          ],
        ),
      ),
    );
    return Column(
      children: [
        header,
        Expanded(
          child: EpisodeGrid(
            episodes: episodes,
            playback: session,
            current: session.index,
            selection: selection,
            downloaded: _downloadMarks.downloaded,
            downloading: _downloadMarks.downloading,
            touch: true,
            singleColumn: _episodesSingleColumn,
            onSelectionChanged: () => setState(() {}),
            onPick: (index) {
              if (index != session.index) unawaited(session.pickEpisode(index));
            },
          ),
        ),
        if (selection != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: OperationSkin.isPictorial(Theme.of(context))
                ? PictorialDownloadActions(
                    allSelected: selection.allSelected,
                    onCancel: () => _select(false),
                    onToggleAll: () => setState(selection.toggleAll),
                    onDownload: selection.count == 0 ? null : _download,
                  )
                : Row(
                    spacing: 8,
                    children: [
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
                      const Spacer(),
                      FilledButton.icon(
                        onPressed: selection.count == 0 ? null : _download,
                        icon: const Icon(Icons.download_rounded, size: 18),
                        label: Text(tr('下载')),
                      ),
                    ],
                  ),
          ),
      ],
    );
  }
}

String _two(int value) => value.toString().padLeft(2, '0');

class _FullSystemStatus extends StatefulWidget {
  const _FullSystemStatus({required this.active, required this.showClock});
  final bool active;
  final bool showClock;

  @override
  State<_FullSystemStatus> createState() => _FullSystemStatusState();
}

class _FullSystemStatusState extends State<_FullSystemStatus> {
  static const _interval = Duration(seconds: 20);
  Timer? _clockTimer;
  DateTime _now = DateTime.now();
  DateTime? _lastBatteryAt;
  bool _batteryLoading = false;
  ({int level, bool charging})? _battery;

  @override
  void initState() {
    super.initState();
    _sync(fromLifecycle: true);
  }

  @override
  void didUpdateWidget(_FullSystemStatus oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) {
      _sync(fromLifecycle: true);
    }
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    super.dispose();
  }

  void _sync({required bool fromLifecycle}) {
    if (!widget.active) {
      _clockTimer?.cancel();
      _clockTimer = null;
      return;
    }
    _tick(notify: !fromLifecycle);
    _clockTimer ??= Timer.periodic(_interval, (_) => _tick(notify: true));
  }

  void _tick({required bool notify}) {
    final now = DateTime.now();
    if (now.hour != _now.hour || now.minute != _now.minute) {
      if (notify && mounted) {
        setState(() => _now = now);
      } else {
        _now = now;
      }
    }
    if (!_batteryLoading &&
        (_lastBatteryAt == null ||
            now.difference(_lastBatteryAt!) >= _interval)) {
      _lastBatteryAt = now;
      _batteryLoading = true;
      unawaited(_pollBattery());
    }
  }

  Future<void> _pollBattery() async {
    try {
      final battery = await AppDevice.battery();
      if (!mounted) return;
      if (battery != _battery) {
        if (widget.active) {
          setState(() => _battery = battery);
        } else {
          _battery = battery;
        }
      }
    } finally {
      _batteryLoading = false;
    }
  }

  Widget _batteryMark(({int level, bool charging}) battery) {
    final level = battery.level.clamp(0, 100);
    return Semantics(
      label: tr('电量 {0}%', [level]),
      excludeSemantics: true,
      child: SizedBox(
        width: 26,
        height: 13,
        child: CustomPaint(
          painter: _BatteryPainter(level: level, charging: battery.charging),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final battery = _battery;
    if (battery == null && !widget.showClock) return const SizedBox.shrink();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.showClock)
          Text(
            '${_two(_now.hour)}:${_two(_now.minute)}',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 13,
              fontWeight: FontWeight.w600,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        if (widget.showClock && battery != null) const SizedBox(width: 10),
        if (battery != null) _batteryMark(battery),
      ],
    );
  }
}

class _BatteryPainter extends CustomPainter {
  const _BatteryPainter({required this.level, required this.charging});

  final int level;
  final bool charging;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4;
    final fill = Paint()..color = Colors.white;
    final body = RRect.fromRectAndRadius(
      Rect.fromLTWH(0.7, 0.7, size.width - 4.8, size.height - 1.4),
      const Radius.circular(3),
    );
    canvas.drawRRect(body, stroke);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(size.width - 3.7, size.height / 2 - 2.2, 3.0, 4.4),
        const Radius.circular(1.2),
      ),
      fill,
    );
    final inner = Rect.fromLTWH(
      1.8,
      1.8,
      size.width - 4.8 - 2.2,
      size.height - 3.6,
    );
    if (level > 0) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(
            inner.left,
            inner.top,
            inner.width * level / 100,
            inner.height,
          ),
          const Radius.circular(1.2),
        ),
        fill,
      );
    }
    if (charging) {
      final centerX = (size.width - 4.8 + 0.7) / 2;
      final centerY = size.height / 2;
      final bolt = Path()
        ..moveTo(centerX - 3.4, centerY + 0.1)
        ..lineTo(centerX - 0.7, centerY - 2.7)
        ..lineTo(centerX - 0.2, centerY - 0.5)
        ..lineTo(centerX + 3.4, centerY - 0.1)
        ..lineTo(centerX + 0.7, centerY + 2.7)
        ..lineTo(centerX + 0.2, centerY + 0.5)
        ..close();
      canvas.drawPath(bolt, Paint()..color = const Color(0xFFFFC400));
      canvas.drawPath(
        bolt,
        Paint()
          ..color = const Color(0xFF8A5A00)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.6,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _BatteryPainter oldDelegate) =>
      oldDelegate.level != level || oldDelegate.charging != charging;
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
                  colors: const [Color(0x99000000), Color(0x00000000)],
                ),
        ),
      ),
    );
  }
}
