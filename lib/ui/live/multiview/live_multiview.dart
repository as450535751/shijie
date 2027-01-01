import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../../app_language.dart';
import '../../../models.dart';
import '../live_library.dart';
import '../live_messages.dart';

enum LiveMultiviewMode {
  single(1),
  dual(2),
  quad(4);

  const LiveMultiviewMode(this.slotCount);

  final int slotCount;
}

enum LiveMultiviewSlotStatus { empty, loading, playing, error }

typedef LiveMultiviewMediaLoader =
    Future<LiveMedia> Function(LiveChannel channel);
typedef LiveMultiviewPlayerFactory =
    LiveMultiviewPlayer Function(int slotIndex);
typedef LiveMultiviewConflictReason = String? Function();

class LiveMultiviewAccess {
  const LiveMultiviewAccess({
    required this.profileEpoch,
    required this.locked,
    required this.allowsSource,
    this.allowsChannel,
  });

  final int Function() profileEpoch;
  final bool Function() locked;
  final bool Function(String source) allowsSource;
  final bool Function(LiveChannel channel)? allowsChannel;

  bool allows(LiveChannel channel) =>
      !locked() &&
      (channel.source == importedLiveSource || allowsSource(channel.source)) &&
      (allowsChannel?.call(channel) ?? true);
}

class LiveMultiviewCapabilities {
  const LiveMultiviewCapabilities({
    this.maxStreams = 4,
    this.minQuadWidth = 720,
    this.supportsMultipleVideo = true,
  });

  final int maxStreams;
  final double minQuadWidth;
  final bool supportsMultipleVideo;

  bool supports(LiveMultiviewMode mode) =>
      mode == LiveMultiviewMode.single ||
      supportsMultipleVideo && maxStreams >= mode.slotCount;
}

abstract interface class LiveMultiviewPlayer {
  Stream<Object> get errors;
  Widget buildView();
  Future<void> open(LiveMedia media);
  Future<void> setMuted(bool muted);
  Future<void> play();
  Future<void> pause();
  Future<void> dispose();
}

class LiveMultiviewSlotState {
  const LiveMultiviewSlotState({
    required this.index,
    this.channel,
    this.media,
    this.status = LiveMultiviewSlotStatus.empty,
    this.error = '',
    this.attempts = 0,
    this.muted = true,
  });

  final int index;
  final LiveChannel? channel;
  final LiveMedia? media;
  final LiveMultiviewSlotStatus status;
  final String error;
  final int attempts;
  final bool muted;

  bool get occupied => channel != null;
  bool get audioOnly => media?.likelyAudioOnly ?? false;

  LiveMultiviewSlotState copyWith({
    LiveChannel? channel,
    bool clearChannel = false,
    LiveMedia? media,
    bool clearMedia = false,
    LiveMultiviewSlotStatus? status,
    String? error,
    int? attempts,
    bool? muted,
  }) => LiveMultiviewSlotState(
    index: index,
    channel: clearChannel ? null : channel ?? this.channel,
    media: clearMedia ? null : media ?? this.media,
    status: status ?? this.status,
    error: error ?? this.error,
    attempts: attempts ?? this.attempts,
    muted: muted ?? this.muted,
  );
}

class LiveMultiviewController extends ChangeNotifier {
  LiveMultiviewController({
    required this.access,
    required this.loadMedia,
    required this.playerFactory,
    this.capabilities = const LiveMultiviewCapabilities(),
    this.conflictReason,
    this.maxRetries = 2,
  }) : _epoch = access.profileEpoch() {
    _slots = [
      for (var index = 0; index < 4; index++)
        LiveMultiviewSlotState(index: index),
    ];
  }

  final LiveMultiviewAccess access;
  final LiveMultiviewMediaLoader loadMedia;
  final LiveMultiviewPlayerFactory playerFactory;
  final LiveMultiviewCapabilities capabilities;
  final LiveMultiviewConflictReason? conflictReason;
  final int maxRetries;

  late List<LiveMultiviewSlotState> _slots;
  final _players = <int, LiveMultiviewPlayer>{};
  final _errorSubscriptions = <int, StreamSubscription<Object>>{};
  final _tokens = List<int>.filled(4, 0);
  final _attempts = List<int>.filled(4, 0);
  final int _epoch;
  LiveMultiviewMode _mode = LiveMultiviewMode.single;
  int _audioSlot = 0;
  String _message = '';
  bool _disposed = false;
  bool _foreground = true;
  Future<void> _audioQueue = Future.value();
  Future<void> _lifecycle = Future.value();

  List<LiveMultiviewSlotState> get slots => List.unmodifiable(_slots);
  LiveMultiviewMode get mode => _mode;
  int get audioSlot => _audioSlot;
  String get message => _message;
  bool get accessValid =>
      !_disposed &&
      access.profileEpoch() == _epoch &&
      !access.locked() &&
      !_invalidated;
  bool _invalidated = false;

  LiveMultiviewPlayer? playerAt(int index) => _players[index];

  bool supports(LiveMultiviewMode mode, {double? width}) {
    if (!capabilities.supports(mode)) return false;
    if (mode == LiveMultiviewMode.quad &&
        width != null &&
        width < capabilities.minQuadWidth) {
      return false;
    }
    return true;
  }

  Future<bool> changeMode(LiveMultiviewMode mode, {double? width}) async {
    if (!await synchronizeAccess() || !supports(mode, width: width)) {
      _setMessage(
        mode == LiveMultiviewMode.quad ? tr('当前设备或窗口不支持四画面') : tr('当前设备不支持多画面'),
      );
      return false;
    }
    if (_mode == mode) return true;
    _mode = mode;
    _setMessage('');
    notifyListeners();
    for (var index = mode.slotCount; index < _slots.length; index++) {
      if (!accessValid || _mode != mode) return false;
      await clearSlot(index);
    }
    return true;
  }

  Future<bool> replaceSlot(int index, LiveChannel channel) =>
      _openSlot(index, channel, attempts: 0);

  Future<bool> retrySlot(int index) async {
    if (index < 0 || index >= _slots.length) return false;
    final channel = _slots[index].channel;
    if (channel == null) return false;
    final next = _attempts[index] + 1;
    if (next > maxRetries) {
      _setMessage(tr('已达到重试上限'));
      return false;
    }
    return _openSlot(index, channel, attempts: next);
  }

  Future<bool> clearSlot(int index) async {
    if (_disposed || index < 0 || index >= _slots.length) return false;
    final token = ++_tokens[index];
    _attempts[index] = 0;
    _slots[index] = LiveMultiviewSlotState(index: index);
    await _disposePlayer(index);
    if (_disposed || _tokens[index] != token) return false;
    notifyListeners();
    if (index == _audioSlot) {
      LiveMultiviewSlotState? replacement;
      for (final slot in _slots.take(_mode.slotCount)) {
        if (slot.status == LiveMultiviewSlotStatus.playing) {
          replacement = slot;
          break;
        }
      }
      if (replacement != null) {
        await setAudioSlot(replacement.index);
      } else {
        _audioSlot = 0;
      }
    }
    return true;
  }

  Future<bool> setAudioSlot(int index) async {
    if (index < 0 || index >= _mode.slotCount) return false;
    final token = _tokens[index];
    if (!await synchronizeAccess() ||
        !_valid(index, token) ||
        _slots[index].status != LiveMultiviewSlotStatus.playing) {
      return false;
    }
    return _chooseAudio(index, token);
  }

  Future<bool> _chooseAudio(int index, int token, {bool opening = false}) {
    final result = _audioQueue.then((_) async {
      if (!_valid(index, token)) return false;
      if (opening && index != _audioSlot) {
        await _players[index]!.setMuted(true);
        return _valid(index, token);
      }
      return _switchAudio(index, token);
    });
    _audioQueue = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<bool> _switchAudio(int index, int token) async {
    final target = _players[index];
    if (target == null) return false;
    final players = [
      for (var i = 0; i < _slots.length; i++)
        if (_players[i] case final player?) (i, player),
    ];
    for (final (slot, player) in players) {
      if (!_valid(index, token)) return false;
      if (!identical(_players[slot], player)) continue;
      try {
        await player.setMuted(true);
      } catch (_) {
        if (identical(_players[slot], player)) {
          _setMessage(tr('主音切换失败，请重试'));
          if (!_disposed) notifyListeners();
          return false;
        }
      }
    }
    if (!_valid(index, token)) return false;
    try {
      await target.setMuted(false);
    } catch (error) {
      _markPlayerError(index, token, error);
      return false;
    }
    if (!_valid(index, token)) return false;
    _audioSlot = index;
    for (var i = 0; i < _slots.length; i++) {
      final slot = _slots[i];
      if (slot.occupied) {
        _slots[i] = slot.copyWith(
          muted: i != index || slot.status == LiveMultiviewSlotStatus.error,
        );
      }
    }
    notifyListeners();
    return true;
  }

  Future<bool> synchronizeAccess() async {
    if (_disposed) return false;
    if (_invalidated) return false;
    if (access.profileEpoch() == _epoch && !access.locked()) {
      for (final slot in _slots.toList()) {
        final channel = slot.channel;
        if (channel != null &&
            !access.allows(channel) &&
            identical(_slots[slot.index].channel, channel)) {
          await clearSlot(slot.index);
        }
      }
      return accessValid;
    }
    _invalidated = true;
    await _releaseAll();
    _setMessage(tr('用户已切换或当前账号无权观看直播'));
    if (!_disposed) notifyListeners();
    return false;
  }

  Future<void> setForeground(bool foreground) {
    _foreground = foreground;
    return _lifecycle = _lifecycle.then((_) async {
      for (final entry in _players.entries.toList()) {
        final index = entry.key;
        final token = _tokens[index];
        if (!accessValid || _foreground != foreground) return;
        if (!identical(_players[index], entry.value)) continue;
        try {
          if (!foreground) {
            await entry.value.pause();
          } else if (_valid(index, token) &&
              _slots[index].status == LiveMultiviewSlotStatus.playing) {
            await entry.value.play();
          }
        } catch (error) {
          _markPlayerError(index, token, error);
        }
      }
    });
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    unawaited(_releaseAll());
    super.dispose();
  }

  Future<bool> _openSlot(
    int index,
    LiveChannel channel, {
    required int attempts,
  }) async {
    if (_disposed ||
        index < 0 ||
        index >= _mode.slotCount ||
        !await synchronizeAccess() ||
        !_foreground ||
        index >= _mode.slotCount) {
      return false;
    }
    final conflict = conflictReason?.call();
    if (conflict != null && conflict.isNotEmpty) {
      _setMessage(conflict);
      return false;
    }
    if (!access.allows(channel)) {
      _setMessage(tr('当前账号无权观看此直播频道'));
      return false;
    }
    if (_slots.any(
      (slot) => slot.index != index && slot.channel?.key == channel.key,
    )) {
      _setMessage(tr('同一频道不能重复加入多画面'));
      return false;
    }
    final token = ++_tokens[index];
    _attempts[index] = attempts;
    _slots[index] = LiveMultiviewSlotState(
      index: index,
      channel: channel,
      status: LiveMultiviewSlotStatus.loading,
      attempts: attempts,
    );
    await _disposePlayer(index);
    if (!_valid(index, token)) return false;
    _setMessage('');
    notifyListeners();

    LiveMultiviewPlayer? player;
    try {
      player = playerFactory(index);
      _players[index] = player;
      _errorSubscriptions[index] = player.errors.listen(
        (error) => _markPlayerError(index, token, error),
      );
      final media = await loadMedia(
        channel,
      ).timeout(const Duration(seconds: 20));
      if (!_valid(index, token)) {
        if (identical(_players[index], player)) await _disposePlayer(index);
        return false;
      }
      if (!_foreground) throw StateError(tr('直播播放失败，请重试'));
      if (!_playable(media)) {
        throw StateError(tr('直播地址不可用'));
      }
      _slots[index] = _slots[index].copyWith(media: media);
      notifyListeners();
      await player.open(media).timeout(const Duration(seconds: 25));
      if (!_valid(index, token)) {
        if (identical(_players[index], player)) await _disposePlayer(index);
        return false;
      }
      if (!_foreground) await player.pause();
      if (!await _chooseAudio(index, token, opening: true) ||
          !_valid(index, token)) {
        throw StateError(tr('主音切换失败，请重试'));
      }
      _slots[index] = _slots[index].copyWith(
        status: LiveMultiviewSlotStatus.playing,
        muted: index != _audioSlot,
        error: '',
      );
      notifyListeners();
      return true;
    } catch (error) {
      if (_valid(index, token)) {
        _slots[index] = _slots[index].copyWith(
          status: LiveMultiviewSlotStatus.error,
          error: _safeError(error),
          muted: true,
        );
        await _disposePlayer(index);
        if (!_disposed) notifyListeners();
      } else if (identical(_players[index], player)) {
        await _disposePlayer(index);
      }
      return false;
    }
  }

  bool _valid(int index, int token) =>
      !_disposed &&
      index >= 0 &&
      index < _mode.slotCount &&
      _tokens[index] == token &&
      accessValid &&
      _slots[index].channel != null &&
      access.allows(_slots[index].channel!) &&
      (conflictReason?.call()?.isEmpty ?? true);

  void _markPlayerError(int index, int token, Object error) {
    if (!_valid(index, token)) return;
    _tokens[index]++;
    _slots[index] = _slots[index].copyWith(
      status: LiveMultiviewSlotStatus.error,
      error: _safeError(error),
      muted: true,
    );
    unawaited(_disposePlayer(index));
    notifyListeners();
  }

  String _safeError(Object error) {
    final message = error is StateError ? error.message : error.toString();
    return safeLiveMessage(message, tr('直播播放失败，请重试'), limit: 180);
  }

  bool _playable(LiveMedia media) {
    final uri = Uri.tryParse(media.url);
    return uri != null &&
        const {'http', 'https', 'rtmp', 'rtmps'}.contains(uri.scheme) &&
        uri.userInfo.isEmpty &&
        uri.host.isNotEmpty;
  }

  void _setMessage(String value) {
    if (_message == value) return;
    _message = value;
  }

  Future<void> _disposePlayer(int index) async {
    final subscription = _errorSubscriptions.remove(index);
    final player = _players.remove(index);
    final retiring = _audioQueue.then((_) async {
      try {
        await subscription?.cancel();
      } catch (_) {}
      try {
        await player?.dispose();
      } catch (_) {
        try {
          await player?.pause();
        } catch (_) {}
      }
    });
    _audioQueue = retiring;
    await retiring;
  }

  Future<void> _releaseAll() async {
    final releasing = <Future<void>>[];
    for (var index = 0; index < _slots.length; index++) {
      _tokens[index]++;
      releasing.add(_disposePlayer(index));
      _slots[index] = LiveMultiviewSlotState(index: index);
    }
    await Future.wait(releasing);
    if (!_disposed) notifyListeners();
  }
}

class MediaKitLiveMultiviewPlayer implements LiveMultiviewPlayer {
  MediaKitLiveMultiviewPlayer()
    : _player = Player(
        configuration: PlayerConfiguration(
          bufferSize: 32 * 1024 * 1024,
          logLevel: MPVLogLevel.error,
        ),
      ) {
    _controller = VideoController(
      _player,
      configuration: VideoControllerConfiguration(
        enableHardwareAcceleration: true,
      ),
    );
    _errorSubscription = _player.stream.error.listen((message) {
      if (message.trim().isNotEmpty && !_errors.isClosed) {
        _errors.add(StateError(message));
      }
    });
  }

  final Player _player;
  late final VideoController _controller;
  final _errors = StreamController<Object>.broadcast();
  late final StreamSubscription<String> _errorSubscription;

  @override
  Stream<Object> get errors => _errors.stream;

  @override
  Widget buildView() => Video(
    key: ObjectKey(_controller),
    controller: _controller,
    controls: NoVideoControls,
    fill: const Color(0xFF000000),
    fit: BoxFit.contain,
    pauseUponEnteringBackgroundMode: false,
  );

  @override
  Future<void> open(LiveMedia media) async {
    if (media.url.trim().isEmpty) {
      throw StateError(tr('直播频道没有可播放地址'));
    }
    await _player.setVolume(0);
    await _player.open(
      Media(
        media.url,
        httpHeaders: media.url.startsWith('http') ? media.headers : null,
      ),
    );
  }

  @override
  Future<void> setMuted(bool muted) => _player.setVolume(muted ? 0 : 100);

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> dispose() async {
    await _errorSubscription.cancel();
    await _player.dispose();
    await _errors.close();
  }
}

LiveMultiviewPlayer defaultLiveMultiviewPlayerFactory(int _) =>
    MediaKitLiveMultiviewPlayer();
