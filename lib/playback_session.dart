import 'dart:async';
import 'dart:io';
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';

import 'android_exo_player.dart';
import 'app_language.dart';
import 'boss_key.dart';
import 'core_bridge.dart';
import 'crash_reporter.dart';
import 'app_device.dart';
import 'danmaku_controller.dart';
import 'danmaku_style.dart';
import 'diary_service.dart';
import 'follow_state.dart';
import 'local_store.dart';
import 'media_controls.dart';
import 'models.dart';
import 'playback_loader.dart';
import 'playback_preferences.dart';
import 'playback_preloader.dart';
import 'episode_routes.dart';
import 'playback_recovery.dart';
import 'video_zoom.dart';

final _mpvHardwareLog = RegExp(
  r'hwdec|videotoolbox|hardware decod|software decoding|CVOpenGLESTexture',
  caseSensitive: false,
);

/// 视频本身的显示宽高比（display aspect ratio）。
///
/// 优先级：aspect（mpv 直接给的宽高比，与窗口无关）
///       → dw/dh（按宽高比缩放后的尺寸）
///       → w/h（原始分辨率）
/// 都用不了时返回 null。
///
/// 注意不能只用 w/h：部分容器（如带旋转元数据的 mp4）在切全屏时
/// 这两个值会跟着窗口刷新，起播阶段会来回跳。
double? videoAspectRatio(VideoParams parameters) {
  final aspect = parameters.aspect;
  if (aspect != null && aspect > 0) {
    final rotation = (parameters.rotate ?? 0) % 180;
    // 旋转 90/270 度时宽高互换
    return rotation == 90 ? 1 / aspect : aspect;
  }
  final dw = parameters.dw ?? 0;
  final dh = parameters.dh ?? 0;
  if (dw > 0 && dh > 0) return dw / dh;
  final w = parameters.w ?? 0;
  final h = parameters.h ?? 0;
  if (w > 0 && h > 0) {
    final rotation = (parameters.rotate ?? 0) % 180;
    return rotation == 90 ? h / w : w / h;
  }
  return null;
}

/// 视频是否本身是横屏（宽高比明显大于 1）。
bool videoLooksWide(VideoParams parameters) {
  final ratio = videoAspectRatio(parameters);
  return ratio != null && ratio > 1.05;
}

Size? videoDisplaySize(VideoParams parameters) {
  final width = (parameters.dw ?? 0) > 0 ? parameters.dw! : parameters.w ?? 0;
  final height = (parameters.dh ?? 0) > 0 ? parameters.dh! : parameters.h ?? 0;
  if (width <= 0 || height <= 0) return null;
  final rotation = (parameters.rotate ?? 0) % 180;
  return rotation == 90
      ? Size(height.toDouble(), width.toDouble())
      : Size(width.toDouble(), height.toDouble());
}

bool hasVideoTrack(Tracks tracks) => tracks.video.any(
  (track) =>
      track.id != 'auto' &&
      track.id != 'no' &&
      track.albumart != true &&
      track.image != true,
);

bool audioOnly(Tracks tracks) {
  bool real(String id) => id != 'auto' && id != 'no';
  return tracks.audio.any((track) => real(track.id)) && !hasVideoTrack(tracks);
}

Tracks realTracks(Tracks tracks) => Tracks(
  video: [
    for (final track in tracks.video)
      if (track.id != 'auto' && track.id != 'no') track,
  ],
  audio: [
    for (final track in tracks.audio)
      if (track.id != 'auto' && track.id != 'no') track,
  ],
  subtitle: [
    for (final track in tracks.subtitle)
      if (track.id != 'auto' && track.id != 'no') track,
  ],
);

final _diagnosticAddress = RegExp(r'[a-z]+://\S+', caseSensitive: false);

final _diagnosticSecret = RegExp(
  r'''\b(?:authorization|cookie|token|decryption[_-]?key|key)["']?\s*[:=].*''',
  caseSensitive: false,
);
final _diagnosticPath = RegExp(
  r'''(?:[a-zA-Z]:[\\/]|\\\\|(?:^|[\s'"(=])/)[^'"\r\n]*''',
);

String _diagnostic(Object error, {PlaybackPlan? plan, int limit = 300}) {
  var text = error is FileSystemException
      ? '${error.message} ${error.osError ?? ''}'.trim()
      : rawFailureMessage(error);
  text = text
      .replaceAll(_diagnosticAddress, '[地址]')
      .replaceAll(_diagnosticSecret, '[已隐藏]')
      .replaceAll(_diagnosticPath, '[路径]');
  if (plan != null) {
    for (final value in [plan.decryptionKey, ...plan.headers.values]) {
      if (value.isNotEmpty) text = text.replaceAll(value, '[已隐藏]');
    }
  }
  return text.length > limit ? text.substring(0, limit) : text;
}

String _diagnosticPlaybackTarget(String? address) {
  if (address == null || address.isEmpty) return 'unknown';
  final uri = Uri.tryParse(address);
  if (uri == null) return 'unknown';
  if (uri.scheme == 'file') return 'local_file';
  if (!const {'http', 'https', 'tcp', 'tls'}.contains(uri.scheme)) {
    return 'unknown';
  }
  final host = uri.host;
  if (host.isEmpty) return 'unknown';
  if (host.toLowerCase() == 'localhost' ||
      InternetAddress.tryParse(host)?.isLoopback == true) {
    return 'loopback port=${uri.port}';
  }
  return 'remote';
}

enum PlaybackCacheState { incomplete, complete }

class PlaybackCacheDecision {
  PlaybackCacheDecision._(
    this.repository,
    this.store,
    this.drama,
    this.episode,
    PlaybackPlan plan,
  ) : _epoch = store.profileEpoch,
      _attachedSession = plan.session {
    _attachment = _start(plan);
  }

  static int _sequence = 0;
  final AppRepository repository;
  final LocalStore store;
  final Drama drama;
  final Episode episode;
  final int _epoch;
  final String _owner =
      '${DateTime.now().microsecondsSinceEpoch}-${++_sequence}';
  late Future<bool> _attachment;
  String _attachedSession;
  bool _hasAttachment = false;
  bool _settling = false;

  Future<bool> _start(PlaybackPlan plan) async {
    try {
      final started = await repository.startPlaybackCache(
        drama,
        episode,
        plan,
        _owner,
      );
      _hasAttachment = _hasAttachment || started;
      return started;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _attach(PlaybackPlan plan) {
    if (plan.session == _attachedSession) return _attachment;
    final previous = _attachment;
    _attachedSession = plan.session;
    return _attachment = () async {
      await previous;
      if (_settling || !allowed || _attachedSession != plan.session) {
        return false;
      }
      return _start(plan);
    }();
  }

  bool get allowed =>
      store.profileEpoch == _epoch &&
      store.canDownload &&
      store.allowsSource(drama.source);

  Future<PlaybackCacheState?> hold() async {
    _settling = true;
    await _attachment;
    if (!_hasAttachment) return null;
    if (!allowed) {
      await discard();
      return null;
    }
    final state = await repository.controlPlaybackCache(
      drama,
      episode,
      _owner,
      'hold',
    );
    return switch (state) {
      'complete' => PlaybackCacheState.complete,
      'incomplete' => PlaybackCacheState.incomplete,
      _ => null,
    };
  }

  Future<void> keep() async {
    if (!allowed) {
      await discard();
      return;
    }
    await repository.controlPlaybackCache(drama, episode, _owner, 'keep');
  }

  Future<void> discard() async {
    _settling = true;
    await _attachment;
    if (_hasAttachment) {
      await repository.controlPlaybackCache(drama, episode, _owner, 'discard');
    }
  }
}

class PlaybackSession extends ChangeNotifier {
  PlaybackSession({
    required this.repository,
    required this.store,
    required this.detail,
    required this._player,
    this._standby,
    this._createStandby,
    this._disposePlayer,
    this._nativeFallback,
    this._hasVideoTexture,
    required int index,
    double position = 0,
    bool autoplay = true,
    this.onEpisodeCompleted,
    bool exploration = false,
    PlaybackPlan? initialPlan,
    this.television = false,
  }) : _engaged = autoplay || exploration,
       _fromExploration = exploration,
       _exploration = exploration,
       _index = index,
       _epoch = store.profileEpoch {
    final preferences = store.playbackPreferences;
    _speed = preferences.speed;
    _quality = preferences.quality;
    _danmakuEnabled = preferences.danmaku;
    _videoFit = exploration ? VideoFit.auto : preferences.videoFit;
    _abLoop = preferences.abLoop;
    _equalizerPreset = preferences.equalizerPreset;
    _equalizerGains = List.of(preferences.equalizerGains);
    _unmutedVolume = store.playerVolume.clamp(1.0, 100.0);
    unawaited(_player.setVolume(_unmutedVolume));
    _loader = PlaybackLoader(repository);
    _preloader = PlaybackPreloader(repository)..addListener(_prime);
    danmaku = DanmakuController(repository)
      ..setEnabled(_danmakuEnabled)
      ..setMergeWindow(preferences.danmakuMerge)
      ..setBlockedWords(preferences.danmakuWords)
      ..setBlockEnabled(preferences.danmakuBlockEnabled);
    store.addListener(_accessChanged);
    store.addListener(_syncDanmakuOptions);
    store.addListener(_syncMedia);
    bossKeyWindowState.addListener(_bossKeyWindowChanged);
    if (Platform.isIOS && !kReleaseMode) {
      for (final target in [_player, ?_standby]) {
        _mpvLogSubscriptions.add(
          target.stream.log.listen((log) => _logMpvHardware(target, log)),
        );
      }
    }
    _bind();
    _saveTimer = Timer.periodic(
      const Duration(seconds: 30),
      (_) => saveProgress(quiet: true),
    );
    unawaited(
      play(
        index,
        position: position,
        playWhenReady: autoplay,
        preparedPlan: initialPlan,
      ),
    );
  }

  void _logOpenFailure(
    String stage,
    Object error,
    StackTrace stack,
    PlaybackPlan? plan,
  ) {
    final platform = player.platform;
    final target = plan?.local == true
        ? 'local_file'
        : _diagnosticPlaybackTarget(
            plan == null ? null : _mediaUrl(player, plan),
          );
    final frames = stack.toString().split('\n').take(10).join('\n');
    final context = [
      'stage=$stage',
      'target=$target',
      if (plan != null) '线路=${plan.routeIndex + 1}/${plan.routeCount}',
      if (platform != null) 'backend=${platform.runtimeType}',
      if (platform is NativePlayer) ...[
        'player_init_done=${platform.completer.isCompleted}',
        'video_attached=${platform.isVideoControllerAttached}',
        'video_init_done=${platform.videoControllerCompleter.isCompleted}',
        'texture=${_hasVideoTexture?.call(player) ?? 'unknown'}',
      ],
    ];
    DiaryService.add(
      '[Play] 无法播放：${context.join(' ')} '
      '${error.runtimeType}: ${_diagnostic(error, plan: plan)}\n'
      '${_diagnostic(frames, limit: 1500)}',
    );
    if (Platform.isWindows && stage == 'player.open' && !_tempChecked) {
      _tempChecked = true;
      unawaited(_checkTempDirectory());
    }
  }

  Future<void> _checkTempDirectory() async {
    var step = 'create';
    try {
      final directory = await Directory.systemTemp.createTemp('guoapp-');
      try {
        final file = File.fromUri(directory.uri.resolve('probe'));
        step = 'write';
        await file.writeAsString('ok');
        step = 'read';
        if (await file.readAsString() != 'ok') throw StateError('mismatch');
        step = 'delete';
      } finally {
        await directory.delete(recursive: true);
      }
      if (_usable) DiaryService.add('[Play] Windows 临时目录读写正常');
    } catch (error) {
      if (_usable) {
        DiaryService.add(
          '[Play] Windows 临时目录检查失败 step=$step '
          '${error.runtimeType}: ${_diagnostic(error)}',
        );
      }
    }
  }

  void _bind() {
    _activeEnhancement = VideoEnhancement.off;
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
    final size = videoDisplaySize(player.state.videoParams);
    if (size != null) _videoSize = size;
    final natural = videoAspectRatio(player.state.videoParams);
    if (natural != null) _naturalRatio = natural;
    _tracks = realTracks(player.state.tracks);
    _track = player.state.track;
    _audioDetected = audioOnly(player.state.tracks);
    _buffering(player.state.buffering);
    final stream = player.stream;
    final queue = _queuePlayer;
    _subscriptions.addAll([
      if (queue != null) queue.onQueueTransition.listen(_handleQueueTransition),
      stream.error.listen(_playerError),
      stream.completed.listen((completed) {
        _syncHealthTimer();
        _completed(completed);
      }),
      stream.position.listen((position) {
        if (_queueStartup?.progressed(position) == true) _queueStartup = null;
        final state = player.state;
        if (!_closed &&
            _openedIndex >= 0 &&
            _openedIndex == _index &&
            (position > Duration.zero || state.duration > Duration.zero)) {
          _sampleWatchPosition(
            position,
            count: state.playing && !state.buffering,
          );
          if (state.duration > Duration.zero) {
            _lastWatchDuration = state.duration;
          }
        }
        if (!_closed && _openedIndex == _index && position > Duration.zero) {
          if (!_isUnexpectedPositionDrop(position)) {
            _resumePosition = position.inMilliseconds / 1000;
          }
          if (position >= const Duration(seconds: 2)) {
            unawaited(_logVideoOutput(player.state.videoParams));
          }
          final a = _abA;
          final b = _abB;
          if (_abLoop && a != null && b != null && b > a && position >= b) {
            _lastWatchPosition = null;
            unawaited(player.seek(a));
          }
          _maybeSkipCredits(position);
        }
        _sync();
      }),
      stream.playing.listen((playing) {
        if (!playing) {
          endBoost();
          _networkSpeed = 0;
        }
        _sync();
      }),
      stream.buffering.listen((buffering) {
        _buffering(buffering);
        _sync();
      }),
      stream.buffer.listen((_) => _syncPreload()),
      for (final changes in [stream.duration, stream.rate])
        changes.listen((_) => _sync()),
      stream.tracks.listen((tracks) {
        _tracks = realTracks(tracks);
        final next = hasVideoTrack(tracks)
            ? false
            : audioOnly(tracks)
            ? true
            : _audioDetected;
        _audioDetected = next;
        _notify();
      }),
      stream.track.listen((track) {
        _track = track;
        _notify();
      }),
      stream.videoParams.listen((parameters) {
        final size = videoDisplaySize(parameters);
        if (size == null || _closed) return;
        _videoSize = size;
        final natural = videoAspectRatio(parameters);
        if (natural != null) _naturalRatio = natural;
        _audioDetected = false;
        _notify();
        unawaited(_logVideoOutput(parameters));
      }),
    ]);
  }

  int? _networkSpeed;
  bool _speedReading = false;
  Duration? _speedResumeAt;
  DateTime? _speedResumeDeadline;

  void _holdNetworkSpeed() {
    _speedResumeAt = player.state.position;
    _speedResumeDeadline = DateTime.now().add(const Duration(seconds: 15));
  }

  final _mpvLogSubscriptions = <StreamSubscription<PlayerLog>>[];
  String _videoOutputSession = '';

  void _logMpvHardware(Player target, PlayerLog log) {
    final message = log.text.trim();
    if (_closed ||
        (!_mpvHardwareLog.hasMatch(log.prefix) &&
            !_mpvHardwareLog.hasMatch(message))) {
      return;
    }
    final role = identical(target, _player) ? 'active' : 'standby';
    unawaited(
      repository.recordVideoDiagnostic(
        'mpv player=$role [${log.prefix}/${log.level}] $message',
      ),
    );
  }

  Future<void> _logVideoOutput(VideoParams parameters) async {
    final platform = player.platform;
    if (!player.state.playing ||
        player.state.buffering ||
        player.state.position < const Duration(seconds: 2)) {
      return;
    }
    final session = _plan?.session ?? '';
    if (session.isEmpty || session == _videoOutputSession) return;
    if (platform is SeamlessQueuePlayer) {
      final queue = platform as SeamlessQueuePlayer;
      _videoOutputSession = session;
      final info = await queue.videoDiagnostics().catchError(
        (Object _) => null,
      );
      if (_closed || _plan?.session != session || player.platform != platform) {
        return;
      }
      if (info != null) {
        final plan = _plan;
        await repository.recordVideoDiagnostic(
          'backend=${info['backend']} software=${info['software']} '
          'low_memory=${info['lowMemory']} session=$session '
          'decrypt=${plan?.decryptedUrl.isNotEmpty ?? false} '
          'local=${plan?.local ?? false} '
          'video=${info['videoCodec']} audio=${info['audioCodec']} '
          'fps=${info['fps']} size=${info['width']}x${info['height']} '
          'rendered=${info['renderedFrames']} '
          'dropped=${info['droppedFrames']}',
        );
      }
      return;
    }
    if (platform is! NativePlayer) return;
    _videoOutputSession = session;
    final decoder = store.playbackPreferences.televisionDecoder.name;
    final values = <String, String>{};
    for (final name in [
      'hwdec',
      'hwdec-current',
      'current-vo',
      'video-codec',
      'container-fps',
    ]) {
      try {
        final value = await platform.getProperty(name);
        values[name] = value.isEmpty ? 'unavailable' : value;
      } catch (error) {
        values[name] = tr('读取失败({0})', [error.runtimeType]);
      }
      if (_closed || _plan?.session != session || player.platform != platform) {
        return;
      }
    }
    if (Platform.isWindows) {
      CrashReporter.noteWindowsPlayback(
        backend: 'mpv',
        requestedDecoder: values['hwdec'],
        activeDecoder: values['hwdec-current'],
      );
    }
    await repository.recordVideoDiagnostic(
      'decoder=$decoder session=$session hwdec=${values['hwdec-current']} '
      'hwdec_option=${values['hwdec']} '
      'vo=${values['current-vo']} codec=${values['video-codec']} '
      'fps=${values['container-fps']} format=${parameters.pixelformat} '
      'hw_format=${parameters.hwPixelformat} size=${parameters.w}x${parameters.h}',
    );
  }

  final AppRepository repository;
  final LocalStore store;
  DramaDetail detail;
  Player _player;
  Player? _standby;
  final Player Function()? _createStandby;
  final Future<void> Function(Player)? _disposePlayer;
  bool _followingPreopenForeground = true;
  final Player Function()? _nativeFallback;
  final bool Function(Player)? _hasVideoTexture;
  bool _tempChecked = false;
  bool _engineFellBack = false;
  late final DanmakuController danmaku;
  late final PlaybackLoader _loader;
  late final PlaybackPreloader _preloader;
  bool _preloading = false;
  static int _nextWarmScope = 0;
  final String _warmScope = 'next-episode-${++_nextWarmScope}';
  Completer<void>? _warmCancelled;
  ({String session, int seconds})? _warmAttempt;
  ({String session, int seconds})? _warmCompleted;

  /// 视频本身的宽高比（与窗口无关），用于判断横竖屏。
  double? _naturalRatio;
  final _recovery = PlaybackRecovery();

  /// 本次播放尝试过的线路名，避免在同一条坏线路上反复重试。
  final _triedRoutes = <String>{};

  /// 当前线路所属的路线名；空表示这部剧没有多线路。
  String _currentRouteName = '';
  final _health = PlaybackHealth();
  final int _epoch;
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  Timer? _saveTimer;
  Timer? _healthTimer;
  Timer? _errorTimer;
  Timer? _boostTimer;
  Timer? _stallTimer;
  Timer? _volumeTimer;
  Timer? _sleepTimer;
  Timer? _standbyIdleTimer;
  Timer? _resumeTimer;
  Timer? _equalizerSaveTimer;
  Timer? _seekWatchdog;
  DateTime? _pausedSince;
  Duration? _pausedPosition;
  DateTime? _sleepAt;
  int _sleepMinutes = 0;
  bool _sleepAtEpisodeEnd = false;
  bool _advancingSeason = false;
  Future<void> _operations = Future<void>.value();
  Future<void> _rates = Future<void>.value();
  int _index;
  int _openedIndex = -1;
  int _generation = 0;
  int _seekSequence = 0;
  bool _loading = true;
  bool _online = false;
  bool _localFailure = false;
  bool _loginRequired = false;
  bool _closed = false;
  bool _acceptErrors = false;
  bool _foreground = true;
  bool _pausedByBossKey = false;
  bool _visible = true;
  bool _docked = false;
  bool _playIntent = true;
  bool _pendingError = false;
  bool _boosting = false;
  bool _boostLocked = false;
  bool _locked = false;
  bool _engaged;
  final bool _fromExploration;
  bool _exploration;
  bool _forceNext = false;
  final bool television;
  final void Function()? onEpisodeCompleted;
  DramaDetail? _completedWork;
  DramaDetail? get completedWork => _completedWork;

  bool get _autoAdvance =>
      !_exploration && (_forceNext || store.playbackPreferences.autoAdvance);
  bool get _preopensNext =>
      store.playbackPreferences.preopens(television: television);
  bool get _preparesNext => _fromExploration
      ? store.explorationPreferences.preloadCount > 0
      : _preopensNext;
  int get _followingCacheSeconds =>
      store.explorationPreferences.cacheSeconds.clamp(0, 8);

  bool get _canPreopenStandby => _fromExploration
      ? _createStandby != null &&
            !_engineFellBack &&
            !_exploration &&
            !_locked &&
            _followingPreopenForeground &&
            _followingCacheSeconds > 0
      : _standby != null;

  bool _staleAudio = false;
  bool _audioDetected = false;
  bool _stalled = false;
  String _loadingMessage = tr('正在准备播放');
  String? _error;
  String? _saveWarning;
  ({String key, bool quiet, Future<void> done})? _progressWrite;
  Future<void>? _exitProgress;
  String? _watchDramaId;
  Episode? _watchEpisode;
  String? _watchEpisodeKey;
  Duration? _lastWatchPosition;
  Duration? _lastWatchDuration;
  Duration _watchedDuration = Duration.zero;
  final _pendingAutoFollows = <String>{};
  PlaybackPlan? _plan;
  PlaybackPlan? _standbyPlan;
  StreamSubscription<String>? _standbyErrors;
  ({Duration position, DateTime deadline})? _swapStartup;
  QueueStartup? _queueStartup;
  int _standbyIndex = -1;
  bool _standbyOpen = false;
  DateTime _standbyAt = DateTime(2000);
  DateTime? _standbyRetryAt;
  ({TelevisionDecoder decoder, int cacheSeconds})? _standbyOptions;
  Future<void>? _standbyPin;
  Future<void> _standbyOperations = Future<void>.value();
  PlaybackPlan? _queuedPlan;
  int _queuedIndex = -1;
  String _queuedTag = '';
  Completer<bool>? _queuedInstallation;
  int _nextContext = 0;
  bool? _queuedPlayIntent;
  DateTime _queuedAt = DateTime(2000);
  Duration _queuedSourceDuration = Duration.zero;
  int _queueSequence = 0;

  bool get _queuedExpired {
    final plan = _queuedPlan;
    return plan != null &&
        (_authorizationExpiring(plan) ||
            DateTime.now().difference(_queuedAt) >= const Duration(minutes: 8));
  }

  SeamlessQueuePlayer? get _queuePlayer => switch (_player.platform) {
    final SeamlessQueuePlayer queue => queue,
    _ => null,
  };

  bool get _canFallbackEngine =>
      !_engineFellBack && _nativeFallback != null && _queuePlayer != null;

  String _mediaUrl(Player target, PlaybackPlan plan) =>
      target.platform is SeamlessQueuePlayer
      ? plan.decryptedOrRawUrl
      : plan.url;
  double _openedAt = 0;
  double _speed = 1;
  int _quality = 0;
  bool _danmakuEnabled = true;
  Size? _videoSize;
  VideoFit _videoFit = VideoFit.auto;
  final videoZoom = VideoZoom();
  VideoEnhancement _activeEnhancement = VideoEnhancement.off;
  double _resumePosition = 0;
  DateTime? _seekAllowDropUntil;
  double _unmutedVolume = 100;
  Tracks _tracks = const Tracks(video: [], audio: [], subtitle: []);
  Track _track = const Track();
  bool _abLoop = false;
  bool _introSkipped = false;
  bool _outroSkipped = false;
  Duration? _previousCreditPosition;
  Duration? _abA;
  Duration? _abB;
  EqualizerPreset _equalizerPreset = EqualizerPreset.flat;
  List<double> _equalizerGains = const [0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
  PlaybackCacheDecision? _playbackCache;
  bool? _episodeDownloadWhilePlaying;
  bool _leaving = false;

  Player get player => _player;

  Player? get standby => _standbyOpen ? _standby : null;
  int get standbyIndex => _standbyOpen ? _standbyIndex : -1;
  int get index => _index;
  Episode get episode => detail.episodes[_index];
  bool get loading => _loading;
  String get loadingMessage => _loadingMessage;
  String? get error => _error;
  bool get localFailure => _localFailure;
  bool get loginRequired => _loginRequired;
  String? get saveWarning => _saveWarning;
  bool get ready => !_loading && _error == null;
  @visibleForTesting
  bool get healthTimerActive => _healthTimer?.isActive ?? false;
  int get videoGeneration => _generation;

  bool get stalled => _stalled;

  bool get paused => !_playIntent;
  bool get visible => _visible;
  bool get boosting => _boosting;
  bool get boostLocked => _boostLocked;
  bool get locked => _locked;
  Size? get videoSize => _videoSize;
  double get aspectRatio => switch (_videoSize) {
    final size? => size.width / size.height,
    null => 9 / 16,
  };
  bool get aspectKnown => _videoSize != null;

  /// 视频本身是横屏。用 aspect 判定，不受窗口尺寸影响。
  bool get naturalWide {
    final ratio = _naturalRatio;
    if (ratio == null) return false;
    return ratio > 1.05;
  }

  bool get naturalKnown => _naturalRatio != null;
  bool get audio => episode.audio || _audioDetected;
  Tracks get tracks => _tracks;
  Track get track => _track;
  bool get abLoop => _abLoop;
  Duration? get abA => _abA;
  Duration? get abB => _abB;
  EqualizerPreset get equalizerPreset => _equalizerPreset;
  List<double> get equalizerGains => List.unmodifiable(_equalizerGains);
  VideoFit get videoFit => _videoFit;
  List<VideoEnhancement> get enhancementOptions =>
      VideoEnhancement.options(exo: player.platform is AndroidExoPlayer);
  VideoEnhancement get videoEnhancement =>
      store.playbackPreferences.videoEnhancement.forOptions(enhancementOptions);
  VideoEnhancement get activeEnhancement => _activeEnhancement;
  bool get canEnhanceVideo =>
      _usable && ready && _visible && !_docked && !_exploration && !audio;
  double get speed => _speed;
  DateTime? get sleepAt => _sleepAt;
  int get sleepMinutes => _sleepMinutes;
  bool get sleepAtEpisodeEnd => _sleepAtEpisodeEnd;
  bool get inLoop => _abLoop && _abA != null && _abB != null;
  bool get settlingSeek =>
      _seekAllowDropUntil?.isAfter(DateTime.now()) ?? false;
  int get quality => _quality;
  int get effectiveQuality {
    final value = _quality;
    if (value <= 0) return 0;
    return qualities.contains(value) ? value : 0;
  }

  bool get local => _plan?.local == true;
  bool get canCachePlayback =>
      store.canDownload &&
      detail.drama.source != linkSourceId &&
      store.allowsSource(detail.drama.source);
  List<int> get qualities => _plan?.qualities ?? const [];
  bool get danmakuSupported => SourceSite.byId(detail.drama.source).danmaku;
  bool get danmakuEnabled => _danmakuEnabled;
  bool get backgroundPlayback => _backgroundPlayback;
  bool get keepPlayingOnExit => store.playbackPreferences.keepPlayingOnExit;
  bool get docked => _docked;
  bool get usable => _usable;
  PlaybackPreferences get preferences => _preferences;
  DanmakuStyle get danmakuStyle => DanmakuStyle.of(store.playbackPreferences);
  List<Episode>? _routeEpisodes;
  List<EpisodeRoute> _routeCache = const [];

  List<EpisodeRoute> get episodeRoutes {
    final episodes = detail.episodes;
    if (!identical(_routeEpisodes, episodes)) {
      _routeEpisodes = episodes;
      _routeCache = extractDetailRoutes(episodes);
    }
    return _routeCache;
  }

  EpisodeRoute? get activeEpisodeRoute => episodeRoutes
      .where((route) => route.entries.any((entry) => entry.index == _index))
      .firstOrNull;

  String get activeRouteLabel {
    final route = activeEpisodeRoute?.name;
    if (route != null) return route;
    final title = episode.title;
    final split = title.indexOf(' · ');
    return split > 0 ? title.substring(0, split) : '';
  }

  List<int> get activeEpisodeIndices =>
      activeEpisodeRoute?.entries
          .map((entry) => entry.index)
          .toList(growable: false) ??
      List<int>.generate(
        detail.episodes.length,
        (index) => index,
        growable: false,
      );

  int? adjacentEpisodeIndex(int step) {
    final route = activeEpisodeRoute;
    if (route == null) {
      final index = _index + step;
      return index >= 0 && index < detail.episodes.length ? index : null;
    }
    final slot =
        route.entries.indexWhere((entry) => entry.index == _index) + step;
    return slot >= 0 && slot < route.entries.length
        ? route.entries[slot].index
        : null;
  }

  bool get hasPrevious => adjacentEpisodeIndex(-1) != null;
  bool get hasNext => adjacentEpisodeIndex(1) != null;

  RouteEntry? episodeOnRoute(EpisodeRoute route) {
    final current = activeEpisodeRoute?.entries
        .where((entry) => entry.index == _index)
        .firstOrNull;
    return current == null ? null : equivalentRouteEntry(current, route);
  }

  Future<bool> changeEpisodeRoute(String name) async {
    final route = episodeRoutes
        .where((route) => route.name == name)
        .firstOrNull;
    if (route == null) return false;
    if (route.name == activeEpisodeRoute?.name) return true;
    final target = episodeOnRoute(route);
    if (target == null) return false;
    await play(
      target.index,
      position: currentPosition,
      playWhenReady: !_playIntent ? false : true,
    );
    return true;
  }

  Future<void> pickEpisode(int index) {
    if (index < 0 || index >= detail.episodes.length || index == _index) {
      return Future.value();
    }
    final route = episodeRoutes
        .where((route) => route.entries.any((entry) => entry.index == index))
        .firstOrNull;
    final corresponding =
        route == null || route.name == activeEpisodeRoute?.name
        ? null
        : episodeOnRoute(route);
    return play(
      index,
      position: corresponding?.index == index ? currentPosition : 0,
    );
  }

  String get qualityLabel {
    final plan = _plan;
    if (plan != null && plan.local) {
      return plan.quality > 0 ? tr('本地 {0}P', [plan.quality]) : tr('本地');
    }
    final effective = effectiveQuality;
    if (effective > 0) return '${effective}P';
    return plan != null && plan.quality > 0 ? '自动（${plan.quality}P）' : '自动';
  }

  bool _isUnexpectedPositionDrop(Duration position) {
    if (_openedIndex != _index || _resumePosition < 15) return false;
    final allowUntil = _seekAllowDropUntil;
    if (allowUntil != null && DateTime.now().isBefore(allowUntil)) {
      return false;
    }
    return position.inMilliseconds / 1000 < _resumePosition - 10;
  }

  Duration _effectivePosition(Duration position) =>
      _isUnexpectedPositionDrop(position)
      ? Duration(milliseconds: (_resumePosition * 1000).round())
      : position;

  double get currentPosition =>
      _openedIndex == _index &&
          player.state.position > Duration.zero &&
          !_isUnexpectedPositionDrop(player.state.position)
      ? player.state.position.inMilliseconds / 1000
      : _resumePosition;

  bool get _usable => !_closed && !_leaving && store.profileEpoch == _epoch;
  bool _current(int ticket) => _usable && ticket == _generation;

  // 只覆盖本会话真正改过的项；autoAdvance / preload 等开关直接取用户偏好，
  // 写死会让设置页的开关失效。
  PlaybackPreferences get _preferences => store.playbackPreferences.copyWith(
    speed: _speed,
    quality: _quality,
    danmaku: _danmakuEnabled,
    videoFit: _videoFit,
    abLoop: _abLoop,
    equalizerPreset: _equalizerPreset,
    equalizerGains: _equalizerGains,
  );

  double get _rate => _boosting ? store.playbackPreferences.boostSpeed : _speed;

  void _buffering(bool buffering) {
    _stallTimer?.cancel();
    if (buffering) {
      _stallTimer = Timer(const Duration(milliseconds: 500), () {
        if (_closed || !player.state.buffering) return;
        _stalled = true;
        _notify();
      });
    } else if (_stalled) {
      _stalled = false;
      _notify();
    }
  }

  bool get _shouldMonitorHealth =>
      _usable &&
      _acceptErrors &&
      _playIntent &&
      _foreground &&
      !_loading &&
      _openedIndex == _index &&
      _error == null &&
      !player.state.completed;

  void _syncHealthTimer() {
    if (_shouldMonitorHealth) {
      _healthTimer ??= Timer.periodic(
        const Duration(seconds: 1),
        (_) => _checkHealth(),
      );
    } else {
      _healthTimer?.cancel();
      _healthTimer = null;
      _swapStartup = null;
      _queueStartup = null;
      _health.reset();
    }
  }

  void _checkHealth() {
    if (!_shouldMonitorHealth) {
      _syncHealthTimer();
      return;
    }
    final state = player.state;
    final now = DateTime.now();
    final queued = _queueStartup;
    if (queued != null &&
        _visible &&
        queued.timedOut(
          now: now,
          buffer: state.buffer,
          playing: state.playing,
          buffering: state.buffering,
        )) {
      DiaryService.add('[Play] 队列切集起播超时 episode=${episode.number}');
      unawaited(_recover('queue_start_timeout'));
      return;
    }
    final startup = _swapStartup;
    if (startup != null) {
      if (state.position > startup.position) {
        _swapStartup = null;
      } else if (_visible &&
          !state.playing &&
          !state.buffering &&
          !now.isBefore(startup.deadline)) {
        DiaryService.add('[Play] 切集起播超时 episode=${episode.number}');
        unawaited(_recover('standby_start_timeout'));
        return;
      }
    }
    if (_health.stalled(position: state.position, now: now)) {
      DiaryService.add(
        '[Play] 停滞检测 位置=${player.state.position.inSeconds}s '
        '播放=${player.state.playing} 缓冲=${player.state.buffering}',
      );
      unawaited(_recover('position_stalled_20s'));
    }
  }

  void _notify() {
    if (_closed) return;
    _syncHealthTimer();
    notifyListeners();
    _syncMedia();
  }

  void _accessChanged() {
    if (_closed || _leaving) return;
    _syncPlaybackCache();
    _syncPreload();
    if (store.profileEpoch != _epoch || store.locked) {
      _pausedByBossKey = false;
      _cancelNextWarm();
      _preloader.clear();
      _dropStandby();
      _dropQueuedNext();
      _playIntent = false;
      endBoost();
      unawaited(player.pause());
      _notify();
    }
    if (store.profileEpoch != _epoch ||
        store.locked ||
        !store.allowsSource(detail.drama.source)) {
      danmaku.setPlan(null);
    }
  }

  void _syncDanmakuOptions() {
    if (_closed) return;
    final preferences = store.playbackPreferences;
    danmaku.setMergeWindow(preferences.danmakuMerge);
    danmaku.setBlockedWords(preferences.danmakuWords);
    danmaku.setBlockEnabled(preferences.danmakuBlockEnabled);
  }

  void _sync() {
    _syncPlaybackCache();
    _syncDanmaku();
    _syncPreload();
    _syncMedia();
  }

  bool get _backgroundPlayback => store.playbackPreferences.backgroundPlayback;
  bool get _videoHidden =>
      Platform.isIOS && (_docked || !_visible && _backgroundPlayback);

  void _syncMedia() {
    if (_closed) return;
    final controls = MediaControls.instance;
    if (!_backgroundPlayback || !_engaged || !_usable || store.locked) {
      controls.release(this);
      return;
    }
    if (!_playIntent && !controls.owns(this)) return;
    final state = player.state;
    final opened = ready && _openedIndex == _index;
    controls.update(
      this,
      MediaState(
        title: detail.drama.title,
        subtitle: episode.title,
        artwork: repository.knownCover(detail.drama) ?? '',
        active: _playIntent && _error == null,
        playing: _playIntent && state.playing,
        position: opened ? state.position : Duration.zero,
        duration: opened ? state.duration : Duration.zero,
        rate: state.rate,
        hasPrevious: hasPrevious,
        hasNext: hasNext,
      ),
      _mediaCommand,
    );
  }

  void _mediaCommand(MediaCommand command, Duration? position) {
    if (_closed) return;
    switch (command) {
      case MediaCommand.play:
        if (paused) togglePlayback();
      case MediaCommand.pause:
        _pause();
      case MediaCommand.toggle:
        if (paused) {
          togglePlayback();
        } else {
          _pause();
        }
      case MediaCommand.next:
        unawaited(next());
      case MediaCommand.previous:
        unawaited(previous());
      case MediaCommand.seek:
        if (position != null) unawaited(seekTo(position));
    }
  }

  void pause() => _pause();

  void _bossKeyWindowChanged() {
    switch (bossKeyWindowState.value) {
      case BossKeyWindowState.hidden:
        if (!_usable || store.locked || !_engaged || paused || _error != null) {
          return;
        }
        _pause();
        _pausedByBossKey = true;
      case BossKeyWindowState.restored:
        _resumeFromBossKey();
      case BossKeyWindowState.shown:
        _pausedByBossKey = false;
    }
  }

  void _resumeFromBossKey() {
    if (!_pausedByBossKey ||
        !_foreground ||
        bossKeyWindowState.value != BossKeyWindowState.restored) {
      return;
    }
    _pausedByBossKey = false;
    if (_usable && !store.locked && paused) togglePlayback();
  }

  void setPlaying(bool playing) {
    if (!_usable) return;
    if (!ready) {
      if (_loading && _error == null && _playIntent != playing) {
        _playIntent = playing;
        if (!playing) _markPaused();
        _notify();
      }
      return;
    }
    if (_playIntent != playing) {
      togglePlayback();
    } else if (playing && !player.state.playing && !player.state.buffering) {
      _resumePlayback();
    }
  }

  void _pause() {
    if (!_usable || !_playIntent) return;
    if (_loading) {
      setPlaying(false);
      return;
    }
    if (ready && player.state.playing) {
      togglePlayback();
      return;
    }
    _markPaused();
    _stop();
    _cancelResumeWatchdog();
    _scheduleStandbyIdle();
    _notify();
  }

  void _syncDanmaku() {
    if (_closed) return;
    final state = player.state;
    danmaku.update(
      position: state.position,
      duration: state.duration,
      speed: state.rate,
      playing: state.playing && _playIntent && !state.completed,
      buffering: state.buffering,
      foreground: _foreground && !_docked,
      available:
          ready &&
          _openedIndex == _index &&
          _usable &&
          !store.locked &&
          store.allowsSource(detail.drama.source),
    );
  }

  void _syncPreload() {
    if (_closed) return;
    final allowed =
        _foreground &&
        _visible &&
        _preparesNext &&
        _usable &&
        _engaged &&
        !store.locked &&
        store.allowsSource(detail.drama.source);
    if (!store.playbackPreferences.preload) {
      _preloader.clear();
      if (_queuedPlan != null) _dropQueuedNext();
      if (_standbyPlan != null ||
          (_createStandby != null && _standby != null)) {
        _dropStandby();
      }
      _cancelNextWarm();
      return;
    }
    if (allowed && _preloader.handingOff) return;
    final nextIndex = adjacentEpisodeIndex(1);
    if (!allowed ||
        _plan?.local == true ||
        !ready ||
        _openedIndex != _index ||
        nextIndex == null ||
        _sleepAtEpisodeEnd) {
      _preloader.clear();
      if (_queuedPlan != null) _dropQueuedNext();
      if (_standbyPlan != null ||
          (_createStandby != null && _standby != null)) {
        _dropStandby();
      }
      _cancelNextWarm();
      return;
    }
    final options = _standbyOptions;
    if (_createStandby != null &&
        (!_canPreopenStandby ||
            !_preopensNext ||
            options != null &&
                (options.decoder !=
                        store.playbackPreferences.televisionDecoder ||
                    options.cacheSeconds != _followingCacheSeconds))) {
      if (_standby != null || _standbyPlan != null) _dropStandby();
    }
    final state = player.state;
    if (_queuedPlan != null &&
        (!_autoAdvance ||
            !_preopensNext ||
            (state.duration > Duration.zero && _queuedExpired))) {
      _dropQueuedNext();
    }
    if (state.completed && !state.playing) {
      _cancelNextWarm();
      return;
    }
    if (state.buffering) {
      if (_createStandby != null) _dropStandby();
      _cancelNextWarm();
      _preloader.pause();
      return;
    }
    final active = state.playing && _playIntent;
    final preopenWindow = _inNextPreopenWindow;
    if (!active && !preopenWindow) {
      _cancelNextWarm();
      if (!_playIntent) _preloader.pause();
      return;
    }
    if ((_standbyOpen ? _standbyFailure : null) case final failure?) {
      _failStandby(failure);
    }
    if (_standbyCoolingDown) {
      _cancelNextWarm();
      return;
    }
    _syncNextWarm(_queuedPlan ?? _standbyPlan ?? _preloader.prepared);
    if (_standbyIndex >= 0 || _queuedIndex >= 0) return;
    if (_preloader.ready) {
      _prime();
      return;
    }
    final bufferedAhead = state.buffer - state.position;
    final fullyBuffered =
        state.duration > Duration.zero && state.buffer >= state.duration;
    if (!preopenWindow &&
        (!active ||
            state.position < const Duration(milliseconds: 500) ||
            (!fullyBuffered && bufferedAhead < const Duration(seconds: 3)))) {
      return;
    }
    _preloader.prepare(
      detail.drama,
      detail.episodes[nextIndex],
      quality: _quality,
      online: _online,
      resolveOnly: true,
      delay: const Duration(milliseconds: 150),
    );
  }

  bool get _inNextPreopenWindow {
    final canQueue = _queuePlayer != null && !_exploration;
    if (!canQueue && !_canPreopenStandby) return false;
    if (_createStandby != null && !_playIntent) return false;
    final state = player.state;
    final remaining = state.duration - state.position;
    final bufferedAhead = state.buffer - state.position;
    return state.duration > Duration.zero &&
        !state.buffering &&
        remaining <= const Duration(seconds: 45) &&
        (bufferedAhead >= const Duration(seconds: 3) ||
            bufferedAhead >= remaining - const Duration(milliseconds: 500));
  }

  void _syncNextWarm(PlaybackPlan? plan) {
    final preferences = store.playbackPreferences;
    final state = player.state;
    final remaining =
        state.duration.inMilliseconds - state.position.inMilliseconds;
    final ahead = state.buffer.inMilliseconds - state.position.inMilliseconds;
    final target = remaining.clamp(0, preferences.cacheSeconds * 1000);
    if (plan == null ||
        plan.local ||
        plan.session.isEmpty ||
        (_createStandby != null && !_exploration) ||
        !state.playing ||
        state.buffering ||
        !_playIntent ||
        !_preopensNext ||
        !preferences.preloadNextEpisode ||
        target <= 0 ||
        ahead < target - 500) {
      _cancelNextWarm();
      return;
    }
    final attempt = (session: plan.session, seconds: preferences.cacheSeconds);
    if (_warmAttempt == attempt || _warmCompleted == attempt) return;
    _cancelNextWarm();
    _warmAttempt = attempt;
    final cancelled = _warmCancelled = Completer<void>();
    unawaited(_warmNext(plan, attempt, cancelled));
  }

  Future<void> _warmNext(
    PlaybackPlan plan,
    ({String session, int seconds}) attempt,
    Completer<void> cancelled,
  ) async {
    try {
      final result = await repository.warmPlayback(
        plan,
        targetSeconds: attempt.seconds,
        scope: _warmScope,
        cancelled: cancelled.future,
      );
      if (!cancelled.isCompleted && result.bytes > 0) {
        DiaryService.add(
          '[Play] 下一集预加载 ${result.seconds.toStringAsFixed(1)} 秒，${result.bytes} 字节',
        );
      }
    } catch (_) {
    } finally {
      if (!cancelled.isCompleted && identical(_warmCancelled, cancelled)) {
        _warmCompleted = attempt;
        _warmCancelled = null;
        _warmAttempt = null;
      }
    }
  }

  void _cancelNextWarm() {
    final cancelled = _warmCancelled;
    _warmCancelled = null;
    _warmAttempt = null;
    cancelled?.complete();
  }

  /// 预解析某一集的播放地址并缓存，点击播放时可直接取用。
  /// 详情页在预开播放器后调用，把首集地址提前拿到手。
  void warmEpisode(int index) {
    if (!_usable ||
        _engaged ||
        index < 0 ||
        index >= detail.episodes.length ||
        _preloading) {
      return;
    }
    _preloading = true;
    // 详情页可能停留较久，有效期给到 5 分钟。
    _preloader.prepare(
      detail.drama,
      detail.episodes[index],
      quality: _quality,
      online: _online,
      ttl: const Duration(minutes: 5),
    );
  }

  void _playerError(String error) {
    if (_closed || !_acceptErrors || error.trim().isEmpty) return;
    final target = _diagnosticAddress.firstMatch(error)?.group(0);
    final plan = _plan;
    final planned = plan?.local == true
        ? 'local_file'
        : _diagnosticPlaybackTarget(plan?.url);
    DiaryService.add(
      '[Play] 播放器报错：${_diagnostic(error)} '
      'error_target=${_diagnosticPlaybackTarget(target)} plan_target=$planned',
    );
    if (_canFallbackEngine && !_defersRecovery) {
      unawaited(_fallbackEngine('player_error'));
      return;
    }
    _queueRecovery('player_error');
  }

  void _completed(bool completed) {
    if (!completed || _loading || _closed || !_acceptErrors || _error != null) {
      return;
    }
    final duration = player.state.duration;
    final position = player.state.position;
    if (duration <= Duration.zero
        ? position <= Duration.zero
        : position < duration - const Duration(seconds: 2)) {
      _queueRecovery('early_completion');
      return;
    }
    if (!_playIntent) return;
    _recordCompletedEpisode(position);
    _clearFinishedHistory();
    if (_foreground && !_sleepAtEpisodeEnd && _exploration) {
      _stop();
      onEpisodeCompleted?.call();
    } else if (_foreground && hasNext && !_sleepAtEpisodeEnd && _autoAdvance) {
      unawaited(next());
    } else if (_foreground &&
        !_sleepAtEpisodeEnd &&
        _autoAdvance &&
        onEpisodeCompleted == null &&
        detail.nextSeason != null) {
      unawaited(_playNextSeason());
    } else {
      if (_foreground &&
          !_sleepAtEpisodeEnd &&
          !_fromExploration &&
          !hasNext &&
          detail.nextSeason == null) {
        _completedWork = detail;
      }
      if (_sleepAtEpisodeEnd) _clearSleep();
      _stop();
      _notify();
    }
  }

  void _stop() {
    _pausedByBossKey = false;
    _playIntent = false;
    if (_createStandby != null) _dropStandby();
    endBoost();
    unawaited(player.pause());
    unawaited(saveProgress());
  }

  void syncSeasons(List<DramaSeason> seasons) {
    if (_closed ||
        seasons.isEmpty ||
        identical(seasons, detail.seasons) ||
        !seasons.any((season) => season.drama.id == detail.drama.id)) {
      return;
    }
    detail = DramaDetail(
      detail.drama,
      detail.episodes,
      warning: detail.warning,
      seasons: seasons,
    );
  }

  bool get switchingSeason => _advancingSeason;

  Future<void> _playNextSeason() async {
    final season = detail.nextSeason;
    if (season == null) return;
    DiaryService.add('[Play] 本季播完，切换到${season.label}');
    await _switchSeason(season, resume: false);
  }

  Future<bool> playSeason(DramaSeason season) async {
    if (season.drama.id == detail.drama.id) return true;
    DiaryService.add('[Play] 手动切换到${season.label}');
    return _switchSeason(season, resume: true);
  }

  Future<bool> _switchSeason(DramaSeason season, {required bool resume}) async {
    if (_advancingSeason || !_usable) return false;
    _advancingSeason = true;
    final ticket = _generation;
    _dropStandby();
    _preloader.clear();
    _notify();
    try {
      await saveProgress();
      final next = await repository.detail(season.drama);
      if (!_current(ticket) || !_foreground) return false;
      if (next.episodes.isEmpty) {
        throw AppFailure(tr('{0}暂时没有可播放的分集', [season.label]));
      }
      final watch = resume ? store.watched(season.drama.id) : null;
      final index = resumeEpisodeIndex(next.episodes, watch);
      final position =
          watch != null &&
              !watch.finished &&
              watch.episode == next.episodes[index].number
          ? watch.position
          : 0.0;
      _resetEpisodePlaybackCache();
      detail = DramaDetail(
        repository.catalogUpdates.current(season.drama).merge(next.drama),
        next.episodes,
        warning: next.warning,
        seasons: detail.seasons,
      );
      _openedIndex = -1;
      _index = index;
      _online = false;
      _notify();
      await play(index, position: position);
      return true;
    } catch (error) {
      DiaryService.add('[Play] 切换${season.label}失败：${_diagnostic(error)}');
      if (_current(ticket)) _stop();
      _notify();
      return false;
    } finally {
      _advancingSeason = false;
    }
  }

  void _clearSleep() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepAt = null;
    _sleepMinutes = 0;
    _sleepAtEpisodeEnd = false;
  }

  void setSleepTimer({int minutes = 0, bool episodeEnd = false}) {
    if (_closed) return;
    _clearSleep();
    if (episodeEnd) {
      _sleepAtEpisodeEnd = true;
      _dropQueuedNext();
    } else if (minutes > 0) {
      final after = Duration(minutes: minutes);
      _sleepMinutes = minutes;
      _sleepAt = DateTime.now().add(after);
      _sleepTimer = Timer(after, () {
        _clearSleep();
        if (!_closed) _stop();
        _notify();
      });
    }
    _notify();
  }

  bool get _defersRecovery =>
      !_foreground ||
      _resumeTimer != null ||
      (_fromExploration && ready && !local && !_playIntent);

  void _queueRecovery(String reason) {
    if (_closed || !_acceptErrors || _error != null) return;
    _pendingError = true;
    if (_defersRecovery || (_errorTimer?.isActive ?? false)) return;
    final ticket = _generation;
    final position = player.state.position;
    _errorTimer = Timer(const Duration(milliseconds: 900), () {
      if (!_current(ticket) || _defersRecovery || !_acceptErrors) return;
      _pendingError = false;
      final state = player.state;
      if (state.playing &&
          !state.buffering &&
          (state.width ?? 0) > 0 &&
          state.position > position + const Duration(milliseconds: 300)) {
        return;
      }
      unawaited(_recover(reason));
    });
  }

  /// 播放失败时换到另一条线路重试。
  ///
  /// 线路是从分集标题拆出来的，同一部剧的每条线路各有一套分集。
  /// 这里挑「当前没试过的一条」，用它在同一集号上的分集重新 resolve。
  /// 返回 true 表示已发起切换。
  Future<bool> _switchRoute(String reason) async {
    if (!store.playbackPreferences.autoSwitchRoute) return false;
    final routes = extractDetailRoutes(detail.episodes);
    if (routes.length < 2) return false;
    if (_currentRouteName.isEmpty) {
      _currentRouteName = _routeOfIndex(_index, routes);
    }
    _triedRoutes.add(_currentRouteName);
    if (_triedRoutes.length >= routes.length) return false;

    // 目标：同集号的下一条未试线路
    final wanted = detail.episodes[_index].number;
    for (final route in routes) {
      if (_triedRoutes.contains(route.name)) continue;
      final entry = episodeOnRoute(route);
      if (entry == null) continue;
      DiaryService.add(
        '[Play] 自动换线路 $reason：$_currentRouteName → ${route.name}（第 $wanted 集）',
      );
      _currentRouteName = route.name;
      final position = currentPosition;
      // 走 play 会重算地址；这里传入目标集的全局下标
      await play(
        entry.index,
        position: position,
        recovery: PlaybackRecoveryAction.alternative,
      );
      return true;
    }
    return false;
  }

  String _routeOfIndex(int index, List<EpisodeRoute> routes) {
    for (final route in routes) {
      if (route.entries.any((e) => e.index == index)) return route.name;
    }
    return routes.isEmpty ? '' : routes.first.name;
  }

  Future<void> _recover(String reason) async {
    final current = _plan;
    if (_closed ||
        !_acceptErrors ||
        !_foreground ||
        current == null ||
        _error != null) {
      return;
    }
    _acceptErrors = false;
    _syncHealthTimer();
    danmaku.setPlan(null);
    _errorTimer?.cancel();
    _pendingError = false;
    final queueTimeout = reason == 'queue_start_timeout';
    if (_canFallbackEngine && !queueTimeout) {
      await _fallbackEngine(reason);
      return;
    }
    final position = currentPosition;
    final action = current.local
        ? PlaybackRecoveryAction.stop
        : _recovery.next(
            current,
            preferRefresh: queueTimeout || reason == 'standby_start_timeout',
          );
    DiaryService.add(
      '[Play] 自动恢复 原因=$reason 处理=${action.name} 线路=${current.routeIndex + 1}/${current.routeCount}',
    );
    if (action != PlaybackRecoveryAction.stop) {
      await play(_index, position: position, recovery: action);
      return;
    }
    // 同一线路内换清晰度也失败了，再试换线路
    if (await _switchRoute(reason)) return;
    _resumePosition = position;
    final ticket = _generation;
    try {
      await _serialize(() async {
        if (!_current(ticket)) return;
        try {
          await saveProgress();
          _openedIndex = -1;
          await player.stop();
        } finally {
          await _release(current.session);
        }
      });
    } catch (_) {}
    if (!_current(ticket)) return;
    _loading = false;
    _localFailure = current.local;
    _loginRequired = false;
    final symptom = switch (reason) {
      'position_stalled_20s' => tr('画面长时间没有进度'),
      'early_completion' => tr('视频提前结束'),
      'open_exception' ||
      'standby_start_timeout' ||
      'queue_start_timeout' => tr('视频打开失败'),
      _ => tr('播放器报错'),
    };
    final routes = extractDetailRoutes(detail.episodes);
    final allTried = routes.length > 1 && _triedRoutes.length >= routes.length;
    _error = current.local
        ? '$symptom，本地视频没能播放。可重试或重新下载，也可以改为在线播放。'
        : allTried
        ? '$symptom，所有线路都试过了，暂时都无法播放。请稍后再试。'
        : '$symptom，自动恢复未成功。可重试、换一集或选择其他清晰度。';
    _notify();
  }

  Future<void> _release(String session) async {
    if (session.isEmpty) return;
    await repository.release(session).catchError((Object _) {});
  }

  Future<void> _serialize(Future<void> Function() operation) {
    final next = _operations.catchError((Object _) {}).then((_) => operation());
    _operations = next;
    return next;
  }

  Future<void> _configure(Player target, PlaybackPlan plan) async {
    final platform = target.platform;
    if (platform is! NativePlayer) return;
    if (Platform.isWindows) {
      await platform.setProperty('scale', 'spline36');
    }
    final decoder = store.playbackPreferences.televisionDecoder;
    final hwdec = switch (decoder) {
      TelevisionDecoder.software => 'no',
      TelevisionDecoder.hardwareDirect when Platform.isAndroid => 'mediacodec',
      TelevisionDecoder.hardware when Platform.isAndroid => 'mediacodec-copy',
      TelevisionDecoder.hardware when Platform.isIOS || Platform.isMacOS =>
        'videotoolbox-copy',
      TelevisionDecoder.hardware when Platform.isLinux => 'auto-copy',
      TelevisionDecoder.optimized || TelevisionDecoder.hardwareDirect
          when Platform.isIOS =>
        'videotoolbox,videotoolbox-copy',
      _ when Platform.isIOS => 'videotoolbox-copy',
      _ when Platform.isWindows => 'd3d11va',
      _ when Platform.isAndroid => 'auto-safe',
      _ when Platform.isMacOS => 'auto-safe',
      _ when Platform.isLinux => 'auto-safe',
      _ => null,
    };
    if (hwdec != null) {
      if (Platform.isWindows && identical(target, _player)) {
        CrashReporter.noteWindowsPlayback(
          backend: 'mpv',
          requestedDecoder: hwdec,
        );
      }
      await platform.setProperty('hwdec', hwdec);
      if (Platform.isIOS) {
        String configured;
        try {
          configured = await platform.getProperty('hwdec');
          if (configured.isEmpty) configured = 'unavailable';
        } catch (error) {
          configured = tr('读取失败({0})', [error.runtimeType]);
        }
        final role = identical(target, _player) ? 'active' : 'standby';
        unawaited(
          repository.recordVideoDiagnostic(
            'configure player=$role session=${plan.session} '
            'decoder=${decoder.name} hwdec_requested=$hwdec '
            'hwdec_option=$configured',
          ),
        );
      }
    }
    if (Platform.isAndroid) {
      await platform.setProperty('hwdec-codecs', 'all');
      await platform.setProperty('vd-lavc-skiploopfilter', 'nonkey');
      await platform.setProperty('vd-lavc-threads', '4');
      await platform.setProperty('vd-lavc-fast', 'yes');
      await platform.setProperty('video-sync', 'audio');
      await platform.setProperty('framedrop', 'vo');
    }
    await platform.setProperty(
      'demuxer-lavf-o',
      [
        'seg_max_retry=3',
        'strict=experimental',
        'allowed_extensions=ALL',
        plan.local
            ? 'protocol_whitelist=[file,crypto,data]'
            : 'protocol_whitelist=[http,https,tcp,tls,crypto,data,file]',
        if (plan.decryptionKey.isNotEmpty)
          'decryption_key=${plan.decryptionKey}',
      ].join(','),
    );
    await platform.setProperty('network-timeout', '20');
    if (!plan.local) {
      await platform.setProperty('cache', 'yes');
      await platform.setProperty(
        'cache-secs',
        '${store.playbackPreferences.cacheSeconds}',
      );
    }
    if (Platform.isIOS) {
      await platform.setProperty('vid', _videoHidden ? 'no' : 'auto');
    }
  }

  Future<void> play(
    int index, {
    double position = 0,
    PlaybackRecoveryAction? recovery,
    bool playWhenReady = true,
    PlaybackPlan? preparedPlan,
  }) => _play(
    index,
    position: position,
    recovery: recovery,
    playWhenReady: playWhenReady,
    preparedPlan: preparedPlan,
  );

  Future<void> _play(
    int index, {
    required double position,
    PlaybackRecoveryAction? recovery,
    required bool playWhenReady,
    PlaybackPlan? preparedPlan,
    void Function(PlaybackPlan)? retainPreviousPlan,
  }) async {
    if (!_usable ||
        index < 0 ||
        index >= detail.episodes.length ||
        !store.allowsSource(detail.drama.source)) {
      if (preparedPlan != null) await _release(preparedPlan.session);
      return;
    }
    _completedWork = null;
    _swapStartup = null;
    _queueStartup = null;
    _standbyRetryAt = null;
    final changingEpisode = index != _index;
    endBoost();
    _staleAudio = false;
    _cancelResumeWatchdog();
    _pausedSince = null;
    _pausedPosition = null;
    if (changingEpisode) _online = false;
    if (preparedPlan == null &&
        recovery == null &&
        position == 0 &&
        _foreground &&
        !store.locked &&
        _canPreopenStandby &&
        _standbyOpen &&
        _standbyIndex == index &&
        !_online) {
      final failure = _standbyFailure;
      if (failure == null) {
        _forceNext = false;
        return _swap(index, playWhenReady);
      }
      DiaryService.add('[Play] 丢弃下一集预开结果 index=$index reason=$failure');
    }
    final queue = _queuePlayer;
    if (preparedPlan == null &&
        recovery == null &&
        position == 0 &&
        queue != null &&
        _queuedIndex == index &&
        !_queuedExpired &&
        !_online) {
      final ticket = _generation;
      final context = _nextContext;
      final tag = _queuedTag;
      final installed = await _queuedInstallation?.future.timeout(
        const Duration(milliseconds: 250),
        onTimeout: () => false,
      );
      if (installed == true) {
        await _serialize(() async {
          if (!_current(ticket) ||
              _nextContext != context ||
              _queuedTag != tag ||
              _queuedExpired) {
            return;
          }
          unawaited(saveProgress());
          _queuedPlayIntent = playWhenReady;
          final advanced = await queue
              .advanceNextItem(play: _foreground && playWhenReady)
              .catchError((Object _) => false);
          if (!_current(ticket) || _queuedTag != tag) return;
          if (advanced) {
            _commitQueuedTransition(
              index: index,
              playWhenReady: playWhenReady,
              auto: false,
            );
          } else {
            _queuedPlayIntent = null;
          }
        });
      }
      if (!_current(ticket) || _nextContext != context) return;
    }
    _forceNext = false;
    _dropStandby();
    _dropQueuedNext();
    final targetEpisode = detail.episodes[index];
    Future<PlaybackPlan?>? handoff;
    if (preparedPlan == null &&
        recovery == null &&
        _foreground &&
        _visible &&
        index == adjacentEpisodeIndex(1)) {
      handoff = _preloader.claimInFlight(
        detail.drama,
        targetEpisode,
        quality: _quality,
        online: _online,
      );
    }
    var warmed = preparedPlan;
    if (handoff != null) {
      final ticket = _generation;
      final context = _nextContext;
      warmed = await handoff;
      if (!_current(ticket) || _nextContext != context) {
        if (warmed != null) await _release(warmed.session);
        return;
      }
    } else {
      if (preparedPlan == null && recovery == null && !_preloader.handingOff) {
        warmed = _preloader.take(
          detail.drama,
          targetEpisode,
          quality: _quality,
          online: _online,
        );
      } else {
        _preloader.clear();
      }
    }
    final ticket = ++_generation;
    _seekSequence++;
    _seekWatchdog?.cancel();
    danmaku.setPlan(null);
    _acceptErrors = false;
    _pendingError = false;
    _errorTimer?.cancel();
    _health.reset();
    if (recovery == null) {
      _resetCreditSkip();
      _recovery.reset();
      // 新一轮播放（切集/手动播放）重置换线路的尝试记录
      _triedRoutes.clear();
      _currentRouteName = '';
      _playIntent = playWhenReady;
    }
    if (!_playIntent) _pausedSince = DateTime.now();
    _resumePosition = position;
    _seekAllowDropUntil = null;
    _openedAt = position;
    if (index != _index) _resetEpisodePlaybackCache();
    _index = index;
    _audioDetected = false;
    if (onEpisodeCompleted != null) {
      _videoSize = null;
      _naturalRatio = null;
    }
    _loading = true;
    _error = null;
    _localFailure = false;
    _loginRequired = false;
    _loadingMessage = switch (recovery) {
      PlaybackRecoveryAction.alternative => tr('正在切换备用线路'),
      PlaybackRecoveryAction.refresh => tr('正在重新获取播放地址'),
      _ => tr('正在准备播放'),
    };
    _notify();
    PlaybackPlan? prepared;
    PlaybackPlan? retained;
    var installed = false;
    var stage = 'player.stop';
    try {
      await _serialize(() async {
        if (!_current(ticket)) return;
        await saveProgress();
        if (!_current(ticket)) return;
        _openedIndex = -1;
        await player.stop();
        final previous = _plan;
        _plan = null;
        if (previous == null || _closed) return;
        if (recovery == PlaybackRecoveryAction.alternative &&
            !changingEpisode) {
          retained = previous;
        } else if (retainPreviousPlan != null &&
            _current(ticket) &&
            !_authorizationExpiring(previous)) {
          try {
            retainPreviousPlan(previous);
          } catch (_) {
            await _release(previous.session);
          }
        } else {
          await _release(previous.session);
        }
      });
      if (!_current(ticket)) return;
      stage = 'prepare';
      final candidate = warmed;
      if (candidate != null) {
        try {
          await repository.pinPlayback(candidate);
          if (!_current(ticket)) return;
          prepared = await _loader.use(candidate);
          if (prepared != null) warmed = null;
        } catch (_) {
          warmed = null;
          await _release(candidate.session);
          if (!_current(ticket)) return;
        }
      }
      prepared ??= retained != null
          ? await _loader.fallback(retained!)
          : await _loader.load(
              detail.drama,
              detail.episodes[index],
              quality: _quality,
              online: _online,
            );
      if (prepared == null) return;
      final plan = prepared;
      await _serialize(() async {
        if (!_current(ticket)) {
          await _release(plan.session);
          return;
        }
        if (plan.url.isEmpty) throw AppFailure(tr('站源未返回播放地址，请重试'));
        stage = 'configure';
        await _configure(player, plan);
        stage = 'cache';
        await _limitCache(player, !_engaged);
        stage = 'audio';
        await _selectAudio(player, true);
        if (!_current(ticket)) {
          await _release(plan.session);
          return;
        }
        _plan = plan;
        installed = true;
        if (_engaged && _playIntent) {
          final cache = _startPlaybackCache(plan);
          if (cache != null) {
            await cache
                ._attach(plan)
                .timeout(
                  const Duration(milliseconds: 500),
                  onTimeout: () => false,
                );
            if (!_current(ticket)) return;
          }
        }
        _acceptErrors = true;
        stage = 'media';
        final media = Media(
          _mediaUrl(player, plan),
          httpHeaders: plan.headers,
          start: position > 0
              ? Duration(milliseconds: (position * 1000).round())
              : null,
          extras: {'tag': 'ep:$index:${++_queueSequence}'},
        );
        stage = 'player.open';
        final playOnOpen = _foreground && _playIntent;
        await player.open(media, play: playOnOpen);
        if (!_current(ticket)) return;
        stage = 'after_open';
        _openedIndex = index;
        _sampleWatchPosition(player.state.position, count: false);
        _health.reset();
        await _setRate(_rate);
        await _applyEqualizer();
        if (!_current(ticket)) return;
        _loading = false;
        _notify();
        danmaku.setPlan(plan);
        _syncDanmaku();
        _syncPlaybackCache();
        unawaited(syncMuteState());
        final shouldPlay = _foreground && _playIntent;
        if (_current(ticket) && shouldPlay != playOnOpen) {
          if (shouldPlay) {
            _resumePlayback(restartCompleted: false);
          } else {
            unawaited(player.pause());
          }
        }
      });
    } catch (error, stack) {
      if (_current(ticket)) {
        _logOpenFailure(stage, error, stack, prepared);
        if (prepared != null && identical(_plan, prepared)) {
          _acceptErrors = true;
          if (_canFallbackEngine) {
            await _fallbackEngine('open_exception');
          } else {
            _queueRecovery('open_exception');
          }
        } else {
          if (prepared != null) await _release(prepared.session);
          if (_current(ticket)) {
            // 解析就失败时先试换线路，换到了就不必报错
            if (await _switchRoute('resolve_failed')) return;
            if (!_current(ticket)) return;
            _loading = false;
            _localFailure = error is AppFailure && error.code == 'local_media';
            _loginRequired =
                error is AppFailure && error.code == 'source_login';
            _error = error is AppFailure
                ? error.message
                : tr('无法播放这一集，请重试或换一集。');
            _notify();
          }
        }
      } else if (prepared != null && !installed) {
        await _release(prepared.session);
      }
    } finally {
      if (warmed != null) await _release(warmed.session);
      if (retained != null) await _release(retained!.session);
    }
  }

  Future<void> _swap(int index, bool playWhenReady) async {
    final plan = _standbyPlan!;
    final next = _standby!;
    final previous = _player;
    final previousPlan = _plan;
    final volume = previous.state.volume;
    unawaited(saveProgress());
    _preloader.clear();
    final ticket = ++_generation;
    _seekSequence++;
    _seekWatchdog?.cancel();
    _pendingError = false;
    _errorTimer?.cancel();
    _health.reset();
    _recovery.reset();
    _playIntent = playWhenReady;
    _resumePosition = 0;
    _seekAllowDropUntil = null;
    _openedAt = 0;
    if (index != _index) _resetEpisodePlaybackCache();
    _index = index;
    _audioDetected = false;
    _error = null;
    _localFailure = false;
    _loginRequired = false;
    _loading = false;
    _detachStandby();
    _player = next;
    _standby = previous;
    _resetCreditSkip();
    _plan = plan;
    _bind();
    _openedIndex = index;
    _sampleWatchPosition(player.state.position, count: false);
    _acceptErrors = true;
    if (!plan.local && _foreground && _playIntent) {
      _swapStartup = (
        position: next.state.position,
        deadline: DateTime.now().add(const Duration(seconds: 5)),
      );
    }
    final stopping = _serializeStandby(() async {
      await previous.stop().catchError((Object _) {});
      if (previousPlan != null) unawaited(_release(previousPlan.session));
    });
    danmaku.setPlan(plan);
    _notify();
    _syncDanmaku();
    _syncPlaybackCache();
    unawaited(syncMuteState());
    try {
      await _limitCache(next, false, following: _createStandby != null);
      if (!_current(ticket)) return;
      await next.setVolume(volume);
      await _setRate(_rate);
      await _applyEqualizer(target: next);
      await stopping;
      if (!_current(ticket)) return;
      await _selectAudio(next, true);
      if (_current(ticket) && _foreground && _playIntent) await next.play();
    } catch (error, stack) {
      if (_current(ticket)) {
        _logOpenFailure('swap', error, stack, plan);
        _queueRecovery('open_exception');
      }
    }
  }

  bool get downloadWhilePlaying =>
      _episodeDownloadWhilePlaying ??
      store.playbackPreferences.downloadWhilePlaying;

  Future<void> setDownloadWhilePlaying(bool enabled) async {
    if (!_usable || !canCachePlayback) return;
    _episodeDownloadWhilePlaying = enabled;
    _syncPlaybackCache();
    _notify();
  }

  void _resetEpisodePlaybackCache() {
    _episodeDownloadWhilePlaying = null;
    _discardPlaybackCache();
  }

  void _syncPlaybackCache() {
    if (!_usable || !canCachePlayback || !downloadWhilePlaying) {
      _discardPlaybackCache();
      return;
    }
    final plan = _plan;
    if (_engaged &&
        ready &&
        _openedIndex == _index &&
        (_playIntent || player.state.playing) &&
        plan != null) {
      final cache = _startPlaybackCache(plan);
      if (cache != null) unawaited(cache._attach(plan));
    }
  }

  PlaybackCacheDecision? _startPlaybackCache(PlaybackPlan plan) {
    if (!_usable || !canCachePlayback || !downloadWhilePlaying || plan.local) {
      return null;
    }
    return _playbackCache ??= PlaybackCacheDecision._(
      repository,
      store,
      detail.drama,
      episode,
      plan,
    );
  }

  void _discardPlaybackCache() {
    final cache = _playbackCache;
    _playbackCache = null;
    if (cache != null) unawaited(cache.discard().catchError((Object _) {}));
  }

  PlaybackCacheDecision? leave() {
    if (_closed || _leaving) return null;
    _leaving = true;
    _acceptErrors = false;
    _preloader.clear();
    _dropStandby();
    _dropQueuedNext();
    final cache = _playbackCache;
    _playbackCache = null;
    return cache;
  }

  void _prime() {
    final next = adjacentEpisodeIndex(1);
    if (!_usable ||
        !_foreground ||
        !_visible ||
        store.locked ||
        !store.allowsSource(detail.drama.source) ||
        !_preparesNext ||
        !_preopensNext ||
        _sleepAtEpisodeEnd ||
        !ready ||
        _openedIndex != _index ||
        player.state.completed ||
        !_inNextPreopenWindow ||
        _preloader.handingOff ||
        !_preloader.ready ||
        next == null) {
      return;
    }
    final queue = _queuePlayer;
    if (queue != null) {
      if (!_autoAdvance || _queuedIndex >= 0) return;
      final plan = _preloader.take(
        detail.drama,
        detail.episodes[next],
        quality: _quality,
        online: _online,
      );
      if (plan == null) return;
      final tag = 'ep:$next:${++_queueSequence}';
      _queuedIndex = next;
      _queuedPlan = plan;
      _queuedTag = tag;
      _queuedAt = DateTime.now();
      _queuedSourceDuration = player.state.duration;
      final installation = _queuedInstallation = Completer<bool>();
      unawaited(_queueNext(queue, plan, tag, installation));
      return;
    }
    if (!_canPreopenStandby || _standbyIndex >= 0 || _standbyCoolingDown) return;
    final plan = _preloader.take(
      detail.drama,
      detail.episodes[next],
      quality: _quality,
      online: _online,
    );
    if (plan == null) return;
    _standbyIndex = next;
    _standbyPlan = plan;
    if (_createStandby != null) {
      _standbyOptions = (
        decoder: store.playbackPreferences.televisionDecoder,
        cacheSeconds: _followingCacheSeconds,
      );
    }
    unawaited(_openStandby(plan));
  }

  Future<void> _queueNext(
    SeamlessQueuePlayer queue,
    PlaybackPlan plan,
    String tag,
    Completer<bool> installation,
  ) async {
    try {
      await repository.pinPlayback(plan);
      if (_closed || _queuedTag != tag) return;
      await queue.setNextItem(
        _mediaUrl(player, plan),
        headers: plan.headers,
        tag: tag,
      );
    } catch (_) {
      if (!_closed && _queuedTag == tag) _dropQueuedNext();
    } finally {
      if (!installation.isCompleted) {
        installation.complete(!_closed && _queuedTag == tag);
      }
    }
  }

  void _handleQueueTransition(({String tag, bool auto}) event) {
    if (_closed || _queuedPlan == null || event.tag != _queuedTag) return;
    _commitQueuedTransition(
      index: _queuedIndex,
      playWhenReady: event.auto
          ? _playIntent
          : _queuedPlayIntent ?? _playIntent,
      auto: event.auto,
    );
  }

  void _commitQueuedTransition({
    required int index,
    required bool playWhenReady,
    required bool auto,
  }) {
    final plan = _queuedPlan;
    if (plan == null || _closed) return;
    if (auto) {
      _recordCompletedEpisode(_queuedSourceDuration);
      unawaited(_saveProgress(completedDuration: _queuedSourceDuration));
    }
    if (_queuedExpired) {
      _openedIndex = -1;
      _dropQueuedNext();
      DiaryService.add('[Play] 队列地址过期，重新获取 index=$index');
      unawaited(play(index, playWhenReady: playWhenReady));
      return;
    }
    final previousPlan = _plan;
    if (index != _index) _resetEpisodePlaybackCache();
    _forceNext = false;
    _cancelNextWarm();
    _queuedPlan = null;
    _queuedIndex = -1;
    _queuedTag = '';
    final installation = _queuedInstallation;
    _queuedInstallation = null;
    if (installation != null && !installation.isCompleted) {
      installation.complete(false);
    }
    _queuedPlayIntent = null;
    _preloader.clear();
    ++_generation;
    _seekSequence++;
    _seekWatchdog?.cancel();
    _pendingError = false;
    _errorTimer?.cancel();
    _health.reset();
    _recovery.reset();
    _triedRoutes.clear();
    _currentRouteName = '';
    _staleAudio = false;
    _cancelResumeWatchdog();
    _pausedSince = playWhenReady ? null : DateTime.now();
    _pausedPosition = null;
    _playIntent = playWhenReady;
    _resumePosition = 0;
    _seekAllowDropUntil = null;
    _openedAt = 0;
    _index = index;
    _openedIndex = index;
    _lastWatchDuration = null;
    if (_fromExploration) {
      DiaryService.add(
        '[Play] queued episode transition auto=$auto index=$index',
      );
    }
    _sampleWatchPosition(Duration.zero, count: false);
    _resetCreditSkip();
    _audioDetected = false;
    _error = null;
    _localFailure = false;
    _loginRequired = false;
    _loading = false;
    _plan = plan;
    _acceptErrors = true;
    _queueStartup = !plan.local && _visible && _foreground && playWhenReady
        ? QueueStartup(DateTime.now(), player.state.position)
        : null;
    if (previousPlan != null) unawaited(_release(previousPlan.session));
    danmaku.setPlan(plan);
    _notify();
    _syncDanmaku();
    _syncPlaybackCache();
  }

  void _dropQueuedNext() {
    _cancelNextWarm();
    final plan = _queuedPlan;
    final hadQueued =
        _queuedIndex >= 0 || plan != null || _queuedTag.isNotEmpty;
    _queuedPlan = null;
    _queuedIndex = -1;
    _queuedTag = '';
    final installation = _queuedInstallation;
    _queuedInstallation = null;
    if (installation != null && !installation.isCompleted) {
      installation.complete(false);
    }
    _queuedPlayIntent = null;
    if (hadQueued) {
      unawaited(_queuePlayer?.clearNextItem().catchError((Object _) {}));
    }
    if (plan != null) unawaited(_release(plan.session));
  }

  Future<void> _serializeStandby(Future<void> Function() operation) {
    final next = _standbyOperations
        .catchError((Object _) {})
        .then((_) => operation());
    _standbyOperations = next;
    return next;
  }

  Future<void> _openStandby(PlaybackPlan plan) async {
    bool current() =>
        _usable && identical(_standbyPlan, plan) && _canPreopenStandby;
    try {
      final pin = _standbyPin = Future<void>.sync(
        () => repository.pinPlayback(plan),
      );
      await pin;
      if (!current()) return;
      await _serializeStandby(() async {
        if (!current()) return;
        final standby = _standby ??= _createStandby!();
        _standbyErrors = standby.stream.error.listen((message) {
          if (current() && message.trim().isNotEmpty) {
            _failStandby('player_error');
          }
        });
        await _configure(standby, plan);
        if (!current()) return;
        await _limitCache(standby, true, following: _createStandby != null);
        if (!current()) return;
        await _selectAudio(standby, false);
        if (!current()) return;
        await standby.open(
          Media(_mediaUrl(standby, plan), httpHeaders: plan.headers),
          play: false,
        );
        if (!current()) return;
        if (_standbyFailure case final failure?) {
          _failStandby(failure);
          return;
        }
        _standbyOpen = true;
        _standbyAt = DateTime.now();
        _notify();
      });
    } catch (_) {
      if (current()) _failStandby('open_exception');
    }
  }

  bool get _standbyCoolingDown =>
      _standbyRetryAt != null && DateTime.now().isBefore(_standbyRetryAt!);

  String? get _standbyFailure {
    final plan = _standbyPlan;
    if (plan == null) return null;
    if (_standby?.state.completed == true) return 'completed';
    if (_authorizationExpiring(plan) ||
        (_standbyOpen &&
            DateTime.now().difference(_standbyAt) >= const Duration(minutes: 8))) {
      return 'expired';
    }
    return null;
  }

  void _failStandby(String reason) {
    DiaryService.add('[Play] 丢弃下一集预开结果 index=$_standbyIndex reason=$reason');
    _standbyRetryAt = DateTime.now().add(const Duration(seconds: 30));
    _dropStandby();
    _notify();
  }

  void _detachStandby() {
    _cancelStandbyIdle();
    unawaited(_standbyErrors?.cancel());
    _standbyErrors = null;
    _standbyPlan = null;
    _standbyPin = null;
    _standbyIndex = -1;
    _standbyOpen = false;
    _standbyOptions = null;
  }

  void _dropStandby() {
    _cancelNextWarm();
    final plan = _standbyPlan;
    final pin = _standbyPin;
    final standby = _standby;
    final dispose = _createStandby != null;
    _detachStandby();
    if (dispose) _standby = null;
    final retiring = standby != null && (dispose || plan != null)
        ? _serializeStandby(() async {
            if (dispose) {
              await _destroyPlayer(standby);
            } else {
              await standby.stop().catchError((Object _) {});
            }
          })
        : Future<void>.value();
    if (plan != null) {
      unawaited(
        Future.wait([
          retiring,
          if (pin != null) pin.catchError((Object _) {}),
        ]).then((_) => _release(plan.session)),
      );
    }
  }

  Future<void> _destroyPlayer(Player target) async {
    try {
      await (_disposePlayer?.call(target) ?? target.dispose());
    } catch (_) {}
  }

  Future<void> _limitCache(
    Player target,
    bool limited, {
    bool following = false,
  }) async {
    final platform = target.platform;
    if (platform is! NativePlayer) return;
    final megabytes = limited ? (following ? 16 : 128) : 1024;
    await platform.setProperty(
      'demuxer-max-bytes',
      '${megabytes * 1024 * 1024}',
    );
    if (following) {
      final seconds = limited
          ? _followingCacheSeconds
          : store.playbackPreferences.cacheSeconds;
      await platform.setProperty('cache-secs', '$seconds');
    }
  }

  Future<int?> networkSpeed() async {
    final platform = player.platform;
    if (_closed || local) return null;
    if (platform is! NativePlayer && platform is! SeamlessQueuePlayer) {
      return null;
    }
    if (_speedReading || _loading || !_foreground || !player.state.playing) {
      return _networkSpeed;
    }
    final resumeAt = _speedResumeAt;
    if (resumeAt != null) {
      final progressed =
          player.state.position > resumeAt + const Duration(milliseconds: 500);
      if (!progressed && DateTime.now().isBefore(_speedResumeDeadline!)) {
        return _networkSpeed;
      }
      _speedResumeAt = null;
      _speedResumeDeadline = null;
    }
    if (player.state.buffering) return _networkSpeed;
    _speedReading = true;
    try {
      final int? speed;
      if (platform is SeamlessQueuePlayer) {
        speed = await (platform as SeamlessQueuePlayer)
            .networkSpeedBytesPerSecond();
      } else {
        final value = await (platform as NativePlayer).getProperty(
          'cache-speed',
        );
        speed = double.tryParse(value)?.round();
      }
      if (speed != null) _networkSpeed = speed;
      return _networkSpeed;
    } catch (_) {
      return _networkSpeed;
    } finally {
      _speedReading = false;
    }
  }

  Future<void> _selectAudio(Player target, bool enabled) async {
    final platform = target.platform;
    if (platform is! NativePlayer || !Platform.isIOS) return;
    await platform.setProperty('aid', enabled ? 'auto' : 'no');
  }

  Future<void> selectSubtitleTrack(SubtitleTrack track) =>
      player.setSubtitleTrack(track);

  Future<void> selectAudioTrack(AudioTrack track) =>
      player.setAudioTrack(track);

  Future<Uint8List?> captureFrame() {
    final platform = player.platform;
    if (platform is AndroidExoPlayer) return platform.screenshot(preview: true);
    return player.screenshot(format: 'image/png', includeLibassSubtitles: true);
  }

  Future<Directory> _screenshotDirectory() async {
    final custom = store.playbackPreferences.screenshotDirectory;
    if (custom != null && custom.isNotEmpty) return Directory(custom);
    if (Platform.isAndroid || Platform.isIOS) {
      final base = await getApplicationSupportDirectory();
      return Directory('${base.path}${Platform.pathSeparator}screenshots');
    }
    final downloads = await getDownloadsDirectory();
    return downloads ??
        Directory((await getApplicationSupportDirectory()).path);
  }

  Future<String?> saveScreenshot() async {
    final generation = _generation;
    final bytes = await player.screenshot(
      format: 'image/png',
      includeLibassSubtitles: true,
    );
    if (bytes == null || !_usable || generation != _generation) return null;
    final directory = await _screenshotDirectory();
    await directory.create(recursive: true);
    final file = File(
      '${directory.path}${Platform.pathSeparator}shot_${DateTime.now().millisecondsSinceEpoch}.png',
    );
    await file.writeAsBytes(bytes);
    DiaryService.add('[Play] 截图已保存 ${file.path}');
    return file.path;
  }

  Future<List<String>> saveLongScreenshot({int count = 9}) async {
    final generation = _generation;
    final directory = await _screenshotDirectory();
    await directory.create(recursive: true);
    final batch = DateTime.now().millisecondsSinceEpoch;
    final saved = <String>[];
    for (var index = 0; index < count; index++) {
      if (!_usable || generation != _generation) break;
      final bytes = await player.screenshot(
        format: 'image/png',
        includeLibassSubtitles: true,
      );
      if (!_usable || generation != _generation) break;
      if (bytes != null) {
        final file = File(
          '${directory.path}${Platform.pathSeparator}long_${batch}_${index + 1}.png',
        );
        await file.writeAsBytes(bytes);
        saved.add(file.path);
      }
      if (index < count - 1) {
        await Future<void>.delayed(const Duration(seconds: 1));
      }
    }
    DiaryService.add('[Play] 长截图已保存 ${saved.length} 张到 ${directory.path}');
    return saved;
  }

  ({Duration? intro, Duration? outro}) get creditPoints =>
      store.creditsFor(detail.drama.id);
  bool get autoSkipCredits => store.autoSkipCredits;
  bool get canMarkCreditPoint =>
      ready &&
      player.state.position >= const Duration(seconds: 2) &&
      player.state.duration - player.state.position >=
          const Duration(seconds: 2);

  Future<void> setAutoSkipCredits(bool enabled) async {
    await store.setAutoSkipCredits(enabled);
    _notify();
  }

  Future<void> markCreditPoint({
    required bool intro,
    bool clear = false,
  }) async {
    if (!clear && !canMarkCreditPoint) return;
    final position = player.state.position;
    final point = intro ? position : player.state.duration - position;
    await store.setCreditPoint(
      detail.drama.id,
      intro: intro,
      point: clear ? null : point,
    );
    _notify();
  }

  void _resetCreditSkip() {
    _introSkipped = false;
    _outroSkipped = false;
    _previousCreditPosition = null;
  }

  void _maybeSkipCredits(Duration position) {
    final previous = _previousCreditPosition;
    _previousCreditPosition = position;
    if (!ready ||
        !_foreground ||
        !_playIntent ||
        !_engaged ||
        audio ||
        _abLoop && _abA != null && _abB != null ||
        !autoSkipCredits) {
      return;
    }
    final duration = player.state.duration;
    final points = creditPoints;
    final intro = points.intro ?? Duration.zero;
    final outro = points.outro ?? Duration.zero;
    if (duration < intro + outro + const Duration(seconds: 5)) return;
    if (!_introSkipped &&
        _openedAt <= 2 &&
        position <= const Duration(seconds: 2) &&
        position < intro) {
      _introSkipped = true;
      unawaited(seekTo(intro));
      return;
    }
    final outroStart = duration - outro;
    if (!_outroSkipped &&
        outro > Duration.zero &&
        previous != null &&
        previous < outroStart &&
        position >= outroStart &&
        position - previous <= const Duration(seconds: 3)) {
      _outroSkipped = true;
      unawaited(seekTo(duration - const Duration(milliseconds: 250)));
    }
  }

  void setAbA() {
    if (!ready) return;
    _abA = player.state.position;
    _abB = null;
    _notify();
  }

  void setAbB() {
    if (!ready) return;
    final b = player.state.position;
    _abB = b;
    final a = _abA;
    if (a != null && b > a) {
      unawaited(
        setAbLoop(true).catchError((Object error) {
          DiaryService.add('[Play] A-B 循环保存失败：${_diagnostic(error)}');
        }),
      );
    } else {
      _notify();
    }
  }

  Future<void> setAbLoop(bool enabled) async {
    _abLoop = enabled;
    if (!enabled) {
      _abA = null;
      _abB = null;
    }
    await _savePreferences(_preferences);
    _notify();
  }

  Future<void> setEqualizerPreset(EqualizerPreset preset) async {
    _equalizerPreset = preset;
    _equalizerGains = List<double>.of(preset.gains);
    await _applyEqualizer();
    await _savePreferences(_preferences);
    _notify();
  }

  Future<void> setEqualizerGain(int band, double gain) async {
    if (band < 0 || band >= _equalizerGains.length) return;
    final gains = List<double>.of(_equalizerGains);
    gains[band] = gain.clamp(equalizerGainMin, equalizerGainMax).toDouble();
    _equalizerGains = gains;
    _equalizerPreset = EqualizerPreset.custom;
    await _applyEqualizer();
    _notify();
    _equalizerSaveTimer?.cancel();
    _equalizerSaveTimer = Timer(const Duration(milliseconds: 500), () {
      unawaited(_savePreferences(_preferences).catchError((Object _) {}));
    });
  }

  String _equalizerFilter() {
    final gains = _equalizerGains;
    if (gains.every((gain) => gain == 0)) return '';
    final parts = <String>[
      for (var index = 0; index < equalizerBands.length; index++)
        'f${index + 1}=${equalizerBands[index]}',
      for (var index = 0; index < gains.length; index++)
        'g${index + 1}=${gains[index].toStringAsFixed(1)}',
    ];
    return 'equalizer=${parts.join(':')}';
  }

  Future<void> _applyEqualizer({Player? target}) async {
    final platform = (target ?? player).platform;
    if (platform is! NativePlayer) return;
    await platform.setProperty('af', _equalizerFilter());
  }

  Future<void> _fallbackEngine(String reason) async {
    final create = _nativeFallback;
    if (_closed || _engineFellBack || create == null || _queuePlayer == null) {
      return;
    }
    final ticket = ++_generation;
    _engineFellBack = true;
    _acceptErrors = false;
    _pendingError = false;
    _errorTimer?.cancel();
    final position = currentPosition;
    final plan = _plan;
    final previous = _player;
    DiaryService.add('[Play] ExoPlayer 播放失败（$reason），改用 mpv 继续播放');
    _dropQueuedNext();
    _dropStandby();
    final next = create();
    _player = next;
    _bind();
    _notify();
    var failed = false;
    try {
      await next.setVolume(_unmutedVolume);
      if (!_current(ticket)) return;
      if (plan != null) {
        await _configure(next, plan);
        if (!_current(ticket)) return;
        await _limitCache(next, !_engaged);
        if (!_current(ticket)) return;
        await next.open(
          Media(
            _mediaUrl(next, plan),
            httpHeaders: plan.headers,
            start: position > 0
                ? Duration(milliseconds: (position * 1000).round())
                : null,
          ),
          play: _foreground && _playIntent,
        );
        if (!_current(ticket)) return;
        _openedIndex = _index;
        _health.reset();
        await _setRate(_rate);
        if (!_current(ticket)) return;
        _loading = false;
        danmaku.setPlan(plan);
        _syncDanmaku();
      }
    } catch (error, stack) {
      failed = true;
      if (_current(ticket)) {
        _logOpenFailure('engine_fallback', error, stack, plan);
        _acceptErrors = true;
        _syncHealthTimer();
        _queueRecovery('engine_fallback');
      }
    } finally {
      unawaited(_destroyPlayer(previous));
    }
    if (failed || !_current(ticket)) return;
    _acceptErrors = true;
    _notify();
  }

  Future<void> playWork(
    DramaDetail work,
    int index, {
    double position = 0,
    PlaybackPlan? plan,
    bool playWhenReady = true,
    void Function(PlaybackPlan)? retainPreviousPlan,
  }) async {
    if (!_usable ||
        index < 0 ||
        index >= work.episodes.length ||
        !store.allowsSource(work.drama.source)) {
      if (plan != null) await _release(plan.session);
      return;
    }
    _swapStartup = null;
    _queueStartup = null;
    final ticket = ++_generation;
    await saveProgress();
    if (!_current(ticket)) {
      if (plan != null) await _release(plan.session);
      return;
    }
    final previous = _plan;
    final canRetain =
        ready &&
        !_pendingError &&
        _openedIndex == _index &&
        previous != null &&
        previous.url.isNotEmpty &&
        previous.session.isNotEmpty &&
        !_authorizationExpiring(previous);
    _openedIndex = -1;
    _dropStandby();
    _dropQueuedNext();
    _preloader.clear();
    _resetEpisodePlaybackCache();
    detail = work;
    _online = false;
    await _play(
      index,
      position: position,
      playWhenReady: playWhenReady,
      preparedPlan: plan,
      retainPreviousPlan: canRetain ? retainPreviousPlan : null,
    );
  }

  void setFollowingPreopenForeground(bool foreground) {
    if (_closed ||
        _createStandby == null ||
        _followingPreopenForeground == foreground) {
      return;
    }
    _followingPreopenForeground = foreground;
    _syncPreload();
  }

  void setExploration(bool value, {bool forceNext = false}) {
    if (_closed) return;
    _exploration = value;
    _forceNext = forceNext;
    if (value) {
      _nextContext++;
      _dropStandby();
      _dropQueuedNext();
      if (_preloader.handingOff) _preloader.pause();
    }
    _syncPreload();
    _notify();
  }

  void start(int index, {double position = 0}) {
    if (!_usable) return;
    final wasEngaged = _engaged;
    _engaged = true;
    if (index != _index ||
        (position - _openedAt).abs() > .5 ||
        _error != null) {
      unawaited(play(index, position: position));
      return;
    }
    _completedWork = null;
    _playIntent = true;
    if (!wasEngaged) unawaited(_limitCache(player, false));
    if (ready) _resumePlayback(restartCompleted: false);
    _notify();
  }

  Future<void> retry() =>
      play(_index, position: currentPosition, playWhenReady: true);

  Future<void> retryFromStart() => play(_index);

  Future<void> switchOnline() {
    _online = true;
    return retry();
  }

  Future<bool> next() async {
    final index = adjacentEpisodeIndex(1);
    if (index == null) return false;
    await play(index);
    return true;
  }

  Future<bool> previous() async {
    final index = adjacentEpisodeIndex(-1);
    if (index == null) return false;
    await play(index);
    return true;
  }

  void togglePlayback() {
    if (!_usable || _error != null) return;
    _pausedByBossKey = false;
    if (_loading) {
      setPlaying(!_playIntent);
      return;
    }
    endBoost();
    _health.reset();
    if (_playIntent) {
      _markPaused();
      _stop();
      _cancelResumeWatchdog();
      _scheduleStandbyIdle();
    } else {
      _completedWork = null;
      _playIntent = true;
      _resumePlayback();
    }
    _syncDanmaku();
    _notify();
  }

  void _markPaused() {
    _pausedSince ??= DateTime.now();
    if (_openedIndex == _index) {
      _pausedPosition ??= Duration(
        milliseconds: (currentPosition * 1000).round(),
      );
    }
  }

  void _resumePlayback({bool restartCompleted = true}) {
    if (!_foreground) return;
    _cancelStandbyIdle();
    final since = _pausedSince;
    _pausedSince = null;
    final paused = since == null
        ? 0
        : DateTime.now().difference(since).inSeconds;
    final target = player;
    final ticket = _generation;
    final state = target.state;
    final position = _pausedPosition ?? _effectivePosition(state.position);
    _pausedPosition = null;
    final plan = _plan;
    final reachedEnd =
        state.duration > Duration.zero &&
        position >= state.duration - const Duration(seconds: 2);
    if (state.completed && reachedEnd && !_pendingError && restartCompleted) {
      unawaited(play(_index));
      return;
    }
    if (plan != null &&
        !plan.local &&
        (_authorizationExpiring(plan) || (state.completed && !reachedEnd))) {
      unawaited(_refreshAt(position));
      return;
    }
    if (paused >= 5) DiaryService.add('[Play] 恢复播放，已暂停 $paused 秒');
    if (!local && (paused >= 5 || _pendingError)) {
      _armResumeWatchdog(position);
    }
    _holdNetworkSpeed();
    final flushAudio = _staleAudio;
    _staleAudio = false;
    unawaited(() async {
      try {
        if (flushAudio &&
            state.duration > Duration.zero &&
            position > Duration.zero) {
          await target.seek(position);
        }
        if (_current(ticket) &&
            _foreground &&
            _playIntent &&
            identical(player, target)) {
          await target.play();
        }
      } catch (_) {
        if (_current(ticket) && _playIntent && identical(player, target)) {
          _queueRecovery('resume_error');
        }
      }
    }());
  }

  void _armResumeWatchdog(Duration position) {
    _cancelResumeWatchdog();
    final ticket = _generation;
    _resumeTimer = Timer(const Duration(seconds: 5), () {
      _resumeTimer = null;
      if (!_current(ticket) || !_foreground || !_playIntent) return;
      final current = player.state.position;
      if (current > position + const Duration(milliseconds: 300) &&
          !_isUnexpectedPositionDrop(current)) {
        _pendingError = false;
        return;
      }
      DiaryService.add('[Play] 恢复后 5 秒没有进展，重新获取当前集播放地址');
      unawaited(_refreshAt(position));
    });
  }

  void _cancelResumeWatchdog() {
    _resumeTimer?.cancel();
    _resumeTimer = null;
  }

  bool _authorizationExpiring(PlaybackPlan plan) =>
      plan.expiresAt > 0 &&
      plan.expiresAt <=
          DateTime.now().add(const Duration(seconds: 5)).millisecondsSinceEpoch;

  Future<void> _refreshAt(Duration target) => play(
    _index,
    position: target.inMilliseconds / 1000,
    recovery: PlaybackRecoveryAction.refresh,
  );

  Future<void> _reopen(Duration target) async {
    final position = target.inMilliseconds / 1000;
    _resumePosition = position;
    _seekAllowDropUntil = null;
    final plan = _plan;
    if (plan == null ||
        plan.local ||
        plan.url.isEmpty ||
        _authorizationExpiring(plan)) {
      if (!local) await _refreshAt(target);
      return;
    }
    final ticket = _generation;
    _dropQueuedNext();
    try {
      _health.reset();
      _staleAudio = false;
      await player.open(
        Media(
          _mediaUrl(player, plan),
          httpHeaders: plan.headers,
          start: position > 0
              ? Duration(milliseconds: (position * 1000).round())
              : null,
          extras: {'tag': 'ep:$_index:${++_queueSequence}'},
        ),
        play: _foreground && _playIntent,
      );
      if (_current(ticket)) _openedIndex = _index;
    } catch (_) {
      if (_current(ticket)) await _refreshAt(target);
    }
  }

  void _scheduleStandbyIdle() {
    _cancelStandbyIdle();
    if (_standby == null) return;
    _standbyIdleTimer = Timer(const Duration(minutes: 1), () {
      _standbyIdleTimer = null;
      if (_closed || _playIntent || _standbyIndex < 0) return;
      _dropStandby();
    });
  }

  void _cancelStandbyIdle() {
    _standbyIdleTimer?.cancel();
    _standbyIdleTimer = null;
  }

  Future<bool> seekTo(Duration target) async {
    if (!_usable || !ready) return false;
    _sampleWatchPosition(player.state.position, count: false);
    _lastWatchPosition = null;
    _cancelResumeWatchdog();
    _swapStartup = null;
    _queueStartup = null;
    final ticket = ++_seekSequence;
    final generation = _generation;
    final previousResume = _resumePosition;
    _resumePosition = target.inMilliseconds / 1000;
    _seekAllowDropUntil = DateTime.now().add(const Duration(seconds: 3));
    danmaku.beginSeek();
    var succeeded = false;
    try {
      await player.seek(target);
      succeeded = true;
    } catch (error) {
      if (!_closed && ticket == _seekSequence && generation == _generation) {
        _resumePosition = previousResume;
        _seekAllowDropUntil = null;
      }
      DiaryService.add('[Play] 跳转失败 目标=${target.inSeconds}s：$error');
    } finally {
      if (!_closed && ticket == _seekSequence && generation == _generation) {
        if (succeeded && !_playIntent) _pausedPosition = target;
        _lastWatchPosition = succeeded ? target : player.state.position;
        danmaku.endSeek(succeeded ? target : player.state.position);
      }
    }
    if (succeeded && ticket == _seekSequence) _watchSeek(target);
    return succeeded;
  }

  void _watchSeek(Duration target) {
    _seekWatchdog?.cancel();
    final ticket = _seekSequence;
    Duration? settled;
    _seekWatchdog = Timer(const Duration(milliseconds: 2500), () {
      if (!_seekWatchStillValid(ticket)) return;
      settled = player.state.position;
      _seekWatchdog = Timer(const Duration(milliseconds: 2500), () {
        _seekWatchdog = null;
        if (!_seekWatchStillValid(ticket)) return;
        final position = player.state.position;
        if ((position - target).abs() <= const Duration(seconds: 2)) return;
        if (position > settled! + const Duration(milliseconds: 800)) return;
        DiaryService.add(
          '[Play] 跳转未生效 目标=${target.inSeconds}s '
          '位置=${position.inSeconds}s，重新打开当前线路',
        );
        unawaited(_reopen(target));
      });
    });
  }

  bool _seekWatchStillValid(int ticket) =>
      !_closed &&
      ticket == _seekSequence &&
      _playIntent &&
      _foreground &&
      !_loading &&
      _error == null;

  Duration? seekBy(int seconds) {
    final duration = player.state.duration;
    if (!ready || duration <= Duration.zero) return null;
    final base = _effectivePosition(player.state.position);
    final target = Duration(
      milliseconds: (base.inMilliseconds + seconds * 1000).clamp(
        0,
        duration.inMilliseconds,
      ),
    );
    unawaited(seekTo(target));
    return target;
  }

  Future<void> _setRate(double value) {
    _rates = _rates
        .catchError((Object _) {})
        .then((_) => player.setRate(value));
    return _rates.catchError((Object _) {});
  }

  void beginBoost() {
    if (!ready || _boostTimer != null || _boosting) return;
    _boostTimer = Timer(const Duration(milliseconds: 350), () {
      _boostTimer = null;
      if (_closed ||
          !ready ||
          !player.state.playing ||
          player.state.completed) {
        return;
      }
      _boosting = true;
      unawaited(_setRate(_rate));
      _notify();
    });
  }

  void holdBoost() {
    if (!_usable || _boosting) return;
    _boostTimer?.cancel();
    _boostTimer = null;
    _boosting = true;
    unawaited(_setRate(_rate));
    _notify();
  }

  void setBoostLocked(bool locked) {
    if (_boostLocked == locked) return;
    if (locked) {
      holdBoost();
      _boostLocked = true;
      _notify();
    } else {
      _boostLocked = false;
      endBoost();
      _notify();
    }
  }

  void setLocked(bool locked) {
    if (_locked == locked) return;
    _locked = locked;
    if (_createStandby != null) _syncPreload();
    _notify();
  }

  bool endBoost() {
    if (_boostLocked) return false;
    final boosted = _boosting;
    _boostTimer?.cancel();
    _boostTimer = null;
    _boosting = false;
    if (boosted) {
      unawaited(_setRate(_speed));
      _notify();
    }
    return boosted;
  }

  void setVolume(double value) {
    final volume = value.clamp(0.0, 100.0);
    if (volume > 0) {
      _unmutedVolume = volume;
      _volumeTimer?.cancel();
      _volumeTimer = Timer(const Duration(milliseconds: 500), _saveVolume);
    }
    _applyVolume(volume);
  }

  bool _muted = false;
  double _lastSystemVolume = 0.5;
  bool get muted => _muted;
  double get systemVolume => _muted ? 0 : _lastSystemVolume;

  Future<void> syncMuteState() async {
    if (Platform.isAndroid) {
      final volume = await AppDevice.volume();
      if (volume == null) return;
      _muted = volume <= 0;
      if (!_muted) _lastSystemVolume = volume;
    } else {
      _muted = player.state.volume <= 0;
    }
    _notify();
  }

  Future<void> toggleMute() async {
    if (Platform.isAndroid) {
      final current = await AppDevice.volume();
      if (current == null) return;
      if (current > 0) _lastSystemVolume = current;
      await AppDevice.setVolume(current > 0 ? 0 : _lastSystemVolume);
      return syncMuteState();
    }
    final current = player.state.volume;
    if (current > 0) {
      _unmutedVolume = current;
      _applyVolume(0);
      _muted = true;
    } else {
      _applyVolume(_unmutedVolume > 0 ? _unmutedVolume : 100);
      _muted = false;
    }
    _notify();
  }

  void _saveVolume() {
    _volumeTimer = null;
    unawaited(store.setPlayerVolume(_unmutedVolume).catchError((Object _) {}));
  }

  void _applyVolume(double volume) {
    if (!player.state.playing) _staleAudio = true;
    unawaited(player.setVolume(volume));
  }

  double changeVolume(double delta) {
    final volume = (player.state.volume + delta).clamp(0.0, 100.0);
    setVolume(volume);
    return volume;
  }

  Future<void> _savePreferences(PlaybackPreferences preferences) async {
    if (!_usable) throw StateError(tr('当前用户已变更'));
    await store.setPlaybackPreferences(preferences);
    if (!_usable) throw StateError(tr('当前用户已变更'));
  }

  Future<void> setSpeed(double value) async {
    if (value == _speed) return;
    await _savePreferences(_preferences.copyWith(speed: value));
    _speed = value;
    _notify();
    if (!_boosting) await _setRate(value);
  }

  /// 双击快进/快退的秒数。
  Future<void> setSeekStep(int value) async {
    if (value == preferences.seekStep) return;
    await _savePreferences(_preferences.copyWith(seekStep: value));
    _notify();
  }

  /// 长按临时倍速档位。只在按住期间生效，不改常驻倍速。
  Future<void> setBoostSpeed(double value) async {
    if (value == preferences.boostSpeed) return;
    await _savePreferences(_preferences.copyWith(boostSpeed: value));
    _notify();
  }

  Future<void> setVideoEnhancement(VideoEnhancement value) async {
    if (store.playbackPreferences.videoEnhancement == value) return;
    await _savePreferences(_preferences.copyWith(videoEnhancement: value));
    _notify();
  }

  void reportVideoEnhancement(Player target, VideoEnhancement mode) {
    if (!_usable || !identical(target, player) || _activeEnhancement == mode) {
      return;
    }
    _activeEnhancement = mode;
    _notify();
  }

  Future<void> setVideoFit(VideoFit value) async {
    if (value == _videoFit) return;
    final previous = _videoFit;
    _videoFit = value;
    _notify();
    try {
      await _savePreferences(_preferences);
    } catch (_) {
      if (_videoFit == value) {
        _videoFit = previous;
        _notify();
      }
      rethrow;
    }
  }

  Future<void> setQuality(int value) async {
    if (value == _quality) return;
    await _savePreferences(_preferences.copyWith(quality: value));
    _quality = value;
    _preloader.clear();
    if (_plan?.local == true) {
      _dropStandby();
      _dropQueuedNext();
      _notify();
      return;
    }
    _notify();
    await play(
      _index,
      position: currentPosition,
      playWhenReady: _error != null || player.state.playing,
    );
  }

  Future<void> toggleDanmaku() async {
    if (!danmakuSupported) return;
    final enabled = !_danmakuEnabled;
    await _savePreferences(_preferences.copyWith(danmaku: enabled));
    _danmakuEnabled = enabled;
    danmaku.setEnabled(enabled);
    _syncDanmaku();
    _notify();
  }

  Future<void> setDanmakuScale(double value) async {
    final scale = value.clamp(danmakuScaleMin, danmakuScaleMax);
    await _savePreferences(_preferences.copyWith(danmakuScale: scale));
    _notify();
  }

  Future<void> setDanmakuColor(int value) async {
    await _savePreferences(_preferences.copyWith(danmakuColor: value));
    _notify();
  }

  Future<void> setDanmakuOpacity(double value) async {
    final opacity = value.clamp(.1, 1.0);
    await _savePreferences(_preferences.copyWith(danmakuOpacity: opacity));
    _notify();
  }

  Future<void> setDanmakuBold(bool value) async {
    await _savePreferences(_preferences.copyWith(danmakuBold: value));
    _notify();
  }

  Future<void> setDanmakuStroke(double value) async {
    final stroke = value.clamp(danmakuStrokeMin, danmakuStrokeMax);
    await _savePreferences(_preferences.copyWith(danmakuStroke: stroke));
    _notify();
  }

  Future<void> setDanmakuShadow(double value) async {
    final shadow = value.clamp(danmakuShadowMin, danmakuShadowMax);
    await _savePreferences(_preferences.copyWith(danmakuShadow: shadow));
    _notify();
  }

  Future<void> setDanmakuSpeed(double value) async {
    final speed = value.clamp(danmakuSpeedMin, danmakuSpeedMax);
    await _savePreferences(_preferences.copyWith(danmakuSpeed: speed));
    _notify();
  }

  Future<void> setDanmakuCoverage(DanmakuCoverage value) async {
    await _savePreferences(_preferences.copyWith(danmakuCoverage: value));
    _notify();
  }

  Future<void> setDanmakuMerge(DanmakuMerge value) async {
    await _savePreferences(_preferences.copyWith(danmakuMerge: value));
    _notify();
  }

  Future<void> setDanmakuWords(List<String> words) async {
    final normalized = normalizeDanmakuWords(words);
    await _savePreferences(_preferences.copyWith(danmakuWords: normalized));
    _notify();
  }

  Future<void> setDanmakuBlockEnabled(bool enabled) async {
    await _savePreferences(_preferences.copyWith(danmakuBlockEnabled: enabled));
    _notify();
  }

  Future<void> setBackgroundPlayback(bool value) async {
    if (value == _backgroundPlayback) return;
    await _savePreferences(_preferences.copyWith(backgroundPlayback: value));
    _notify();
  }

  void suspendExploration() => setForeground(false, forcePause: true);

  Future<void> setKeepPlayingOnExit(bool value) async {
    if (value == keepPlayingOnExit) return;
    await _savePreferences(_preferences.copyWith(keepPlayingOnExit: value));
    _notify();
  }

  void setDocked(bool docked) {
    if (_closed || _docked == docked) return;
    _docked = docked;
    _syncVideoVisibility();
    _sync();
  }

  void setForeground(bool visible, {bool forcePause = false}) {
    if (_closed) return;
    final visibilityChanged = visible != _visible;
    if (visibilityChanged && !visible) _nextContext++;
    _setVisible(visible);
    final foreground =
        visible ||
        (!forcePause && onEpisodeCompleted == null && _backgroundPlayback);
    if (_foreground == foreground) {
      if (visibilityChanged) {
        _syncPreload();
        notifyListeners();
      }
      return;
    }
    DiaryService.add(foreground ? '[Play] 应用回到前台' : '[Play] 应用不可见，暂停播放');
    _foreground = foreground;
    _health.reset();
    _sync();
    if (!foreground) {
      endBoost();
      _markPaused();
      _playIntent = false;
      _cancelResumeWatchdog();
      _cancelStandbyIdle();
      _dropStandby();
      _dropQueuedNext();
      _preloader.clear();
      _cancelNextWarm();
      unawaited(player.pause());
      unawaited(saveProgress());
      _notify();
    } else {
      _syncHealthTimer();
      _holdNetworkSpeed();
      if (_pendingError) _queueRecovery('foreground_pending_error');
      _resumeFromBossKey();
      if (visibilityChanged) notifyListeners();
    }
  }

  void _setVisible(bool visible) {
    if (_visible == visible) return;
    _visible = visible;
    if (!visible) _queueStartup = null;
    if (!visible && _backgroundPlayback) {
      DiaryService.add('[Play] 应用不可见，后台继续播放');
    }
    if (!Platform.isIOS) return;
    if (visible) {
      _dropStandby();
      _preloader.clear();
    }
    _syncVideoVisibility();
  }

  void _syncVideoVisibility() {
    if (!Platform.isIOS) return;
    for (final target in [_player, ?_standby]) {
      final platform = target.platform;
      if (platform is! NativePlayer) continue;
      unawaited(
        platform
            .setProperty('vid', _videoHidden ? 'no' : 'auto')
            .catchError((Object _) {}),
      );
    }
  }

  String _logicalWatchEpisodeKey(int index) {
    var episode = detail.episodes[index];
    RouteEntry? current;
    for (final route in episodeRoutes) {
      current = route.entries
          .where((entry) => entry.index == index)
          .firstOrNull;
      if (current != null) break;
    }
    if (current != null) {
      for (final route in episodeRoutes) {
        final match = equivalentRouteEntry(current, route);
        if (match == null) continue;
        episode = match.episode;
        break;
      }
    }
    return episode.id.isNotEmpty
        ? episode.id
        : '${episode.number}:${episode.label}';
  }

  void _sampleWatchPosition(Duration position, {required bool count}) {
    if (!_engaged || _openedIndex < 0 || _openedIndex != _index) return;
    final drama = detail.drama;
    final episode = detail.episodes[_openedIndex];
    if (_watchDramaId != drama.id || !identical(_watchEpisode, episode)) {
      final key = _logicalWatchEpisodeKey(_openedIndex);
      if (_watchDramaId != drama.id || _watchEpisodeKey != key) {
        _watchedDuration = Duration.zero;
      }
      _watchDramaId = drama.id;
      _watchEpisode = episode;
      _watchEpisodeKey = key;
      _lastWatchPosition = Duration(milliseconds: (_openedAt * 1000).round());
    }
    final previous = _lastWatchPosition;
    _lastWatchPosition = position;
    if (!count || previous == null) return;
    final watched = position - previous;
    final maximumSample = Duration(milliseconds: (2000 * _rate).round());
    if (watched <= Duration.zero || watched > maximumSample) return;
    final priorSeconds = _watchedDuration.inSeconds;
    _watchedDuration += watched;
    if (_watchedDuration.inSeconds == priorSeconds) return;

    final preferences = store.playbackPreferences;
    final threshold = preferences.autoFollowSeconds;
    if (preferences.incognito ||
        !preferences.autoFollow ||
        threshold <= 0 ||
        _watchedDuration.inSeconds < threshold ||
        store.isFavorite(drama.id) ||
        !_pendingAutoFollows.add(drama.id)) {
      return;
    }
    unawaited(
      store
          .recordAutoFollow(
            repository.catalogUpdates.current(drama),
            epoch: _epoch,
            watched: _watchedDuration,
          )
          .catchError((Object error) {
            _pendingAutoFollows.remove(drama.id);
            DiaryService.add('[Play] 自动追剧保存失败：$error');
          }),
    );
  }

  bool _finishedLastEpisode() {
    if (!_engaged || _openedIndex < 0 || _openedIndex != _index) return false;
    if (hasNext || detail.nextSeason != null) return false;
    final state = player.state;
    final duration = state.duration;
    return duration > Duration.zero &&
        state.position >= duration - const Duration(seconds: 2);
  }

  void _clearFinishedHistory() {
    if (!store.playbackPreferences.clearHistoryOnFinished) return;
    if (!_finishedLastEpisode()) return;
    final dramaId = detail.drama.id;
    unawaited(
      store
          .removeHistory({dramaId})
          .then((_) {
            if (_closed) return;
            _progressWrite = null;
            _notify();
          })
          .catchError((Object error) {
            DiaryService.add('[Play] 清除看完记录失败：$error');
          }),
    );
  }

  void _recordCompletedEpisode(Duration position) {
    if (!_engaged || _openedIndex < 0 || _openedIndex != _index) return;
    _sampleWatchPosition(position, count: true);
    final preferences = store.playbackPreferences;
    final drama = detail.drama;
    if (preferences.incognito ||
        !preferences.autoFollow ||
        preferences.autoFollowEpisodes <= 0 ||
        store.isFavorite(drama.id)) {
      return;
    }
    unawaited(
      store
          .recordAutoFollow(
            repository.catalogUpdates.current(drama),
            epoch: _epoch,
            completedEpisode: _watchEpisodeKey,
          )
          .catchError((Object error) {
            DiaryService.add('[Play] 自动追剧保存失败：$error');
          }),
    );
  }

  Future<void> flushProgressOnExit() {
    _saveTimer?.cancel();
    return _exitProgress ??= saveProgress();
  }

  Future<void> saveProgress({bool quiet = false}) =>
      _saveProgress(quiet: quiet);

  Future<void> _saveProgress({
    bool quiet = false,
    Duration? completedDuration,
  }) async {
    final exiting = _exitProgress;
    if (exiting != null) return exiting;
    final previous = _progressWrite;
    if (detail.drama.source == linkSourceId) {
      await previous?.done;
      return;
    }
    if (!_engaged || _openedIndex < 0 || store.profileEpoch != _epoch) {
      await previous?.done;
      return;
    }
    final opened = detail.episodes[_openedIndex];
    final preferences = store.playbackPreferences;
    final sameEpisode =
        _watchDramaId == detail.drama.id && identical(_watchEpisode, opened);
    if (preferences.incognito) {
      await previous?.done;
      return;
    }
    if (preferences.limitWatchHistory &&
        (!sameEpisode ||
            _watchedDuration.inSeconds <
                preferences.minimumWatchHistorySeconds)) {
      await previous?.done;
      return;
    }
    if (preferences.clearHistoryOnFinished && _finishedLastEpisode()) {
      await previous?.done;
      final dramaId = detail.drama.id;
      await store.removeHistory({dramaId});
      return;
    }
    final state = player.state;
    final watchPosition =
        completedDuration ?? _effectivePosition(state.position);
    final watchDuration =
        completedDuration ??
        (state.duration > Duration.zero || !sameEpisode
            ? state.duration
            : _lastWatchDuration ?? state.duration);
    final position = watchPosition.inMilliseconds / 1000;
    final duration = watchDuration.inMilliseconds / 1000;
    final minimumPosition = onEpisodeCompleted == null ? .1 : 2;
    if (position < minimumPosition) {
      await previous?.done;
      return;
    }
    final routes = episodeRoutes;
    final singleEpisode =
        detail.episodes.length == 1 ||
        routes.isNotEmpty && routes.every((route) => route.entries.length == 1);
    final key =
        '${detail.drama.id}:$_openedIndex:$position:$duration:$singleEpisode';
    if (previous != null && previous.key == key && (quiet || !previous.quiet)) {
      return previous.done;
    }
    final entry = WatchEntry(
      drama: repository.catalogUpdates.current(detail.drama),
      episode: opened.number,
      position: position,
      duration: duration,
      updatedAt: DateTime.now(),
      singleEpisode: singleEpisode,
    );
    late final Future<void> write;
    write = store
        .saveWatch(entry, quiet: quiet)
        .then((_) {
          if (_saveWarning != null) {
            _saveWarning = null;
            _notify();
          }
        })
        .catchError((Object _) {
          if (_progressWrite?.done == write) _progressWrite = null;
          if (_saveWarning == null) {
            _saveWarning = tr('观看进度尚未保存，请检查存储空间后重试。');
            _notify();
          }
        });
    _progressWrite = (key: key, quiet: quiet, done: write);
    await write;
  }

  @override
  void dispose() {
    unawaited(flushProgressOnExit());
    _cancelNextWarm();
    _closed = true;
    _discardPlaybackCache();
    _generation++;
    store.removeListener(_accessChanged);
    store.removeListener(_syncDanmakuOptions);
    store.removeListener(_syncMedia);
    bossKeyWindowState.removeListener(_bossKeyWindowChanged);
    MediaControls.instance.release(this);
    _saveTimer?.cancel();
    _saveTimer = null;
    _healthTimer?.cancel();
    _healthTimer = null;
    _errorTimer?.cancel();
    _boostTimer?.cancel();
    _stallTimer?.cancel();
    _seekWatchdog?.cancel();
    _volumeTimer?.cancel();
    _sleepTimer?.cancel();
    _resumeTimer?.cancel();
    _equalizerSaveTimer?.cancel();
    if (_volumeTimer != null) _saveVolume();
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    for (final subscription in _mpvLogSubscriptions) {
      unawaited(subscription.cancel());
    }
    danmaku.dispose();
    videoZoom.dispose();
    _preloader.dispose();
    final session = _plan?.session ?? '';
    unawaited(_release(session));
    _dropStandby();
    _dropQueuedNext();
    final standby = _standby;
    unawaited(_loader.close().catchError((Object _) {}));
    unawaited(
      _operations.catchError((Object _) {}).then((_) async {
        await _rates.catchError((Object _) {});
        await _destroyPlayer(player);
        await _standbyOperations.catchError((Object _) {});
        if (standby != null) await _destroyPlayer(standby);
      }),
    );
    super.dispose();
  }
}
