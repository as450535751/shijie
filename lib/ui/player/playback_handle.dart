import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../android_exo_player.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../platform_capabilities.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';

Player _mpvPlayer() => Player(
  configuration: PlayerConfiguration(
    bufferSize: 1024 * 1024 * 1024,
    logLevel: Platform.isIOS && !kReleaseMode
        ? MPVLogLevel.v
        : Platform.isWindows
        ? MPVLogLevel.warn
        : MPVLogLevel.error,
  ),
);

Player _exoPlayer({
  required bool software,
  required bool lowMemory,
  required int cacheSeconds,
}) {
  final configuration = const PlayerConfiguration();
  return Player(
    configuration: configuration,
    platformPlayer: AndroidExoPlayer(
      configuration: configuration,
      software: software,
      lowMemory: lowMemory,
      cacheSeconds: cacheSeconds,
    ),
  );
}

class PlaybackHandle {
  PlaybackHandle({
    required AppRepository repository,
    required LocalStore store,
    required DramaDetail detail,
    required int index,
    double position = 0,
    bool autoplay = true,
    bool preopen = true,
    bool preopenWhileFollowing = false,
    bool television = false,
    bool exploration = false,
    PlaybackPlan? initialPlan,
    VoidCallback? onEpisodeCompleted,
  }) {
    final preferences = store.playbackPreferences;
    final decoder = preferences.televisionDecoder;
    final useExoPlayer =
        Platform.isAndroid &&
        preferences.androidEngine == AndroidPlayerEngine.exoplayer;
    final Player main;
    final Player? standby;
    if (useExoPlayer) {
      main = _exoPlayer(
        software: decoder == TelevisionDecoder.software,
        lowMemory: television,
        cacheSeconds: preferences.cacheSeconds,
      );
      standby = null;
    } else {
      main = _mpv(decoder);
      standby = preopen && !exploration ? _mpv(decoder) : null;
    }
    session = PlaybackSession(
      repository: repository,
      store: store,
      detail: detail,
      player: main,
      standby: standby,
      hasVideoTexture: (player) => _videos[player]?.id.value != null,
      createStandby:
          exploration &&
              preopenWhileFollowing &&
              PlatformCapabilities.explorationStandbyPlayer &&
              !useExoPlayer
          ? () => _mpv(store.playbackPreferences.televisionDecoder)
          : null,
      disposePlayer: _disposePlayer,
      nativeFallback: useExoPlayer ? () => _mpv(decoder) : null,
      index: index,
      position: position,
      autoplay: autoplay,
      exploration: exploration,
      initialPlan: initialPlan,
      onEpisodeCompleted: onEpisodeCompleted,
      television: television,
    );
  }

  PlaybackHandle.forSession(this.session);

  late final PlaybackSession session;
  final _videos = <Player, VideoController>{};

  VideoController? video(Player player) => _videos[player];

  Future<void> maybePop(BuildContext context) async {
    final navigator = Navigator.of(context);
    final route = ModalRoute.of(context);
    if (route != null &&
        route.isCurrent &&
        route.popDisposition == RoutePopDisposition.pop) {
      await session.saveProgress();
      if (!navigator.mounted || !route.isCurrent) return;
    }
    await navigator.maybePop();
  }

  Player _mpv(TelevisionDecoder decoder) {
    final player = _mpvPlayer();
    final configuration =
        Platform.isAndroid && decoder == TelevisionDecoder.hardwareDirect
        ? const VideoControllerConfiguration(
            vo: 'mediacodec_embed',
            hwdec: 'mediacodec',
          )
        : VideoControllerConfiguration(
            enableHardwareAcceleration:
                (!Platform.isAndroid ||
                    decoder != TelevisionDecoder.software) ||
                decoder == TelevisionDecoder.optimized ||
                decoder == TelevisionDecoder.hardwareDirect,
          );
    _videos[player] = VideoController(player, configuration: configuration);
    SchedulerBinding.instance.ensureVisualUpdate();
    return player;
  }

  Future<void> _disposePlayer(Player player) {
    _videos.remove(player);
    return player.dispose();
  }

  void dispose() => session.dispose();
}
