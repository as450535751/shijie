import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import '../../app_language.dart';
import '../../episode_download_selection.dart';
import '../../local_store.dart';
import '../../desktop_player_bindings.dart';
import '../../models.dart';
import '../../picture_in_picture.dart';
import '../../playback_session.dart';
import '../../wide_window.dart';
import '../app_scope.dart';
import '../downloads/download_actions.dart';
import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../widgets/episode_layout_button.dart';
import '../widgets/focus_ring.dart';
import '../widgets/follow_button.dart';
import 'episode_grid.dart';
import 'episode_download_marks.dart';
import 'mini_player.dart';
import 'playback_handle.dart';
import 'playback_sheets.dart' show playerTheme;
import 'player_surface.dart';
import 'player_input.dart';
import 'window_fullscreen.dart';

const _panelWidth = 360.0;

class PlayerPage extends StatefulWidget {
  const PlayerPage({
    super.key,
    required this.store,
    required this.handle,
    this.padFullscreen,
    this.onWindowFullscreen,
    this.onMiniWindow,
  });
  final LocalStore store;
  final PlaybackHandle handle;
  final ValueNotifier<bool>? padFullscreen;
  final ValueChanged<bool>? onWindowFullscreen;
  final VoidCallback? onMiniWindow;

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage>
    with WidgetsBindingObserver, WindowListener {
  final _focus = FocusNode(debugLabel: 'player');
  final _surfaceKey = GlobalKey<PlayerSurfaceState>();
  final _hint = ValueNotifier('');
  EpisodeDownloadSelection? _downloadSelection;
  Timer? _hintTimer;
  late bool _wide = widget.store.playerWide;
  bool _portraitFit = false;
  final _pip = PictureInPicture.instance;
  late ({double? aspect, bool mini}) _lastWideInputs;
  bool _wideSyncScheduled = false;
  bool _windowFullscreen = false;
  LogicalKeyboardKey? _seekKey;
  int? _seekEpisode;
  late final _inputs = PlayerInputController(
    session: () => _playback,
    scope: PlayerInputScope.video,
    onFullscreen: () => unawaited(_toggleFullscreen()),
    onHint: _say,
  );
  bool _episodesSingleColumn = false;
  late final EpisodeDownloadMarks _downloadMarks;

  PlaybackSession get _playback => widget.handle.session;
  Drama get _drama => _playback.detail.drama;
  List<Episode> get _episodes => _playback.detail.episodes;
  EpisodeDownloadSelection? get _selection =>
      identical(_downloadSelection?.episodes, _episodes)
      ? _downloadSelection
      : null;
  bool get _selecting => _selection != null;
  bool get _touch => widget.padFullscreen != null;
  bool get _fullscreen => widget.padFullscreen?.value ?? _windowFullscreen;
  bool get _desktopWindow => desktopPlatform && !_touch;
  bool get _wideAllowed =>
      !_touch &&
      !_playback.audio &&
      _playback.aspectKnown &&
      (_playback.aspectRatio >= 1 ||
          defaultTargetPlatform == TargetPlatform.windows);
  bool get _portrait => _wideAllowed && _playback.aspectRatio < 1;
  bool get _wideEffective => _portrait ? _portraitFit : _wide && _wideAllowed;
  bool get _widePaused => !_desktopWindow || _fullscreen || _pip.window;
  ({double? aspect, bool mini}) get _wideWindowInputs => (
    aspect: _wideAllowed
        ? wideTargetAspect(_playback.aspectRatio, _playback.videoFit)
        : null,
    mini: _pip.window,
  );

  @override
  void initState() {
    super.initState();
    _downloadMarks = EpisodeDownloadMarks(_playback.repository)
      ..addListener(_marksChanged);
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_key);
    if (defaultTargetPlatform == TargetPlatform.windows) {
      windowManager.addListener(this);
    }
    _lastWideInputs = _wideWindowInputs;
    _playback.addListener(_wideChanged);
    _pip.addListener(_wideChanged);
    if (_wideEffective || _portrait) unawaited(_syncWideWindow());
  }

  @override
  void didUpdateWidget(PlayerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.handle.session != _playback) {
      oldWidget.handle.session.removeListener(_wideChanged);
      _playback.addListener(_wideChanged);
    }
    if (desktopPlatform &&
        oldWidget.padFullscreen == null &&
        _touch &&
        !_fullscreen &&
        !_pip.window) {
      unawaited(WideWindow.instance.restore());
    }
    _wideChanged();
  }

  @override
  void onWindowUnmaximize() {
    if (_portrait && !_widePaused) unawaited(_syncWideWindow());
  }

  void _wideChanged() {
    final next = _wideWindowInputs;
    if (next == _lastWideInputs) return;
    final aspectChanged = next.aspect != _lastWideInputs.aspect;
    _lastWideInputs = next;
    if (aspectChanged && mounted) setState(() {});
    unawaited(_syncWideWindow());
  }

  Future<void> _syncWideWindow() async {
    if (_widePaused || !mounted) return;
    final window = WideWindow.instance;
    if (_selecting || (!_portrait && !_wideEffective)) return window.restore();
    if (window.active && window.portrait != _portrait) {
      unawaited(window.restore());
    }
    if (_wideSyncScheduled) return;
    _wideSyncScheduled = true;
    Future<void> pending;
    do {
      pending = window.settled;
      await pending;
      await WidgetsBinding.instance.endOfFrame;
    } while (mounted && !_widePaused && pending != window.settled);
    _wideSyncScheduled = false;
    if (!mounted || _widePaused || _selecting) return;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    if (_portrait) {
      return window.portraitMode(
        aspectRatio: _portraitFit ? _lastWideInputs.aspect : null,
        clientSize: MediaQuery.sizeOf(context),
        devicePixelRatio: dpr,
        displaySize: View.of(context).display.size / dpr,
      );
    }
    if (!_wideEffective) return;
    return window.sync(
      aspectRatio: _lastWideInputs.aspect!,
      clientSize: MediaQuery.sizeOf(context),
      devicePixelRatio: dpr,
      displaySize: View.of(context).display.size / dpr,
    );
  }

  @override
  void dispose() {
    _downloadMarks.removeListener(_marksChanged);
    _downloadMarks.dispose();
    _playback.removeListener(_wideChanged);
    _pip.removeListener(_wideChanged);
    HardwareKeyboard.instance.removeHandler(_key);
    if (defaultTargetPlatform == TargetPlatform.windows) {
      windowManager.removeListener(this);
    }
    _cancelSeekBoost();
    WidgetsBinding.instance.removeObserver(this);
    _hintTimer?.cancel();
    _hint.dispose();
    _focus.dispose();
    if (!_pip.window) {
      if (_windowFullscreen) {
        widget.onWindowFullscreen?.call(false);
        unawaited(_setFullScreen(false));
      }
      if (_desktopWindow) unawaited(WideWindow.instance.restore());
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _playback.setForeground(playerVisible(state));
    if (state != AppLifecycleState.resumed) _cancelSeekBoost();
  }

  void _cancelSeekBoost() {
    if (_seekKey == null) return;
    _seekKey = null;
    _seekEpisode = null;
    _playback.endBoost();
  }

  bool get _canDownload =>
      AppScope.of(context).repository.supportsDownloads &&
      widget.store.canDownload;

  bool get _roomy => MediaQuery.sizeOf(context).width - 32 >= 840;

  Future<void> _setFullScreen(bool value) => WideWindow.instance.transition(
    () => setWindowFullScreen(value, waitForTransition: true),
  );

  Future<void> _toggleFullscreen() async {
    if (_playback.locked) return _say(tr('已锁定，点屏幕显示锁图标'));
    if (widget.padFullscreen case final pad?) {
      pad.value = !pad.value;
      _focus.requestFocus();
      return;
    }
    final next = !_windowFullscreen;
    widget.onWindowFullscreen?.call(next);
    setState(() => _windowFullscreen = next);
    _focus.requestFocus();
    await _setFullScreen(next);
    if (mounted && !next) unawaited(_syncWideWindow());
  }

  void _toggleWide() {
    if (!_wideAllowed) return;
    if (_portrait) {
      setState(() => _portraitFit = !_portraitFit);
    } else {
      setState(() => _wide = !_wide);
      unawaited(widget.store.setPlayerWide(_wide).catchError((Object _) {}));
    }
    _focus.requestFocus();
    unawaited(_syncWideWindow());
  }

  bool get _filled => _fullscreen || _wideEffective && !_selecting;

  void _back() {
    if (_surfaceKey.currentState?.dismissPopup() ?? false) return;
    if (_playback.locked) {
      _say(tr('已锁定，点屏幕显示锁图标'));
    } else if (_fullscreen) {
      unawaited(_toggleFullscreen());
    } else if (_selecting) {
      _endSelection();
    } else if (_wideEffective) {
      _toggleWide();
    } else {
      unawaited(widget.handle.maybePop(context));
    }
  }

  void _startSelection() {
    if (!_playback.usable || !_canDownload || !_roomy) return;
    setState(() {
      _downloadSelection = EpisodeDownloadSelection(
        _episodes,
        routeName: _playback.activeEpisodeRoute?.name,
        includeVip: widget.store.downloadPreferences.includeVip,
        locked: _downloadMarks.locked,
      );
    });
    _focus.requestFocus();
  }

  void _endSelection() {
    setState(() => _downloadSelection = null);
    _focus.requestFocus();
  }

  void _marksChanged() {
    if (!mounted) return;
    setState(() => _selection?.removeLocked());
  }

  void _download() {
    final selection = _selection;
    if (selection == null || !_playback.usable || !_canDownload) return;
    final episodes = [
      for (final index in selection.selectedIndexes) _episodes[index],
    ];
    _endSelection();
    unawaited(
      downloadEpisodes(context, widget.store, _playback.detail, episodes),
    );
  }

  void _say(String text) {
    _hintTimer?.cancel();
    _hint.value = text;
    _hintTimer = Timer(const Duration(milliseconds: 1200), () {
      _hint.value = '';
    });
  }

  void _seek(int seconds) {
    final target = _playback.seekBy(seconds);
    if (target == null) return;
    _say(
      seconds > 0
          ? tr('快进至 {0}', [formatClock(target)])
          : tr('后退至 {0}', [formatClock(target)]),
    );
  }

  void _volume(double volume) =>
      _say(volume == 0 ? tr('已静音') : tr('音量 {0}%', [volume.round()]));

  void _episode(int direction) {
    final target = _playback.index + direction;
    if (target < 0) return _say(tr('已经是第一集'));
    if (target >= _episodes.length) return _say(tr('已经是最后一集'));
    unawaited(_playback.play(target));
    _say(tr('第 {0} 集', [_episodes[target].number]));
  }

  bool _key(KeyEvent event) {
    if (!mounted) return false;
    final key = event.logicalKey;
    final down = event is KeyDownEvent;
    final repeat = down || event is KeyRepeatEvent;
    if (key == _seekKey && event is KeyUpEvent) {
      _seekKey = null;
      final sameEpisode = _seekEpisode == _playback.index;
      _seekEpisode = null;
      if (!_playback.endBoost() && sameEpisode) _seek(_inputs.seekStep);
      PlayerKeyClaim.claim(event);
      return true;
    }
    if (PlayerKeyClaim.isClaimed(event) ||
        PictureInPicture.instance.shown ||
        ModalRoute.of(context)?.isCurrent == false ||
        focusedTextField() != null) {
      return false;
    }
    final keyboard = HardwareKeyboard.instance;
    if (key == LogicalKeyboardKey.escape &&
        !keyboard.isAltPressed &&
        !keyboard.isControlPressed &&
        !keyboard.isMetaPressed &&
        !keyboard.isShiftPressed) {
      if (down) _back();
      PlayerKeyClaim.claim(event);
      return true;
    }
    if (keyboardControlsFocused(event) ||
        (_surfaceKey.currentState?.blocksShortcuts ?? false)) {
      return false;
    }
    final action = _inputs.bindings.resolveKey(event, PlayerInputScope.video);
    if (_playback.locked && action != PlayerInputAction.fullscreen) {
      return false;
    }
    switch (action) {
      case PlayerInputAction.fullscreen:
        if (down) unawaited(_toggleFullscreen());
      case PlayerInputAction.playPause:
        if (down) _playback.togglePlayback();
      case PlayerInputAction.seekForward:
        if (down) {
          _seekKey = key;
          _seekEpisode = _playback.index;
          _playback.beginBoost();
        }
      case PlayerInputAction.seekBackward:
        if (down) _seek(-_inputs.seekStep);
      case PlayerInputAction.volumeUp:
        if (repeat) _volume(_playback.changeVolume(5));
      case PlayerInputAction.volumeDown:
        if (repeat) _volume(_playback.changeVolume(-5));
      case PlayerInputAction.mute:
        if (down) {
          _playback.toggleMute();
          _say(tr('已切换静音'));
        }
      case PlayerInputAction.nextEpisode:
        if (down && !_playback.loading) _episode(1);
      case PlayerInputAction.previousEpisode:
        if (down && !_playback.loading) _episode(-1);
      default:
        return false;
    }
    PlayerKeyClaim.claim(event);
    return true;
  }

  @override
  Widget build(BuildContext context) {
    _downloadMarks.watch(_playback.detail);
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final cinema = playerTheme(context);
    final surface = Theme(
      data: cinema,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(
          _filled || isle
              ? 0
              : OperationSkin.isPictorial(theme)
              ? PictorialTheme.groupRadius
              : 16,
        ),
        child: ColoredBox(
          color: Colors.black,
          child: PlayerSurface(
            key: _surfaceKey,
            handle: widget.handle,
            hint: _hint,
            touch: _touch,
            fullscreen: _fullscreen,
            wide: _wideEffective,
            onWindowBack:
                defaultTargetPlatform == TargetPlatform.windows &&
                    _desktopWindow &&
                    _wideEffective &&
                    !_fullscreen &&
                    !_selecting &&
                    !_pip.window &&
                    !_pip.leaving
                ? _back
                : null,
            onFullscreen: () => unawaited(_toggleFullscreen()),
            onWide: _wideAllowed ? _toggleWide : null,
            onWheel: (event) => _inputs.wheel(event, context),
            onPointerDown: (event) => _inputs.pointerDown(event, context),
            onMiniWindow: widget.onMiniWindow,
            onSurface: _focus.requestFocus,
            onSay: _say,
          ),
        ),
      ),
    );
    final panel = _roomy && (!_wide || _selecting);
    final hiddenSize = desktopPlatform && (_pip.window || _pip.leaving)
        ? MediaQuery.sizeOf(context)
        : null;
    return PopScope(
      canPop: !_fullscreen && !_selecting && !_wide,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Focus(
        focusNode: _focus,
        autofocus: true,
        child: OverflowBox(
          minWidth: hiddenSize?.width,
          maxWidth: hiddenSize?.width,
          minHeight: hiddenSize?.height,
          maxHeight: hiddenSize?.height,
          child: Scaffold(
            backgroundColor: _filled
                ? Colors.black
                : isle
                ? cinema.colorScheme.surface
                : theme.colorScheme.surface,
            body: _filled
                ? SafeArea(child: surface)
                : SafeArea(
                    child: ListenableBuilder(
                      listenable: _playback,
                      builder: (context, _) => Column(
                        children: [
                          Theme(
                            data: isle ? cinema : theme,
                            child: Builder(builder: _header),
                          ),
                          Expanded(
                            child: Padding(
                              padding: isle
                                  ? (panel
                                        ? const EdgeInsets.fromLTRB(12, 0, 8, 8)
                                        : EdgeInsets.zero)
                                  : const EdgeInsets.fromLTRB(16, 0, 16, 16),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Expanded(child: surface),
                                  if (panel) ...[
                                    SizedBox(width: isle ? 8 : 16),
                                    SizedBox(
                                      width: isle
                                          ? (MediaQuery.sizeOf(context).width *
                                                    .29)
                                                .clamp(280.0, 380.0)
                                          : _panelWidth,
                                      child: Theme(
                                        data: isle ? cinema : theme,
                                        child: Builder(builder: _panel),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _header(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    final selection = _selection;
    final download = _canDownload && _roomy && _playback.usable;
    final title = '${_drama.title} · ${_playback.episode.label}';
    final actions = <Widget>[
      if (selection != null) ...[
        Text(
          tr('已选 {0} 集', [selection.count]),
          style: TextStyle(fontSize: 14, color: colors.onSurfaceVariant),
        ),
        TextButton(onPressed: _endSelection, child: Text(tr('取消'))),
        TextButton(
          onPressed: () => setState(selection.toggleAll),
          child: Text(selection.allSelected ? tr('取消全选') : tr('全选')),
        ),
        FilledButton.icon(
          onPressed: selection.count == 0 || !download ? null : _download,
          icon: const Icon(Icons.download_rounded, size: 18),
          label: Text(tr('下载')),
        ),
      ] else ...[
        FollowPill(
          store: widget.store,
          drama: _drama,
          radius: OperationSkin.isPictorial(theme)
              ? PictorialTheme.controlRadius
              : 10,
          height: isle ? 44 : 40,
          onToggled: _focus.requestFocus,
        ),
        IconButton(
          onPressed: download ? _startSelection : null,
          tooltip: tr('下载选集'),
          icon: Icon(isle ? Icons.download_outlined : Icons.download_rounded),
          style: IconButton.styleFrom(fixedSize: const Size.square(44)),
        ),
      ],
    ];
    return Container(
      constraints: BoxConstraints(minHeight: isle ? 54 : 64),
      padding: isle
          ? const EdgeInsets.symmetric(horizontal: 7, vertical: 5)
          : const EdgeInsets.fromLTRB(12, 0, 16, 0),
      child: LayoutBuilder(
        builder: (context, bounds) => Row(
          spacing: isle ? 4 : 8,
          children: [
            IconButton(
              onPressed: _back,
              tooltip: isle ? tr('返回') : null,
              icon: Icon(
                isle ? Icons.arrow_back_ios_new : Icons.arrow_back_rounded,
              ),
              style: IconButton.styleFrom(fixedSize: const Size.square(44)),
            ),
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: isle
                    ? theme.textTheme.bodyLarge?.copyWith(
                        fontWeight: FontWeight.w600,
                      )
                    : const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
              ),
            ),
            if (isle || OperationSkin.isPictorial(theme))
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: (bounds.maxWidth - 112).clamp(0.0, bounds.maxWidth),
                ),
                child: Wrap(
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  children: actions,
                ),
              )
            else
              ...actions,
          ],
        ),
      ),
    );
  }

  Widget _panel(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    final episodeCount = _episodes.length;
    final showEpisodeCount = defaultTargetPlatform == TargetPlatform.windows
        ? episodeCount > 1
        : isle;
    final radius = BorderRadius.circular(
      pictorial
          ? PictorialTheme.groupRadius
          : isle
          ? IsleTheme.groupRadius
          : 20,
    );
    return ClipRRect(
      borderRadius: radius,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: isle ? colors.surface : colors.surfaceContainerLow,
          borderRadius: radius,
          border: pictorial ? Border.all(color: colors.outlineVariant) : null,
        ),
        child: Column(
          children: [
            if (!_selecting)
              Padding(
                padding: isle
                    ? const EdgeInsets.fromLTRB(17, 12, 8, 4)
                    : const EdgeInsets.fromLTRB(16, 4, 4, 0),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        tr('选集'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: pictorial
                            ? theme.appBarTheme.titleTextStyle
                            : isle
                            ? theme.textTheme.titleLarge
                            : null,
                      ),
                    ),
                    if (showEpisodeCount)
                      Expanded(
                        child: Text(
                          tr('共 {0} 集', [episodeCount]),
                          textAlign: TextAlign.end,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                    EpisodeLayoutButton(
                      singleColumn: _episodesSingleColumn,
                      onPressed: () => setState(() {
                        _episodesSingleColumn = !_episodesSingleColumn;
                      }),
                    ),
                  ],
                ),
              ),
            if (pictorial) const Divider(),
            Expanded(child: _episodeList()),
          ],
        ),
      ),
    );
  }

  Widget _episodeList() => EpisodeGrid(
    episodes: _episodes,
    playback: _playback,
    singleColumn: _episodesSingleColumn,
    current: _playback.index,
    selection: _selection,
    downloaded: _downloadMarks.downloaded,
    downloading: _downloadMarks.downloading,
    onSelectionChanged: () => setState(() {}),
    onPick: (index) {
      if (index != _playback.index) unawaited(_playback.play(index));
      _focus.requestFocus();
    },
  );
}
