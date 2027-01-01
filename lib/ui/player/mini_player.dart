import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import '../../app_language.dart';
import '../../picture_in_picture.dart';
import '../../desktop_player_bindings.dart';
import '../../playback_session.dart';
import '../../playback_visibility.dart';
import '../theme/isle_theme.dart';
import '../theme/motion.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../widgets/contained_slider.dart';
import '../widgets/focus_ring.dart';
import '../widgets/motion/motion_widgets.dart';
import 'playback_handle.dart';
import 'playback_sheets.dart' show playerTheme;
import 'player_surface.dart';
import 'player_video.dart';
import 'player_input.dart';
import 'window_opacity.dart';

bool playerVisible(AppLifecycleState? state) =>
    PlaybackVisibility.instance.isVisible(state) ||
    PictureInPicture.instance.active;

Widget _video(PlaybackHandle handle) => PlayerVideo(
  key: ValueKey(handle.session.player),
  handle: handle,
  player: handle.session.player,
  mini: true,
);

const _spinner = IgnorePointer(
  child: Center(
    child: SizedBox.square(
      dimension: 28,
      child: CircularProgressIndicator(strokeWidth: 3),
    ),
  ),
);

class PictureInPictureView extends StatelessWidget {
  const PictureInPictureView({super.key, required this.handle});
  final PlaybackHandle handle;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: handle.session,
    builder: (context, _) {
      final session = handle.session;
      return ColoredBox(
        color: Colors.black,
        child: Stack(
          fit: StackFit.expand,
          children: [
            _video(handle),
            if (session.loading || session.ready && session.stalled) _spinner,
          ],
        ),
      );
    },
  );
}

class MiniControlLayout {
  MiniControlLayout(Size size, {required bool adaptive, required bool open}) {
    final width = math.max(0.0, size.width - 12);
    final height = math.max(0.0, size.height - 12);
    singleRow = height < 132 && width >= 168;
    vertical = width < 132 && height >= 156;
    final rows = singleRow ? 1 : (vertical ? 4 : 2);
    final maxButton = adaptive ? 44.0 : (height < 128 ? 32.0 : 36.0);
    windowButton = math.min(
      maxButton,
      math.min(width / (singleRow ? 6 : 3), math.max(0.0, height - 20) / rows),
    );
    button = vertical
        ? math.min(44.0, (height - 20 - windowButton) / 3)
        : windowButton;
    final transportHeight = (vertical ? 3 : 1) * button;
    final used = windowButton + (singleRow ? 0 : transportHeight);
    track = (height - used).clamp(0.0, adaptive ? 44.0 : 20.0);
    horizontal = width >= 144;
    final room = height - windowButton;
    final minimum = horizontal ? 28.0 : 96.0;
    showProgress = !open || room >= minimum + track;
    final available = room - (showProgress ? track : 0);
    showTransport =
        !open || singleRow || available >= minimum + transportHeight;
    final panelHeight = math.min(
      horizontal ? 40.0 : 156.0,
      math.max(
        0.0,
        available - (showTransport && !singleRow ? transportHeight : 0),
      ),
    );
    final panelWidth = math.min(width, horizontal ? 228.0 : 3 * windowButton);
    panel = Rect.fromLTWH(
      size.width - 6 - panelWidth,
      6 + windowButton,
      panelWidth,
      panelHeight,
    );
  }

  late final bool singleRow, vertical, horizontal, showProgress, showTransport;
  late final double button, windowButton, track;
  late final Rect panel;
}

class MiniWindowView extends StatefulWidget {
  const MiniWindowView({
    super.key,
    required this.handle,
    required this.onRestore,
    required this.onClose,
  });
  final PlaybackHandle handle;
  final VoidCallback onRestore;
  final VoidCallback onClose;

  @override
  State<MiniWindowView> createState() => _MiniWindowViewState();
}

class _MiniWindowViewState extends State<MiniWindowView> {
  late final _inputs = PlayerInputController(
    session: () => _session,
    scope: PlayerInputScope.mini,
  );
  Timer? _hideTimer;
  Timer? _opacityTimer;
  bool _controlsShown = false;
  bool _opacityOpen = false;
  bool _draggingOpacity = false;
  bool _overOpacity = false;
  final _opacityClick = Stopwatch();
  double? _seekValue;
  SeekDragHaptic? _seekHaptic;

  PlaybackSession get _session => widget.handle.session;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_key);
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _opacityTimer?.cancel();
    _opacityClick.stop();
    HardwareKeyboard.instance.removeHandler(_key);
    super.dispose();
  }

  void _pointerActivity(PointerEvent event) {
    if (event.delta != Offset.zero) _showControls();
  }

  void _showControls() {
    if (!_controlsShown) setState(() => _controlsShown = true);
    _hideTimer?.cancel();
    if (!_draggingOpacity && !_overOpacity) {
      _hideTimer = Timer(const Duration(seconds: 2), _hideControls);
    }
  }

  void _hideControls() {
    _hideTimer?.cancel();
    if (_draggingOpacity || _overOpacity) return;
    if (_controlsShown || _opacityOpen) {
      setState(() {
        _controlsShown = false;
        _opacityOpen = false;
      });
    }
  }

  void _enterOpacity(PointerEnterEvent event) {
    if (_seekValue != null || event.buttons != 0 && !_draggingOpacity) return;
    _opacityTimer?.cancel();
    _overOpacity = true;
    if (!_opacityOpen) setState(() => _opacityOpen = true);
    _showControls();
  }

  void _leaveOpacity(PointerExitEvent event) {
    _overOpacity = false;
    _closeOpacityLater();
    _showControls();
  }

  void _closeOpacityLater() {
    _opacityTimer?.cancel();
    if (!_opacityOpen || _draggingOpacity || _overOpacity) return;
    _opacityTimer = Timer(const Duration(milliseconds: 200), () {
      if (mounted && !_draggingOpacity && !_overOpacity) {
        setState(() => _opacityOpen = false);
      }
    });
  }

  void _openOpacity() {
    _opacityTimer?.cancel();
    if (_opacityClick.isRunning && _opacityClick.elapsed <= kDoubleTapTimeout) {
      _opacityClick.stop();
      resetWindowOpacity();
    } else {
      _opacityClick
        ..reset()
        ..start();
    }
    if (!_opacityOpen) setState(() => _opacityOpen = true);
    _showControls();
  }

  bool _key(KeyEvent event) {
    if (!mounted ||
        PlayerKeyClaim.isClaimed(event) ||
        ModalRoute.of(context)?.isCurrent == false ||
        focusedTextField() != null) {
      return false;
    }
    final down = event is KeyDownEvent;
    final keyboard = HardwareKeyboard.instance;
    if (event.logicalKey == LogicalKeyboardKey.escape &&
        !keyboard.isAltPressed &&
        !keyboard.isControlPressed &&
        !keyboard.isMetaPressed &&
        !keyboard.isShiftPressed) {
      if (down) widget.onRestore();
      PlayerKeyClaim.claim(event);
      return true;
    }
    if (keyboardControlsFocused(event)) return false;
    final action = _inputs.bindings.resolveKey(event, PlayerInputScope.mini);
    if (action == null || action == PlayerInputAction.fullscreen) return false;
    if (down || action.repeats && event is KeyRepeatEvent) {
      _inputs.invoke(action);
    }
    PlayerKeyClaim.claim(event);
    return true;
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: _pointerActivity,
    onHover: _pointerActivity,
    onExit: (_) => _hideControls(),
    child: ListenableBuilder(
      listenable: _session,
      builder: (context, _) => StreamBuilder<bool>(
        stream: _session.player.stream.playing,
        initialData: _session.player.state.playing,
        builder: (context, snapshot) =>
            _body(context, playing: snapshot.data ?? false),
      ),
    ),
  );

  Widget _body(BuildContext context, {required bool playing}) {
    return PlayerPointerRegion(
      controller: _inputs,
      enabled: true,
      child: _bodyContent(context, playing: playing),
    );
  }

  Widget _bodyContent(BuildContext context, {required bool playing}) {
    final session = _session;
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final visible =
        _controlsShown || _opacityOpen || session.paused || _seekValue != null;
    return Material(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          _video(widget.handle),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _showControls,
            onPanStart: (_) => unawaited(windowManager.startDragging()),
            onDoubleTap: widget.onRestore,
          ),
          if (session.loading || session.ready && session.stalled) _spinner,
          if (session.error != null)
            IgnorePointer(
              child: Center(
                child: Text(
                  tr('暂时无法播放'),
                  style: TextStyle(color: Colors.white, fontSize: 14),
                ),
              ),
            ),
          IgnorePointer(
            ignoring: !visible,
            child: ExcludeFocus(
              excluding: !visible,
              child: AnimatedOpacity(
                opacity: visible ? 1 : 0,
                duration: Motion.of(context, Motion.short),
                child: Theme(
                  data: isle || OperationSkin.isPictorial(theme)
                      ? playerTheme(context)
                      : theme,
                  child: LayoutBuilder(
                    builder: (context, bounds) => _controls(
                      context,
                      playing: playing,
                      visible: visible,
                      size: bounds.biggest,
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (defaultTargetPlatform == TargetPlatform.windows) ..._edges(),
        ],
      ),
    );
  }

  Widget _controls(
    BuildContext context, {
    required bool playing,
    required bool visible,
    required Size size,
  }) {
    final session = _session;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    final adaptive = isle || pictorial;
    final hasOpacity = defaultTargetPlatform == TargetPlatform.windows;
    final compact = size.height < 140 || size.width < 152;
    final short = size.height < 104;
    final width = math.max(0.0, size.width - 12);
    final height = math.max(0.0, size.height - 12);
    final layout = hasOpacity
        ? MiniControlLayout(size, adaptive: adaptive, open: _opacityOpen)
        : null;
    final singleRow = layout?.singleRow ?? (height < 132 && width >= 220);
    final vertical = layout?.vertical ?? (width < 132 && height >= 196);
    final rows = singleRow
        ? 1
        : vertical
        ? 4
        : 2;
    final target = math.min(
      math.min(44.0, width / 2),
      math.max(0.0, height - 20) / rows,
    );
    final button =
        layout?.button ??
        (adaptive
            ? math.min(target, width / (vertical ? 2 : 3))
            : compact
            ? 32.0
            : 38.0);
    final windowButton =
        layout?.windowButton ??
        (adaptive
            ? math.min(target, width / 2)
            : compact
            ? 32.0
            : 36.0);
    final used = singleRow ? target : target + button * (vertical ? 3 : 1);
    final track =
        layout?.track ?? (adaptive ? (height - used).clamp(0.0, 44.0) : 20.0);
    final controlsColor = colors.surfaceContainer.withValues(alpha: .94);
    final showTransport = layout?.showTransport ?? true;
    final showProgress = layout?.showProgress ?? true;
    final topRow = hasOpacity && singleRow;
    final alignBottom = !hasOpacity && adaptive && singleRow;
    final transport = Flex(
      direction: (adaptive || hasOpacity) && vertical
          ? Axis.vertical
          : Axis.horizontal,
      mainAxisSize: MainAxisSize.min,
      children: [
        _icon(
          Icons.skip_previous_rounded,
          tr('上一集'),
          session.hasPrevious ? () => unawaited(session.previous()) : null,
          size: button,
        ),
        _icon(
          playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
          playing ? tr('暂停') : tr('播放'),
          session.ready ? session.togglePlayback : null,
          size: adaptive || hasOpacity
              ? button
              : compact
              ? 36
              : 44,
          iconSize: compact ? 26 : 30,
          animated: true,
          primary: adaptive ? colors : null,
        ),
        _icon(
          Icons.skip_next_rounded,
          tr('下一集'),
          session.hasNext ? () => unawaited(session.next()) : null,
          size: button,
        ),
      ],
    );
    return Stack(
      children: [
        if (adaptive && showProgress)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: track + 6,
            child: IgnorePointer(child: ColoredBox(color: controlsColor)),
          )
        else if (!adaptive)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: compact ? 70 : 100,
            child: const IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.transparent,
                      Color(0x81000000),
                      Color(0xB3000000),
                    ],
                  ),
                ),
              ),
            ),
          ),
        Positioned(
          top: alignBottom ? null : 6,
          bottom: alignBottom ? 6 + track : null,
          right: 6,
          child: Material(
            color: adaptive ? controlsColor : const Color(0x85000000),
            shape: pictorial
                ? const RoundedRectangleBorder(
                    borderRadius: BorderRadius.all(
                      Radius.circular(PictorialTheme.controlRadius),
                    ),
                  )
                : isle
                ? const RoundedRectangleBorder(
                    borderRadius: BorderRadius.all(
                      Radius.circular(IsleTheme.groupRadius),
                    ),
                  )
                : const StadiumBorder(),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (hasOpacity)
                  MouseRegion(
                    onEnter: _enterOpacity,
                    onExit: _leaveOpacity,
                    child: _icon(
                      Icons.opacity_rounded,
                      tr('窗口不透明度'),
                      _openOpacity,
                      size: windowButton,
                      iconSize: 18,
                    ),
                  ),
                _icon(
                  Icons.open_in_full_rounded,
                  tr('还原'),
                  widget.onRestore,
                  size: windowButton,
                  iconSize: 18,
                ),
                _icon(
                  Icons.close_rounded,
                  MaterialLocalizations.of(context).closeButtonTooltip,
                  widget.onClose,
                  size: windowButton,
                  iconSize: 20,
                ),
              ],
            ),
          ),
        ),
        if (showTransport)
          Positioned(
            left: 6,
            right: adaptive || hasOpacity
                ? 6 + (singleRow ? (hasOpacity ? 3 : 2) * windowButton : 0)
                : short
                ? 76
                : 6,
            top: topRow ? 6 : null,
            bottom: topRow ? null : 6 + (showProgress ? track : 0),
            child: adaptive
                ? Align(
                    alignment: Alignment.center,
                    child: Material(
                      color: controlsColor,
                      borderRadius: BorderRadius.circular(
                        pictorial
                            ? PictorialTheme.controlRadius
                            : IsleTheme.groupRadius,
                      ),
                      child: transport,
                    ),
                  )
                : FittedBox(fit: BoxFit.scaleDown, child: transport),
          ),
        if (_opacityOpen && layout != null)
          Positioned.fromRect(
            rect: layout.panel,
            child: MouseRegion(
              onEnter: _enterOpacity,
              onExit: _leaveOpacity,
              child: Material(
                color: adaptive ? controlsColor : const Color(0xE0141414),
                borderRadius: BorderRadius.circular(
                  pictorial
                      ? PictorialTheme.controlRadius
                      : isle
                      ? IsleTheme.groupRadius
                      : 12,
                ),
                child: WindowOpacitySlider(
                  height: layout.panel.height,
                  horizontal: layout.horizontal,
                  onDragging: (dragging) {
                    _draggingOpacity = dragging;
                    _closeOpacityLater();
                    _showControls();
                  },
                ),
              ),
            ),
          ),
        if (showProgress)
          Positioned(
            left: 6,
            right: 6,
            bottom: 6,
            height: track,
            child: KeyboardControls(
              handles: (_) => isle,
              child: PlaybackProgressBuilder(
                player: session.player,
                active: visible,
                builder: (context) => _progress(context),
              ),
            ),
          ),
      ],
    );
  }

  Widget _progress(BuildContext context) {
    final session = _session;
    final state = session.player.state;
    final duration = state.duration.inMilliseconds;
    final max = duration > 0 ? duration.toDouble() : 1.0;
    final enabled = session.ready && duration > 0;
    final position = (_seekValue ?? state.position.inMilliseconds.toDouble())
        .clamp(0.0, max);
    final colors = Theme.of(context).colorScheme;
    final isle = OperationSkin.isIsle(Theme.of(context));
    return SliderTheme(
      data: SliderTheme.of(context).copyWith(
        trackHeight: 3,
        activeTrackColor: colors.primary,
        thumbColor: colors.primary,
        inactiveTrackColor: Colors.white.withValues(alpha: .25),
        secondaryActiveTrackColor: Colors.white.withValues(alpha: .6),
        trackShape: const RoundedRectSliderTrackShape(),
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 10),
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
          onChangeStart: enabled
              ? (value) => setState(() => _seekValue = value)
              : null,
          onChanged: enabled
              ? (value) {
                  _seekHaptic ??= SeekDragHaptic(
                    enabled: session.store.playbackPreferences.seekDragHaptic,
                  );
                  setState(() => _seekValue = value);
                  _seekHaptic?.update(value, max);
                }
              : null,
          onChangeEnd: (value) {
            _seekHaptic = null;
            setState(() => _seekValue = null);
            _showControls();
            if (enabled) {
              unawaited(session.seekTo(Duration(milliseconds: value.round())));
            }
          },
        ),
      ),
    );
  }

  Widget _icon(
    IconData icon,
    String label,
    VoidCallback? onPressed, {
    double size = 36,
    double iconSize = 22,
    bool animated = false,
    ColorScheme? primary,
  }) => IconButton(
    onPressed: onPressed == null
        ? null
        : () {
            _showControls();
            onPressed();
          },
    icon: animated
        ? ToggleIconSwitcher(child: Icon(icon, key: ValueKey(icon)))
        : Icon(icon),
    iconSize: iconSize,
    tooltip: label,
    color: primary?.onPrimaryFixed ?? Colors.white,
    disabledColor: Colors.white.withValues(alpha: .36),
    style: IconButton.styleFrom(
      minimumSize: Size.zero,
      backgroundColor: primary?.primaryFixed,
      shape: primary != null && OperationSkin.isIsle(Theme.of(context))
          ? const CircleBorder()
          : null,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      fixedSize: Size.square(size),
      padding: EdgeInsets.zero,
    ),
  );

  List<Widget> _edges() {
    const thickness = 6.0;
    const corner = 12.0;
    Widget edge(
      ResizeEdge edge,
      MouseCursor cursor, {
      double? left,
      double? top,
      double? right,
      double? bottom,
      double? width,
      double? height,
    }) => Positioned(
      left: left,
      top: top,
      right: right,
      bottom: bottom,
      width: width,
      height: height,
      child: MouseRegion(
        cursor: cursor,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanStart: (_) => unawaited(windowManager.startResizing(edge)),
        ),
      ),
    );
    return [
      edge(
        ResizeEdge.top,
        SystemMouseCursors.resizeUpDown,
        left: corner,
        right: corner,
        top: 0,
        height: thickness,
      ),
      edge(
        ResizeEdge.bottom,
        SystemMouseCursors.resizeUpDown,
        left: corner,
        right: corner,
        bottom: 0,
        height: thickness,
      ),
      edge(
        ResizeEdge.left,
        SystemMouseCursors.resizeLeftRight,
        left: 0,
        top: corner,
        bottom: corner,
        width: thickness,
      ),
      edge(
        ResizeEdge.right,
        SystemMouseCursors.resizeLeftRight,
        right: 0,
        top: corner,
        bottom: corner,
        width: thickness,
      ),
      edge(
        ResizeEdge.topLeft,
        SystemMouseCursors.resizeUpLeftDownRight,
        left: 0,
        top: 0,
        width: corner,
        height: corner,
      ),
      edge(
        ResizeEdge.bottomRight,
        SystemMouseCursors.resizeUpLeftDownRight,
        right: 0,
        bottom: 0,
        width: corner,
        height: corner,
      ),
      edge(
        ResizeEdge.topRight,
        SystemMouseCursors.resizeUpRightDownLeft,
        right: 0,
        top: 0,
        width: corner,
        height: corner,
      ),
      edge(
        ResizeEdge.bottomLeft,
        SystemMouseCursors.resizeUpRightDownLeft,
        left: 0,
        bottom: 0,
        width: corner,
        height: corner,
      ),
    ];
  }
}
