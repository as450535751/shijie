import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import '../../app_language.dart';
import '../../media_controls.dart';
import '../../models.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';
import '../app_scope.dart';
import '../explore/custom_action_sheet.dart';
import '../search/player_search.dart';
import '../settings/sorani_account_view.dart';
import '../theme/isle_theme.dart';
import '../theme/motion.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../widgets/contained_slider.dart';
import '../widgets/focus_ring.dart';
import '../widgets/motion/motion_widgets.dart';
import 'cast_page.dart';
import 'danmaku_overlay.dart';
import 'fade_presence.dart';
import 'isle_playback_options.dart';
import 'playback_handle.dart';
import 'playback_settings_panel.dart';
import 'pictorial_playback.dart';
import 'playback_sheets.dart';
import 'player_lock.dart';
import 'player_status.dart';
import 'player_video.dart';
import 'swipe_controls.dart';
import 'window_opacity.dart';

part 'isle_player_bar.dart';

String formatClock(Duration value) {
  final seconds = value.inSeconds;
  String two(int number) => number.toString().padLeft(2, '0');
  final clock = '${two(seconds ~/ 60 % 60)}:${two(seconds % 60)}';
  return seconds >= 3600 ? '${seconds ~/ 3600}:$clock' : clock;
}

enum _Popup { quality, speed, fit, enhancement, sleep, volume, opacity }

class PlayerSurface extends StatefulWidget {
  const PlayerSurface({
    super.key,
    required this.handle,
    required this.hint,
    this.touch = false,
    required this.fullscreen,
    required this.wide,
    required this.onFullscreen,
    this.onWindowBack,
    this.onWide,
    this.onWheel,
    this.onPointerDown,
    this.onMiniWindow,
    required this.onSurface,
    required this.onSay,
  });
  final PlaybackHandle handle;
  final ValueListenable<String> hint;
  final bool touch;
  final bool fullscreen;
  final bool wide;
  final VoidCallback onFullscreen;
  final VoidCallback? onWindowBack;
  final VoidCallback? onWide;
  final bool Function(PointerSignalEvent)? onWheel;
  final bool Function(PointerDownEvent)? onPointerDown;
  final VoidCallback? onMiniWindow;
  final VoidCallback onSurface;
  final ValueChanged<String> onSay;

  @override
  State<PlayerSurface> createState() => PlayerSurfaceState();
}

class PlayerSurfaceState extends State<PlayerSurface> {
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  final _links = {for (final popup in _Popup.values) popup: LayerLink()};
  final _seekBarKey = GlobalKey();
  Timer? _hideTimer;
  Timer? _pointerTimer;
  Timer? _closeTimer;
  Timer? _tapTimer;
  Timer? _streakTimer;
  bool _refreshQueued = false;
  int? _primaryPointer;
  Offset? _primaryDown;
  int? _secondaryPointer;
  Offset? _secondaryDown;
  Offset? _lastDesktopTap;
  int _streak = 0;
  int _streakTaps = 0;
  bool _holding = false;
  bool _visible = true;
  bool _overBar = false;
  bool _overPopup = false;
  bool _draggingVolume = false;
  bool _draggingOpacity = false;
  bool _overOpacity = false;
  final _opacityClick = Stopwatch();
  bool _pointer = false;
  _Popup? _popup;
  double? _seekValue;
  double? _seekTarget;
  Timer? _seekTimer;
  SeekDragHaptic? _seekHaptic;
  Player? _bound;

  PlaybackSession get _session => widget.handle.session;
  bool get _isle => OperationSkin.isIsle(Theme.of(context));
  bool get _hasQualityOptions =>
      !_session.local && _session.qualities.isNotEmpty;
  bool get _canSelectQuality => _session.ready && _hasQualityOptions;
  bool get popupOpen => _popup != null && _isle;
  bool get blocksShortcuts => popupOpen && _popup != _Popup.opacity;

  bool dismissPopup() {
    if (!popupOpen) return false;
    _close();
    widget.onSurface();
    return true;
  }

  void _endSeek() {
    _seekTimer?.cancel();
    _seekTarget = null;
    _seekValue = null;
  }

  @override
  void initState() {
    super.initState();
    _session.addListener(_bind);
    _bind();
  }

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
        if (_controlsVisible) _refresh();
      }),
    );
    _subscriptions.add(
      stream.buffer.listen((_) {
        if (_controlsVisible) _refresh();
      }),
    );
    for (final changes in [stream.duration, stream.buffering, stream.volume]) {
      _subscriptions.add(changes.listen((_) => _refresh()));
    }
    _subscriptions.add(
      stream.playing.listen((playing) {
        if (playing) _scheduleHide();
        _refresh();
      }),
    );
  }

  @override
  void dispose() {
    _session.removeListener(_bind);
    _hideTimer?.cancel();
    _pointerTimer?.cancel();
    _closeTimer?.cancel();
    _seekTimer?.cancel();
    _tapTimer?.cancel();
    _streakTimer?.cancel();
    _opacityClick.stop();
    if (_holding) _session.endBoost();
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    super.dispose();
  }

  void _refresh() {
    if (!mounted || _refreshQueued) return;
    _refreshQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refreshQueued = false;
      if (mounted) setState(() {});
    });
  }

  bool get _controlsVisible =>
      !_session.locked &&
      (_visible || _session.paused || _session.stalled || !_session.ready);

  bool get _lockable => widget.touch && widget.fullscreen && !desktopPlatform;

  void _lock() {
    _pressEnd();
    _tapTimer?.cancel();
    _hideTimer?.cancel();
    if (_streak != 0) setState(_commitStreak);
    _close();
    unawaited(HapticFeedback.selectionClick());
    _session.setLocked(true);
    widget.onSay(tr('已锁定，点屏幕显示锁图标'));
  }

  void _unlock() {
    unawaited(HapticFeedback.selectionClick());
    _session.setLocked(false);
    _show();
    widget.onSay(tr('已解锁'));
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(Duration(milliseconds: widget.touch ? 3000 : 500), () {
      final state = _session.player.state;
      if (!mounted ||
          _overBar ||
          _popup != null ||
          _draggingOpacity ||
          _seekValue != null ||
          !state.playing ||
          state.buffering ||
          _session.boosting) {
        return;
      }
      setState(() => _visible = false);
    });
  }

  void _movePointer() {
    if (!_pointer) setState(() => _pointer = true);
    _pointerTimer?.cancel();
    _pointerTimer = Timer(const Duration(seconds: 1), () {
      if (mounted) setState(() => _pointer = false);
    });
  }

  void _show() {
    if (!mounted) return;
    if (!_visible) setState(() => _visible = true);
    _scheduleHide();
  }

  void _openOpacity() {
    if (_opacityClick.isRunning && _opacityClick.elapsed <= kDoubleTapTimeout) {
      _opacityClick.stop();
      resetWindowOpacity();
    } else {
      _opacityClick
        ..reset()
        ..start();
    }
    _open(_Popup.opacity);
  }

  void _open(_Popup popup) {
    _closeTimer?.cancel();
    if ((_draggingVolume && popup != _Popup.volume) ||
        (_draggingOpacity && popup != _Popup.opacity)) {
      return;
    }
    if (_popup != popup) setState(() => _popup = popup);
    _show();
  }

  void _closeLater() {
    _closeTimer?.cancel();
    if (_draggingOpacity || _draggingVolume) return;
    _closeTimer = Timer(const Duration(milliseconds: 200), _close);
  }

  void _close() {
    _closeTimer?.cancel();
    _draggingVolume = false;
    _draggingOpacity = false;
    _overOpacity = false;
    _overPopup = false;
    if (!mounted || _popup == null) return;
    setState(() => _popup = null);
    _scheduleHide();
  }

  void _toggleControls() {
    if (_visible && !_session.paused && _session.ready && !_session.stalled) {
      _hideTimer?.cancel();
      setState(() => _visible = false);
    } else {
      _show();
    }
  }

  void _tapUp(TapUpDetails details, double width) {
    widget.onSurface();
    final x = details.localPosition.dx;
    // 左 1/4 双击快退，右 1/4 双击快进，中间为暂停/播放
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

  bool get _controlsHandlePointer =>
      _overBar ||
      _overPopup ||
      _draggingOpacity ||
      _draggingVolume ||
      (_popup != null && _popup != _Popup.opacity);

  void _wheel(PointerSignalEvent event) {
    if (_controlsHandlePointer) return;
    widget.onWheel?.call(event);
  }

  void _pointerDown(PointerDownEvent event) {
    if (_controlsHandlePointer) return;
    widget.onPointerDown?.call(event);
  }

  void _desktopPointerDown(PointerDownEvent event) {
    _pointerDown(event);
    if (event.buttons == kPrimaryMouseButton) {
      _primaryPointer = event.pointer;
      _primaryDown = event.position;
    } else if (event.buttons == kSecondaryMouseButton) {
      _secondaryPointer = event.pointer;
      _secondaryDown = event.position;
    }
  }

  void _desktopPointerMove(PointerMoveEvent event) {
    if (event.pointer == _primaryPointer &&
        _primaryDown != null &&
        (event.position - _primaryDown!).distance > kTouchSlop) {
      _primaryPointer = null;
      _primaryDown = null;
    }
    if (event.pointer == _secondaryPointer &&
        _secondaryDown != null &&
        (event.position - _secondaryDown!).distance > kTouchSlop) {
      _secondaryPointer = null;
      _secondaryDown = null;
    }
  }

  void _desktopPointerUp(PointerUpEvent event) {
    if (event.pointer == _primaryPointer) {
      final down = _primaryDown;
      _primaryPointer = null;
      _primaryDown = null;
      if (down == null || (event.position - down).distance > kTouchSlop) {
        return;
      }
      if ((_tapTimer?.isActive ?? false) &&
          _lastDesktopTap != null &&
          (event.position - _lastDesktopTap!).distance <= kDoubleTapSlop) {
        _tapTimer!.cancel();
        _lastDesktopTap = null;
        widget.onFullscreen();
        return;
      }
      _lastDesktopTap = event.position;
      _tapTimer?.cancel();
      _tapTimer = Timer(kDoubleTapTimeout, () {
        _lastDesktopTap = null;
        if (!mounted) return;
        widget.onSurface();
        _session.togglePlayback();
      });
      return;
    }
    if (event.pointer == _secondaryPointer) {
      final down = _secondaryDown;
      _secondaryPointer = null;
      _secondaryDown = null;
      if (down == null ||
          widget.fullscreen ||
          (event.position - down).distance > kTouchSlop) {
        return;
      }
      widget.onWide?.call();
    }
  }

  void _desktopPointerCancel(PointerCancelEvent event) {
    if (event.pointer == _primaryPointer) {
      _primaryPointer = null;
      _primaryDown = null;
    }
    if (event.pointer == _secondaryPointer) {
      _secondaryPointer = null;
      _secondaryDown = null;
    }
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
    if (!_session.ready) return;
    _session.holdBoost();
    unawaited(HapticFeedback.selectionClick());
    _holding = true;
  }

  void _pressEnd() {
    if (!_holding) return;
    _holding = false;
    _session.endBoost();
  }

  void _saveFailed() {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(tr('播放偏好未能保存，请重试'))));
  }

  Future<void> _change(Future<void> Function() change) async {
    _close();
    widget.onSurface();
    try {
      await change();
    } catch (_) {
      _saveFailed();
    }
  }

  Future<void> _openPlaybackSettings() async {
    _close();
    _hideTimer?.cancel();
    _overBar = false;
    if (defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.android) {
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
      );
    }
    if (!mounted) return;
    widget.onSurface();
    _scheduleHide();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _session,
    builder: (context, _) => LayoutBuilder(builder: _stage),
  );

  Widget _stage(BuildContext context, BoxConstraints constraints) {
    final isle = _isle;
    final pictorial = OperationSkin.isPictorial(Theme.of(context));
    final state = _session.player.state;
    final locked = _session.locked;
    final visible = _controlsVisible;
    final popup = visible ? _popup : null;
    final max = math.max(1.0, state.duration.inMilliseconds.toDouble());
    final position = (_seekValue ?? state.position.inMilliseconds.toDouble())
        .clamp(0.0, max);
    final bar = _toolbar(
      context,
      position,
      math.max(0, constraints.maxWidth - 24),
    );
    final bottom = bar.extent;
    final qualityUnavailable = popup == _Popup.quality && !_canSelectQuality;
    if (popup != null && (qualityUnavailable || isle && bar.anchor == null)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _popup == popup) _close();
      });
    }
    return PopScope(
      canPop: !isle || popup == null,
      child: MouseRegion(
        onHover: (_) => _movePointer(),
        cursor: visible || _pointer
            ? MouseCursor.defer
            : SystemMouseCursors.none,
        child: Stack(
          fit: StackFit.expand,
          children: [
            RepaintBoundary(
              child: PlayerVideo(
                key: ValueKey(_session.player),
                handle: widget.handle,
                player: _session.player,
                fit: _session.videoFit,
              ),
            ),
            DanmakuOverlay(
              controller: _session.danmaku,
              video: _session.videoSize,
              fit: _session.videoFit,
              style: _session.danmakuStyle,
            ),
            if (widget.touch)
              Listener(
                behavior: HitTestBehavior.translucent,
                onPointerSignal: _wheel,
                onPointerDown: _pointerDown,
                child: SwipeControls(
                  session: _session,
                  enabled:
                      !locked &&
                      (widget.fullscreen ||
                          MediaQuery.orientationOf(context) ==
                              Orientation.landscape),
                  levels: _session.store.playbackPreferences.swipeLevels,
                  episodes:
                      widget.fullscreen &&
                      _session.store.playbackPreferences.swipeEpisodes,
                  child: LayoutBuilder(
                    builder: (context, constraints) => GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTapUp: locked
                          ? null
                          : (details) => _tapUp(details, constraints.maxWidth),
                      onLongPressStart: locked ? null : (_) => _pressStart(),
                      onLongPressEnd: locked ? null : (_) => _pressEnd(),
                      onLongPressCancel: locked ? null : _pressEnd,
                    ),
                  ),
                ),
              )
            else
              Listener(
                behavior: HitTestBehavior.opaque,
                onPointerSignal: _wheel,
                onPointerDown: _desktopPointerDown,
                onPointerMove: _desktopPointerMove,
                onPointerUp: _desktopPointerUp,
                onPointerCancel: _desktopPointerCancel,
              ),
            FadePresence(
              duration: Motion.medium,
              child: _session.ready && _session.stalled
                  ? const IgnorePointer(
                      child: Center(child: CircularProgressIndicator()),
                    )
                  : null,
            ),
            Positioned.fill(
              bottom: isle ? bottom : 0,
              child: Column(
                children: [
                  if (_session.saveWarning case final warning? when isle)
                    _isleSaveWarning(warning, constraints.maxHeight - bottom),
                  Expanded(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        FadePresence(
                          duration: Motion.medium,
                          child: _session.loading
                              ? PlaybackLoading(session: _session)
                              : null,
                        ),
                        FadePresence(
                          duration: Motion.medium,
                          child: switch (_session.error) {
                            final error? => PlaybackFailure(
                              session: _session,
                              error: error,
                            ),
                            null => null,
                          },
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            _pausedMark(_session.ready && _session.paused, bottom + 12),
            FadePresence(
              scaleFrom: .9,
              child: _streak != 0 ? _streakBadge() : null,
            ),
            RepaintBoundary(
              child: IgnorePointer(
                ignoring: !visible,
                child: ExcludeFocus(
                  excluding: !visible,
                  child: AnimatedOpacity(
                    opacity: visible ? 1 : 0,
                    duration: state.playing
                        ? Motion.of(context, const Duration(milliseconds: 180))
                        : Duration.zero,
                    child: Listener(
                      onPointerDown: widget.touch
                          ? (_) => _scheduleHide()
                          : null,
                      child: _controls(
                        context,
                        visible,
                        bar,
                        position,
                        max,
                        constraints,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: bottom,
              child: MouseRegion(
                hitTestBehavior: HitTestBehavior.translucent,
                onEnter: (_) => _overBar = true,
                onHover: (_) => _show(),
                onExit: (_) {
                  _overBar = false;
                  _scheduleHide();
                },
              ),
            ),
            if (popup != null && widget.touch)
              GestureDetector(behavior: HitTestBehavior.opaque, onTap: _close),
            if (isle && popup != null && bar.anchor != null)
              _islePopup(context, popup, bar, constraints.biggest)
            else if (!isle && popup != null)
              Positioned(
                left: 0,
                top: 0,
                child: CompositedTransformFollower(
                  link: _links[popup]!,
                  showWhenUnlinked: false,
                  targetAnchor: Alignment.topCenter,
                  followerAnchor: Alignment.bottomCenter,
                  offset: pictorial && popup == _Popup.enhancement
                      ? const Offset(-32, -6)
                      : const Offset(0, -6),
                  child: MouseRegion(
                    onEnter: (_) {
                      _overPopup = true;
                      if (popup == _Popup.opacity) _overOpacity = true;
                      _closeTimer?.cancel();
                    },
                    onExit: (_) => _popupExit(popup),
                    child: _PopupEnter(
                      key: ValueKey(popup),
                      child: pictorial
                          ? ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth: math.max(
                                  0,
                                  constraints.maxWidth - 12,
                                ),
                                maxHeight: math.max(
                                  0,
                                  constraints.maxHeight -
                                      bar.height -
                                      bar.bottomInset -
                                      12,
                                ),
                              ),
                              child: _popupBody(context, popup),
                            )
                          : _popupBody(context, popup),
                    ),
                  ),
                ),
              ),
            if (_session.boostLocked && !locked && popup == null)
              Align(
                alignment: const Alignment(0, -.5),
                child: BoostUnlockButton(
                  onPressed: () => _session.setBoostLocked(false),
                ),
              )
            else
              _hint(),
            if (_session.saveWarning case final warning? when !isle)
              _saveWarning(warning),
            PlayerLockOverlay(
              locked: locked,
              alignments: [Alignment.centerLeft, Alignment.centerRight],
              padding: const EdgeInsets.only(left: 20, right: 20),
              onUnlock: _unlock,
              onBlocked: () => widget.onSay(tr('已锁定，点击锁图标解锁')),
            ),
          ],
        ),
      ),
    );
  }

  Widget _pausedMark(bool shown, double bottom) => Positioned(
    right: 20,
    bottom: bottom,
    child: IgnorePointer(
      child: AnimatedOpacity(
        opacity: shown ? 1 : 0,
        duration: Motion.of(context, Motion.short),
        curve: shown ? Motion.enter : Motion.exit,
        child: AnimatedScale(
          scale: shown ? 1 : .8,
          duration: Motion.of(context, Motion.short),
          curve: shown ? Motion.enter : Motion.exit,
          child: Container(
            width: 68,
            height: 68,
            decoration: BoxDecoration(
              color: _isle || OperationSkin.isPictorial(Theme.of(context))
                  ? Theme.of(
                      context,
                    ).colorScheme.surfaceContainer.withValues(alpha: .85)
                  : Colors.black.withValues(alpha: .4),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.play_arrow_rounded,
              size: 42,
              color: Colors.white.withValues(alpha: .9),
            ),
          ),
        ),
      ),
    ),
  );

  /// 双击快进/快退的角标。
  /// 只放一个小胶囊，贴在对应的那一侧，不挡画面中心。
  Widget _streakBadge() {
    final forward = _streak > 0;
    final step = _session.store.playbackPreferences.seekStep;
    final amount = _streak.abs() * step;
    final pictorial = OperationSkin.isPictorial(Theme.of(context));
    return IgnorePointer(
      child: Align(
        // 贴在对应一侧、垂直居中
        alignment: Alignment(forward ? .86 : -.86, 0),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: Colors.black.withValues(
              alpha: _isle || pictorial ? .78 : .42,
            ),
            borderRadius: BorderRadius.circular(
              pictorial
                  ? PictorialTheme.controlRadius
                  : _isle
                  ? IsleTheme.groupRadius
                  : 999,
            ),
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

  Widget _controls(
    BuildContext context,
    bool visible,
    _PlayerBar bar,
    double position,
    double max,
    BoxConstraints bounds,
  ) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    final colors = theme.colorScheme;
    final slider = _seekBar(context, position, max);
    return Stack(
      fit: StackFit.expand,
      children: [
        IgnorePointer(
          child: Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(
              width: double.infinity,
              height: math.max(200, bar.extent + 80),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: pictorial
                      ? pictorialBottomShade
                      : const LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Color(0x00000000),
                            Color(0x4006090D),
                            Color(0xDB080B10),
                          ],
                          stops: [0, 0.48, 1],
                        ),
                ),
              ),
            ),
          ),
        ),
        if (widget.onWindowBack case final back?
            when bounds.maxHeight >= bar.extent + 56 &&
                bounds.maxWidth >= 100 &&
                _session.saveWarning == null)
          Positioned(top: 0, left: 0, right: 0, child: _windowHeader(back)),
        if (_lockable)
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(left: 20),
              child: PlayerLockButton(locked: false, onPressed: _lock),
            ),
          ),
        Positioned(
          left: 12,
          right: 12,
          bottom: bar.height + bar.bottomInset,
          height: bar.trackHeight,
          child: KeyboardControls(
            handles: (_) => isle,
            child: _timeline(bar, slider, position),
          ),
        ),
        Positioned(
          left: 12,
          right: 12,
          bottom: bar.bottomInset,
          height: bar.height,
          child: bar.buttons,
        ),
        if (widget.fullscreen &&
            (_session.preferences.showClock ||
                _session.preferences.showNetworkSpeed))
          Positioned(
            top: 12,
            right: 20,
            child: IgnorePointer(
              child: Offstage(
                offstage: (isle || pictorial) && _session.saveWarning != null,
                child: Container(
                  padding: isle || pictorial
                      ? const EdgeInsets.symmetric(horizontal: 10, vertical: 5)
                      : EdgeInsets.zero,
                  decoration: isle || pictorial
                      ? BoxDecoration(
                          color: colors.surface.withValues(alpha: .86),
                          borderRadius: BorderRadius.circular(
                            pictorial ? PictorialTheme.controlRadius : 10,
                          ),
                        )
                      : const BoxDecoration(),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 12,
                    children: [
                      if (_session.preferences.showNetworkSpeed)
                        NetworkSpeedText(
                          session: _session,
                          active: visible,
                          style: _statusStyle,
                        ),
                      if (_session.preferences.showClock)
                        ClockText(style: _statusStyle, active: visible),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _windowHeader(VoidCallback back) {
    final episode = _session.episode;
    final title = _session.detail.drama.title;
    final number = tr('第 {0} 集', [episode.number]);
    final name = episode.named && episode.label != title
        ? '$title · ${episode.label}'
        : title;
    return MouseRegion(
      onEnter: (_) => _overBar = true,
      onHover: (_) => _show(),
      onExit: (_) {
        _overBar = false;
        _scheduleHide();
      },
      child: Material(
        color: const Color(0x99080B10),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(6, 4, 14, 4),
          child: Row(
            spacing: 8,
            children: [
              IconButton(
                onPressed: back,
                tooltip: tr('返回'),
                color: Colors.white,
                icon: const Icon(Icons.arrow_back_rounded),
                style: IconButton.styleFrom(fixedSize: const Size.square(44)),
              ),
              Expanded(
                child: Tooltip(
                  message: name,
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: MediaQuery.sizeOf(context).width * .32,
                ),
                child: Text(
                  number,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontSize: 14),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _timeline(_PlayerBar bar, Widget slider, double position) {
    final style = _clockStyle;
    final start = Text(
      formatClock(Duration(milliseconds: position.round())),
      style: _seekValue == null
          ? style
          : style.copyWith(color: Theme.of(context).colorScheme.primary),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final end = Text(
      formatClock(_session.player.state.duration),
      style: style,
      textAlign: TextAlign.end,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    if (bar.separateClock) {
      return Column(
        children: [
          Expanded(
            child: Row(
              children: [
                Expanded(child: start),
                Expanded(child: end),
              ],
            ),
          ),
          SizedBox(height: 44, child: slider),
        ],
      );
    }
    return Row(
      spacing: 10,
      children: [
        start,
        Expanded(child: slider),
        end,
      ],
    );
  }

  Widget _seekBar(BuildContext context, double position, double max) {
    final state = _session.player.state;
    final duration = state.duration;
    final colors = Theme.of(context).colorScheme;
    final isle = OperationSkin.isIsle(Theme.of(context));
    return SliderTheme(
      key: _seekBarKey,
      data: SliderTheme.of(context).copyWith(
        trackHeight: isle && _seekValue != null ? 5 : 3,
        activeTrackColor: colors.primary,
        thumbColor: colors.primary,
        inactiveTrackColor: Colors.white.withValues(alpha: .25),
        secondaryActiveTrackColor: Colors.white.withValues(alpha: .6),
        trackShape: const RoundedRectSliderTrackShape(),
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
      ),
      child: ContainedSlider(
        slider: Slider(
          value: position,
          max: max,
          label: isle ? tr('播放进度') : null,
          secondaryTrackValue: bufferedTrackEnd(
            state,
            displayedPosition: position,
          ),
          semanticFormatterCallback: (value) =>
              formatClock(Duration(milliseconds: value.round())),
          onChangeStart: _session.ready && duration > Duration.zero
              ? (_) {
                  _hideTimer?.cancel();
                  _seekTimer?.cancel();
                  _seekTarget = null;
                  _seekHaptic = SeekDragHaptic(
                    enabled: _session.store.playbackPreferences.seekDragHaptic,
                  );
                }
              : null,
          onChanged: _session.ready && duration > Duration.zero
              ? (value) {
                  setState(() => _seekValue = value);
                  _seekHaptic?.update(value, max);
                }
              : null,
          onChangeEnd: (value) {
            _seekHaptic = null;
            if (_session.ready && duration > Duration.zero) {
              _seekTarget = value;
              _seekTimer?.cancel();
              _seekTimer = Timer(const Duration(seconds: 2), () {
                if (mounted) setState(_endSeek);
              });
              unawaited(_session.seekTo(Duration(milliseconds: value.round())));
            } else {
              setState(_endSeek);
            }
            widget.onSurface();
            _scheduleHide();
          },
        ),
      ),
    );
  }

  static const _statusStyle = TextStyle(
    color: Colors.white,
    fontSize: 13,
    fontWeight: FontWeight.w600,
    fontFeatures: [FontFeature.tabularFigures()],
    shadows: [Shadow(color: Color(0x99000000), blurRadius: 3)],
  );

  static const _iconSlot = 48.0;
  static final _clockStyle = TextStyle(
    fontSize: 13,
    color: Colors.white.withValues(alpha: .86),
    fontFeatures: const [FontFeature.tabularFigures()],
  );

  static TextStyle _textButtonStyle(bool bold) => TextStyle(
    fontSize: 14,
    fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
  );

  Size _measure(String text, TextStyle style) {
    final effective = DefaultTextStyle.of(context).style.merge(style);
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: MediaQuery.boldTextOf(context)
            ? effective.copyWith(fontWeight: FontWeight.bold)
            : effective,
      ),
      textDirection: Directionality.of(context),
      locale: Localizations.maybeLocaleOf(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final size = Size(
      painter.width.ceilToDouble(),
      painter.height.ceilToDouble(),
    );
    painter.dispose();
    return size;
  }

  _PlayerBar _toolbar(BuildContext context, double position, double width) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    final state = _session.player.state;
    final playing =
        !_session.paused &&
        (_session.loading || state.playing || state.buffering);
    final ready = _session.ready;
    final sleeping = _session.sleepAt != null || _session.sleepAtEpisodeEnd;
    final clock =
        '${formatClock(Duration(milliseconds: position.round()))} / ${formatClock(state.duration)}';
    final clockSize = _measure(clock, _clockStyle);
    final clockHeight = clockSize.height + 4;
    final separateClock = width < clockSize.width + 84;
    final trackHeight = separateClock
        ? 44 + clockHeight
        : math.max(44.0, clockHeight);
    _PlayerBar standardBar(Widget buttons) => _PlayerBar(
      buttons,
      trackHeight: trackHeight,
      separateClock: separateClock,
      bottomInset: 10,
    );
    final portrait = _session.aspectRatio < 1;
    final speed = _speedLabel(_session.speed);
    late final speedSize = _measure(speed, _textButtonStyle(true));
    late final speedWidth = math.max(64.0, speedSize.width + 28);
    late final quality = playbackQualityLabel(_session);
    late final qualitySize = _measure(quality, _textButtonStyle(false));
    late final qualityWidth = math.max(64.0, qualitySize.width + 28);
    _BarItem qualityButton() => _popupTarget(
      _Popup.quality,
      _text(
        quality,
        tr('清晰度'),
        _canSelectQuality ? () => _open(_Popup.quality) : null,
      ),
      width: qualityWidth,
    );
    _BarItem speedButton() => _popupTarget(
      _Popup.speed,
      _text(
        speed,
        tr('倍速'),
        ready ? () => _open(_Popup.speed) : null,
        bold: true,
      ),
      width: isle ? speedWidth : 64,
    );
    _BarItem settingsButton() => _icon(
      isle ? Icons.settings_outlined : Icons.settings_rounded,
      tr('播放设置'),
      () => unawaited(_openPlaybackSettings()),
    );
    _BarItem danmakuButton() => _icon(
      _session.danmakuEnabled
          ? Icons.subtitles_rounded
          : Icons.subtitles_off_rounded,
      _session.danmakuEnabled ? tr('关闭弹幕') : tr('打开弹幕'),
      () => _change(_session.toggleDanmaku),
      id: Icons.subtitles_rounded,
      color: _session.danmakuEnabled ? colors.primary : null,
    );
    final danmakuSupported = _session.danmakuSupported;
    final android = defaultTargetPlatform == TargetPlatform.android;
    final windows = defaultTargetPlatform == TargetPlatform.windows;
    final showVolume = !widget.touch || !android || width >= _iconSlot * 6;
    final muted = widget.touch ? _session.muted : state.volume == 0;
    final volume = _icon(
      muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
      muted ? tr('取消静音') : tr('静音'),
      _session.toggleMute,
      id: Icons.volume_up_rounded,
    );
    final playback = [
      _icon(
        Icons.skip_previous_rounded,
        tr('上一集'),
        _session.hasPrevious ? () => unawaited(_session.previous()) : null,
      ),
      _icon(
        playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
        playing ? tr('暂停') : tr('播放'),
        ready || _session.loading ? () => _session.setPlaying(!playing) : null,
        size: 48,
        iconSize: 30,
        primary: true,
      ),
      _icon(
        Icons.skip_next_rounded,
        tr('下一集'),
        _session.hasNext ? () => unawaited(_session.next()) : null,
      ),
      if (showVolume)
        widget.touch ? volume : _popupTarget(_Popup.volume, volume.child),
    ];
    final fullscreen = _icon(
      widget.fullscreen
          ? Icons.fullscreen_exit_rounded
          : Icons.fullscreen_rounded,
      widget.fullscreen ? tr('退出全屏') : tr('全屏'),
      widget.onFullscreen,
      id: Icons.fullscreen_rounded,
    );
    _BarItem mini() => _icon(
      isle
          ? Icons.picture_in_picture_alt_outlined
          : Icons.picture_in_picture_alt_rounded,
      widget.touch ? tr('画中画') : tr('小窗播放'),
      widget.onMiniWindow,
    );
    _BarItem opacityButton() => _popupTarget(
      _Popup.opacity,
      _icon(Icons.opacity_rounded, tr('窗口不透明度'), _openOpacity).child,
    );
    _PlayerBar isleBar(List<_BarItem> actions, {bool showQuality = false}) {
      final height = math.max(
        math.max(clockSize.height, speedSize.height),
        showQuality ? qualitySize.height : 0.0,
      );
      return _PlayerBar.isle(
        width: width,
        rowHeight: math.max(48, height + 8),
        playback: playback,
        actions: actions,
        trackHeight: trackHeight,
        separateClock: separateClock,
        popup: _popup,
      );
    }

    if (!widget.touch) {
      final showQuality = windows && _hasQualityOptions;
      final actions = [
        if (showQuality) qualityButton(),
        speedButton(),
        settingsButton(),
        if (widget.onMiniWindow != null) mini(),
        if (widget.onWide != null)
          _icon(
            portrait
                ? Icons.stay_current_portrait_rounded
                : Icons.width_wide_rounded,
            portrait
                ? (widget.wide ? tr('退出竖屏适配') : tr('适配竖屏'))
                : (widget.wide ? tr('退出宽屏') : tr('宽屏')),
            widget.onWide!,
            color: widget.wide ? colors.primary : null,
          ),
        fullscreen,
      ];
      if (danmakuSupported && (isle || windows)) {
        final remaining = [
          ...playback,
          ...actions,
        ].fold<double>(width - 6, (room, item) => room - item.width);
        if (remaining >= _iconSlot) actions.insert(0, danmakuButton());
      }
      if (windows) actions.insert(actions.length - 1, opacityButton());
      if (isle) return isleBar(actions, showQuality: showQuality);
      Widget group(List<_BarItem> items) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [for (final item in items) item.child],
      );
      return standardBar(
        FittedBox(
          fit: BoxFit.scaleDown,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: width),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [group(playback), group(actions)],
            ),
          ),
        ),
      );
    }
    final showSettings = android || windows || isle || danmakuSupported;
    final fixedSlots = 4 + (showVolume ? 1 : 0) + (showSettings ? 1 : 0);
    var room = width - _iconSlot * fixedSlots - 8;
    bool fits(double slot) {
      if (room < slot) {
        room = 0;
        return false;
      }
      room -= slot;
      return true;
    }

    final showDanmaku =
        danmakuSupported && fits(isle ? _iconSlot : _iconSlot + 4);
    final showSpeed = fits(speedWidth);
    final showQuality = _session.qualities.isNotEmpty && fits(qualityWidth);
    final showEnhancement =
        VideoEnhancement.supported && !_session.audio && fits(_iconSlot);
    final showFit = !_session.audio && fits(_iconSlot);
    final showMiniWindow = widget.onMiniWindow != null && fits(_iconSlot);
    final showSleep = fits(_iconSlot);
    final showBackground =
        MediaControls.backgroundToggleSupported && fits(_iconSlot);
    final showCast = castSupported && fits(_iconSlot);
    final actions = [
      if (showDanmaku) danmakuButton(),
      if (showQuality) qualityButton(),
      if (showSpeed) speedButton(),
      if (showSettings) settingsButton(),
      if (showEnhancement)
        _popupTarget(
          _Popup.enhancement,
          _icon(
            Icons.auto_awesome_rounded,
            tr('画质增强 · 当前：{0}', [_session.activeEnhancement.label]),
            () => _open(_Popup.enhancement),
            color: _session.activeEnhancement == VideoEnhancement.off
                ? null
                : colors.primary,
          ).child,
        ),
      if (showFit)
        _popupTarget(
          _Popup.fit,
          _icon(
            Icons.aspect_ratio_rounded,
            tr('画面比例 · {0}', [_session.videoFit.label]),
            () => _open(_Popup.fit),
            color: _session.videoFit == VideoFit.auto ? null : colors.primary,
          ).child,
        ),
      if (showSleep)
        _popupTarget(
          _Popup.sleep,
          _icon(
            sleeping ? Icons.bedtime_rounded : Icons.bedtime_outlined,
            sleepTimerLabel(_session),
            () => _open(_Popup.sleep),
            color: sleeping ? colors.primary : null,
          ).child,
        ),
      if (showBackground)
        _icon(
          _session.backgroundPlayback
              ? Icons.headphones_rounded
              : Icons.headphones_outlined,
          _session.backgroundPlayback ? tr('关闭后台播放') : tr('开启后台播放'),
          () => unawaited(
            _change(() async {
              final next = !_session.backgroundPlayback;
              await _session.setBackgroundPlayback(next);
              widget.onSay(next ? tr('已开启后台播放') : tr('已关闭后台播放'));
            }),
          ),
          id: Icons.headphones_rounded,
          color: _session.backgroundPlayback ? colors.primary : null,
        ),
      if (showMiniWindow) mini(),
      if (showCast)
        _icon(Icons.cast_rounded, tr('投屏'), () {
          _close();
          unawaited(startCast(context, _session));
        }),
      fullscreen,
    ];
    if (isle) return isleBar(actions, showQuality: showQuality);
    if (OperationSkin.isPictorial(theme) && width < fixedSlots * _iconSlot) {
      return standardBar(
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final item in [...playback, ...actions]) item.child,
            ],
          ),
        ),
      );
    }
    return standardBar(
      Row(
        children: [
          for (final item in playback) item.child,
          const Spacer(),
          for (final item in actions) item.child,
        ],
      ),
    );
  }

  String _speedLabel(double speed) => '$speed${_isle ? '×' : 'x'}';

  _BarItem _popupTarget(
    _Popup popup,
    Widget child, {
    double width = _iconSlot,
  }) {
    final enabled =
        popup == _Popup.opacity ||
        (popup == _Popup.quality ? _canSelectQuality : _session.ready);
    final target = MouseRegion(
      onEnter: enabled
          ? (_) {
              if (popup == _Popup.opacity && !_draggingVolume) {
                _overOpacity = true;
              }
              _open(popup);
            }
          : null,
      onExit: (_) => _popupExit(popup),
      child: child,
    );
    return _BarItem(
      _isle
          ? target
          : CompositedTransformTarget(link: _links[popup]!, child: target),
      width: width,
      id: popup,
    );
  }

  _BarItem _icon(
    IconData icon,
    String label,
    VoidCallback? onPressed, {
    double size = 44,
    double iconSize = 24,
    Color? color,
    bool primary = false,
    IconData? id,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    return _BarItem(
      Semantics(
        label: label,
        button: true,
        enabled: onPressed != null,
        onTap: onPressed,
        selected: isle && color != null ? true : null,
        excludeSemantics: true,
        child: _HoverScale(
          enabled: !isle && onPressed != null,
          child: IconButton(
            onPressed: onPressed,
            tooltip: widget.touch || _popup != null ? null : label,
            icon: ToggleIconSwitcher(child: Icon(icon, key: ValueKey(icon))),
            iconSize: isle && primary ? 26 : iconSize,
            color: isle ? color ?? colors.onSurface : color ?? Colors.white,
            disabledColor: Colors.white.withValues(alpha: .36),
            style: IconButton.styleFrom(
              fixedSize: Size.square(isle ? _iconSlot : size),
              backgroundColor: isle ? Colors.transparent : null,
              side: isle ? BorderSide.none : null,
              shape: isle
                  ? RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    )
                  : null,
              overlayColor: isle ? colors.onSurface : Colors.transparent,
            ),
          ),
        ),
      ),
      id: id ?? (primary ? Icons.play_arrow_rounded : icon),
    );
  }

  Widget _text(
    String text,
    String label,
    VoidCallback? onPressed, {
    bool bold = false,
  }) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final colors = theme.colorScheme;
    return Semantics(
      label: label,
      button: true,
      child: _HoverScale(
        enabled: !isle && onPressed != null,
        child: TextButton(
          onPressed: onPressed,
          style: TextButton.styleFrom(
            fixedSize: isle ? null : const Size.fromHeight(40),
            side: isle ? BorderSide.none : null,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            foregroundColor: isle ? colors.onSurface : Colors.white,
            disabledForegroundColor: Colors.white.withValues(alpha: .6),
            overlayColor: isle ? colors.onSurface : Colors.transparent,
            textStyle: _textButtonStyle(bold),
          ),
          child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      ),
    );
  }

  Widget _islePopup(
    BuildContext context,
    _Popup popup,
    _PlayerBar bar,
    Size size,
  ) {
    final anchor = bar.anchor!;
    final bottom = bar.height + bar.bottomInset - anchor.top;
    final available = math.max(0.0, size.height - bottom - 6);
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final preferred = switch (popup) {
      _Popup.volume => 242.0,
      _Popup.speed => math.max(112.0, anchor.width + 32),
      _Popup.quality => math.max(124.0, anchor.width + 32),
      _Popup.enhancement => 256.0,
      _Popup.opacity => 64.0,
      _ => 180.0,
    };
    final width = math.min(
      math.max(0.0, size.width - 12),
      preferred * scale.clamp(1.0, 1.5),
    );
    final left = (12.0 + anchor.center.dx - width / 2).clamp(
      6.0,
      math.max(6.0, size.width - width - 6),
    );
    return Positioned(
      bottom: bottom,
      left: left.toDouble(),
      width: width,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: popup == _Popup.speed
              ? math.min(390, available)
              : available,
        ),
        child: MouseRegion(
          hitTestBehavior: HitTestBehavior.opaque,
          onEnter: (_) {
            _overPopup = true;
            if (popup == _Popup.opacity) _overOpacity = true;
            _closeTimer?.cancel();
          },
          onExit: (_) {
            _overPopup = false;
            if (popup == _Popup.opacity) _overOpacity = false;
            _closeLater();
          },
          child: Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: KeyboardControls(
              child: FocusScope(
                key: ValueKey(popup),
                child: _PopupEnter(child: _popupBody(context, popup)),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _popupExit(_Popup popup) {
    _overPopup = false;
    if (popup == _Popup.opacity) _overOpacity = false;
    _closeLater();
  }

  Widget _popupBody(BuildContext context, _Popup popup) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    final body = switch (popup) {
      _Popup.volume => _volume(context),
      _Popup.opacity => WindowOpacitySlider(
        onDragging: (dragging) {
          _draggingOpacity = dragging;
          if (dragging) {
            _closeTimer?.cancel();
          } else if (!_overPopup && !_overOpacity) {
            _closeLater();
          }
        },
      ),
      _Popup.speed => _options<double>(
        values: playbackSpeedOptions(_session.speed).reversed.toList(),
        selected: _session.speed,
        label: _speedLabel,
        onSelected: (value) {
          if (!_session.ready) return _close();
          unawaited(_change(() => _session.setSpeed(value)));
        },
      ),
      _Popup.quality => _options<int>(
        values: [..._session.qualities, 0],
        selected: _session.effectiveQuality,
        label: (value) => value == 0 ? tr('自动') : '${value}P',
        onSelected: (value) {
          if (!_canSelectQuality ||
              value != 0 && !_session.qualities.contains(value)) {
            return _close();
          }
          unawaited(_change(() => _session.setQuality(value)));
        },
      ),
      _Popup.fit => _options<VideoFit>(
        values: VideoFit.values,
        selected: _session.videoFit,
        label: (value) => value.label,
        onSelected: (value) => _change(() => _session.setVideoFit(value)),
      ),
      _Popup.enhancement => _options<VideoEnhancement>(
        header: tr('画质增强 · 当前：{0}', [_session.activeEnhancement.label]),
        values: _session.enhancementOptions,
        selected: _session.videoEnhancement,
        label: (mode) => mode.label,
        onSelected: (mode) => _change(() => _session.setVideoEnhancement(mode)),
      ),
      _Popup.sleep => _options<SleepChoice>(
        values: sleepChoices,
        selected: sleepChoices.firstWhere(
          (choice) => choice.selected(_session),
        ),
        label: (value) => value.label,
        onSelected: (value) => _change(() async => value.apply(_session)),
      ),
    };
    return Material(
      color: isle || pictorial
          ? theme.colorScheme.surfaceContainer
          : const Color(0xE0141414),
      borderRadius: BorderRadius.circular(
        pictorial
            ? PictorialTheme.groupRadius
            : isle
            ? IsleTheme.groupRadius
            : 12,
      ),
      clipBehavior: isle || pictorial ? Clip.antiAlias : Clip.none,
      child: Padding(padding: const EdgeInsets.all(6), child: body),
    );
  }

  Widget _options<T>({
    String? header,
    required List<T> values,
    required T selected,
    required String Function(T) label,
    required void Function(T) onSelected,
  }) {
    if (OperationSkin.isPictorial(Theme.of(context))) {
      return ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: header == null ? 128 : 188,
          maxHeight: 368,
        ),
        child: PictorialPlaybackOptions<T>(
          header: header,
          values: values,
          selected: selected,
          label: label,
          onSelected: onSelected,
        ),
      );
    }
    if (_isle) {
      return IslePlaybackOptions<T>(
        header: header,
        values: values,
        selected: selected,
        label: label,
        onSelected: onSelected,
      );
    }
    final colors = Theme.of(context).colorScheme;
    return IntrinsicWidth(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (header != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
              child: Text(
                header,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 12, color: Colors.white70),
              ),
            ),
          for (final value in values)
            InkWell(
              borderRadius: BorderRadius.circular(8),
              hoverColor: Colors.white.withValues(alpha: .14),
              onTap: () => onSelected(value),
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

  Widget _volume(BuildContext context) {
    final volume = _session.player.state.volume.clamp(0.0, 100.0);
    final isle = _isle;
    final theme = Theme.of(context);
    final pictorial = OperationSkin.isPictorial(theme);
    final active = isle || pictorial ? theme.colorScheme.primary : Colors.white;
    final slider = SliderTheme(
      data: SliderTheme.of(context).copyWith(
        trackHeight: 4,
        activeTrackColor: active,
        thumbColor: active,
        inactiveTrackColor: Colors.white.withValues(alpha: .25),
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
      ),
      child: ContainedSlider(
        slider: Slider(
          value: volume,
          max: 100,
          autofocus: isle,
          label: isle ? tr('音量') : null,
          onChangeStart: (_) {
            _closeTimer?.cancel();
            _draggingVolume = true;
          },
          semanticFormatterCallback: (value) => tr('音量 {0}%', [value.round()]),
          onChanged: _session.setVolume,
          onChangeEnd: (_) {
            _draggingVolume = false;
            if (!_overPopup) _closeLater();
          },
        ),
      ),
    );
    final level = Text(
      '${volume.round()}${isle ? '%' : ''}',
      maxLines: 1,
      style: TextStyle(
        color: Colors.white,
        fontSize: isle ? 13 : 12,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
    if (isle) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: LayoutBuilder(
          builder: (context, constraints) => Row(
            spacing: 8,
            children: [
              if (constraints.maxWidth >= 190)
                Text(tr('音量'), style: const TextStyle(fontSize: 13)),
              Expanded(child: SizedBox(height: 44, child: slider)),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 65),
                child: FittedBox(fit: BoxFit.scaleDown, child: level),
              ),
            ],
          ),
        ),
      );
    }
    Widget vertical(Widget volumeLabel) => Column(
      children: [
        volumeLabel,
        Expanded(child: RotatedBox(quarterTurns: -1, child: slider)),
      ],
    );
    return SizedBox(
      width: 44,
      height: 156,
      child: pictorial
          ? LayoutBuilder(
              builder: (context, bounds) => vertical(
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: math.min(24, bounds.maxHeight / 2),
                  ),
                  child: FittedBox(fit: BoxFit.scaleDown, child: level),
                ),
              ),
            )
          : vertical(level),
    );
  }

  Widget _hint() => ValueListenableBuilder(
    valueListenable: widget.hint,
    builder: (context, hint, _) {
      final boosting = _session.boosting;
      final text = boosting ? tr('倍速播放中') : hint;
      return FadePresence(
        child: text.isEmpty
            ? null
            : IgnorePointer(
                child: Align(
                  alignment: const Alignment(0, -.5),
                  child: AnimatedContainer(
                    duration: Motion.of(context, Motion.medium),
                    curve: Motion.standard,
                    padding: boosting
                        ? const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          )
                        : const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 10,
                          ),
                    decoration: BoxDecoration(
                      color: _isle
                          ? Theme.of(context).colorScheme.surfaceContainer
                          : Colors.black.withValues(alpha: boosting ? .6 : .72),
                      borderRadius: BorderRadius.circular(boosting ? 10 : 12),
                    ),
                    child: Text(
                      text,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: boosting ? 13 : 14,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ),
      );
    },
  );

  Widget _isleSaveWarning(String warning, double room) {
    final colors = Theme.of(context).colorScheme;
    final retry = tr('重试保存');
    final labelWidth = _measure(retry, _textButtonStyle(true)).width + 32;
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: math.max(0, math.min(room, math.max(64, room / 2))),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
        child: LayoutBuilder(
          builder: (context, bounds) => Material(
            color: colors.surfaceContainer,
            borderRadius: BorderRadius.circular(IsleTheme.groupRadius),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 8,
                children: [
                  Flexible(
                    child: SingleChildScrollView(
                      primary: false,
                      child: Text(
                        warning,
                        style: TextStyle(color: colors.onSurface, fontSize: 13),
                      ),
                    ),
                  ),
                  if (labelWidth + 148 <= bounds.maxWidth)
                    TextButton(
                      onPressed: _session.saveProgress,
                      child: Text(retry),
                    )
                  else
                    IconButton(
                      tooltip: retry,
                      onPressed: _session.saveProgress,
                      icon: const Icon(Icons.refresh_rounded),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _saveWarning(String warning) => Positioned(
    top: 12,
    left: 12,
    right: 12,
    child: Align(
      alignment: Alignment.topCenter,
      child: Material(
        color: const Color(0xE6322424),
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  warning,
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                ),
              ),
              TextButton(
                onPressed: _session.saveProgress,
                child: Text(tr('重试保存')),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

double? bufferedTrackEnd(PlayerState state, {double? displayedPosition}) {
  final duration = state.duration.inMilliseconds.toDouble();
  if (duration <= 0) return null;
  final position = state.position.inMilliseconds.toDouble().clamp(
    0.0,
    duration,
  );
  final end = state.buffer.inMilliseconds.toDouble().clamp(0.0, duration);
  final displayed = displayedPosition ?? position;
  return displayed >= position && end > displayed ? end : null;
}

/// 拖动进度条调节进度时的刻度触感，与滑动快进的触感相互独立。
class SeekDragHaptic {
  SeekDragHaptic({required this.enabled});

  final bool enabled;
  int? _lastTick;

  void reset() => _lastTick = null;

  void update(double value, double max) {
    if (!enabled || max <= 0) return;
    final step = (max / 60).clamp(1.0, double.infinity);
    final tick = (value / step).floor();
    if (_lastTick != null && tick == _lastTick) return;
    _lastTick = tick;
    unawaited(HapticFeedback.selectionClick());
  }
}

class PlaybackProgressBuilder extends StatefulWidget {
  const PlaybackProgressBuilder({
    super.key,
    required this.player,
    required this.builder,
    this.active = true,
    this.listenBuffer = true,
    this.minInterval = Duration.zero,
  });
  final Player player;
  final WidgetBuilder builder;
  final bool active;
  final bool listenBuffer;
  final Duration minInterval;

  @override
  State<PlaybackProgressBuilder> createState() =>
      _PlaybackProgressBuilderState();
}

class _PlaybackProgressBuilderState extends State<PlaybackProgressBuilder> {
  final List<StreamSubscription<Duration>> _subscriptions = [];
  final Stopwatch _throttle = Stopwatch();

  @override
  void initState() {
    super.initState();
    _listen();
  }

  @override
  void didUpdateWidget(PlaybackProgressBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.player, widget.player) ||
        oldWidget.active != widget.active ||
        oldWidget.listenBuffer != widget.listenBuffer) {
      _listen();
    } else if (oldWidget.minInterval != widget.minInterval) {
      _throttle
        ..stop()
        ..reset();
    }
  }

  @override
  void dispose() {
    _cancel();
    super.dispose();
  }

  void _listen() {
    _cancel();
    if (!widget.active) return;
    final stream = widget.player.stream;
    final streams = [stream.position, if (widget.listenBuffer) stream.buffer];
    for (final changes in streams) {
      _subscriptions.add(changes.listen(_onProgress));
    }
  }

  void _onProgress(Duration _) {
    if (!mounted) return;
    final interval = widget.minInterval;
    if (interval > Duration.zero) {
      if (_throttle.isRunning && _throttle.elapsed < interval) return;
      _throttle
        ..reset()
        ..start();
    }
    setState(() {});
  }

  void _cancel() {
    _throttle
      ..stop()
      ..reset();
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}

class PlaybackLoading extends StatelessWidget {
  const PlaybackLoading({super.key, required this.session});
  final PlaybackSession session;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (OperationSkin.isIsle(theme)) {
      final colors = theme.colorScheme;
      return ColoredBox(
        color: Colors.transparent,
        child: Center(
          child: SingleChildScrollView(
            primary: false,
            padding: const EdgeInsets.all(12),
            child: Material(
              color: colors.surfaceContainer,
              borderRadius: BorderRadius.circular(IsleTheme.groupRadius),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 12,
                  children: [
                    const SizedBox.square(
                      dimension: 22,
                      child: CircularProgressIndicator(strokeWidth: 2.5),
                    ),
                    Flexible(
                      child: Text(
                        session.loadingMessage,
                        style: theme.textTheme.bodyMedium,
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
    return ColoredBox(
      color: Colors.black.withValues(alpha: .78),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 16),
            Text(
              session.loadingMessage,
              style: const TextStyle(color: Colors.white, fontSize: 14),
            ),
          ],
        ),
      ),
    );
  }
}

class PlaybackFailure extends StatelessWidget {
  const PlaybackFailure({
    super.key,
    required this.session,
    required this.error,
    this.retryFocus,
  });
  final PlaybackSession session;
  final String error;
  final FocusNode? retryFocus;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    final store = session.store;
    final source = SourceSite.byId(session.detail.drama.source);
    bool loginAllowed() =>
        session.usable &&
        session.loginRequired &&
        session.detail.drama.source == source.id &&
        SourceSite.byId(source.id).account &&
        store.profile.admin &&
        store.allowsSource(source.id);
    final canLogin = loginAllowed();
    return ColoredBox(
      color: isle ? Colors.transparent : Colors.black.withValues(alpha: .9),
      child: Center(
        child: SingleChildScrollView(
          primary: false,
          padding: EdgeInsets.all(isle ? 12 : 24),
          child: Container(
            constraints: BoxConstraints(maxWidth: isle ? 580 : double.infinity),
            padding: EdgeInsets.all(isle ? 16 : 0),
            decoration: BoxDecoration(
              color: isle ? colors.surfaceContainer : null,
              borderRadius: BorderRadius.circular(IsleTheme.groupRadius),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.play_disabled_rounded,
                  size: isle ? 36 : 48,
                  color: colors.primary,
                ),
                SizedBox(height: isle ? 8 : 16),
                Text(
                  tr('暂时无法播放'),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: isle ? colors.onSurface : Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: Text(
                    session.loginRequired && !canLogin
                        ? tr('当前站源暂时无法播放')
                        : error,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: isle
                          ? colors.onSurfaceVariant
                          : Colors.white.withValues(alpha: .78),
                      fontSize: 14,
                      height: 1.5,
                    ),
                  ),
                ),
                SizedBox(height: isle ? 12 : 20),
                Wrap(
                  spacing: isle ? 8 : 12,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    if (canLogin)
                      FilledButton(
                        focusNode: retryFocus,
                        onPressed: () async {
                          if (!loginAllowed()) return;
                          final epoch = store.profileEpoch;
                          final drama = session.detail.drama.id;
                          final episode = session.index;
                          final loggedIn = source.id == 'sorani'
                              ? (await showSoraniLogin(context))?.loggedIn ==
                                    true
                              : await CustomActionSheet.show(
                                      context,
                                      source: source.id,
                                      title: '${source.name} · ${tr('登录')}',
                                      account: true,
                                      finishOnLogin: true,
                                    ) ==
                                    true;
                          if (loggedIn &&
                              context.mounted &&
                              epoch == store.profileEpoch &&
                              loginAllowed() &&
                              session.detail.drama.id == drama &&
                              session.index == episode) {
                            await session.retry();
                          }
                        },
                        child: Text(tr('去登录')),
                      )
                    else
                      FilledButton(
                        focusNode: retryFocus,
                        onPressed: session.retry,
                        child: Text(
                          session.localFailure ? tr('重试本地播放') : tr('重试'),
                        ),
                      ),
                    if (!canLogin)
                      TextButton(
                        onPressed: () => openPlayerSearch(
                          context,
                          session,
                          alternateSource: true,
                        ),
                        child: Text(tr('换其它源')),
                      ),
                    if (!session.loginRequired && session.currentPosition > 0)
                      TextButton(
                        onPressed: session.retryFromStart,
                        child: Text(tr('从头播放')),
                      ),
                    if (session.localFailure)
                      TextButton(
                        onPressed: session.switchOnline,
                        child: Text(tr('改为在线播放')),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _HoverScale extends StatefulWidget {
  const _HoverScale({required this.enabled, required this.child});
  final bool enabled;
  final Widget child;

  @override
  State<_HoverScale> createState() => _HoverScaleState();
}

class _HoverScaleState extends State<_HoverScale> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: widget.enabled ? (_) => setState(() => _hovered = true) : null,
    onExit: (_) => setState(() => _hovered = false),
    child: AnimatedScale(
      scale: _hovered && widget.enabled ? 1.15 : 1,
      duration: Motion.of(context, const Duration(milliseconds: 120)),
      child: widget.child,
    ),
  );
}

class _PopupEnter extends StatelessWidget {
  const _PopupEnter({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final duration = Motion.of(context, Motion.short);
    if (duration == Duration.zero) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: duration,
      curve: Motion.enter,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.scale(
          scale: .9 + .1 * t,
          alignment: Alignment.bottomCenter,
          child: child,
        ),
      ),
      child: child,
    );
  }
}
