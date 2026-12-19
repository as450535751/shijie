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
import 'live_channel_switcher.dart';
import 'live_chat_overlay.dart';
import 'live_library.dart';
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
    this.onChannelStarted,
    this.channels = const [],
  });

  final LocalStore store;
  final String source;
  final String sourceName;
  final LiveRoom room;
  final LiveMedia? directMedia;
  final String? statusWarning;
  final VoidCallback? onStarted;
  final ValueChanged<LiveChannel>? onChannelStarted;
  final List<LiveChannel> channels;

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

enum _LiveFailure { unknown, network, ended, line, drm }

enum _LiveGesture { brightness, volume }

class _AudioOnlyStream implements Exception {
  const _AudioOnlyStream();
}

class _LivePlayerPageState extends State<LivePlayerPage>
    with WidgetsBindingObserver {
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
  _LiveFailure _streamFailure = _LiveFailure.unknown;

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
  static const _maxRecoveries = 5;
  String _errorHint = '';
  Timer? _watchdog;
  bool _userPaused = false;
  bool _fullscreen = false;
  bool _recorded = false;
  bool _muted = false;
  double _volume = 100;
  bool _showControls = true;
  bool? _recording;
  BoxFit _fit = BoxFit.contain;
  bool _controlsLocked = false;
  bool? _portraitOverride;
  bool _backgroundAudio = false;
  bool _resumeAfterBackground = false;
  Timer? _sleepTimer;
  int _sleepMinutes = 0;
  Timer? _channelInputTimer;
  String _channelInput = '';
  _LiveGesture? _gesture;
  double? _gestureValue;
  double _gesturePending = 0;
  double _volumeBeforeGesture = 100;
  bool _brightnessAdjusted = false;
  String _toastMessage = '';
  Timer? _toastTimer;

  static const _accent = Color(0xFF5EE6E1);
  static const _accentInk = Color(0xFF06302F);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _television = AppScope.of(context).television;
    if (_started) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    _showChat = widget.store.playbackPreferences.danmaku;
    _repository = AppScope.of(context).repository;
    _pip.addListener(_miniChanged);
    _pip.onAction = _miniAction;
    final saved = _roomPreference();
    if (saved['quality'] case final String quality) _quality = quality;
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
      if (!mounted) return;
      final initialQuality = _quality;
      var chosen = _quality;
      if (chosen.isEmpty && qualities.isNotEmpty) {
        final preference = widget.store.liveLibrary['qualityPreference'];
        if (preference == 'highest') {
          chosen = qualities
              .reduce((a, b) => a.rank >= b.rank ? a : b)
              .id;
        } else if (preference == 'lowest') {
          chosen = qualities
              .reduce((a, b) => a.rank <= b.rank ? a : b)
              .id;
        }
      }
      setState(() {
        _qualities = qualities;
        _qualityError = null;
        _quality = chosen;
      });
      if (chosen.isNotEmpty && chosen != _qualifiedBefore(qualities)) {
        unawaited(_rememberRoom(quality: chosen));
      }
      if (chosen != initialQuality) {
        _recoveries = 0;
        unawaited(_connect());
      }
    } catch (error) {
      if (mounted) {
        setState(() => _qualityError = liveErrorMessage(error, '无法加载清晰度'));
      }
    }
  }

  String _qualifiedBefore(List<LiveQuality> qualities) {
    final saved = _roomPreference()['quality'];
    return saved is String ? saved : '';
  }

  String get _roomKey => '${widget.source}:${widget.room.id}';

  Map<String, dynamic> _roomPreference() {
    final all = widget.store.liveLibrary['roomSettings'];
    if (all is! Map) return const {};
    final entry = all[_roomKey];
    return entry is Map ? Map<String, dynamic>.from(entry) : const {};
  }

  Future<void> _rememberRoom({String? quality, String? line}) async {
    if (widget.store.locked) return;
    try {
      await widget.store.updateLiveLibrary((data) {
        final all = data['roomSettings'] is Map
            ? Map<String, Object?>.from(data['roomSettings'] as Map)
            : <String, Object?>{};
        final current = all[_roomKey] is Map
            ? Map<String, Object?>.from(all[_roomKey] as Map)
            : <String, Object?>{};
        if (quality != null) current['quality'] = quality;
        if (line != null) current['line'] = line;
        all[_roomKey] = current;
        return {...data, 'roomSettings': all};
      });
    } catch (_) {}
  }

  LiveChannel _selfChannel() => LiveChannel(
    widget.source,
    widget.sourceName,
    widget.room,
    url: widget.directMedia?.url ?? '',
    headers: widget.directMedia?.headers ?? const {},
  );

  List<LiveChannel> _switchableChannels() {
    final self = _selfChannel();
    final list = widget.channels.isEmpty
        ? <LiveChannel>[self]
        : [...widget.channels];
    if (!list.any((channel) => channel.key == self.key)) list.insert(0, self);
    return list;
  }

  Map<String, List<LiveChannel>> _channelGroups() {
    final library = widget.store.liveLibrary;
    final current = _switchableChannels();
    final favorites = LiveChannel.read(library['favorites']);
    final history = LiveChannel.read(library['history']);
    final imports = LiveChannel.read(library['imports']);
    return {
      '频道': current,
      if (favorites.isNotEmpty) '收藏': favorites,
      if (history.isNotEmpty) '历史': history,
      if (imports.isNotEmpty) '导入': imports,
    };
  }

  Future<void> _openChannelSwitcher() async {
    final selected = await showLiveChannelSwitcher(
      context,
      groups: _channelGroups(),
      playingKey: _selfChannel().key,
    );
    if (selected != null && mounted) _switchToChannel(selected);
  }

  void _switchToChannel(LiveChannel channel) {
    if (channel.key == _selfChannel().key) return;
    final form = AppScope.formFactorOf(context);
    final navigator = Navigator.of(
      context,
      rootNavigator: form == FormFactor.phone || form == FormFactor.television,
    );
    unawaited(
      navigator.pushReplacement<void, void>(
        MaterialPageRoute<void>(
          builder: (_) => LivePlayerPage(
            store: widget.store,
            source: channel.source,
            sourceName: channel.sourceName,
            room: channel.room,
            directMedia: channel.url.isEmpty
                ? null
                : LiveMedia(url: channel.url, headers: channel.headers),
            channels: widget.channels,
            onChannelStarted: widget.onChannelStarted,
          ),
        ),
      ),
    );
  }

  void _switchRelative(int delta) {
    final list = _switchableChannels();
    if (list.length <= 1) return;
    final key = _selfChannel().key;
    final index = list.indexWhere((channel) => channel.key == key);
    final next = ((index < 0 ? 0 : index) + delta) % list.length;
    _switchToChannel(list[next < 0 ? next + list.length : next]);
  }

  void _nextFavorite() {
    final favorites = LiveChannel.read(
      widget.store.liveLibrary['favorites'],
    );
    if (favorites.isEmpty) {
      _snack('还没有收藏的直播频道');
      return;
    }
    final key = _selfChannel().key;
    final index = favorites.indexWhere((channel) => channel.key == key);
    _switchToChannel(favorites[(index + 1) % favorites.length]);
  }

  void _snack(String message) {
    if (!mounted) return;
    _toastTimer?.cancel();
    setState(() => _toastMessage = message);
    _toastTimer = Timer(const Duration(seconds: 3), () {
      if (mounted && _toastMessage == message) {
        setState(() => _toastMessage = '');
      }
    });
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

  void _notifyRecording(String message) => _snack(message);

  Future<void> _shareRoom() async {
    final url = liveRoomShareUrl(widget.source, widget.room);
    if (url == null || !mounted) {
      if (mounted) _snack('此直播间没有可复制的网页链接');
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
                      if (mounted) _snack('直播间链接已复制');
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
    WidgetsBinding.instance.removeObserver(this);
    _sleepTimer?.cancel();
    _channelInputTimer?.cancel();
    _toastTimer?.cancel();
    if (_brightnessAdjusted) unawaited(AppDevice.resetBrightness());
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

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      final player = _player;
      if (player == null || _state != _LiveState.playing) return;
      if (_backgroundAudio) {
        unawaited(player.play().catchError((Object _) {}));
      } else if (player.state.playing) {
        _resumeAfterBackground = true;
        unawaited(player.pause().catchError((Object _) {}));
      }
    } else if (state == AppLifecycleState.resumed && _resumeAfterBackground) {
      _resumeAfterBackground = false;
      unawaited(_player?.play().catchError((Object _) {}));
    }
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
      final savedLine = _roomPreference()['line'];
      if (savedLine is String && savedLine.isNotEmpty) {
        final preferred = _streams
            .where((stream) => _lineSignature(stream) == savedLine)
            .toList();
        if (preferred.isNotEmpty) {
          _streams = [
            ...preferred,
            ..._streams.where(
              (stream) => _lineSignature(stream) != savedLine,
            ),
          ];
        }
      }
      if (_streams.isEmpty && _chat != null) {
        setState(() {
          _showChat = true;
          _state = _LiveState.playing;
        });
        return;
      }
      _streamFailure = _LiveFailure.unknown;
      final opened = await _tryStreams(_streams, generation);
      if (opened || !mounted || generation != _generation) return;
      final failureKind = _streamFailure == _LiveFailure.unknown
          ? _LiveFailure.line
          : _streamFailure;
      if (failureKind != _LiveFailure.drm &&
          _streams.isNotEmpty &&
          _scheduleRecovery(generation, failureKind)) {
        return;
      }
      _showError(_lineError(_streams), kind: failureKind);
    } catch (error) {
      if (!mounted || generation != _generation) return;
      final reason = liveErrorMessage(error, '无法获取直播地址');
      final kind = _classifyFailure(reason);
      final temporary =
          kind == _LiveFailure.network ||
          error is TimeoutException ||
          error is SocketException ||
          RegExp(
            r'超时|连接失败|连接重置|timeout|temporarily unavailable|connection reset',
            caseSensitive: false,
          ).hasMatch(reason);
      if (temporary &&
          _scheduleRecovery(
            generation,
            _LiveFailure.network,
          )) {
        return;
      }
      _showError(reason, kind: kind);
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

  String _lineSignature(LiveMedia stream) =>
      '${stream.quality}|${stream.qualityLabel}';

  _LiveFailure _classifyFailure(String message) {
    final lower = message.toLowerCase();
    if (RegExp(
      r'drm|decrypt|decryption|版权|加密|解密|无法解码|protected|(?:unsupported|not supported).*(?:codec|video|audio|format)',
    ).hasMatch(lower)) {
      return _LiveFailure.drm;
    }
    if (RegExp(
      r'timeout|timed out|超时|socket|连接失败|连接重置|connection reset|network|网络|offline|temporarily unavailable',
    ).hasMatch(lower)) {
      return _LiveFailure.network;
    }
    if (RegExp(r'403|404|410|not found|forbidden|gone').hasMatch(lower)) {
      return _LiveFailure.line;
    }
    return _LiveFailure.line;
  }

  void _showError(String reason, {_LiveFailure kind = _LiveFailure.unknown}) {
    unawaited(_releasePlayer());
    setState(() {
      _state = _LiveState.error;
      _error = reason;
      _errorHint = switch (kind) {
        _LiveFailure.network => '网络连接异常，请检查网络后重新连接',
        _LiveFailure.ended => '直播可能已结束或主播已下播',
        _LiveFailure.line => '当前线路无法播放，可尝试切换线路或重新连接',
        _LiveFailure.drm => '该直播受版权保护或当前设备无法解码，暂不支持播放',
        _LiveFailure.unknown => '',
      };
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
        _showError(_lineError(choices), kind: _LiveFailure.line);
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
    void failedStream(_LiveFailure kind) {
      if (!mounted || generation != _generation) return;
      failed = true;
      if (!interrupted.isCompleted) interrupted.complete();
      if (_state != _LiveState.playing &&
          kind != _LiveFailure.unknown) {
        _streamFailure = kind;
      }
      if (_state == _LiveState.playing) {
        if (_scheduleRecovery(generation, kind)) return;
        _showError(
          kind == _LiveFailure.ended ? '直播已结束' : '直播已断开',
          kind: kind,
        );
      }
    }

    _errorSub = player.stream.error.listen((message) {
      if (message.trim().isNotEmpty) {
        failedStream(_classifyFailure(message));
      }
    });
    _completedSub = player.stream.completed.listen((ended) {
      if (ended) failedStream(_LiveFailure.ended);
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
      if (_roomPreference()['line'] != _lineSignature(media)) {
        unawaited(_rememberRoom(line: _lineSignature(media)));
      }
      _startWatchdog(
        player,
        generation,
        () => failedStream(_LiveFailure.network),
      );
      if (Platform.isWindows) {
        unawaited(_recordWindowsPlayback(player, generation));
      }
      _syncMini();
      if (!_recorded) {
        _recorded = true;
        if (widget.onChannelStarted case final callback?) {
          callback(_selfChannel());
        } else {
          widget.onStarted?.call();
        }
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
    if (!_muted && _volume <= 1) _volume = 100;
    final volume = _player?.setVolume(_muted ? 0 : _volume);
    unawaited(volume?.catchError((Object _) {}));
  }

  void _toggleChat() => setState(() => _showChat = !_showChat);

  void _cycleFit() {
    const order = [BoxFit.contain, BoxFit.cover, BoxFit.fill];
    final next = order[(order.indexOf(_fit) + 1) % order.length];
    setState(() => _fit = next);
    _snack(switch (next) {
      BoxFit.cover => '画面比例：裁剪铺满',
      BoxFit.fill => '画面比例：拉伸铺满',
      _ => '画面比例：适应',
    });
  }

  void _toggleControlsLock() {
    setState(() {
      _controlsLocked = !_controlsLocked;
      _showControls = !_controlsLocked;
    });
  }

  void _toggleOrientationOverride() {
    final next = !(_portraitOverride ?? _portraitStream);
    _portraitOverride = next;
    setState(() {});
    unawaited(
      AppDevice.setPlayerOrientation(
        next
            ? PlayerOrientation.lockedPortrait
            : PlayerOrientation.lockedLandscape,
      ),
    );
    _snack(next ? '竖屏显示' : '横屏显示');
  }

  void _toggleBackgroundAudio() {
    setState(() => _backgroundAudio = !_backgroundAudio);
    _snack(_backgroundAudio ? '后台音频已开启：切到后台继续播放声音' : '后台音频已关闭');
  }

  Future<void> _pickSleepTimer() async {
    final picked = await showDialog<int>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('定时关闭'),
        children: [
          for (final minutes in const [0, 15, 30, 60, 90])
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, minutes),
              child: Text(
                minutes == 0
                    ? '关闭定时'
                    : '$minutes 分钟后暂停播放'
                    '${_sleepMinutes == minutes ? '（已设置）' : ''}',
              ),
            ),
        ],
      ),
    );
    if (picked == null || !mounted) return;
    _sleepTimer?.cancel();
    _sleepTimer = null;
    setState(() => _sleepMinutes = picked);
    if (picked == 0) {
      _snack('已关闭定时关闭');
      return;
    }
    _sleepTimer = Timer(Duration(minutes: picked), () {
      if (!mounted) return;
      final player = _player;
      if (player != null && player.state.playing) {
        unawaited(player.pause().catchError((Object _) {}));
      }
      setState(() {
        _sleepMinutes = 0;
        _showControls = true;
      });
      _snack('定时关闭：已暂停播放');
    });
    _snack('将在 $picked 分钟后暂停播放');
  }

  Future<void> _gestureStart(DragStartDetails details) async {
    if (_controlsLocked) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize || box.size.width <= 0) return;
    final kind = details.localPosition.dx < box.size.width / 2
        ? _LiveGesture.brightness
        : _LiveGesture.volume;
    setState(() {
      _gesture = kind;
      _gestureValue = null;
      _gesturePending = 0;
    });
    if (kind == _LiveGesture.brightness) {
      final value = await AppDevice.brightness();
      if (!mounted || _gesture != kind || _gestureValue != null) return;
      if (value == null) {
        setState(() => _gesture = null);
        return;
      }
      _applyGesture(value + _gesturePending);
    } else {
      _volumeBeforeGesture = _muted ? 0 : _volume / 100;
      _applyGesture(_volumeBeforeGesture + _gesturePending);
    }
  }

  void _gestureUpdate(DragUpdateDetails details) {
    final kind = _gesture;
    if (kind == null) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize || box.size.height <= 0) return;
    final delta = -details.delta.dy / box.size.height;
    if (_gestureValue case final value?) {
      _applyGesture(value + delta);
    } else {
      _gesturePending += delta;
    }
  }

  void _applyGesture(double value) {
    final next = value.clamp(0.0, 1.0);
    setState(() => _gestureValue = next);
    if (_gesture == _LiveGesture.brightness) {
      _brightnessAdjusted = true;
      unawaited(AppDevice.setBrightness(next));
    } else {
      _volume = next * 100;
      _muted = next <= 0.001;
      final player = _player;
      if (player != null) {
        unawaited(player.setVolume(_volume).catchError((Object _) {}));
      }
    }
  }

  void _gestureEnd(DragEndDetails _) {
    if (_gesture == null) return;
    setState(() {
      _gesture = null;
      _gestureValue = null;
    });
  }

  void _appendChannelDigit(int digit) {
    if (_pip.shown) return;
    final current = _channelInput == '0' ? '' : _channelInput;
    final next = '$current$digit';
    if (next.length > 4) return;
    setState(() => _channelInput = next);
    _channelInputTimer?.cancel();
    _channelInputTimer = Timer(
      const Duration(milliseconds: 900),
      _commitChannelInput,
    );
  }

  void _commitChannelInput() {
    final value = int.tryParse(_channelInput);
    if (!mounted) return;
    setState(() => _channelInput = '');
    if (value == null) return;
    final list = _switchableChannels();
    if (value < 1 || value > list.length) {
      _snack('没有第 $value 个频道');
      return;
    }
    _switchToChannel(list[value - 1]);
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final digit = _digitKeys[event.logicalKey];
    if (digit == null) return KeyEventResult.ignored;
    _appendChannelDigit(digit);
    return KeyEventResult.handled;
  }

  static final Map<LogicalKeyboardKey, int> _digitKeys = {
    LogicalKeyboardKey.digit0: 0,
    LogicalKeyboardKey.digit1: 1,
    LogicalKeyboardKey.digit2: 2,
    LogicalKeyboardKey.digit3: 3,
    LogicalKeyboardKey.digit4: 4,
    LogicalKeyboardKey.digit5: 5,
    LogicalKeyboardKey.digit6: 6,
    LogicalKeyboardKey.digit7: 7,
    LogicalKeyboardKey.digit8: 8,
    LogicalKeyboardKey.digit9: 9,
    LogicalKeyboardKey.numpad0: 0,
    LogicalKeyboardKey.numpad1: 1,
    LogicalKeyboardKey.numpad2: 2,
    LogicalKeyboardKey.numpad3: 3,
    LogicalKeyboardKey.numpad4: 4,
    LogicalKeyboardKey.numpad5: 5,
    LogicalKeyboardKey.numpad6: 6,
    LogicalKeyboardKey.numpad7: 7,
    LogicalKeyboardKey.numpad8: 8,
    LogicalKeyboardKey.numpad9: 9,
  };

  String get _statusLabel => switch (_state) {
    _LiveState.loading when _recoveries > 0 =>
      '重连中 $_recoveries/$_maxRecoveries',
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

  bool _scheduleRecovery(int generation, _LiveFailure kind) {
    if (_recoveries >= _maxRecoveries) return false;
    _recoveries++;
    setState(() {
      _state = _LiveState.loading;
      _error = '';
    });
    unawaited(_recoverStream(generation));
    return true;
  }

  Future<void> _recoverStream(int generation) async {
    final seconds = 1 << (_recoveries - 1).clamp(0, 4);
    await Future<void>.delayed(Duration(seconds: seconds));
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
          onKeyEvent: _handleKey,
          child: Scaffold(
            backgroundColor: Colors.black,
            body: Stack(
              fit: StackFit.expand,
              children: [
                if (controller != null)
                  GestureDetector(
                    key: ObjectKey(controller),
                    behavior: HitTestBehavior.opaque,
                    onTap: mini || _controlsLocked ? null : _toggleControls,
                    onDoubleTap: mini || _controlsLocked
                        ? null
                        : _toggleFullscreen,
                    onVerticalDragStart: mini ||
                            _controlsLocked ||
                            _state != _LiveState.playing
                        ? null
                        : (details) => unawaited(_gestureStart(details)),
                    onVerticalDragUpdate: mini || _controlsLocked
                        ? null
                        : _gestureUpdate,
                    onVerticalDragEnd: mini || _controlsLocked
                        ? null
                        : _gestureEnd,
                    child: Video(
                      key: ObjectKey(controller),
                      controller: controller,
                      controls: NoVideoControls,
                      fill: Colors.black,
                      fit: _fit,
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
                if (!mini && !_controlsLocked)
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
                if (!mini &&
                    !_controlsLocked &&
                    _player != null &&
                    _state == _LiveState.playing)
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
                if (!mini && _controlsLocked)
                  SafeArea(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: _roundButton(
                          icon: Icons.lock_open_rounded,
                          label: '解锁屏幕',
                          onTap: _toggleControlsLock,
                        ),
                      ),
                    ),
                  ),
                if (_gestureValue case final value?
                    when !mini && _gesture != null)
                  Center(
                    child: IgnorePointer(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: .62),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              _gesture == _LiveGesture.brightness
                                  ? Icons.brightness_6_rounded
                                  : _muted
                                  ? Icons.volume_off_rounded
                                  : Icons.volume_up_rounded,
                              color: Colors.white,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              '${(value * 100).round()}%',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                if (_channelInput.isNotEmpty && !mini)
                  SafeArea(
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: IgnorePointer(
                        child: Container(
                          margin: EdgeInsets.only(
                            top: _toastMessage.isEmpty ? 72 : 132,
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: .72),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            '频道 $_channelInput',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (_toastMessage.isNotEmpty && !mini)
                  SafeArea(
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: Padding(
                        padding: const EdgeInsets.only(
                          top: 68,
                          left: 16,
                          right: 16,
                        ),
                        child: IgnorePointer(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 420),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 9,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: .76),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: .14),
                                ),
                              ),
                              child: Text(
                                _toastMessage,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 13,
                                  height: 1.35,
                                ),
                              ),
                            ),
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
          _barIcon(
            Icons.live_tv_rounded,
            '切换频道',
            () => unawaited(_openChannelSwitcher()),
          ),
          if (_recorder != null && _recording == true)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: _recBadge(),
            ),
          _barIcon(
            Icons.more_vert_rounded,
            '更多设置',
            () => unawaited(_openMoreSheet()),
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
    padding: const EdgeInsets.fromLTRB(12, 22, 12, 10),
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
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_qualityLabel != null ||
              _qualityError != null ||
              _lineIndex != null) ...[
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: _qualityLineStrip(),
            ),
            const SizedBox(height: 8),
          ],
          Row(
            children: [
              _primaryControls(),
              const Spacer(),
              _sessionControls(),
            ],
          ),
        ],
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
        unawaited(_rememberRoom(quality: id));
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

  Widget _primaryControls() => Row(
    mainAxisSize: MainAxisSize.min,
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
          size: 48,
          onTap: _togglePlay,
        ),
      ),
      const SizedBox(width: 4),
      _roundButton(
        icon: _muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
        label: _muted ? '取消静音' : '静音',
        onTap: _toggleMute,
      ),
      if (_switchableChannels().length > 1) ...[
        const SizedBox(width: 4),
        _roundButton(
          icon: Icons.skip_previous_rounded,
          label: '上一台',
          onTap: () => _switchRelative(-1),
        ),
        const SizedBox(width: 4),
        _roundButton(
          icon: Icons.skip_next_rounded,
          label: '下一台',
          onTap: () => _switchRelative(1),
        ),
      ],
      if (_chat != null) ...[
        const SizedBox(width: 4),
        _roundButton(
          icon: _showChat ? Icons.chat_rounded : Icons.chat_outlined,
          label: _showChat ? '隐藏直播弹幕' : '显示直播弹幕',
          onTap: _toggleChat,
        ),
      ],
    ],
  );

  Widget _sessionControls() => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (!_television) ...[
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
        const SizedBox(width: 4),
      ],
      _roundButton(
        icon: Icons.tune_rounded,
        label: '更多设置',
        onTap: () => unawaited(_openMoreSheet()),
      ),
    ],
  );

  Future<void> _openMoreSheet() async {
    final fitLabel = switch (_fit) {
      BoxFit.cover => '裁剪铺满',
      BoxFit.fill => '拉伸铺满',
      _ => '适应',
    };
    final favorites = LiveChannel.read(
      widget.store.liveLibrary['favorites'],
    );
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (sheet) {
        final theme = Theme.of(sheet);
        final colors = theme.colorScheme;
        final items = <Widget>[];
        void item(
          String value,
          IconData icon,
          String title, {
          String? subtitle,
          Color? color,
        }) {
          items.add(
            ListTile(
              dense: true,
              leading: Icon(icon, color: color),
              title: Text(title, style: TextStyle(color: color)),
              subtitle: subtitle == null ? null : Text(subtitle),
              onTap: () => Navigator.pop(sheet, value),
            ),
          );
        }

        item('reconnect', Icons.refresh_rounded, '重新连接');
        item('fit', Icons.aspect_ratio_rounded, '画面比例', subtitle: fitLabel);
        item(
          'background',
          _backgroundAudio
              ? Icons.headphones_rounded
              : Icons.headphones_outlined,
          '后台音频',
          subtitle: _backgroundAudio ? '已开启' : '已关闭',
        );
        item(
          'sleep',
          Icons.timer_outlined,
          '定时关闭',
          subtitle: _sleepMinutes > 0 ? '$_sleepMinutes 分钟后暂停' : '未设置',
        );
        item('lock', Icons.lock_outline_rounded, '锁定屏幕');
        if (favorites.isNotEmpty) {
          item('favorite', Icons.star_rounded, '下一收藏');
        }
        if (!_television && !desktopPlatform) {
          item('orientation', Icons.screen_rotation_alt_rounded, '切换横竖屏');
        }
        if (_superChatAvailable || _superChatError != null) {
          item(
            'superchat',
            _showSuperChat
                ? Icons.star_rounded
                : Icons.star_border_rounded,
            _showSuperChat ? '隐藏超级留言' : '查看超级留言',
          );
        }
        if (_recorder != null ||
            (_state == _LiveState.playing && _current != null)) {
          item(
            'record',
            _recorder != null
                ? Icons.stop_circle_rounded
                : Icons.fiber_manual_record_outlined,
            _recorder != null ? '停止录制' : '录制直播',
            color: _recorder != null ? colors.error : null,
          );
        }
        if (_videoReady && !_television && _pip.available) {
          item('pip', Icons.picture_in_picture_alt_rounded, '小窗播放');
        }
        if (liveRoomShareUrl(widget.source, widget.room) != null) {
          item('share', Icons.share_rounded, '分享直播间');
        }
        return SafeArea(
          child: Container(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheet).height * .72,
            ),
            decoration: BoxDecoration(
              color: colors.surfaceContainerHigh,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(22),
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 8, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '更多设置',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: '关闭',
                        onPressed: () => Navigator.pop(sheet),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                ),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.only(bottom: 8),
                    children: items,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'reconnect':
        _reconnect();
      case 'fit':
        _cycleFit();
      case 'background':
        _toggleBackgroundAudio();
      case 'sleep':
        await _pickSleepTimer();
      case 'lock':
        _toggleControlsLock();
      case 'favorite':
        _nextFavorite();
      case 'orientation':
        _toggleOrientationOverride();
      case 'superchat':
        _toggleSuperChat();
      case 'record':
        await _toggleRecording();
      case 'pip':
        await _enterMini();
      case 'share':
        await _shareRoom();
    }
  }

  Widget _roundButton({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool filled = false,
    double size = 42,
  }) => IconButton(
    onPressed: onTap,
    tooltip: label,
    style: IconButton.styleFrom(
      backgroundColor: filled ? _accent : Colors.white.withValues(alpha: .12),
      foregroundColor: filled ? _accentInk : Colors.white,
      minimumSize: Size.square(size),
      maximumSize: Size.square(size),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.compact,
      side: filled
          ? BorderSide.none
          : BorderSide(color: Colors.white.withValues(alpha: .16)),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(size >= 48 ? 14 : 12),
      ),
    ),
    icon: Icon(icon, size: size >= 48 ? 22 : 20),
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
                if (_errorHint.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    _errorHint,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white70, fontSize: 13),
                  ),
                ],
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
