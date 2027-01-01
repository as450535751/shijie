import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import '../../app_language.dart';
import '../../app_device.dart';
import '../../background_playback.dart';
import '../../local_store.dart';
import '../../picture_in_picture.dart';
import '../../playback_session.dart';
import '../../wide_window.dart';
import '../app_scope.dart';
import 'audio_player_page.dart';
import 'landscape_player_page.dart';
import 'mini_player.dart';
import 'playback_handle.dart';
import 'player_page.dart';
import 'portrait_player_page.dart';
import 'television_player_page.dart';
import 'window_fullscreen.dart';
import 'window_opacity.dart';

class PlaybackPage extends StatefulWidget {
  const PlaybackPage({super.key, required this.store, required this.handle});
  final LocalStore store;
  final PlaybackHandle handle;

  @override
  State<PlaybackPage> createState() => _PlaybackPageState();
}

class _PlaybackPageState extends State<PlaybackPage> {
  final _padFullscreen = ValueNotifier(false);
  bool _windowFullscreen = false;
  bool _manualLandscape = false;

  void _setManualLandscape(bool value) {
    setState(() => _manualLandscape = value);
    unawaited(
      value
          ? AppDevice.setPlayerOrientation(PlayerOrientation.autoLandscape)
          : AppDevice.setPlayerOrientation(PlayerOrientation.lockedPortrait),
    );
  }

  final _pageScope = FocusScopeNode(debugLabel: 'playbackPage');
  final _pip = PictureInPicture.instance;
  late bool _wideVideo = _measure();

  /// 自动横屏只做一次：避免用户手动转回竖屏后又被拉回去。
  bool _autoLandscapeApplied = false;
  late bool _audio = _session.audio;
  MediaQueryData? _media;
  bool _shown = false;
  bool _locked = false;
  bool _forceDispose = false;
  bool _televisionCached = false;
  BackgroundPlaybackController? _backgroundPlayback;
  Player? _bound;
  StreamSubscription<bool>? _playing;
  NavigatorState? _navigator;

  PlaybackSession get _session => widget.handle.session;

  /// 判定「横屏视频」。
  /// 用视频原始分辨率（w/h）而不是 aspectRatio —— 后者基于显示尺寸，
  /// 会随窗口和全屏状态变化，起播阶段判断不稳。
  bool _measure() => _session.naturalWide && !_session.audio;

  bool get _television =>
      AppScope.formFactorOf(context) == FormFactor.television;

  @override
  void initState() {
    super.initState();
    _session.setDocked(false);
    _session.setForeground(
      playerVisible(WidgetsBinding.instance.lifecycleState),
    );
    _session.addListener(_changed);
    widget.store.addListener(_sync);
    _padFullscreen.addListener(_padFullscreenChanged);
    _pip.addListener(_pipChanged);
    _pip.onAction = _action;
    _bind();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _sync();
      _maybeAutoLandscape();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _navigator = Navigator.of(context);
    _backgroundPlayback = AppScope.of(context).backgroundPlayback;
    _televisionCached = _television;
  }

  @override
  void didUpdateWidget(covariant PlaybackPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.store != widget.store) {
      oldWidget.store.removeListener(_sync);
      widget.store.addListener(_sync);
      _sync();
    }
  }

  @override
  void dispose() {
    _settleDownloadOnExit();
    _session.removeListener(_changed);
    widget.store.removeListener(_sync);
    _pip.removeListener(_pipChanged);
    if (_pip.onAction == _action) _pip.onAction = null;
    _pip.clear();
    if (_pip.window) {
      unawaited(_restore());
      if (_windowFullscreen) {
        unawaited(
          WideWindow.instance.transition(
            () => setWindowFullScreen(false, waitForTransition: true),
          ),
        );
      }
      unawaited(WideWindow.instance.restore());
    }
    unawaited(_playing?.cancel());
    _pageScope.dispose();
    if (_padFullscreen.value) _applyPadFullscreen(false);
    if (_manualLandscape) unawaited(AppDevice.releaseOrientation());
    _padFullscreen.dispose();
    unawaited(AppDevice.resetBrightness());
    if (Platform.isWindows) resetWindowOpacity();
    final canDock =
        !_forceDispose &&
        !_televisionCached &&
        widget.store.playbackPreferences.keepPlayingOnExit &&
        _session.usable &&
        !widget.store.locked &&
        !_session.paused &&
        _session.error == null &&
        _backgroundPlayback != null;
    if (canDock) {
      _backgroundPlayback!.dock(widget.handle, deferNotify: true);
    } else {
      widget.handle.dispose();
    }
    super.dispose();
  }

  void _settleDownloadOnExit() {
    unawaited(_session.flushProgressOnExit());
    final decision = _session.leave();
    if (decision != null) unawaited(_settleDownload(decision, _navigator));
  }

  Future<void> _settleDownload(
    PlaybackCacheDecision decision,
    NavigatorState? navigator,
  ) async {
    var kept = false;
    try {
      final state = await decision.hold();
      if (state == null || navigator == null) return;
      await WidgetsBinding.instance.endOfFrame;
      if (!navigator.mounted || !decision.allowed) return;
      final overlay = navigator.overlay;
      if (overlay == null || !overlay.mounted) return;
      final complete = state == PlaybackCacheState.complete;
      final keep = await showDialog<bool>(
        context: overlay.context,
        useRootNavigator: false,
        builder: (context) => AlertDialog(
          title: Text(tr(complete ? '本集已缓存完成，是否保存？' : '本集尚未缓存完成，是否继续后台下载？')),
          actions: [
            TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(context, false),
              child: Text(tr('删除')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(tr(complete ? '保存' : '后台下载')),
            ),
          ],
        ),
      );
      if (keep == true && decision.allowed) {
        await decision.keep();
        kept = true;
      }
    } catch (error) {
      final overlay = navigator?.mounted == true ? navigator?.overlay : null;
      if (overlay != null && overlay.mounted && decision.allowed) {
        ScaffoldMessenger.maybeOf(
          overlay.context,
        )?.showSnackBar(SnackBar(content: Text(tr('播放缓存操作失败，请稍后重试'))));
      }
    } finally {
      if (!kept) await decision.discard().catchError((Object _) {});
    }
  }

  void _changed() {
    _bind();
    _sync();
    final wide = _measure();
    final audio = _session.audio;
    if (wide != _wideVideo || audio != _audio) {
      final wasWide = _wideVideo;
      setState(() {
        _wideVideo = wide;
        _audio = audio;
      });
      // 自动横屏一旦生效就不再跟随尺寸抖动释放。
      // 起播阶段宽高会在「未知 → 已知」之间闪跳，跟着释放会让屏幕
      // 转回竖屏再转回去，表现为「进了横屏又自己退出来」。
      // 真正需要释放的场合只有：整集都是竖屏（_wideVideo 稳定为 false
      // 且已确认过尺寸），见下面的 _maybeAutoLandscape。
      if (wasWide && !wide && _autoLandscapeApplied && _session.naturalKnown) {
        _autoLandscapeApplied = false;
        unawaited(AppDevice.releaseOrientation());
      }
    }
    _maybeAutoLandscape();
    if (_session.locked != _locked) {
      _locked = _session.locked;
      _holdOrientation(_locked);
    }
  }

  /// 横屏视频默认横屏播放：确认是横屏后切到锁定横屏。
  /// 只在手机形态、非电视、视频确实是横屏时触发一次。
  void _maybeAutoLandscape() {
    if (_autoLandscapeBlocked() != null) return;
    _autoLandscapeApplied = true;
    // 用 autoLandscape 而不是 lockedLandscape：后者会挂重力监听，
    // 重力方向还没转过来时会把刚锁好的横屏解除。
    unawaited(AppDevice.setPlayerOrientation(PlayerOrientation.autoLandscape));
  }

  /// 返回不能自动横屏的原因；null 表示可以执行。
  String? _autoLandscapeBlocked() {
    if (_autoLandscapeApplied || _manualLandscape) return 'done';
    if (!mounted) return 'unmounted';
    if (!widget.store.playbackPreferences.autoLandscapeForWide) {
      return 'disabled';
    }
    if (!_wideVideo) return 'notWide';
    // 宽高还没确认时不要动方向，否则会先转横屏再被后面的尺寸变化打回竖屏。
    if (!_session.naturalKnown) return 'aspectUnknown';
    if (_television) return 'television';
    if (AppScope.formFactorOf(context) != FormFactor.phone) return 'notPhone';
    return null;
  }

  void _holdOrientation(bool locked) {
    if (desktopPlatform) return;
    if (!locked) {
      unawaited(AppDevice.releaseHeldOrientation());
      return;
    }
    final landscape =
        (_media ?? MediaQuery.of(context)).orientation == Orientation.landscape;
    unawaited(AppDevice.holdOrientation(landscape: landscape));
  }

  void _bind() {
    final player = _session.player;
    if (identical(player, _bound)) return;
    _bound = player;
    unawaited(_playing?.cancel());
    _playing = player.stream.playing.listen((_) => _sync());
  }

  void _sync() {
    if (!mounted) return;
    final session = _session;
    final playing = session.player.state.playing;
    final iosVideo =
        Platform.isIOS &&
        !session.audio &&
        (session.ready && session.aspectKnown || _pip.active);
    _pip.update(
      aspectRatio: session.aspectRatio,
      playing: playing,
      hasPrevious: session.hasPrevious,
      hasNext: session.hasNext,
      iosPlayer: iosVideo ? session.player : null,
      autoEnter:
          playing &&
          !_television &&
          !_audio &&
          widget.store.playbackPreferences.autoPictureInPicture,
    );
    _pip.resize(session.aspectRatio);
  }

  void _pipChanged() {
    if (!mounted) return;
    final shown = _pip.shown;
    if (shown && !_shown) _closeRoutesAbove();
    if (!shown && _shown) _pageScope.requestFocus();
    _shown = shown;
    if (!_television) {
      _session.setForeground(
        playerVisible(WidgetsBinding.instance.lifecycleState),
      );
    }
    _sync();
    setState(() {});
  }

  void _closeRoutesAbove() {
    final route = ModalRoute.of(context);
    if (route == null || route.isCurrent) return;
    Navigator.of(context).popUntil((other) => other == route);
  }

  void _action(String action) {
    switch (action) {
      case 'play':
        if (!_session.player.state.playing) _session.togglePlayback();
      case 'pause':
        if (_session.player.state.playing) _session.togglePlayback();
      case 'toggle':
        _session.togglePlayback();
      case 'previous':
        unawaited(_session.previous());
      case 'next':
        unawaited(_session.next());
    }
  }

  Future<void> _enterMini() async {
    _closeRoutesAbove();
    _session.setLocked(false);
    Future<void> enter() async {
      if (!mounted) return;
      await _pip.enter(_session.aspectRatio, frame: widget.store.miniWindow);
    }

    if (desktopPlatform) {
      await WideWindow.instance.transition(enter);
    } else {
      await enter();
    }
  }

  Future<void> _restore() async {
    if (!_pip.window) return;
    final store = widget.store;
    await WideWindow.instance.transition(() async {
      final frame = await _pip.exit();
      if (frame != null) {
        unawaited(store.setMiniWindow(frame).catchError((Object _) {}));
      }
    });
  }

  Future<void> _close() async {
    _forceDispose = true;
    final progress = _session.flushProgressOnExit();
    final decision = _session.leave();
    final navigator = _navigator;
    try {
      await Future.wait([progress, _restore()]);
    } finally {
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context);
      }
      if (decision != null) unawaited(_settleDownload(decision, navigator));
    }
  }

  void _padFullscreenChanged() {
    _applyPadFullscreen(_padFullscreen.value);
    setState(() {});
  }

  void _applyPadFullscreen(bool full) {
    if (desktopPlatform) {
      unawaited(setWindowFullScreen(full));
      return;
    }
    // 退出平板的「伪全屏」时，如果自动横屏正在生效，方向仍应是
    // 锁定横屏；设成 auto 会让刚转好的屏幕立刻弹回竖屏。
    final keepLandscape = !full && _autoLandscapeApplied;
    unawaited(
      AppDevice.setPlayerOrientation(
        full || keepLandscape
            ? PlayerOrientation.lockedLandscape
            : PlayerOrientation.auto,
      ),
    );
    unawaited(
      SystemChrome.setEnabledSystemUIMode(
        full ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      ).catchError((Object _) {}),
    );
  }

  @override
  Widget build(BuildContext context) {
    final live = MediaQuery.of(context);
    final ios = Platform.isIOS;
    final shown = ios
        ? _pip.systemWindowActive
        : _pip.shown || _pip.leaving && live.size != _media?.size;
    if (!shown || _media == null) _media = live;
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _settleDownloadOnExit();
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          FocusScope(
            autofocus: true,
            descendantsAreFocusable: !ios || !shown,
            child: Offstage(
              offstage: shown,
              child: MediaQuery(
                data: _media!,
                child: Builder(builder: _page),
              ),
            ),
          ),
          if (ios && shown)
            Scaffold(
              body: Center(
                child: OutlinedButton(
                  onPressed: () => unawaited(_enterMini()),
                  child: Text(tr('返回播放器')),
                ),
              ),
            )
          else if (shown)
            _pip.window
                ? MiniWindowView(
                    handle: widget.handle,
                    onRestore: () => unawaited(_restore()),
                    onClose: () => unawaited(_close()),
                  )
                : PictureInPictureView(handle: widget.handle),
        ],
      ),
    );
  }

  Widget _page(BuildContext context) {
    final form = AppScope.formFactorOf(context);
    final mini = _pip.available && (!Platform.isIOS || !_audio)
        ? () => unawaited(_enterMini())
        : null;
    if (_audio && form != FormFactor.television) {
      return AudioPlayerPage(
        store: widget.store,
        handle: widget.handle,
        onMiniWindow: mini,
      );
    }
    if (desktopPlatform) {
      final size = MediaQuery.sizeOf(context);
      final keepDesktop =
          Platform.isWindows &&
          (AppScope.of(context).formFactor == null ||
              form == FormFactor.window) &&
          (WideWindow.instance.portrait ||
              _windowFullscreen ||
              !_padFullscreen.value && _session.aspectKnown && !_wideVideo);
      return switch (keepDesktop ? FormFactor.window : form) {
        FormFactor.phone when _padFullscreen.value => _padPage(context, mini),
        FormFactor.phone
            when _wideVideo &&
                !widget.store.playbackPreferences.portraitStyleForWide =>
          LandscapePlayerPage(
            store: widget.store,
            handle: widget.handle,
            onFullscreen: () => _padFullscreen.value = true,
            onMiniWindow: mini,
          ),
        FormFactor.phone => PortraitPlayerPage(
          store: widget.store,
          handle: widget.handle,
          onShortcutFullscreen: () => _padFullscreen.value = true,
          onMiniWindow: mini,
        ),
        FormFactor.pad => _padPage(context, mini),
        FormFactor.window
            when !keepDesktop &&
                !_windowFullscreen &&
                (_padFullscreen.value || size.width <= size.height) =>
          _padPage(context, mini),
        FormFactor.window => PlayerPage(
          store: widget.store,
          handle: widget.handle,
          onWindowFullscreen: (value) => _windowFullscreen = value,
          onMiniWindow: mini,
        ),
        FormFactor.television => TelevisionPlayerPage(handle: widget.handle),
      };
    }
    if (_manualLandscape && form != FormFactor.television) {
      return LandscapePlayerPage(
        store: widget.store,
        handle: widget.handle,
        followSensor: false,
        onExitLandscape: () => _setManualLandscape(false),
        onMiniWindow: mini,
      );
    }
    final portraitStyle = widget.store.playbackPreferences.portraitStyleForWide;
    return switch (form) {
      FormFactor.pad || FormFactor.window => _padPage(context, mini),
      FormFactor.phone
          when _wideVideo &&
              !(portraitStyle &&
                  MediaQuery.orientationOf(context) == Orientation.portrait) =>
        LandscapePlayerPage(
          store: widget.store,
          handle: widget.handle,
          followSensor: !portraitStyle,
          onMiniWindow: mini,
        ),
      FormFactor.phone => PortraitPlayerPage(
        store: widget.store,
        handle: widget.handle,
        onFullscreen: () => _setManualLandscape(true),
        onMiniWindow: mini,
      ),
      FormFactor.television => TelevisionPlayerPage(handle: widget.handle),
    };
  }

  Widget _padPage(BuildContext context, VoidCallback? mini) {
    final size = MediaQuery.sizeOf(context);
    if (_padFullscreen.value || size.width > size.height) {
      return PlayerPage(
        store: widget.store,
        handle: widget.handle,
        padFullscreen: _padFullscreen,
        onMiniWindow: mini,
      );
    }
    final portraitStyle = widget.store.playbackPreferences.portraitStyleForWide;
    return _wideVideo && !portraitStyle
        ? LandscapePlayerPage(
            store: widget.store,
            handle: widget.handle,
            onFullscreen: () => _padFullscreen.value = true,
            onMiniWindow: mini,
          )
        : PortraitPlayerPage(
            store: widget.store,
            handle: widget.handle,
            onFullscreen: desktopPlatform
                ? () => _padFullscreen.value = true
                : () => _setManualLandscape(true),
            onShortcutFullscreen: desktopPlatform
                ? () => _padFullscreen.value = true
                : null,
            onMiniWindow: mini,
          );
  }
}
