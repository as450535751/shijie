import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import '../../app_language.dart';
import '../../app_device.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../picture_in_picture.dart';
import '../../playback_session.dart';
import '../app_scope.dart';
import 'audio_player_page.dart';
import 'landscape_player_page.dart';
import 'mini_player.dart';
import 'playback_handle.dart';
import 'player_page.dart';
import 'portrait_player_page.dart';
import 'television_player_page.dart';
import 'window_fullscreen.dart';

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
  final _pageScope = FocusScopeNode(debugLabel: 'playbackPage');
  final _pip = PictureInPicture.instance;
  late bool _wideVideo = _measure();

  /// 自动横屏只做一次：避免用户手动转回竖屏后又被拉回去。
  bool _autoLandscapeApplied = false;
  late bool _audio = _session.audio;
  MediaQueryData? _media;
  bool _shown = false;
  bool _locked = false;
  Player? _bound;
  StreamSubscription<bool>? _playing;
  NavigatorState? _navigator;
  bool _tvFormFactor = false;
  bool _downloadSettled = false;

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
    _session.addListener(_changed);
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
    _navigator ??= Navigator.of(context);
    _tvFormFactor = AppScope.formFactorOf(context) == FormFactor.television;
  }

  @override
  void dispose() {
    _settleDownloadOnExit();
    _session.removeListener(_changed);
    _pip.removeListener(_pipChanged);
    if (_pip.onAction == _action) _pip.onAction = null;
    _pip.clear();
    if (_pip.window) unawaited(_restore());
    unawaited(_playing?.cancel());
    _pageScope.dispose();
    if (_padFullscreen.value) _applyPadFullscreen(false);
    _padFullscreen.dispose();
    unawaited(AppDevice.resetBrightness());
    widget.handle.dispose();
    super.dispose();
  }

  void _settleDownloadOnExit() {
    if (_downloadSettled) return;
    _downloadSettled = true;
    final session = _session;
    final jobId = session.downloadJobId;
    final duration = session.lastKnownDuration;
    if (jobId == null || jobId.isEmpty) return;
    unawaited(
      _settleDownload(jobId, duration, session.repository, _tvFormFactor),
    );
  }

  Future<void> _settleDownload(
    String jobId,
    Duration duration,
    AppRepository repository,
    bool television,
  ) async {
    DownloadJob? job;
    try {
      final jobs = await repository.downloads();
      for (final candidate in jobs) {
        if (candidate.id == jobId) {
          job = candidate;
          break;
        }
      }
    } catch (_) {
      return;
    }
    if (job == null) return;
    if (job.completed && duration > const Duration(minutes: 10)) {
      _promptKeep(job, repository, television);
      return;
    }
    try {
      await repository.controlDownloads('remove', id: jobId);
    } catch (_) {}
  }

  void _promptKeep(DownloadJob job, AppRepository repository, bool television) {
    final navigator = _navigator;
    if (navigator == null || !navigator.mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final overlay = navigator.overlay;
      if (!navigator.mounted || overlay == null || !overlay.mounted) return;
      if (television) {
        final messenger = ScaffoldMessenger.maybeOf(overlay.context);
        messenger?.showSnackBar(
          SnackBar(
            content: const Text('本集已完整缓存到下载，是否保留？'),
            action: SnackBarAction(
              label: '删除',
              onPressed: () => unawaited(
                repository
                    .controlDownloads('remove', id: job.id)
                    .catchError((Object _) {}),
              ),
            ),
          ),
        );
        return;
      }
      showDialog<void>(
        context: overlay.context,
        builder: (context) => AlertDialog(
          title: const Text('本集已完整缓存到下载，是否保留？'),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.pop(context);
                unawaited(
                  repository
                      .controlDownloads('remove', id: job.id)
                      .catchError((Object _) {}),
                );
              },
              child: const Text('删除'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('保留'),
            ),
          ],
        ),
      );
    });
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
    if (_autoLandscapeApplied) return 'done';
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
    await _pip.enter(_session.aspectRatio, frame: widget.store.miniWindow);
  }

  Future<void> _restore() async {
    final frame = await _pip.exit();
    if (frame != null) {
      unawaited(widget.store.setMiniWindow(frame).catchError((Object _) {}));
    }
  }

  Future<void> _close() async {
    await _restore();
    if (mounted) Navigator.pop(context);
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
    return Stack(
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
      return switch (form) {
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
            when !_windowFullscreen &&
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
        onFullscreen: _wideVideo
            ? () => unawaited(
                AppDevice.setPlayerOrientation(PlayerOrientation.landscape),
              )
            : null,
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
            onFullscreen: _wideVideo ? () => _padFullscreen.value = true : null,
            onShortcutFullscreen: desktopPlatform
                ? () => _padFullscreen.value = true
                : null,
            onMiniWindow: mini,
          );
  }
}
