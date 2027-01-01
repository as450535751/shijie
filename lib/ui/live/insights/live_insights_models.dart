import 'package:media_kit/media_kit.dart';

import '../../../android_exo_player.dart';
import '../../../app_language.dart';
import '../../../models.dart';

enum LiveMetricSource { exact, declared, estimated, unavailable }

enum LiveNetworkType { wifi, cellular, ethernet, vpn, other, offline, unknown }

enum LiveAudioMode { video, dedicatedSource, audioTrack, unavailable }

class LiveNetworkStatus {
  const LiveNetworkStatus({
    required this.type,
    required this.connected,
    this.metered,
    this.screenOff,
    this.monitorsNetwork = true,
    this.canIdentifyCellular = true,
  });

  const LiveNetworkStatus.unknown()
    : type = LiveNetworkType.unknown,
      connected = false,
      metered = null,
      screenOff = null,
      monitorsNetwork = false,
      canIdentifyCellular = false;

  final LiveNetworkType type;
  final bool connected;
  final bool? metered;
  final bool? screenOff;
  final bool monitorsNetwork;
  final bool canIdentifyCellular;

  bool get isCellular => connected && type == LiveNetworkType.cellular;
  bool get isWifi => connected && type == LiveNetworkType.wifi;

  @override
  bool operator ==(Object other) =>
      other is LiveNetworkStatus &&
      other.type == type &&
      other.connected == connected &&
      other.metered == metered &&
      other.screenOff == screenOff &&
      other.monitorsNetwork == monitorsNetwork &&
      other.canIdentifyCellular == canIdentifyCellular;

  @override
  int get hashCode => Object.hash(
    type,
    connected,
    metered,
    screenOff,
    monitorsNetwork,
    canIdentifyCellular,
  );
}

class LiveTrafficReading {
  const LiveTrafficReading({required int this.totalBytes})
    : bytesPerSecond = null;

  const LiveTrafficReading.rate(double this.bytesPerSecond) : totalBytes = null;

  const LiveTrafficReading.unavailable()
    : totalBytes = null,
      bytesPerSecond = null;

  final int? totalBytes;
  final double? bytesPerSecond;

  static Future<LiveTrafficReading> fromPlayer(Player player) async {
    try {
      final platform = player.platform;
      final speed = switch (platform) {
        NativePlayer() => double.tryParse(
          await platform.getProperty(
            'cache-speed',
            waitForInitialization: false,
          ),
        ),
        SeamlessQueuePlayer() =>
          (await (platform as SeamlessQueuePlayer).networkSpeedBytesPerSecond())
              ?.toDouble(),
        _ => null,
      };
      if (speed != null && speed.isFinite && speed >= 0) {
        return LiveTrafficReading.rate(speed);
      }
    } catch (_) {}
    return const LiveTrafficReading.unavailable();
  }
}

class LivePlaybackReading {
  const LivePlaybackReading({
    required this.sampledAt,
    this.position = Duration.zero,
    this.bufferedPosition,
    this.playing = false,
    this.buffering = false,
    this.width,
    this.height,
    this.fps,
    this.fpsSource = LiveMetricSource.unavailable,
    this.videoCodec,
    this.audioCodec,
    this.hasVideoTrack = false,
    this.hasAudioTrack = false,
    this.dedicatedAudioSource = false,
    this.lineLabel = '',
  });

  factory LivePlaybackReading.fromPlayer(
    Player player, {
    required LiveMedia media,
    String? lineLabel,
    DateTime? now,
  }) {
    final state = player.state;
    final video = _selectedVideo(state);
    final audio = _selectedAudio(state);
    final hasVideo =
        state.track.video.id != 'no' &&
        (video != null || (state.videoParams.w ?? state.width ?? 0) > 0);
    final hasAudio =
        state.track.audio.id != 'no' &&
        (audio != null || state.tracks.audio.any((t) => _usableTrack(t.id)));
    final fps = video?.fps;
    final width = state.videoParams.w ?? state.width ?? video?.w;
    final height = state.videoParams.h ?? state.height ?? video?.h;
    final validFps = hasVideo && fps != null && fps.isFinite && fps > 0;
    return LivePlaybackReading(
      sampledAt: now ?? DateTime.now(),
      position: state.position,
      bufferedPosition: state.buffer > Duration.zero ? state.buffer : null,
      playing: state.playing,
      buffering: state.buffering,
      width: hasVideo && width != null && width > 0 ? width : null,
      height: hasVideo && height != null && height > 0 ? height : null,
      fps: validFps ? fps : null,
      fpsSource: validFps
          ? LiveMetricSource.declared
          : LiveMetricSource.unavailable,
      videoCodec: video?.codec,
      audioCodec: audio?.codec,
      hasVideoTrack: hasVideo,
      hasAudioTrack: hasAudio,
      dedicatedAudioSource:
          media.audioOnly || (media.likelyAudioOnly && !hasVideo),
      lineLabel: sanitizeLiveLabel(lineLabel ?? media.qualityLabel),
    );
  }

  final DateTime sampledAt;
  final Duration position;
  final Duration? bufferedPosition;
  final bool playing;
  final bool buffering;
  final int? width;
  final int? height;
  final double? fps;
  final LiveMetricSource fpsSource;
  final String? videoCodec;
  final String? audioCodec;
  final bool hasVideoTrack;
  final bool hasAudioTrack;
  final bool dedicatedAudioSource;
  final String lineLabel;

  Duration? get bufferAhead {
    final end = bufferedPosition;
    if (end == null || end < position || position.isNegative) return null;
    return end - position;
  }

  LiveAudioMode get audioMode {
    if (dedicatedAudioSource) return LiveAudioMode.dedicatedSource;
    if (hasVideoTrack) return LiveAudioMode.video;
    if (hasAudioTrack) {
      return LiveAudioMode.audioTrack;
    }
    return LiveAudioMode.unavailable;
  }

  LivePlaybackReading get sanitized => LivePlaybackReading(
    sampledAt: sampledAt,
    position: position,
    bufferedPosition: bufferedPosition,
    playing: playing,
    buffering: buffering,
    width: width,
    height: height,
    fps: fps,
    fpsSource: fpsSource,
    videoCodec: _cleanCodec(videoCodec),
    audioCodec: _cleanCodec(audioCodec),
    hasVideoTrack: hasVideoTrack,
    hasAudioTrack: hasAudioTrack,
    dedicatedAudioSource: dedicatedAudioSource,
    lineLabel: sanitizeLiveLabel(lineLabel),
  );

  static VideoTrack? _selectedVideo(PlayerState state) {
    final selected = state.track.video;
    if (selected.id == 'no') return null;
    if (_realVideo(selected)) return selected;
    for (final track in state.tracks.video) {
      if (_realVideo(track)) return track;
    }
    return null;
  }

  static AudioTrack? _selectedAudio(PlayerState state) {
    final selected = state.track.audio;
    if (selected.id == 'no') return null;
    if (_usableTrack(selected.id)) return selected;
    for (final track in state.tracks.audio) {
      if (_usableTrack(track.id)) return track;
    }
    return null;
  }

  static bool _realVideo(VideoTrack track) =>
      _usableTrack(track.id) && track.albumart != true && track.image != true;

  static bool _usableTrack(String id) =>
      id.isNotEmpty && id != 'auto' && id != 'no';

  static String? _cleanCodec(String? value) {
    final cleaned = value?.trim() ?? '';
    return RegExp(
          r'^(?:(?:video|audio)/)?[A-Za-z0-9_.+-]{1,28}$',
        ).hasMatch(cleaned)
        ? cleaned
        : null;
  }
}

class LiveInsightsState {
  const LiveInsightsState({
    required this.sampledAt,
    required this.playback,
    required this.network,
    this.sampledNetwork,
    this.sessionBytes,
    this.mobileBytes,
    this.wifiBytes,
    this.speedBytesPerSecond,
    this.trafficSource = LiveMetricSource.unavailable,
    this.error,
  });

  const LiveInsightsState.empty()
    : sampledAt = null,
      playback = null,
      network = const LiveNetworkStatus.unknown(),
      sampledNetwork = null,
      sessionBytes = null,
      mobileBytes = null,
      wifiBytes = null,
      speedBytesPerSecond = null,
      trafficSource = LiveMetricSource.unavailable,
      error = null;

  final DateTime? sampledAt;
  final LivePlaybackReading? playback;
  final LiveNetworkStatus network;
  final LiveNetworkStatus? sampledNetwork;
  final int? sessionBytes;
  final int? mobileBytes;
  final int? wifiBytes;
  final double? speedBytesPerSecond;
  final LiveMetricSource trafficSource;
  final String? error;

  bool get hasPlayback => playback != null;
  bool get hasTraffic => sessionBytes != null;
  LiveNetworkStatus get displayNetwork =>
      network.monitorsNetwork ? network : sampledNetwork ?? network;

  int? get unclassifiedBytes {
    final total = sessionBytes;
    if (total == null) return null;
    return total - (mobileBytes ?? 0) - (wifiBytes ?? 0);
  }

  LiveInsightsState withNetwork(LiveNetworkStatus network) => LiveInsightsState(
    sampledAt: sampledAt,
    playback: playback,
    network: network,
    sampledNetwork: sampledNetwork,
    sessionBytes: sessionBytes,
    mobileBytes: mobileBytes,
    wifiBytes: wifiBytes,
    speedBytesPerSecond: speedBytesPerSecond,
    trafficSource: trafficSource,
    error: error,
  );
}

LiveMedia? chooseDedicatedAudioSource(Iterable<LiveMedia> streams) {
  LiveMedia? hinted;
  for (final stream in streams) {
    if (!stream.likelyAudioOnly) continue;
    final uri = Uri.tryParse(stream.url);
    if (uri == null ||
        uri.host.isEmpty ||
        !const {'http', 'https', 'rtmp', 'rtmps'}.contains(uri.scheme)) {
      continue;
    }
    if (stream.audioOnly) return stream;
    hinted ??= stream;
  }
  return hinted;
}

String formatLiveBytes(int? bytes) {
  if (bytes == null || bytes < 0) return tr('不可用');
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  final digits = unit == 0 || value >= 100
      ? 0
      : value >= 10
      ? 1
      : 2;
  final formatted = digits == 0
      ? value.toStringAsFixed(0)
      : value
            .toStringAsFixed(digits)
            .replaceFirst(RegExp(r'0+$'), '')
            .replaceFirst(RegExp(r'\.$'), '');
  return '$formatted ${units[unit]}';
}

String formatLiveSpeed(double? bytesPerSecond) {
  if (bytesPerSecond == null ||
      !bytesPerSecond.isFinite ||
      bytesPerSecond < 0) {
    return tr('不可用');
  }
  return '${formatLiveBytes(bytesPerSecond.round())}/s';
}

String formatLiveBuffer(Duration? value) {
  if (value == null || value.isNegative) return tr('不可用');
  if (value > Duration.zero && value.inMilliseconds < 1000) return tr('<1 秒');
  final seconds = value.inMilliseconds / 1000;
  return tr('{0} 秒', [
    seconds == seconds.roundToDouble()
        ? seconds.toInt()
        : seconds.toStringAsFixed(1),
  ]);
}

String sanitizeLiveLabel(String value) {
  if (value.length > 48 ||
      !RegExp(r'^[\p{L}\p{N} ·_+()（）×-]+$', unicode: true).hasMatch(value) ||
      RegExp(
        r'authorization|cookie|bearer|token|password|signature|api[_-]?key',
        caseSensitive: false,
      ).hasMatch(value)) {
    return '';
  }
  return value.trim();
}
