import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:window_manager/window_manager.dart';

import '../../app_device.dart';
import '../../core_bridge.dart';
import '../../crash_reporter.dart';
import '../../local_store.dart';
import '../../picture_in_picture.dart';
import '../../playback_session.dart'
    show audioOnly, videoAspectRatio, videoDisplaySize;
import '../../models.dart';
import '../app_scope.dart';
import '../player/window_fullscreen.dart';
import '../theme/motion.dart';
import 'live_chat_overlay.dart';
import 'live_playback_watchdog.dart';
import 'live_recorder.dart';

class LivePlayerPage extends StatefulWidget {
  const LivePlayerPage({
    super.key,
    required this.store,
    required this.source,
    required this.sourceName,
    required this.room,
    this.directMedia,
    this.statusWarning,
    this.onStarted,
  });

  final LocalStore store;
  final String source;
  final String sourceName;
  final LiveRoom room;
  final LiveMedia? directMedia;
  final String? statusWarning;
  final VoidCallback? onStarted;

  @override
  State<LivePlayerPage> createState() => _LivePlayerPageState();
}

String? liveRoomShareUrl(String source, LiveRoom room) {
  final share = room.shareUrl.trim();
  if (share.isNotEmpty) return share;
  final id = room.id.trim();
  if (id.isEmpty) return null;
  final template = switch (source) {
    'bilibili' || 'bililive' => 'https://live.bilibili.com/{id}',
    'huyalive' => 'https://www.huya.com/{id}',
    'douyuchat' => 'https://www.douyu.com/{id}',
    'douyinlive' => 'https://live.douyin.com/{id}',
    'kuaishoulive' => 'https://live.kuaishou.com/u/{id}',
    'picartolive' => 'https://picarto.tv/{id}',
    _ => null,
  };
  return template?.replaceAll('{id}', id);
}

String liveErrorMessage(Object error, String fallback) {
  final message = switch (error) {
    AppFailure(:final message) => message,
    TimeoutException() => '请求超时',
    SocketException() => '直播请求连接失败',
    UnsupportedError(:final message) => message ?? fallback,
    _ => fallback,
  };
  final cleaned = message
      .replaceAll(
        RegExp(
          r"""\b(?:https?|rtmps?|wss?)://[^\s'"<>]+""",
          caseSensitive: false,
        ),
        '[地址已隐藏]',
      )
      .replaceAll(
        RegExp(
          r'\b(?:authorization|cookie|set-cookie)\s*:\s*[^\r\n]+',
          caseSensitive: false,
        ),
        '[凭据已隐藏]',
      )
      .replaceAll(
        RegExp(
          r'\b(?:token|access_token|refresh_token|password|signature|api_key)\s*=\s*[^\s,;]+',
          caseSensitive: false,
        ),
        '[凭据已隐藏]',
      )
      .trim();
  return cleaned.isEmpty
      ? fallback
      : String.fromCharCodes(cleaned.runes.take(300));
}

enum _LiveState { loading, playing, error }

class _AudioOnlyStream implements Exception {
  const _AudioOnlyStream();
}

class _LivePlayerPageState extends State<LivePlayerPage> {
  late final AppRepository _repository;
  Player? _player;
  VideoController? _controller;
  StreamSubscription<String>? _errorSub;
  StreamSubscription<bool>? _completedSub;
  StreamSubscription<bool>? _playingSub;
  StreamSubscription<VideoParams>? _paramsSub;
  final _pip = PictureInPicture.instance;
  bool _miniTransition = false;
  bool _miniRequested = false;
  bool _television = false;

  bool get _videoReady =>
      _state == _LiveState.playing && _player != null && !_playingAudioOnly;
  double get _aspectRatio {
    final params = _player?.state.videoParams;
    return params == null ? 16 / 9 : videoAspectRatio(params) ?? 16 / 9;
  }

  bool get _portraitStream =>
      _player?.state.videoParams != null && _aspectRatio < 1;

  _LiveState _state = _LiveState.loading;
  String _error = '';
  String? _qualityError;
  bool _superChatAvailable = false;
  bool _showSuperChat = false;
  Timer? _superChatTimer;
  bool _pollingSuperChat = false;
  final _seenSuperChats = <String>{};
  final _superChats = <LiveSuperChat>[];
  String? _superChatError;
  LiveRecorder? _recorder;
  int _generation = 0;
  bool _started = false;
  Completer<void>? _interrupted;
  List<LiveMedia> _streams = const [];
  LiveChat? _chat;
  bool _showChat = false;
  LiveMedia? _current;
  bool _playingAudioOnly = false;
  List<LiveQuality> _qualities = const [];
  String _quality = '';
  int _recoveries = 0;
  Timer? _watchdog;
  bool _userPaused = false;
  bool _fullscreen = false;
  bool _recorded = false;
  bool _muted = false;
  bool _showControls = true;
  bool? _recording;

  static const _accent = Color(0xFF5EE6E1);
  static const _accentInk = Color(0xFF06302F);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _television = AppScope.of(context).television;
    if (_started) return;
    _started = true;
    _showChat = widget.store.playbackPreferences.danmaku;
    _repository = AppScope.of(context).repository;
    _pip.addListener(_miniChanged);
    _pip.onAction = _miniAction;
    unawaited(_connect());
    if (widget.directMedia == null) {
      unawaited(_loadQualities());
      unawaited(_loadSuperChat());
    }
  }

  Future<void> _loadQualities() async {
    try {
      final qualities = await _repository.liveQualities(
        widget.source,
        widget.room.id,
      );
      if (mounted) {
        setState(() {
          _qualities = qualities;
          _qualityError = null;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() => _qualityError = liveErrorMessage(error, '无法加载清晰度'));
      }
    }
  }

  Future<void> _loadSuperChat() async {
    if (_pollingSuperChat) return;
    _pollingSuperChat = true;
    try {
      final items = await _repository.liveSuperChats(
        widget.source,
        widget.room.id,
      );
      if (!mounted) return;
      setState(() {
        _superChatAvailable = items != null;
        _superChatError = null;
        for (final item in items ?? const <LiveSuperChat>[]) {
          if (_seenSuperChats.add(item.id)) _superChats.add(item);
        }
        while (_seenSuperChats.length > 200) {
          _seenSuperChats.remove(_seenSuperChats.first);
        }
        if (_superChats.length > 3) {
          _superChats.removeRange(0, _superChats.length - 3);
        }
      });
    } catch (error) {
      if (mounted) {
        setState(() => _superChatError = liveErrorMessage(error, '超级留言加载失败'));
      }
    } finally {
      _pollingSuperChat = false;
    }
  }

  void _toggleSuperChat() {
    setState(() => _showSuperChat = !_showSuperChat);
    _superChatTimer?.cancel();
    if (_showSuperChat) {
      unawaited(_loadSuperChat());
      _superChatTimer = Timer.periodic(const Duration(seconds: 10), (_) {
        final lifecycle = WidgetsBinding.instance.lifecycleState;
        if (lifecycle == null || lifecycle == AppLifecycleState.resumed) {
          unawaited(_loadSuperChat());
        }
      });
    }
  }

  Future<void> _toggleRecording() async {
    if (_recorder case final active?) {
      setState(() => _recording = false);
      try {
        await active.stop();
      } catch (_) {
        if (mounted) _notifyRecording('暂时无法停止录制');
      }
      return;
    }
    final current = _current;
    if (current == null || _state != _LiveState.playing) return;
    final recorder = LiveRecorder();
    setState(() => _recorder = recorder);
    try {
      final media = widget.directMedia == null
          ? await _repository.liveRecordingMedia(
              widget.source,
              widget.room.id,
              quality: _quality,
            )
          : null;
      if (!mounted) return;
      final stream = media == null
          ? current
          : [media, ...media.variants].where(_isPlayable).firstOrNull;
      if (stream == null) throw AppFailure('站源未返回可录制的直播线路');
      if (_recording == null) setState(() => _recording = true);
      final output = await recorder.record(stream, widget.room.name);
      if (!mounted) return;
      _notifyRecording(output == null ? '录像已停止，没有可保存的片段' : '录像已保存\n$output');
    } catch (error) {
      if (mounted) _notifyRecording(liveErrorMessage(error, '无法录制直播'));
    } finally {
      if (mounted) {
        setState(() {
          _recorder = null;
          _recording = null;
        });
      }
    }
  }

  void _notifyRecording(String message) => ScaffoldMessenger.of(
    context,
  ).showSnackBar(SnackBar(content: Text(message)));

  Future<void> _shareRoom() async {
    final url = liveRoomShareUrl(widget.source, widget.room);
    if (url == null || !mounted) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('此直播间没有可复制的网页链接')));
      }
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheet) {
        final theme = Theme.of(sheet);
        final colors = theme.colorScheme;
        return SafeArea(
          child: Container(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
            decoration: BoxDecoration(
              color: colors.surfaceContainerHigh,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(22),
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.room.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 10),
                SelectableText(
                  url,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: url));
                      if (sheet.mounted) Navigator.pop(sheet);
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('直播间链接已复制')),
                        );
                      }
                    },
                    icon: const Icon(Icons.copy_rounded, size: 18),
                    label: const Text('复制链接'),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  void dispose() {
    _generation++;
    _superChatTimer?.cancel();
    unawaited(_recorder?.stop().catchError((Object _) {}));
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
    _watchdog?.cancel();
    _watchdog = null;
    final interrupted = _interrupted;
    if (interrupted != null && !interrupted.isCompleted) interrupted.complete();
    _interrupted = null;
    final subscription = _errorSub;
    final completed = _completedSub;
    _completedSub = null;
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
    await completed?.cancel();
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
    _paramsSub = player.stream.videoParams.listen((_) {
      _syncMini();
      if (_fullscreen) unawaited(_applyFullscreen(true));
    });
    return player;
  }

  Future<void> _configureLive(Player player) async {
    final platform = player.platform;
    if (platform is! NativePlayer) return;
    await platform.setProperty('network-timeout', '20');
    await platform.setProperty('cache', 'yes');
    await platform.setProperty('cache-secs', '4');
    await platform.setProperty('cache-pause', 'yes');
    await platform.setProperty('demuxer-max-bytes', '16777216');
    if (Platform.isAndroid) {
      await platform.setProperty('hwdec', 'auto-safe');
      await platform.setProperty('vd-lavc-skiploopfilter', 'nonkey');
      await platform.setProperty('vd-lavc-fast', 'yes');
      await platform.setProperty('video-sync', 'audio');
      await platform.setProperty('framedrop', 'vo');
    }
  }

  Future<void> _connect({bool recover = false}) async {
    final generation = ++_generation;
    setState(() {
      _state = _LiveState.loading;
      _error = '';
    });
    try {
      final media =
          widget.directMedia ??
          await _repository.livePlayback(
            widget.source,
            widget.room.id,
            quality: _quality,
            recover: recover,
          );
      if (!mounted || generation != _generation) return;
      _chat = media.chat;
      final seen = <String>{};
      _streams = [
        for (final stream in [media, ...media.variants])
          if (_isPlayable(stream) && seen.add(stream.url)) stream,
      ];
      if (_current case final previous? when recover) {
        _streams = [
          ..._streams.where((stream) => stream.quality == previous.quality),
          ..._streams.where((stream) => stream.quality != previous.quality),
        ];
      }
      _streams = [
        ..._streams.where((stream) => !stream.likelyAudioOnly),
        ..._streams.where((stream) => stream.likelyAudioOnly),
      ];
      if (_streams.isEmpty && _chat != null) {
        setState(() {
          _showChat = true;
          _state = _LiveState.playing;
        });
        return;
      }
      final opened = await _tryStreams(_streams, generation);
      if (opened || !mounted || generation != _generation) return;
      if (_streams.isNotEmpty && _scheduleRecovery(generation)) return;
      _showError(_lineError(_streams));
    } catch (error) {
      if (!mounted || generation != _generation) return;
      final reason = liveErrorMessage(error, '无法获取直播地址');
      final temporary =
          error is TimeoutException ||
          error is SocketException ||
          RegExp(
            r'超时|连接失败|连接重置|timeout|temporarily unavailable|connection reset',
            caseSensitive: false,
          ).hasMatch(reason);
      if (temporary && _scheduleRecovery(generation)) return;
      _showError(reason);
    }
  }

  bool _isPlayable(LiveMedia stream) {
    final uri = Uri.tryParse(stream.url);
    return uri != null &&
        const {'http', 'https', 'rtmp', 'rtmps'}.contains(uri.scheme) &&
        uri.host.isNotEmpty;
  }

  String _lineError(List<LiveMedia> streams) =>
      streams.isEmpty ? '直播源未返回可用线路' : '播放器无法打开这 ${streams.length} 条直播线路';

  void _showError(String reason) {
    unawaited(_releasePlayer());
    setState(() {
      _state = _LiveState.error;
      _error = reason;
    });
    _syncMini();
  }

  Future<bool> _tryStreams(List<LiveMedia> streams, int generation) async {
    final discoveredAudio = <LiveMedia>[];
    for (final stream in streams) {
      try {
        if (await _open(
          stream,
          generation,
          acceptAudio: stream.likelyAudioOnly,
        )) {
          return true;
        }
      } on _AudioOnlyStream {
        discoveredAudio.add(stream);
      } catch (_) {
        // Keep credential-bearing playback URLs out of error messages.
      }
      if (!mounted || generation != _generation) return false;
    }
    for (final stream in discoveredAudio) {
      try {
        if (await _open(stream, generation, acceptAudio: true)) return true;
      } catch (_) {}
      if (!mounted || generation != _generation) return false;
    }
    return false;
  }

  void _switchStream(LiveMedia stream) {
    if (identical(stream, _current)) return;
    final generation = ++_generation;
    setState(() => _state = _LiveState.loading);
    unawaited(() async {
      final choices = [stream, ?_current];
      if (!await _tryStreams(choices, generation) &&
          mounted &&
          generation == _generation) {
        _showError(_lineError(choices));
      }
    }());
  }

  Future<void> _applyFullscreen(bool enabled) async {
    if (desktopPlatform) {
      await setWindowFullScreen(enabled);
      return;
    }
    if (enabled) {
      await AppDevice.setPlayerOrientation(
        _portraitStream
            ? PlayerOrientation.lockedPortrait
            : PlayerOrientation.lockedLandscape,
      );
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

  Future<bool> _open(
    LiveMedia media,
    int generation, {
    required bool acceptAudio,
  }) async {
    await _releasePlayer();
    if (!mounted || generation != _generation) return false;
    final player = _createPlayer();
    if (Platform.isWindows && player.platform is NativePlayer) {
      CrashReporter.noteWindowsPlayback(backend: 'mpv');
    }
    unawaited(_configureLive(player).catchError((Object _) {}));
    final controller = _controller!;
    final interrupted = _interrupted = Completer<void>();
    var failed = false;
    var opening = true;
    void failedStream() {
      if (!mounted || generation != _generation) return;
      failed = true;
      if (!interrupted.isCompleted) interrupted.complete();
      if (_state == _LiveState.playing && _scheduleRecovery(generation)) return;
      if (_state == _LiveState.playing) {
        setState(() {
          _state = _LiveState.error;
          _error = '直播已断开';
        });
        _syncMini();
      }
    }

    _errorSub = player.stream.error.listen((message) {
      if (message.trim().isNotEmpty) failedStream();
    });
    _completedSub = player.stream.completed.listen((ended) {
      if (ended) failedStream();
    });
    setState(() {});
    try {
      final audio = await Future.any<bool>([
        () async {
          await player.setVolume(_muted ? 0 : 100);
          await player.open(
            Media(
              media.url,
              httpHeaders: media.url.startsWith('http') ? media.headers : null,
            ),
          );
          return Future.any<bool>([
            controller.waitUntilFirstFrameRendered.then((_) => false),
            () async {
              final minimum = media.audioOnly
                  ? const Duration(milliseconds: 300)
                  : const Duration(seconds: 2);
              while (opening && !interrupted.isCompleted) {
                if (player.state.position >= minimum &&
                    (media.audioOnly || audioOnly(player.state.tracks))) {
                  if (!acceptAudio) throw const _AudioOnlyStream();
                  return true;
                }
                await Future<void>.delayed(const Duration(milliseconds: 150));
              }
              return false;
            }(),
          ]);
        }(),
        interrupted.future.then((_) => false),
      ]).timeout(const Duration(seconds: 12));
      opening = false;
      if (!mounted || generation != _generation || failed) return false;
      setState(() {
        _current = media;
        _playingAudioOnly = audio;
        _state = _LiveState.playing;
        _showControls = true;
      });
      _startWatchdog(player, generation, failedStream);
      if (Platform.isWindows) {
        unawaited(_recordWindowsPlayback(player, generation));
      }
      _syncMini();
      if (!_recorded) {
        _recorded = true;
        widget.onStarted?.call();
      }
      return true;
    } finally {
      opening = false;
      if (mounted &&
          generation == _generation &&
          _state != _LiveState.playing) {
        final release = _releasePlayer();
        setState(() {});
        await release;
      }
    }
  }

  Future<void> _recordWindowsPlayback(Player player, int generation) async {
    final platform = player.platform;
    if (platform is! NativePlayer) return;
    try {
      final requested = await platform.getProperty('hwdec');
      final active = await platform.getProperty('hwdec-current');
      if (!mounted ||
          generation != _generation ||
          !identical(player, _player)) {
        return;
      }
      CrashReporter.noteWindowsPlayback(
        backend: 'mpv',
        requestedDecoder: requested,
        activeDecoder: active,
      );
    } catch (_) {
      return;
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

  void _startWatchdog(Player player, int generation, VoidCallback onStall) {
    _watchdog?.cancel();
    _userPaused = false;
    final clock = Stopwatch()..start();
    final watchdog = LivePlaybackWatchdog();
    _watchdog = Timer.periodic(const Duration(seconds: 2), (timer) {
      if (!mounted ||
          generation != _generation ||
          _state != _LiveState.playing) {
        timer.cancel();
        return;
      }
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      final visible =
          lifecycle == null ||
          lifecycle == AppLifecycleState.resumed ||
          _pip.active;
      final health = watchdog.sample(
        clock.elapsed,
        player.state.position,
        active: visible && !_userPaused,
        buffering: player.state.buffering,
      );
      if (health == LivePlaybackHealth.stable) _recoveries = 0;
      if (health == LivePlaybackHealth.stalled) {
        timer.cancel();
        onStall();
      }
    });
  }

  Future<void> _togglePlay() async {
    final player = _player;
    if (player == null) return;
    try {
      final pause = player.state.playing;
      await player.playOrPause();
      if (identical(_player, player)) _userPaused = pause;
    } catch (_) {}
  }

  void _toggleControls() {
    if (!_videoReady || _television) return;
    setState(() => _showControls = !_showControls);
  }

  void _toggleMute() {
    setState(() => _muted = !_muted);
    final volume = _player?.setVolume(_muted ? 0 : 100);
    unawaited(volume?.catchError((Object _) {}));
  }

  void _toggleChat() => setState(() => _showChat = !_showChat);

  String get _statusLabel => switch (_state) {
    _LiveState.loading when _recoveries > 0 => '重连中',
    _LiveState.loading => '连接中',
    _LiveState.error => '连接失败',
    _LiveState.playing when _player == null => '仅弹幕',
    _LiveState.playing when _player!.state.buffering => '缓冲中',
    _LiveState.playing when !_player!.state.playing => '已暂停',
    _LiveState.playing when _playingAudioOnly => '纯音频',
    _LiveState.playing => '直播中',
  };

  String? get _qualityLabel {
    if (_playingAudioOnly) return '纯音频';
    if (_current case final current?) {
      if (current.qualityLabel.isNotEmpty) return current.qualityLabel;
      if (current.quality > 0) return '${current.quality}p';
    }
    for (final quality in _qualities) {
      if (quality.id == _quality) return quality.label;
    }
    return _qualities.isEmpty ? null : '自动';
  }

  int? get _lineIndex {
    final index = _streams.indexWhere((stream) => identical(stream, _current));
    return index < 0 ? null : index + 1;
  }

  String _streamTitle(LiveMedia stream, int index) {
    if (stream.qualityLabel.isNotEmpty) {
      return '${stream.qualityLabel} · 线路 ${index + 1}';
    }
    if (stream.quality > 0) return '${stream.quality}p · 线路 ${index + 1}';
    return index == 0 ? '默认线路' : '线路 ${index + 1}';
  }

  bool get _topVisible => _showControls || !_videoReady || _recorder != null;

  Duration get _controlFadeDuration => Motion.of(context, Motion.short);

  bool _scheduleRecovery(int generation) {
    if (_recoveries >= 2) return false;
    _recoveries++;
    setState(() => _state = _LiveState.loading);
    unawaited(_recoverStream(generation));
    return true;
  }

  Future<void> _recoverStream(int generation) async {
    await Future<void>.delayed(Duration(seconds: _recoveries));
    if (mounted && generation == _generation) {
      await _connect(recover: _current != null);
    }
  }

  void _reconnect() {
    if (_state == _LiveState.loading) return;
    _recoveries = 0;
    unawaited(_connect(recover: _current != null));
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    final videoParams = _player?.state.videoParams;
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
                    onTap: mini ? null : _toggleControls,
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
                if (_chat case final LiveChat chat
                    when !mini && _showChat && _state == _LiveState.playing)
                  LiveChatOverlay(
                    key: ObjectKey(chat),
                    chat: chat,
                    store: widget.store,
                    video: videoParams != null
                        ? videoDisplaySize(videoParams)
                        : null,
                  ),
                if (!mini)
                  SafeArea(
                    bottom: false,
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: ExcludeFocus(
                        excluding: !_topVisible,
                        child: AnimatedOpacity(
                          opacity: _topVisible ? 1 : 0,
                          duration: _controlFadeDuration,
                          child: IgnorePointer(
                            ignoring: !_topVisible,
                            child: StreamBuilder<bool>(
                              key: ObjectKey(_player),
                              stream: _player?.stream.playing,
                              builder: (context, _) => StreamBuilder<bool>(
                                stream: _player?.stream.buffering,
                                builder: (context, _) => _topBar(),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                if ((!mini || _pip.window) && _state == _LiveState.loading)
                  _progressView(mini ? null : _statusLabel),
                if (!mini && _state == _LiveState.error) _errorView(),
                if (!mini && _state == _LiveState.playing && _playingAudioOnly)
                  const Center(child: _AudioOnlyBadge()),
                if (_player case final Player player
                    when !mini && _state == _LiveState.playing)
                  StreamBuilder<bool>(
                    stream: player.stream.buffering,
                    initialData: player.state.buffering,
                    builder: (context, snapshot) => snapshot.data == true
                        ? _progressView('缓冲中', audio: _playingAudioOnly)
                        : const SizedBox.shrink(),
                  ),
                if (!mini && _showSuperChat)
                  SafeArea(
                    child: Align(
                      alignment: const Alignment(0.85, 0.3),
                      child: _superChatPanel(),
                    ),
                  ),
                if (!mini && _player != null && _state == _LiveState.playing)
                  SafeArea(
                    top: false,
                    child: Align(
                      alignment: Alignment.bottomCenter,
                      child: ExcludeFocus(
                        excluding: !_showControls,
                        child: AnimatedOpacity(
                          opacity: _showControls ? 1 : 0,
                          duration: _controlFadeDuration,
                          child: IgnorePointer(
                            ignoring: !_showControls,
                            child: _controls(),
                          ),
                        ),
                      ),
                    ),
                  ),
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

  Widget _topBar() => Container(
    width: double.infinity,
    padding: const EdgeInsets.fromLTRB(4, 2, 4, 14),
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Colors.black.withValues(alpha: .78),
          Colors.black.withValues(alpha: .38),
          Colors.transparent,
        ],
        stops: const [0, .6, 1],
      ),
    ),
    child: FocusTraversalGroup(
      policy: WidgetOrderTraversalPolicy(),
      child: Row(
        children: [
          _barIcon(
            Icons.arrow_back_rounded,
            '返回',
            () => Navigator.of(context).maybePop(),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.room.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 3),
                Row(
                  mainAxisSize: MainAxisSize.max,
                  children: [
                    Flexible(
                      child: Text(
                        widget.sourceName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      _statusLabel,
                      style: const TextStyle(
                        color: _accent,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (_recorder != null) ...[
            const SizedBox(width: 4),
            if (_recording == true) _recBadge(),
            _barIcon(
              Icons.stop_circle_rounded,
              '停止录制',
              () => unawaited(_toggleRecording()),
            ),
          ] else if (_state == _LiveState.playing && _current != null)
            _barIcon(
              Icons.fiber_manual_record_outlined,
              '录制直播',
              () => unawaited(_toggleRecording()),
            ),
          if (_videoReady && !_television && _pip.available)
            _barIcon(
              Icons.picture_in_picture_alt_rounded,
              '小窗播放',
              () => unawaited(_enterMini()),
            ),
          if (liveRoomShareUrl(widget.source, widget.room) != null)
            _barIcon(
              Icons.share_rounded,
              '分享直播间',
              () => unawaited(_shareRoom()),
            ),
          if (_superChatAvailable || _superChatError != null)
            _barIcon(
              _showSuperChat ? Icons.star_rounded : Icons.star_border_rounded,
              _showSuperChat ? '隐藏超级留言' : '查看超级留言',
              _toggleSuperChat,
            ),
        ],
      ),
    ),
  );

  Widget _barIcon(IconData icon, String label, VoidCallback onTap) =>
      IconButton(
        onPressed: onTap,
        tooltip: label,
        style: IconButton.styleFrom(
          backgroundColor: Colors.black.withValues(alpha: .32),
          foregroundColor: Colors.white,
          minimumSize: const Size(40, 40),
          maximumSize: const Size(40, 40),
          padding: EdgeInsets.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          visualDensity: VisualDensity.compact,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        icon: Icon(icon, size: 21),
      );

  Widget _recBadge() => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: const Color(0xE6D32F2F),
      borderRadius: BorderRadius.circular(6),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: const BoxDecoration(
            color: Colors.white,
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 4),
        const Text(
          'REC',
          style: TextStyle(
            color: Colors.white,
            fontSize: 10,
            fontWeight: FontWeight.w800,
            letterSpacing: .6,
          ),
        ),
      ],
    ),
  );

  Widget _controls() => Container(
    width: double.infinity,
    padding: const EdgeInsets.fromLTRB(12, 24, 12, 10),
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.bottomCenter,
        end: Alignment.topCenter,
        colors: [
          Colors.black.withValues(alpha: .82),
          Colors.black.withValues(alpha: .42),
          Colors.transparent,
        ],
        stops: const [0, .55, 1],
      ),
    ),
    child: FocusTraversalGroup(
      policy: WidgetOrderTraversalPolicy(),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final showStream =
              _qualityLabel != null ||
              _qualityError != null ||
              _lineIndex != null;
          if (constraints.maxWidth >= 600) {
            return Row(
              spacing: 12,
              children: [
                _primaryControls(),
                Expanded(
                  child: showStream
                      ? Align(
                          alignment: AlignmentDirectional.centerEnd,
                          heightFactor: 1,
                          child: _qualityLineStrip(),
                        )
                      : const SizedBox.shrink(),
                ),
                _sessionControls(),
              ],
            );
          }
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (showStream) ...[
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: _qualityLineStrip(),
                ),
                const SizedBox(height: 8),
              ],
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                runSpacing: 6,
                children: [_primaryControls(), _sessionControls()],
              ),
            ],
          );
        },
      ),
    ),
  );

  Widget _qualityLineStrip() => Wrap(
    alignment: WrapAlignment.end,
    crossAxisAlignment: WrapCrossAlignment.center,
    spacing: 8,
    runSpacing: 6,
    children: [
      if (_qualityLabel != null || _qualityError != null) _qualityPill(),
      if (_lineIndex != null) _linePill(),
    ],
  );

  Widget _qualityPill() {
    if (_qualityError case final error?) {
      return Tooltip(
        message: error,
        child: _pill(
          onTap: _loadQualities,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.error_outline_rounded,
                size: 14,
                color: Colors.white70,
              ),
              const SizedBox(width: 5),
              const Text('清晰度加载失败'),
              const SizedBox(width: 5),
              const Icon(Icons.refresh_rounded, size: 14, color: _accent),
            ],
          ),
        ),
      );
    }
    final label = '画质 ${_qualityLabel ?? '自动'}';
    if (_qualities.isEmpty) {
      return _pill(
        child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
      );
    }
    return PopupMenuButton<String>(
      tooltip: '选择清晰度',
      position: PopupMenuPosition.over,
      initialValue: _quality,
      onSelected: (id) {
        if (id == _quality) return;
        _quality = id;
        _recoveries = 0;
        unawaited(_connect());
      },
      itemBuilder: (_) => [
        const PopupMenuItem(value: '', child: Text('自动')),
        for (final quality in _qualities)
          PopupMenuItem(value: quality.id, child: Text(quality.label)),
      ],
      child: _pill(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
            const SizedBox(width: 3),
            const Icon(
              Icons.arrow_drop_down_rounded,
              size: 16,
              color: Colors.white70,
            ),
          ],
        ),
      ),
    );
  }

  Widget _linePill() {
    final label = '线路 $_lineIndex';
    if (_streams.length <= 1) return _pill(child: Text(label));
    return PopupMenuButton<LiveMedia>(
      tooltip: '切换线路',
      position: PopupMenuPosition.over,
      initialValue: _current,
      onSelected: _switchStream,
      itemBuilder: (_) => [
        for (final (index, stream) in _streams.indexed)
          PopupMenuItem(
            value: stream,
            child: Text(_streamTitle(stream, index)),
          ),
      ],
      child: _pill(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
            const SizedBox(width: 3),
            const Icon(
              Icons.arrow_drop_down_rounded,
              size: 16,
              color: Colors.white70,
            ),
          ],
        ),
      ),
    );
  }

  Widget _pill({required Widget child, VoidCallback? onTap}) {
    final pill = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: .10),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: Colors.white.withValues(alpha: .16)),
      ),
      child: DefaultTextStyle(
        style: const TextStyle(
          color: Colors.white,
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
        child: child,
      ),
    );
    if (onTap == null) return pill;
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      canRequestFocus: true,
      focusColor: Colors.white.withValues(alpha: .10),
      onTap: onTap,
      child: pill,
    );
  }

  Widget _primaryControls() => Wrap(
    alignment: WrapAlignment.center,
    crossAxisAlignment: WrapCrossAlignment.center,
    spacing: 6,
    runSpacing: 6,
    children: [
      StreamBuilder<bool>(
        stream: _player?.stream.playing,
        initialData: _player?.state.playing ?? false,
        builder: (context, snapshot) => _roundButton(
          icon: snapshot.data == true
              ? Icons.pause_rounded
              : Icons.play_arrow_rounded,
          label: snapshot.data == true ? '暂停' : '播放',
          filled: true,
          onTap: _togglePlay,
        ),
      ),
      _roundButton(
        icon: _muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
        label: _muted ? '取消静音' : '静音',
        onTap: _toggleMute,
      ),
      if (_chat != null)
        _roundButton(
          icon: _showChat ? Icons.chat_rounded : Icons.chat_outlined,
          label: _showChat ? '隐藏直播弹幕' : '显示直播弹幕',
          onTap: _toggleChat,
        ),
    ],
  );

  Widget _sessionControls() => Wrap(
    alignment: WrapAlignment.end,
    crossAxisAlignment: WrapCrossAlignment.center,
    spacing: 6,
    children: [
      _roundButton(icon: Icons.refresh_rounded, label: '重连', onTap: _reconnect),
      if (!_television)
        _roundButton(
          icon: _fullscreen
              ? Icons.fullscreen_exit_rounded
              : Icons.fullscreen_rounded,
          label: _fullscreen
              ? '退出全屏'
              : desktopPlatform
              ? '全屏'
              : _portraitStream
              ? '竖屏全屏'
              : '横屏播放',
          onTap: _toggleFullscreen,
        ),
    ],
  );

  Widget _roundButton({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool filled = false,
  }) => IconButton(
    onPressed: onTap,
    tooltip: label,
    style: IconButton.styleFrom(
      backgroundColor: filled ? _accent : Colors.white.withValues(alpha: .12),
      foregroundColor: filled ? _accentInk : Colors.white,
      minimumSize: const Size(48, 48),
      maximumSize: const Size(48, 48),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.compact,
      side: filled
          ? BorderSide.none
          : BorderSide(color: Colors.white.withValues(alpha: .16)),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ),
    icon: Icon(icon, size: 22),
  );

  Widget _superChatPanel() {
    return IgnorePointer(
      child: Container(
        width: 240,
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.75),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_superChatError case final error?)
              Text(error, style: const TextStyle(color: Colors.white))
            else if (_superChats.isEmpty)
              const Text('暂无超级留言', style: TextStyle(color: Colors.white70)),
            for (final item in _superChats)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text(
                  [
                    item.amount,
                    item.user,
                    item.text,
                  ].where((part) => part.isNotEmpty).join(' · '),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.amberAccent),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _progressView(String? label, {bool audio = false}) => IgnorePointer(
    child: Align(
      alignment: audio ? const Alignment(0, .34) : Alignment.center,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: const Color(0xD9182328),
          borderRadius: BorderRadius.circular(18),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(
                  color: _accent,
                  strokeWidth: 2,
                ),
              ),
              if (label != null) ...[
                const SizedBox(width: 8),
                Text(label, style: const TextStyle(color: Colors.white)),
              ],
            ],
          ),
        ),
      ),
    ),
  );

  Widget _errorView() => SafeArea(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(20, 72, 20, 12),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.signal_wifi_off_rounded,
                  size: 36,
                  color: _accent,
                ),
                const SizedBox(height: 12),
                Text(
                  _error,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 16),
                ),
                if (widget.statusWarning case final warning?) ...[
                  const SizedBox(height: 6),
                  Text(
                    warning,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white70),
                  ),
                ],
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: _reconnect,
                  style: FilledButton.styleFrom(
                    backgroundColor: _accent,
                    foregroundColor: _accentInk,
                  ),
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('重新连接'),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class _AudioOnlyBadge extends StatelessWidget {
  const _AudioOnlyBadge();

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
    decoration: BoxDecoration(
      color: Colors.black.withValues(alpha: .45),
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: Colors.white.withValues(alpha: .14)),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: const [
        Icon(Icons.graphic_eq_rounded, color: _LivePlayerPageState._accent),
        SizedBox(width: 8),
        Text(
          '纯音频直播',
          style: TextStyle(
            color: Colors.white,
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    ),
  );
}
