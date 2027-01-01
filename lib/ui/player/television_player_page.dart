import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import '../../app_language.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';
import '../app_scope.dart';
import '../theme/app_theme.dart';
import '../theme/isle_theme.dart';
import '../theme/motion.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../widgets/isle_controls.dart';
import '../widgets/motion/motion_widgets.dart';
import 'danmaku_overlay.dart';
import 'fade_presence.dart';
import 'playback_handle.dart';
import 'pictorial_playback.dart';
import 'playback_sheets.dart';
import 'player_status.dart';
import 'player_surface.dart';
import 'player_video.dart';
import 'video_zoom_slider.dart';

enum _Menu { speed, quality, fit }

ThemeData _televisionTheme(BuildContext context) {
  final theme = Theme.of(context);
  final operation = OperationSkin.of(theme);
  if (theme.brightness == Brightness.dark && operation.television) {
    return theme;
  }
  return AppTheme.build(
    operation.seed ?? theme.colorScheme.primary,
    Brightness.dark,
    television: true,
    skin: operation.skin,
    pureBlack: operation.pureBlack,
  );
}

final _arrows = {
  LogicalKeyboardKey.arrowUp,
  LogicalKeyboardKey.arrowDown,
  LogicalKeyboardKey.arrowLeft,
  LogicalKeyboardKey.arrowRight,
};

final _confirms = {
  LogicalKeyboardKey.enter,
  LogicalKeyboardKey.numpadEnter,
  LogicalKeyboardKey.select,
  LogicalKeyboardKey.gameButtonA,
};

class TelevisionPlayerPage extends StatefulWidget {
  const TelevisionPlayerPage({super.key, required this.handle});
  final PlaybackHandle handle;

  @override
  State<TelevisionPlayerPage> createState() => _TelevisionPlayerPageState();
}

class _TelevisionPlayerPageState extends State<TelevisionPlayerPage>
    with WidgetsBindingObserver {
  final _surface = FocusNode(debugLabel: 'tv-player');
  final _bar = FocusNode(debugLabel: 'tv-player-bar');
  final _previous = FocusNode();
  final _play = FocusNode();
  final _next = FocusNode();
  final _danmaku = FocusNode();
  final _speed = FocusNode();
  final _quality = FocusNode();
  final _fit = FocusNode();
  final _more = FocusNode();
  final _retry = FocusNode();
  late final _row = [
    _previous,
    _play,
    _next,
    _danmaku,
    for (final menu in _Menu.values) _button(menu),
    _more,
  ];
  final _options = <Object, FocusNode>{};
  final _links = {for (final menu in _Menu.values) menu: LayerLink()};
  late ThemeData _dark;
  StreamSubscription<bool>? _playing;
  Player? _bound;
  Timer? _hideTimer;
  Timer? _seekCommit;
  Timer? _seekDisplay;
  bool _visible = true;
  bool _failed = false;
  bool _showingMore = false;
  _Menu? _menu;
  Duration? _seekTarget;
  Duration _seekFrom = Duration.zero;
  int _seekOffset = 0;
  bool _seekShown = false;

  PlaybackSession get _session => widget.handle.session;
  bool get _isle => OperationSkin.isIsle(_dark);
  bool get _pictorial => OperationSkin.isPictorial(_dark);
  bool get _canOperate =>
      _session.usable &&
      _session.store.allowsSource(_session.detail.drama.source);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _session.addListener(_changed);
    _changed();
    _scheduleHide();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_failed && _visible) _play.requestFocus();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _dark = _televisionTheme(context);
    _revealCurrentFocus();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _session.removeListener(_changed);
    unawaited(_playing?.cancel());
    _hideTimer?.cancel();
    _seekCommit?.cancel();
    _seekDisplay?.cancel();
    for (final node in [_surface, _bar, ..._row, _retry, ..._options.values]) {
      node.dispose();
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _session.setForeground(state == AppLifecycleState.resumed);
  }

  void _changed() {
    final player = _session.player;
    if (!identical(player, _bound)) {
      _bound = player;
      unawaited(_playing?.cancel());
      _playing = player.stream.playing.listen((playing) {
        if (!mounted) return;
        if (playing) {
          _scheduleHide();
        } else if (_session.paused || !_session.hasNext) {
          _reveal();
        }
        setState(() {});
      });
    }
    final failed = _session.error != null;
    if (failed == _failed) {
      if (!failed && _visible && !_showingMore) _checkFocus();
      return;
    }
    _failed = failed;
    _closeMenu(refocus: false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || failed != _failed || _showingMore) return;
      if (failed) {
        _retry.requestFocus();
      } else {
        _reveal(force: true);
      }
    });
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    if (_showingMore || _menu != null || _failed || !_visible) return;
    _hideTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted ||
          !_visible ||
          _showingMore ||
          _menu != null ||
          !_session.player.state.playing ||
          _session.error != null) {
        return;
      }
      _hide();
    });
  }

  void _hide() {
    _hideTimer?.cancel();
    _surface.requestFocus();
    setState(() => _visible = false);
  }

  void _reveal({bool force = false}) {
    if (_visible && !force) return _scheduleHide();
    setState(() => _visible = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _visible && !_failed && !_showingMore && _menu == null) {
        _play.requestFocus();
      }
    });
    _scheduleHide();
  }

  void _back() {
    if (_menu != null) {
      _closeMenu();
    } else if (_visible) {
      _hide();
    }
  }

  void _tapSurface() {
    if (_menu != null) {
      _closeMenu();
    } else if (_visible) {
      _hide();
    } else {
      _reveal();
    }
  }

  void _doubleTapSurface() {
    if (!_canOperate) return;
    if (_menu != null) _closeMenu();
    _session.togglePlayback();
  }

  Duration? _seekFraction(double dx, double width) {
    final duration = _session.player.state.duration;
    if (!_canOperate ||
        !_session.ready ||
        duration <= Duration.zero ||
        width <= 0) {
      return null;
    }
    final fraction = (dx / width).clamp(0.0, 1.0);
    return Duration(milliseconds: (duration.inMilliseconds * fraction).round());
  }

  void _previewSeekAt(double dx, double width) {
    final target = _seekFraction(dx, width);
    if (target == null) return;
    _seekDisplay?.cancel();
    _seekCommit?.cancel();
    _scheduleHide();
    setState(() {
      _seekTarget = target;
      _seekShown = true;
    });
  }

  void _commitPointerSeek([Duration? target]) {
    final resolved = target ?? _seekTarget;
    if (resolved == null || !_canOperate) return;
    _seekDisplay?.cancel();
    _seekCommit?.cancel();
    _scheduleHide();
    setState(() {
      _seekTarget = resolved;
      _seekShown = false;
    });
    unawaited(_session.seekTo(resolved));
    _seekDisplay = Timer(const Duration(milliseconds: 250), () {
      if (mounted) setState(() => _seekTarget = null);
    });
  }

  void _step(int seconds) {
    final state = _session.player.state;
    final duration = state.duration;
    if (!_session.ready || duration <= Duration.zero) return;
    if (!(_seekCommit?.isActive ?? false)) {
      _seekFrom = _seekTarget ?? state.position;
      _seekOffset = 0;
    }
    _seekOffset += seconds;
    final target = _seekFrom.inMilliseconds + _seekOffset * 1000;
    _seekDisplay?.cancel();
    _seekCommit?.cancel();
    _seekCommit = Timer(const Duration(milliseconds: 500), _commitSeek);
    setState(() {
      _seekTarget = Duration(
        milliseconds: target.clamp(0, duration.inMilliseconds),
      );
      _seekShown = true;
    });
    if (_visible) _scheduleHide();
  }

  void _commitSeek() {
    final target = _seekTarget;
    if (target == null || !_canOperate) return;
    unawaited(_session.seekTo(target));
    _seekDisplay = Timer(const Duration(milliseconds: 1500), () {
      if (!mounted) return;
      setState(() {
        _seekShown = false;
        _seekTarget = null;
      });
    });
  }

  void _episode(int direction) {
    if (direction < 0) {
      unawaited(_session.previous());
    } else {
      unawaited(_session.next());
    }
    _reveal();
  }

  Future<void> _change(Future<void> Function() change) async {
    try {
      await change();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(tr('播放偏好未能保存，请重试'))));
    }
  }

  Future<void> _openMore() async {
    if (_showingMore || !_canOperate) return;
    _showingMore = true;
    _hideTimer?.cancel();
    try {
      final action = await _dialog<String>(_moreDialog);
      if (!mounted || !_canOperate || _failed) return;
      await _runMore(action);
    } finally {
      if (mounted) {
        _showingMore = false;
        if (_failed) {
          _retry.requestFocus();
        } else if (_visible) {
          _restoreButton(_more);
          _scheduleHide();
        }
      }
    }
  }

  Future<T?> _dialog<T>(WidgetBuilder builder) => showDialog<T>(
    context: context,
    requestFocus: true,
    animationStyle: Motion.reduced(context) ? AnimationStyle.noAnimation : null,
    builder: (context) {
      final theme = _televisionTheme(context);
      final data = OperationSkin.isIsle(theme)
          ? theme.copyWith(
              dialogTheme: theme.dialogTheme.copyWith(
                backgroundColor: theme.colorScheme.surfaceContainer,
                titleTextStyle: theme.textTheme.titleLarge,
                shape: const RoundedRectangleBorder(
                  borderRadius: BorderRadius.all(
                    Radius.circular(IsleTheme.groupRadius),
                  ),
                ),
              ),
            )
          : theme;
      return Theme(
        data: data,
        child: ListenableBuilder(
          listenable: Listenable.merge([_session, _session.store]),
          builder: (context, _) => _canOperate
              ? builder(context)
              : AlertDialog(title: Text(tr('当前用户无权访问'))),
        ),
      );
    },
  );

  Widget _moreDialog(BuildContext context) {
    final session = _session;
    final options = <(String, String, bool)>[
      if (!session.audio && session.tracks.subtitle.isNotEmpty)
        (
          'subtitle',
          tr('字幕 · {0}', [currentTrackLabel(session, subtitle: true)]),
          true,
        ),
      if (session.tracks.audio.isNotEmpty)
        (
          'audio',
          tr('音轨 · {0}', [currentTrackLabel(session, subtitle: false)]),
          true,
        ),
      if (!session.audio) ...[
        if (VideoEnhancement.supported)
          (
            'enhancement',
            tr('画质增强 · 当前：{0}', [session.activeEnhancement.label]),
            true,
          ),
        ('shot', tr('截图'), session.ready),
        ('long', tr('长截图'), session.ready),
      ],
      ('a', tr('设为 A 点 · {0}', [_abLabel(session.abA)]), session.ready),
      ('b', tr('设为 B 点 · {0}', [_abLabel(session.abB)]), session.ready),
      ('ab', session.abLoop ? tr('关闭 A-B 循环') : tr('开启 A-B 循环'), true),
    ];
    final first = options.indexWhere((item) => item.$3);
    return SimpleDialog(
      title: Text(tr('更多功能')),
      contentPadding: const EdgeInsets.all(16),
      children: [
        if (!session.audio) VideoZoomSlider(zoom: session.videoZoom),
        for (final (index, (id, label, enabled)) in options.indexed)
          _dialogChoice(
            context,
            id,
            label,
            autofocus: index == first,
            onPressed: !enabled
                ? null
                : () {
                    if (!_canOperate || _failed) return;
                    switch (id) {
                      case 'a':
                        session.setAbA();
                      case 'b':
                        session.setAbB();
                      default:
                        Navigator.pop(context, id);
                    }
                  },
          ),
      ],
    );
  }

  Widget _dialogChoice(
    BuildContext context,
    Object id,
    String label, {
    required bool autofocus,
    required VoidCallback? onPressed,
    bool? selected,
  }) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      key: ValueKey(id),
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Semantics(
        selected: selected,
        child: TextButton(
          autofocus: autofocus,
          onPressed: onPressed,
          style: TextButton.styleFrom(
            minimumSize: IsleTheme.televisionTarget,
            alignment: Alignment.centerLeft,
            foregroundColor: selected == true
                ? colors.primary
                : colors.onSurface,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          ),
          child: Text(selected == true ? '✓ $label' : label),
        ),
      ),
    );
  }

  Future<void> _runMore(String? action) async {
    final session = _session;
    switch (action) {
      case 'subtitle' when !session.audio && session.tracks.subtitle.isNotEmpty:
        await _openTrackDialog(subtitle: true);
      case 'audio' when session.tracks.audio.isNotEmpty:
        await _openTrackDialog(subtitle: false);
      case 'enhancement' when !session.audio && VideoEnhancement.supported:
        final selected = await _dialog<VideoEnhancement>(
          (context) => SimpleDialog(
            title: Text(tr('画质增强')),
            contentPadding: const EdgeInsets.all(16),
            children: [
              for (final mode in session.enhancementOptions)
                _dialogChoice(
                  context,
                  mode,
                  mode.label,
                  autofocus: mode == session.videoEnhancement,
                  selected: mode == session.videoEnhancement,
                  onPressed: session.audio
                      ? null
                      : () => Navigator.pop(context, mode),
                ),
            ],
          ),
        );
        if (selected != null &&
            mounted &&
            _canOperate &&
            !session.audio &&
            session.enhancementOptions.contains(selected)) {
          unawaited(_change(() => session.setVideoEnhancement(selected)));
        }
      case 'shot' || 'long' when !session.audio && session.ready:
        unawaited(_saveShot(long: action == 'long'));
      case 'ab':
        unawaited(_change(() => session.setAbLoop(!session.abLoop)));
    }
  }

  Future<void> _openTrackDialog({required bool subtitle}) => _dialog<void>(
    (context) => Dialog(
      child: SizedBox(
        width: 420,
        height: 380,
        child: TrackPickerSheet(session: _session, subtitle: subtitle),
      ),
    ),
  );

  Future<void> _saveShot({required bool long}) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      if (long) {
        final paths = await _session.saveLongScreenshot();
        if (!mounted || !messenger.mounted || !_canOperate) return;
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              paths.isEmpty
                  ? tr('长截图失败，请稍后重试')
                  : tr('长截图已保存 {0} 张', [paths.length]),
            ),
          ),
        );
      } else {
        final path = await _session.saveScreenshot();
        if (!mounted || !messenger.mounted || !_canOperate) return;
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              path == null ? tr('截图失败，请稍后重试') : tr('截图已保存：{0}', [path]),
            ),
          ),
        );
      }
    } catch (_) {
      if (!mounted || !messenger.mounted || !_canOperate) return;
      messenger.showSnackBar(SnackBar(content: Text(tr('截图失败，请稍后重试'))));
    }
  }

  String _abLabel(Duration? point) =>
      point == null ? tr('未设置') : formatClock(point);

  bool _shown(FocusNode node) {
    if (node == _danmaku) return _session.danmakuSupported;
    if (node == _quality) return _session.qualities.isNotEmpty;
    if (node == _fit) return !_session.audio;
    return true;
  }

  bool _enabled(FocusNode node) {
    if (!_shown(node) || !_canOperate || _failed) return false;
    if (node == _previous) return _session.hasPrevious;
    if (node == _next) return _session.hasNext;
    if (node == _speed) return _session.ready;
    if (node == _quality) return _session.ready && !_session.local;
    return true;
  }

  FocusNode? _adjacent(FocusNode from, int direction) {
    for (
      var index = _row.indexOf(from) + direction;
      index >= 0 && index < _row.length;
      index += direction
    ) {
      if (_enabled(_row[index])) return _row[index];
    }
    return null;
  }

  void _restoreButton(FocusNode from) {
    if (!_visible || _failed || _showingMore || !_canOperate) return;
    final target = _enabled(from)
        ? from
        : _adjacent(from, 1) ?? _adjacent(from, -1) ?? _play;
    target.requestFocus();
  }

  void _checkFocus() {
    final active = FocusManager.instance.primaryFocus;
    if (_menu case final menu?) {
      if (!_enabled(_button(menu))) {
        _closeMenu();
      } else if (_options.containsValue(active) &&
          !_values(menu).any((value) => _options[value] == active)) {
        _focusSelection(menu);
      }
    } else if (active != null && _row.contains(active) && !_enabled(active)) {
      _restoreButton(active);
    }
  }

  void _revealCurrentFocus() {
    final node = FocusManager.instance.primaryFocus;
    if (node != null && (_row.contains(node) || _options.containsValue(node))) {
      _revealFocus(node);
    }
  }

  void _revealFocus(FocusNode node) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !node.hasPrimaryFocus) return;
      void reveal(FocusNode focus, Axis axis) {
        final target = focus.context;
        final box = target?.findRenderObject();
        if (target == null || box == null || !box.attached) return;
        unawaited(
          Scrollable.maybeOf(target, axis: axis)?.position.ensureVisible(
            box,
            alignment: .5,
            duration: Motion.of(context, Motion.short),
          ),
        );
      }

      if (_menu case final menu?) {
        reveal(_button(menu), Axis.horizontal);
        reveal(node, Axis.vertical);
      } else {
        reveal(node, Axis.horizontal);
      }
    });
  }

  List<Object> _values(_Menu menu) => switch (menu) {
    _Menu.speed => playbackSpeedOptions(_session.speed).reversed.toList(),
    _Menu.quality => {..._session.qualities, 0}.toList(),
    _Menu.fit => VideoFit.values,
  };

  Object _selected(_Menu menu) => switch (menu) {
    _Menu.speed => _session.speed,
    _Menu.quality => _session.effectiveQuality,
    _Menu.fit => _session.videoFit,
  };

  FocusNode _button(_Menu menu) => switch (menu) {
    _Menu.speed => _speed,
    _Menu.quality => _quality,
    _Menu.fit => _fit,
  };

  void _openMenu(_Menu menu) {
    if (!_enabled(_button(menu)) || _menu != null) return;
    _hideTimer?.cancel();
    setState(() => _menu = menu);
    _focusSelection(menu);
  }

  void _focusSelection(_Menu menu) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _menu == menu) {
        final values = _values(menu);
        final selected = _selected(menu);
        _options[values.contains(selected) ? selected : values.first]
            ?.requestFocus();
      }
    });
  }

  void _closeMenu({bool refocus = true}) {
    final menu = _menu;
    if (menu == null) return;
    setState(() => _menu = null);
    if (refocus) _restoreButton(_button(menu));
    _scheduleHide();
  }

  void _pick(_Menu menu, Object value) {
    if (_menu != menu ||
        !_enabled(_button(menu)) ||
        !_values(menu).contains(value)) {
      return;
    }
    _closeMenu();
    unawaited(
      _change(
        () => switch (menu) {
          _Menu.speed => _session.setSpeed(value as double),
          _Menu.quality => _session.setQuality(value as int),
          _Menu.fit => _session.setVideoFit(value as VideoFit),
        },
      ),
    );
  }

  KeyEventResult _key(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent || _session.error != null || !_canOperate) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final down = event is KeyDownEvent;
    if (!down && _confirms.contains(key)) return KeyEventResult.handled;
    switch (key) {
      case LogicalKeyboardKey.mediaPlayPause || LogicalKeyboardKey.space:
        if (down) _session.togglePlayback();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.mediaPlay || LogicalKeyboardKey.mediaPause:
        if (down &&
            _session.player.state.playing !=
                (key == LogicalKeyboardKey.mediaPlay)) {
          _session.togglePlayback();
        }
        return KeyEventResult.handled;
      case LogicalKeyboardKey.mediaTrackNext:
        if (down) _episode(1);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.mediaTrackPrevious:
        if (down) _episode(-1);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.mediaFastForward:
        _step(10);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.mediaRewind:
        _step(-10);
        return KeyEventResult.handled;
    }
    if (_menu case final menu?) return _menuKey(menu, key);
    final horizontal = key == LogicalKeyboardKey.arrowLeft
        ? -1
        : key == LogicalKeyboardKey.arrowRight
        ? 1
        : 0;
    if (!_visible) {
      if (horizontal != 0) {
        _step(horizontal * 10);
        return KeyEventResult.handled;
      }
      if (_arrows.contains(key) || _confirms.contains(key)) {
        if (down) _reveal();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    _scheduleHide();
    final node = FocusManager.instance.primaryFocus;
    if (node == _bar) {
      if (horizontal != 0) {
        _step(horizontal * 10);
      } else if (key == LogicalKeyboardKey.arrowDown) {
        _play.requestFocus();
      } else if (_confirms.contains(key)) {
        if (down) _session.togglePlayback();
      } else if (key != LogicalKeyboardKey.arrowUp) {
        return KeyEventResult.ignored;
      }
      return KeyEventResult.handled;
    }
    if (!_arrows.contains(key)) return KeyEventResult.ignored;
    if (node != null && _row.contains(node)) {
      if (horizontal != 0) {
        _adjacent(node, horizontal)?.requestFocus();
      } else if (key == LogicalKeyboardKey.arrowUp) {
        _bar.requestFocus();
      }
    } else {
      _play.requestFocus();
    }
    return KeyEventResult.handled;
  }

  KeyEventResult _menuKey(_Menu menu, LogicalKeyboardKey key) {
    if (!_arrows.contains(key)) return KeyEventResult.ignored;
    final values = _values(menu);
    final index = values.indexWhere(
      (value) => _options[value]?.hasPrimaryFocus == true,
    );
    final step = key == LogicalKeyboardKey.arrowUp
        ? -1
        : key == LogicalKeyboardKey.arrowDown
        ? 1
        : 0;
    final target = index < 0 ? 0 : (index + step).clamp(0, values.length - 1);
    _options[values[target]]?.requestFocus();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: _dark,
      child: ListenableBuilder(
        listenable: _session,
        builder: (context, _) {
          final failed = _session.error != null;
          return PopScope(
            canPop: failed || !_visible && _menu == null,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop) _back();
            },
            child: Focus(
              focusNode: _surface,
              autofocus: true,
              onKeyEvent: _key,
              child: Scaffold(
                backgroundColor: Colors.black,
                body: Stack(
                  fit: StackFit.expand,
                  children: [
                    PlayerVideo(
                      key: ValueKey(_session.player),
                      handle: widget.handle,
                      player: _session.player,
                      fit: _session.videoFit,
                    ),
                    DanmakuOverlay(
                      controller: _session.danmaku,
                      video: _session.videoSize,
                      fit: _session.videoFit,
                      style: _session.danmakuStyle,
                    ),
                    Positioned.fill(
                      child: GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onTap: failed ? null : _tapSurface,
                        onDoubleTap: failed ? null : _doubleTapSurface,
                      ),
                    ),
                    FadePresence(
                      duration: Motion.medium,
                      child: _session.loading
                          ? PlaybackLoading(session: _session)
                          : null,
                    ),
                    FadePresence(
                      duration: Motion.medium,
                      child: _session.ready && _session.stalled
                          ? const Center(child: CircularProgressIndicator())
                          : null,
                    ),
                    FadePresence(
                      child: !_visible && _seekShown
                          ? const _Shade(top: false)
                          : null,
                    ),
                    FadePresence(
                      child: !_visible && _seekShown ? _bubble() : null,
                    ),
                    if (!_visible && _seekShown)
                      _progress(bottom: 27, focusable: false),
                    ExcludeFocus(
                      excluding: !_visible || failed,
                      child: Visibility(
                        visible: _visible,
                        maintainState: true,
                        child: NotificationListener<ScrollMetricsNotification>(
                          onNotification: (event) {
                            if (event.metrics.maxScrollExtent > 0) {
                              _revealCurrentFocus();
                            }
                            return false;
                          },
                          child: SafeArea(
                            child: LayoutBuilder(builder: _controls),
                          ),
                        ),
                      ),
                    ),
                    if (_session.saveWarning case final warning?)
                      _saveWarning(warning),
                    if (_session.error case final error?)
                      PlaybackFailure(
                        session: _session,
                        error: error,
                        retryFocus: _retry,
                      ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _controls(BuildContext context, BoxConstraints constraints) {
    final menu = _menu;
    final preferences = _session.preferences;
    final inset = _isle ? IsleTheme.televisionInset : televisionInset;
    return Stack(
      fit: StackFit.expand,
      children: [
        const _Shade(top: true),
        const _Shade(top: false),
        Positioned(
          left: inset,
          right: inset,
          top: 27,
          child: Row(
            spacing: 24,
            children: [
              Expanded(
                child: Text(
                  '${_session.detail.drama.title} ${_session.episode.label}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 24,
                    fontWeight: FontWeight.w700,
                    height: 1.3,
                    shadows: [Shadow(color: Color(0x66000000), blurRadius: 3)],
                  ),
                ),
              ),
              if (_visible &&
                  (preferences.showNetworkSpeed || preferences.showClock)) ...[
                Row(
                  spacing: 16,
                  children: [
                    if (preferences.showNetworkSpeed)
                      NetworkSpeedText(session: _session, style: _statusStyle),
                    if (preferences.showClock)
                      const ClockText(style: _statusStyle),
                  ],
                ),
              ],
            ],
          ),
        ),
        _progress(bottom: _isle || _pictorial ? 99 : 103, focusable: true),
        Positioned(
          left: inset - 6,
          right: inset - 6,
          bottom: 27,
          height: 60,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            physics: menu == null ? null : const NeverScrollableScrollPhysics(),
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minWidth: (constraints.maxWidth - 2 * inset).clamp(
                  0.0,
                  double.infinity,
                ),
              ),
              child: _buttonRow(),
            ),
          ),
        ),
        if (menu != null) ...[
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _closeMenu,
            ),
          ),
          Positioned(
            left: 0,
            top: 0,
            child: CompositedTransformFollower(
              link: _links[menu]!,
              showWhenUnlinked: false,
              targetAnchor: Alignment.topRight,
              followerAnchor: Alignment.bottomRight,
              offset: const Offset(0, -20),
              child: _MenuEnter(
                key: ValueKey(menu),
                child: _menuBody(
                  menu,
                  (constraints.maxHeight - 128).clamp(0.0, double.infinity),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buttonRow() {
    final playing = _session.player.state.playing;
    final gap = _isle ? 16.0 : 12.0;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      spacing: gap,
      children: [
        Row(
          spacing: gap,
          children: [
            _round(
              _previous,
              Icons.skip_previous_rounded,
              tr('上一集'),
              () => _episode(-1),
            ),
            _round(
              _play,
              playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
              playing ? tr('暂停') : tr('播放'),
              _session.togglePlayback,
              strong: true,
            ),
            _round(
              _next,
              Icons.skip_next_rounded,
              tr('下一集'),
              () => _episode(1),
            ),
          ],
        ),
        Row(
          spacing: gap,
          children: [
            if (_shown(_danmaku))
              _pill(
                _danmaku,
                _session.danmakuEnabled ? tr('弹幕 开') : tr('弹幕 关'),
                _session.danmakuEnabled ? tr('关闭弹幕') : tr('打开弹幕'),
                () => unawaited(_change(_session.toggleDanmaku)),
                selected: _session.danmakuEnabled,
              ),
            for (final menu in _Menu.values)
              if (_shown(_button(menu))) _menuButton(menu),
            _pill(_more, tr('更多'), tr('更多功能'), () => unawaited(_openMore())),
          ],
        ),
      ],
    );
  }

  Widget _menuButton(_Menu menu) {
    final (text, label) = switch (menu) {
      _Menu.speed => ('${_session.speed}x', tr('倍速')),
      _Menu.quality => (playbackQualityLabel(_session), tr('清晰度')),
      _Menu.fit => (tr('比例 {0}', [_session.videoFit.label]), tr('画面比例')),
    };
    return CompositedTransformTarget(
      key: ValueKey(menu),
      link: _links[menu]!,
      child: _pill(
        _button(menu),
        text,
        '$label · $text',
        () => _openMenu(menu),
      ),
    );
  }

  static const _statusStyle = TextStyle(
    color: Colors.white,
    fontSize: 24,
    fontWeight: FontWeight.w600,
    height: 1.3,
    fontFeatures: [FontFeature.tabularFigures()],
    shadows: [Shadow(color: Color(0x99000000), blurRadius: 3)],
  );

  Widget _bubble() {
    final forward = _seekOffset >= 0;
    final colors = _dark.colorScheme;
    return Align(
      alignment: const Alignment(0, -.07),
      child: Container(
        height: 48,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        decoration: BoxDecoration(
          color: _isle || _pictorial
              ? colors.surfaceContainer
              : Colors.black.withValues(alpha: .55),
          borderRadius: BorderRadius.circular(
            _pictorial
                ? PictorialTheme.controlRadius
                : _isle
                ? IsleTheme.groupRadius
                : 24,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 8,
          children: [
            Icon(
              forward ? Icons.fast_forward_rounded : Icons.fast_rewind_rounded,
              size: 24,
              color: _isle ? colors.primary : Colors.white,
            ),
            Text(
              tr('{0} {1} 秒', [
                forward ? tr('快进') : tr('快退'),
                _seekOffset.abs(),
              ]),
              style: const TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _progress({required double bottom, required bool focusable}) =>
      Positioned(
        left: televisionInset,
        right: televisionInset,
        bottom: bottom,
        height: _pictorial && focusable
            ? PictorialTheme.televisionTarget.height
            : _isle && focusable
            ? IsleTheme.televisionTarget.height
            : 28,
        child: PlaybackProgressBuilder(
          player: _session.player,
          active: !focusable || _visible,
          builder: (context) => ListenableBuilder(
            listenable: _bar,
            builder: (context, _) => _progressRow(
              focused: focusable && _bar.hasPrimaryFocus,
              focusable: focusable,
            ),
          ),
        ),
      );

  Widget _progressRow({required bool focused, required bool focusable}) {
    final colors = _dark.colorScheme;
    final state = _session.player.state;
    final duration = state.duration;
    final total = duration.inMilliseconds;
    final position = _seekTarget ?? state.position;
    double fraction(Duration value) =>
        total > 0 ? (value.inMilliseconds / total).clamp(0.0, 1.0) : 0.0;
    final played = fraction(position);
    final bufferedEnd = bufferedTrackEnd(
      state,
      displayedPosition: position.inMilliseconds.toDouble(),
    );
    final thickness = focused
        ? 8.0
        : _seekShown
        ? 6.0
        : 4.0;
    final knob = focused
        ? 20.0
        : _seekShown
        ? 14.0
        : 0.0;
    final clock = TextStyle(
      color: Colors.white,
      fontSize: _isle ? 20 : 16,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final track = LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final x = width * played;
        final bar = Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.centerLeft,
          children: [
            Container(
              height: thickness,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: .22),
                borderRadius: BorderRadius.circular(thickness / 2),
              ),
            ),
            if (bufferedEnd != null)
              Container(
                width: width * bufferedEnd / total,
                height: thickness,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: .6),
                  borderRadius: BorderRadius.circular(thickness / 2),
                ),
              ),
            Container(
              width: x,
              height: thickness,
              decoration: BoxDecoration(
                color: colors.primary,
                borderRadius: BorderRadius.circular(thickness / 2),
              ),
            ),
            if (knob > 0)
              Positioned(
                left: x - knob / 2,
                child: Container(
                  width: knob,
                  height: knob,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    shape: BoxShape.circle,
                    boxShadow: focused
                        ? [
                            BoxShadow(
                              color: colors.primary.withValues(alpha: .45),
                              spreadRadius: 5,
                            ),
                          ]
                        : null,
                  ),
                ),
              ),
            if (focused)
              Positioned(
                left: x,
                bottom: 24,
                child: FractionalTranslation(
                  translation: const Offset(-.5, 0),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: _isle || _pictorial
                          ? colors.primary
                          : Colors.white,
                      borderRadius: BorderRadius.circular(8),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x59000000),
                          blurRadius: 14,
                          offset: Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Text(
                      formatClock(position),
                      style: TextStyle(
                        color: _isle || _pictorial
                            ? colors.onPrimary
                            : const Color(0xFF111111),
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
        if (!focusable) return bar;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (details) => _commitPointerSeek(
            _seekFraction(details.localPosition.dx, width),
          ),
          onHorizontalDragStart: (details) =>
              _previewSeekAt(details.localPosition.dx, width),
          onHorizontalDragUpdate: (details) =>
              _previewSeekAt(details.localPosition.dx, width),
          onHorizontalDragEnd: (_) => _commitPointerSeek(),
          onHorizontalDragCancel: () => setState(() {
            _seekTarget = null;
            _seekShown = false;
          }),
          child: SizedBox.expand(child: Center(child: bar)),
        );
      },
    );
    return Row(
      spacing: 16,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 48),
          child: Text(
            formatClock(position),
            style: clock.copyWith(fontWeight: FontWeight.w600),
          ),
        ),
        Expanded(
          child: focusable
              ? Semantics(
                  label: tr('播放进度'),
                  value: formatClock(position),
                  child: Focus(focusNode: _bar, child: track),
                )
              : track,
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 48),
          child: Text(
            formatClock(duration),
            textAlign: TextAlign.right,
            style: clock.copyWith(color: Colors.white.withValues(alpha: .72)),
          ),
        ),
      ],
    );
  }

  Widget _control(
    FocusNode node,
    String label,
    VoidCallback onPressed, {
    required ShapeBorder shape,
    required Widget Function(bool focused, bool enabled) builder,
    bool? selected,
  }) {
    final enabled = _enabled(node);
    void activate() {
      if (!_enabled(node) || _menu != null || !_visible || _showingMore) return;
      onPressed();
      _scheduleHide();
    }

    return ListenableBuilder(
      key: ObjectKey(node),
      listenable: node,
      builder: (context, _) {
        final focused = enabled && node.hasPrimaryFocus;
        return Semantics(
          label: label,
          button: true,
          enabled: enabled,
          selected: selected,
          focused: enabled ? focused : null,
          onTap: enabled ? activate : null,
          excludeSemantics: true,
          child: AnimatedScale(
            scale: focused && !_isle && !_pictorial ? 1.08 : 1,
            duration: Motion.of(context, const Duration(milliseconds: 120)),
            curve: Motion.enter,
            child: InkWell(
              focusNode: node,
              canRequestFocus: enabled,
              onFocusChange: (focused) {
                if (focused) _revealFocus(node);
              },
              onTap: enabled ? activate : null,
              customBorder: shape,
              focusColor: Colors.transparent,
              hoverColor: Colors.transparent,
              highlightColor: Colors.transparent,
              splashColor: Colors.transparent,
              child: builder(focused, enabled),
            ),
          ),
        );
      },
    );
  }

  Decoration _look(
    bool focused,
    bool enabled,
    OutlinedBorder shape, {
    bool strong = false,
    bool selected = false,
  }) {
    final colors = _dark.colorScheme;
    if (_isle || _pictorial) {
      return ShapeDecoration(
        shape: focused
            ? shape.copyWith(
                side: BorderSide(
                  color: colors.onSurface,
                  width: 3,
                  strokeAlign: BorderSide.strokeAlignOutside,
                ),
              )
            : shape,
        color: !enabled
            ? colors.surfaceContainer.withValues(alpha: .68)
            : strong
            ? colors.primaryFixed
            : selected
            ? colors.primaryContainer
            : colors.surfaceContainer,
      );
    }
    return ShapeDecoration(
      shape: shape,
      color: focused
          ? colors.primary
          : Colors.white.withValues(
              alpha: !enabled
                  ? .06
                  : strong
                  ? .22
                  : .14,
            ),
      shadows: focused
          ? const [
              BoxShadow(
                color: Color(0x73000000),
                blurRadius: 20,
                offset: Offset(0, 6),
              ),
            ]
          : null,
    );
  }

  Color _ink(
    bool focused,
    bool enabled, {
    bool strong = false,
    bool selected = false,
  }) {
    final colors = _dark.colorScheme;
    if (_isle || _pictorial) {
      if (!enabled) return colors.onSurface.withValues(alpha: .38);
      if (strong) return colors.onPrimaryFixed;
      return selected ? colors.onPrimaryContainer : colors.onSurface;
    }
    if (focused) return colors.onPrimary;
    if (!enabled) return Colors.white.withValues(alpha: .3);
    return selected ? colors.primary : Colors.white;
  }

  Widget _round(
    FocusNode node,
    IconData icon,
    String label,
    VoidCallback onPressed, {
    bool strong = false,
  }) {
    final shape = _pictorial
        ? const RoundedRectangleBorder(
            borderRadius: BorderRadius.all(
              Radius.circular(PictorialTheme.controlRadius),
            ),
          )
        : const CircleBorder();
    return _control(
      node,
      label,
      onPressed,
      shape: shape,
      builder: (focused, enabled) => AnimatedContainer(
        duration: Motion.of(context, const Duration(milliseconds: 120)),
        width: 52,
        height: 52,
        decoration: _look(focused, enabled, shape, strong: strong),
        child: ToggleIconSwitcher(
          child: Icon(
            icon,
            key: ValueKey(icon),
            size: strong ? 24 : 22,
            color: _ink(focused, enabled, strong: strong),
          ),
        ),
      ),
    );
  }

  Widget _pill(
    FocusNode node,
    String text,
    String label,
    VoidCallback onPressed, {
    bool? selected,
  }) {
    final shape = _pictorial
        ? const RoundedRectangleBorder(
            borderRadius: BorderRadius.all(
              Radius.circular(PictorialTheme.controlRadius),
            ),
          )
        : _isle
        ? const RoundedRectangleBorder(
            borderRadius: BorderRadius.all(
              Radius.circular(IsleTheme.thumbnailRadius),
            ),
          )
        : const StadiumBorder();
    return _control(
      node,
      label,
      onPressed,
      shape: shape,
      selected: selected,
      builder: (focused, enabled) => AnimatedContainer(
        duration: Motion.of(context, const Duration(milliseconds: 120)),
        height: _pictorial
            ? PictorialTheme.televisionTarget.height
            : _isle
            ? IsleTheme.televisionTarget.height
            : 44,
        constraints: BoxConstraints(
          minWidth: _pictorial
              ? PictorialTheme.televisionTarget.width
              : _isle
              ? IsleTheme.televisionTarget.width
              : 0,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 18),
        alignment: Alignment.center,
        decoration: _look(focused, enabled, shape, selected: selected == true),
        child: Text(
          text,
          maxLines: 1,
          style: TextStyle(
            color: _ink(focused, enabled, selected: selected == true),
            fontSize: _isle ? 20 : 17,
            fontWeight: FontWeight.w700,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }

  Widget _menuBody(_Menu menu, double maxHeight) {
    final colors = _dark.colorScheme;
    final themed = _isle || _pictorial;
    final values = _values(menu);
    final selected = _selected(menu);
    String label(Object value) => switch (menu) {
      _Menu.speed => '${value}x',
      _Menu.quality => value == 0 ? tr('自动') : '${value}P',
      _Menu.fit => (value as VideoFit).label,
    };
    return Container(
      constraints: BoxConstraints(maxHeight: maxHeight),
      decoration: BoxDecoration(
        color: themed ? colors.surfaceContainer : const Color(0xF018181A),
        borderRadius: BorderRadius.circular(
          _pictorial
              ? PictorialTheme.groupRadius
              : _isle
              ? IsleTheme.groupRadius
              : 16,
        ),
        border: themed ? Border.all(color: colors.outlineVariant) : null,
        boxShadow: themed
            ? null
            : const [
                BoxShadow(
                  color: Color(0x80000000),
                  blurRadius: 32,
                  offset: Offset(0, 12),
                ),
              ],
      ),
      clipBehavior: Clip.antiAlias,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(8),
        child: IntrinsicWidth(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: themed ? 8 : 2,
            children: [
              for (final value in values)
                _menuOption(menu, value, label(value), value == selected),
            ],
          ),
        ),
      ),
    );
  }

  Widget _menuOption(_Menu menu, Object value, String label, bool current) {
    final colors = _dark.colorScheme;
    final node = _options.putIfAbsent(value, FocusNode.new);
    final radius = BorderRadius.circular(
      _pictorial ? PictorialTheme.controlRadius : IsleTheme.thumbnailRadius,
    );
    final themed = _isle || _pictorial;
    return ListenableBuilder(
      key: ValueKey(value),
      listenable: node,
      builder: (context, _) {
        final focused = node.hasPrimaryFocus;
        final color = themed
            ? current
                  ? colors.onPrimaryContainer
                  : colors.onSurface
            : focused
            ? colors.onPrimary
            : current
            ? colors.primary
            : Colors.white.withValues(alpha: .88);
        final style = TextStyle(
          color: color,
          fontSize: _isle ? 19 : 17,
          fontWeight: current || focused ? FontWeight.w700 : FontWeight.w500,
          fontFeatures: const [FontFeature.tabularFigures()],
        );
        return Semantics(
          label: label,
          selected: current,
          focused: focused,
          button: true,
          onTap: () => _pick(menu, value),
          excludeSemantics: true,
          child: InkWell(
            focusNode: node,
            onFocusChange: (focused) {
              if (focused) _revealFocus(node);
            },
            onTap: () => _pick(menu, value),
            borderRadius: radius,
            focusColor: Colors.transparent,
            hoverColor: Colors.transparent,
            highlightColor: Colors.transparent,
            splashColor: Colors.transparent,
            child: Container(
              constraints: BoxConstraints(
                minHeight: _pictorial
                    ? PictorialTheme.televisionTarget.height
                    : _isle
                    ? IsleTheme.televisionTarget.height
                    : 44,
                minWidth: _pictorial
                    ? PictorialTheme.televisionTarget.width
                    : IsleTheme.televisionTarget.width,
              ),
              padding: _isle
                  ? const EdgeInsets.symmetric(horizontal: 15)
                  : const EdgeInsets.fromLTRB(12, 0, 18, 0),
              decoration: BoxDecoration(
                color: themed
                    ? current
                          ? colors.primaryContainer
                          : null
                    : focused
                    ? colors.primary
                    : null,
                borderRadius: radius,
                border: themed && focused
                    ? Border.all(
                        color: colors.onSurface,
                        width: 3,
                        strokeAlign: BorderSide.strokeAlignOutside,
                      )
                    : null,
              ),
              child: _isle
                  ? IsleChoiceLabel(
                      label,
                      selected: current,
                      checkColor: color,
                      style: style,
                    )
                  : Row(
                      spacing: 8,
                      children: [
                        SizedBox(
                          width: 18,
                          child: current
                              ? Icon(
                                  Icons.check_rounded,
                                  size: 18,
                                  color: color,
                                )
                              : null,
                        ),
                        Text(label, style: style),
                      ],
                    ),
            ),
          ),
        );
      },
    );
  }

  Widget _saveWarning(String warning) => Positioned(
    top: 27,
    left: televisionInset,
    right: televisionInset,
    child: Align(
      alignment: Alignment.topCenter,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: _isle
              ? _dark.colorScheme.errorContainer
              : const Color(0xE6322424),
          borderRadius: BorderRadius.circular(
            _isle ? IsleTheme.groupRadius : 12,
          ),
        ),
        child: Text(
          warning,
          style: TextStyle(
            color: _isle ? _dark.colorScheme.onErrorContainer : Colors.white,
            fontSize: 16,
          ),
        ),
      ),
    ),
  );
}

class _Shade extends StatelessWidget {
  const _Shade({required this.top});
  final bool top;

  @override
  Widget build(BuildContext context) {
    final isle = OperationSkin.isIsle(Theme.of(context));
    final edge = top ? Alignment.topCenter : Alignment.bottomCenter;
    return IgnorePointer(
      child: Align(
        alignment: edge,
        child: SizedBox(
          width: double.infinity,
          height: top
              ? 130
              : isle
              ? 240
              : 190,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: OperationSkin.isPictorial(Theme.of(context))
                  ? top
                        ? pictorialTopShade
                        : pictorialBottomShade
                  : LinearGradient(
                      begin: edge,
                      end: -edge,
                      stops: isle ? const [0, .55, 1] : null,
                      colors: isle
                          ? const [
                              Color(0xD9000000),
                              Color(0xA6000000),
                              Color(0x00000000),
                            ]
                          : [
                              top
                                  ? const Color(0xA6000000)
                                  : const Color(0xB3000000),
                              const Color(0x00000000),
                            ],
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MenuEnter extends StatelessWidget {
  const _MenuEnter({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final duration = Motion.of(context, Motion.medium);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: duration == Duration.zero ? 1 : 0, end: 1),
      duration: duration,
      curve: Motion.enter,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(24 * (1 - t), 0),
          child: child,
        ),
      ),
      child: child,
    );
  }
}
