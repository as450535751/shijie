import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:window_manager/window_manager.dart';

import '../../app_device.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../picture_in_picture.dart';
import '../../playback_session.dart' show videoAspectRatio;
import '../../models.dart';
import '../app_scope.dart';
import '../player/window_fullscreen.dart';
import 'live_chat_overlay.dart';

class LivePlayerPage extends StatefulWidget {
  const LivePlayerPage({
    super.key,
    required this.store,
    required this.source,
    required this.sourceName,
    required this.room,
    this.directMedia,
    this.onStarted,
  });

  final LocalStore store;
  final String source;
  final String sourceName;
  final LiveRoom room;
  final LiveMedia? directMedia;
  final VoidCallback? onStarted;

  @override
  State<LivePlayerPage> createState() => _LivePlayerPageState();
}

enum _LiveState { loading, playing, error }

class _LivePlayerPageState extends State<LivePlayerPage> {
  late final AppRepository _repository;
  Player? _player;
  VideoController? _controller;
  StreamSubscription<String>? _errorSub;
  StreamSubscription<bool>? _playingSub;
  StreamSubscription<VideoParams>? _paramsSub;
  final _pip = PictureInPicture.instance;
  bool _miniTransition = false;
  bool _miniRequested = false;
  bool _television = false;

  bool get _videoReady => _state == _LiveState.playing && _player != null;
  double get _aspectRatio {
    final params = _player?.state.videoParams;
    return params == null ? 16 / 9 : videoAspectRatio(params) ?? 16 / 9;
  }

  _LiveState _state = _LiveState.loading;
  String _error = '';
  int _generation = 0;
  bool _started = false;
  Completer<void>? _interrupted;
  List<LiveMedia> _streams = const [];
  LiveChat? _chat;
  bool _showChat = false;
  LiveMedia? _current;
  bool _fullscreen = false;
  bool _recorded = false;
  bool _muted = false;
  bool _showControls = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _television = AppScope.of(context).television;
    if (_started) return;
    _started = true;
    _repository = AppScope.of(context).repository;
    _pip.addListener(_miniChanged);
    _pip.onAction = _miniAction;
    unawaited(_connect());
  }

  @override
  void dispose() {
    _generation++;
    _pip.removeListener(_miniChanged);
    if (_pip.onAction == _miniAction) {
      _pip.onAction = null;
      _pip.clear();
    }
    if (_miniRequested && _pip.window && !_miniTransition) {
      unawaited(_restoreMini());
    }
    unawaited(_releasePlayer());
    if (_fullscreen) unawaited(_applyFullscreen(false));
    super.dispose();
  }

  Future<void> _releasePlayer() async {
    final interrupted = _interrupted;
    if (interrupted != null && !interrupted.isCompleted) interrupted.complete();
    _interrupted = null;
    final subscription = _errorSub;
    final player = _player;
    final playing = _playingSub;
    final params = _paramsSub;
    _playingSub = null;
    _paramsSub = null;
    _errorSub = null;
    _player = null;
    _controller = null;
    _syncMini();
    await subscription?.cancel();
    await playing?.cancel();
    await params?.cancel();
    await player?.dispose();
  }

  Player _createPlayer() {
    final player = Player(
      configuration: PlayerConfiguration(
        bufferSize: 32 * 1024 * 1024,
        logLevel: MPVLogLevel.error,
      ),
    );
    _player = player;
    _controller = VideoController(
      player,
      configuration: VideoControllerConfiguration(
        enableHardwareAcceleration: !Platform.isIOS,
      ),
    );
    _playingSub = player.stream.playing.listen((_) => _syncMini());
    _paramsSub = player.stream.videoParams.listen((_) => _syncMini());
    return player;
  }

  Future<void> _connect() async {
    final generation = ++_generation;
    setState(() {
      _state = _LiveState.loading;
      _error = '';
    });
    try {
      final media =
          widget.directMedia ??
          await _repository.liveMedia(widget.source, widget.room.id);
      if (!mounted || generation != _generation) return;
      _chat = media.chat;
      final seen = <String>{};
      _streams = [
        for (final stream in [media, ...media.variants])
          if (_isPlayable(stream) && seen.add(stream.url)) stream,
      ];
      if (_streams.isEmpty && _chat != null) {
        setState(() {
          _showChat = true;
          _state = _LiveState.playing;
        });
        return;
      }
      await _tryStreams(_streams, generation);
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _state = _LiveState.error;
        _error = '无法获取直播地址，请稍后重试';
      });
    }
  }

  bool _isPlayable(LiveMedia stream) {
    final uri = Uri.tryParse(stream.url);
    return uri != null &&
        const {'http', 'https', 'rtmp', 'rtmps'}.contains(uri.scheme) &&
        uri.host.isNotEmpty;
  }

  Future<void> _tryStreams(List<LiveMedia> streams, int generation) async {
    for (final stream in streams) {
      try {
        if (await _open(stream, generation)) return;
      } catch (_) {
        // Keep credential-bearing playback URLs out of error messages.
      }
      if (!mounted || generation != _generation) return;
    }
    if (mounted && generation == _generation) {
      setState(() {
        _state = _LiveState.error;
        _error = streams.isEmpty ? '直播源未返回可用地址' : '所有直播线路均未收到画面';
      });
    }
  }

  void _switchStream(LiveMedia stream) {
    if (identical(stream, _current)) return;
    final generation = ++_generation;
    setState(() => _state = _LiveState.loading);
    unawaited(_tryStreams([stream, ?_current], generation));
  }

  Future<void> _applyFullscreen(bool enabled) async {
    if (desktopPlatform) {
      await setWindowFullScreen(enabled);
      return;
    }
    if (enabled) {
      await AppDevice.setPlayerOrientation(PlayerOrientation.lockedLandscape);
    } else {
      await AppDevice.releaseOrientation();
    }
    try {
      await SystemChrome.setEnabledSystemUIMode(
        enabled ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      );
    } catch (_) {}
  }

  void _toggleFullscreen() {
    if (AppScope.of(context).television) return;
    setState(() {
      _fullscreen = !_fullscreen;
      _showControls = true;
    });
    unawaited(_applyFullscreen(_fullscreen));
  }

  Future<bool> _open(LiveMedia media, int generation) async {
    await _releasePlayer();
    if (!mounted || generation != _generation) return false;
    final player = _createPlayer();
    final controller = _controller!;
    final interrupted = _interrupted = Completer<void>();
    var failed = false;
    _errorSub = player.stream.error.listen((message) {
      if (!mounted || generation != _generation || message.trim().isEmpty) {
        return;
      }
      failed = true;
      if (!interrupted.isCompleted) interrupted.complete();
      if (_state == _LiveState.playing) {
        setState(() {
          _state = _LiveState.error;
          _error = '直播已断开';
        });
        _syncMini();
      }
    });
    setState(() {});
    try {
      await Future.any([
        () async {
          await player.setVolume(_muted ? 0 : 100);
          await player.open(
            Media(
              media.url,
              httpHeaders: media.url.startsWith('http') ? media.headers : null,
            ),
          );
          await controller.waitUntilFirstFrameRendered;
        }(),
        interrupted.future,
      ]).timeout(const Duration(seconds: 12));
      if (!mounted || generation != _generation || failed) return false;
      setState(() {
        _current = media;
        _state = _LiveState.playing;
      });
      _syncMini();
      if (!_recorded) {
        _recorded = true;
        widget.onStarted?.call();
      }
      return true;
    } finally {
      if (mounted &&
          generation == _generation &&
          _state != _LiveState.playing) {
        final release = _releasePlayer();
        setState(() {});
        await release;
      }
    }
  }

  void _syncMini() {
    if (_pip.onAction != _miniAction) return;
    final player = _player;
    final playing = player?.state.playing ?? false;
    _pip.update(
      aspectRatio: _aspectRatio,
      playing: playing,
      hasPrevious: false,
      hasNext: false,
      autoEnter:
          _videoReady &&
          playing &&
          !_television &&
          widget.store.playbackPreferences.autoPictureInPicture,
      iosPlayer: _videoReady && Platform.isIOS ? player : null,
    );
    if (_videoReady && !_miniTransition) _pip.resize(_aspectRatio);
  }

  void _miniChanged() {
    if (!mounted || _pip.onAction != _miniAction) return;
    _syncMini();
    setState(() {});
  }

  void _miniAction(String action) {
    final player = _player;
    if (player == null) return;
    if (action == 'toggle' ||
        action == 'play' && !player.state.playing ||
        action == 'pause' && player.state.playing) {
      unawaited(_togglePlay());
    }
  }

  Future<void> _enterMini() async {
    if (_miniTransition || !_videoReady || !_pip.available || _pip.shown) {
      return;
    }
    _miniTransition = true;
    try {
      if (_fullscreen) {
        setState(() => _fullscreen = false);
        await _applyFullscreen(false);
      }
      if (!mounted) return;
      _miniRequested = true;
      _syncMini();
      await _pip.enter(_aspectRatio, frame: widget.store.miniWindow);
    } finally {
      _miniTransition = false;
      if (!mounted && _miniRequested && _pip.window) {
        unawaited(_restoreMini());
      }
    }
  }

  Future<void> _restoreMini() async {
    if (_miniTransition) return;
    _miniTransition = true;
    try {
      final frame = await _pip.exit();
      if (frame != null) {
        await widget.store.setMiniWindow(frame).catchError((Object _) {});
      }
    } finally {
      _miniTransition = false;
      _miniRequested = false;
    }
  }

  Future<void> _closeMini() async {
    if (_miniTransition) return;
    await _restoreMini();
    if (mounted) await Navigator.of(context).maybePop();
  }

  Widget _miniControls() => Stack(
    fit: StackFit.expand,
    children: [
      GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanStart: (_) =>
            unawaited(windowManager.startDragging().catchError((Object _) {})),
        onDoubleTap: () => unawaited(_restoreMini()),
      ),
      Positioned(
        top: 2,
        right: 2,
        child: Row(
          children: [
            _miniButton(Icons.open_in_full_rounded, '还原播放器', _restoreMini),
            _miniButton(Icons.close_rounded, '关闭直播', _closeMini),
          ],
        ),
      ),
      if (_videoReady)
        Align(
          alignment: Alignment.bottomCenter,
          child: StreamBuilder<bool>(
            stream: _player?.stream.playing,
            initialData: _player?.state.playing,
            builder: (context, snapshot) => _miniButton(
              snapshot.data == true
                  ? Icons.pause_rounded
                  : Icons.play_arrow_rounded,
              snapshot.data == true ? '暂停' : '播放',
              _togglePlay,
            ),
          ),
        )
      else if (_state == _LiveState.error)
        Center(
          child: _miniButton(
            Icons.refresh_rounded,
            '重新连接',
            () async => _reconnect(),
          ),
        ),
    ],
  );

  Widget _miniButton(
    IconData icon,
    String tooltip,
    Future<void> Function() action,
  ) => IconButton.filledTonal(
    style: IconButton.styleFrom(
      backgroundColor: Colors.black54,
      foregroundColor: Colors.white,
    ),
    icon: Icon(icon, size: 19),
    tooltip: tooltip,
    onPressed: () => unawaited(action()),
  );

  Future<void> _togglePlay() async {
    final player = _player;
    if (player == null) return;
    try {
      await player.playOrPause();
    } catch (_) {}
  }

  void _reconnect() {
    if (_state == _LiveState.loading) return;
    unawaited(_connect());
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    final mini = _pip.shown && _pip.onAction == _miniAction;
    final desktopMini = mini && _pip.window;
    return PopScope(
      canPop: !_fullscreen && !desktopMini,
      onPopInvokedWithResult: (popped, _) {
        if (popped) return;
        if (desktopMini) {
          unawaited(_restoreMini());
        } else if (_fullscreen) {
          _toggleFullscreen();
        }
      },
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(
            LogicalKeyboardKey.f11,
            includeRepeats: false,
          ): () {
            if (!mini) _toggleFullscreen();
          },
          const SingleActivator(
            LogicalKeyboardKey.space,
            includeRepeats: false,
          ): () =>
              unawaited(_togglePlay()),
        },
        child: Focus(
          autofocus: true,
          child: Scaffold(
            backgroundColor: Colors.black,
            body: Stack(
              fit: StackFit.expand,
              children: [
                if (controller != null)
                  GestureDetector(
                    key: ObjectKey(controller),
                    behavior: HitTestBehavior.opaque,
                    onTap: mini
                        ? null
                        : () => setState(() => _showControls = !_showControls),
                    onDoubleTap: mini ? null : _toggleFullscreen,
                    child: Video(
                      key: ObjectKey(controller),
                      controller: controller,
                      controls: NoVideoControls,
                      fill: Colors.black,
                      fit: BoxFit.contain,
                      pauseUponEnteringBackgroundMode: false,
                    ),
                  ),
                if (!mini &&
                    (_showControls ||
                        !_fullscreen ||
                        _state != _LiveState.playing))
                  SafeArea(
                    bottom: false,
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: _topBar(),
                    ),
                  ),
                if ((!mini || _pip.window) && _state == _LiveState.loading)
                  const Center(
                    child: CircularProgressIndicator(color: Colors.white),
                  ),
                if (!mini && _state == _LiveState.error) _errorView(),
                if (_player case final Player player
                    when !mini && _state == _LiveState.playing)
                  StreamBuilder<bool>(
                    stream: player.stream.buffering,
                    initialData: player.state.buffering,
                    builder: (context, snapshot) => snapshot.data == true
                        ? const IgnorePointer(
                            child: Center(child: CircularProgressIndicator()),
                          )
                        : const SizedBox.shrink(),
                  ),
                if (_chat case final LiveChat chat
                    when !mini && _showChat && _state == _LiveState.playing)
                  SafeArea(
                    child: Align(
                      alignment: const Alignment(-0.9, 0.65),
                      child: LiveChatOverlay(key: ObjectKey(chat), chat: chat),
                    ),
                  ),
                if (_player != null &&
                    _state == _LiveState.playing &&
                    _showControls)
                  Align(alignment: Alignment.bottomCenter, child: _controls()),
                if (desktopMini) _miniControls(),
                if (mini && Platform.isIOS && _pip.systemWindowActive)
                  Center(
                    child: FilledButton(
                      onPressed: () => unawaited(_pip.enter(_aspectRatio)),
                      child: const Text('返回播放器'),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _topBar() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
    child: Row(
      children: [
        IconButton(
          onPressed: () => Navigator.of(context).maybePop(),
          icon: const Icon(Icons.arrow_back_rounded),
          color: Colors.white,
          tooltip: '返回',
        ),
        Expanded(
          child: Text(
            '${widget.sourceName} · ${widget.room.name}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        if (_videoReady && !_television && _pip.available)
          IconButton(
            onPressed: () => unawaited(_enterMini()),
            icon: const Icon(Icons.picture_in_picture_alt_rounded),
            color: Colors.white,
            tooltip: '小窗播放',
          ),
        if (!_television)
          IconButton(
            onPressed: _toggleFullscreen,
            icon: Icon(_fullscreen ? Icons.fullscreen_exit : Icons.fullscreen),
            color: Colors.white,
            tooltip: _fullscreen
                ? '退出全屏'
                : desktopPlatform
                ? '全屏'
                : '横屏播放',
          ),
      ],
    ),
  );

  Widget _controls() => SafeArea(
    top: false,
    child: Container(
      margin: const EdgeInsets.all(16),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: const Color(0xE6202226),
        border: Border.all(color: Colors.white24),
        boxShadow: const [
          BoxShadow(
            color: Colors.black38,
            blurRadius: 16,
            offset: Offset(0, 4),
          ),
        ],
        borderRadius: BorderRadius.circular(18),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          StreamBuilder<bool>(
            stream: _player?.stream.playing,
            initialData: _player?.state.playing ?? false,
            builder: (context, snapshot) => IconButton.filled(
              style: IconButton.styleFrom(
                backgroundColor: Colors.white,
                foregroundColor: Colors.black,
              ),
              onPressed: _togglePlay,
              icon: Icon(
                snapshot.data == true
                    ? Icons.pause_rounded
                    : Icons.play_arrow_rounded,
              ),
              color: Colors.black,
              tooltip: snapshot.data == true ? '暂停' : '播放',
            ),
          ),
          IconButton(
            onPressed: () {
              setState(() => _muted = !_muted);
              final volume = _player?.setVolume(_muted ? 0 : 100);
              unawaited(volume?.catchError((Object _) {}));
            },
            icon: Icon(_muted ? Icons.volume_off : Icons.volume_up),
            color: Colors.white,
            tooltip: _muted ? '取消静音' : '静音',
          ),
          if (_chat != null)
            IconButton(
              onPressed: () => setState(() => _showChat = !_showChat),
              icon: Icon(_showChat ? Icons.chat : Icons.chat_outlined),
              color: Colors.white,
              tooltip: _showChat ? '隐藏直播弹幕' : '显示直播弹幕',
            ),
          if (_streams.length > 1)
            PopupMenuButton<LiveMedia>(
              tooltip: '切换清晰度或线路',
              icon: const Icon(Icons.tune_rounded, color: Colors.white),
              initialValue: _current,
              onSelected: _switchStream,
              itemBuilder: (context) => [
                for (final (index, stream) in _streams.indexed)
                  PopupMenuItem(
                    value: stream,
                    child: Text(
                      stream.quality > 0
                          ? '${stream.quality}p · 线路 ${index + 1}'
                          : index == 0
                          ? '默认线路'
                          : '线路 ${index + 1}',
                    ),
                  ),
              ],
            ),
          IconButton(
            onPressed: _reconnect,
            icon: const Icon(Icons.refresh_rounded),
            color: Colors.white,
            tooltip: '重连',
          ),
        ],
      ),
    ),
  );

  Widget _errorView() => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.live_tv_rounded, size: 56, color: Colors.white70),
          const SizedBox(height: 12),
          Text(
            _error,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white, fontSize: 16),
          ),
          const SizedBox(height: 16),
          FilledButton.tonalIcon(
            onPressed: _reconnect,
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('重连'),
          ),
        ],
      ),
    ),
  );
}
