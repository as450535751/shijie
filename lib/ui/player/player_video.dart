import 'dart:async';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../android_exo_player.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';
import '../../video_output_coordinator.dart';
import 'audio_artwork.dart';
import 'playback_handle.dart';
import 'video_viewport.dart';

class PlayerVideo extends StatelessWidget {
  const PlayerVideo({
    super.key,
    required this.handle,
    required this.player,
    this.fit = VideoFit.auto,
    this.mini = false,
  });
  final PlaybackHandle handle;
  final Player player;
  final VideoFit fit;
  final bool mini;

  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: player.stream.tracks,
    initialData: player.state.tracks,
    builder: (context, snapshot) {
      final session = handle.session;
      return session.audio || audioOnly(snapshot.requireData)
          ? AudioArtwork(drama: session.detail.drama)
          : _video(context);
    },
  );

  Widget _video(BuildContext context) {
    final platform = player.platform;
    final controller = handle.video(player);
    final Widget video;
    if (platform is AndroidExoPlayer) {
      final texture = ListenableBuilder(
        listenable: Listenable.merge([platform.textureId, platform.videoCrop]),
        builder: (context, _) {
          final textureId = platform.textureId.value;
          if (textureId == null) return const ColoredBox(color: Colors.black);
          final rotation = player.state.videoParams.rotate ?? 0;
          final crop = platform.videoCrop.value;
          final texture = Texture(
            textureId: textureId,
            filterQuality: FilterQuality.low,
          );
          Widget content = texture;
          if (crop.left > 0 ||
              crop.top > 0 ||
              crop.right < 1 ||
              crop.bottom < 1) {
            final widthFactor = (crop.right - crop.left).clamp(0.01, 1.0);
            final heightFactor = (crop.bottom - crop.top).clamp(0.01, 1.0);
            content = ClipRect(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final width = constraints.maxWidth / widthFactor;
                  final height = constraints.maxHeight / heightFactor;
                  return Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Positioned(
                        left: -crop.left * width,
                        top: -crop.top * height,
                        width: width,
                        height: height,
                        child: texture,
                      ),
                    ],
                  );
                },
              ),
            );
          }
          if (rotation % 360 == 0) return content;
          return RotatedBox(quarterTurns: (rotation ~/ 90) % 4, child: content);
        },
      );
      video = _ExoVideoWakelock(
        session: handle.session,
        player: player,
        textureId: platform.textureId,
        child: texture,
      );
    } else if (controller != null) {
      video = Video(
        controller: controller,
        controls: NoVideoControls,
        fill: Colors.black,
        fit: BoxFit.fill,
        pauseUponEnteringBackgroundMode: false,
      );
    } else {
      return const ColoredBox(color: Colors.black);
    }
    final ratio = MediaQuery.devicePixelRatioOf(context);
    return ColoredBox(
      color: Colors.black,
      child: StreamBuilder(
        stream: player.stream.videoParams,
        initialData: player.state.videoParams,
        builder: (context, snapshot) => VideoViewport(
          zoom: handle.session.videoZoom,
          mini: mini,
          fit: (box) {
            final source = videoDisplaySize(snapshot.requireData);
            return source == null ? box : fit.size(box, source, ratio);
          },
          builder: (_, scaledVideo) {
            final output = scaledVideo * ratio;
            if (!VideoEnhancement.supported ||
                !output.isFinite ||
                output.isEmpty) {
              return video;
            }
            return _OutputSize(
              player: player,
              controller: controller,
              session: handle.session,
              mini: mini,
              box: output,
              child: video,
            );
          },
        ),
      ),
    );
  }
}

class _ExoVideoWakelock extends StatefulWidget {
  const _ExoVideoWakelock({
    required this.session,
    required this.player,
    required this.textureId,
    required this.child,
  });

  final PlaybackSession session;
  final Player player;
  final ValueNotifier<int?> textureId;
  final Widget child;

  @override
  State<_ExoVideoWakelock> createState() => _ExoVideoWakelockState();
}

class _ExoVideoWakelockState extends State<_ExoVideoWakelock> {
  final _wakelock = Wakelock();
  final _subscriptions = <StreamSubscription<Object?>>[];

  @override
  void initState() {
    super.initState();
    _bind();
  }

  @override
  void didUpdateWidget(_ExoVideoWakelock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session != widget.session ||
        oldWidget.player != widget.player ||
        oldWidget.textureId != widget.textureId) {
      _unbind(oldWidget);
      _bind();
    }
  }

  @override
  void dispose() {
    _unbind(widget);
    _wakelock.disable();
    super.dispose();
  }

  void _bind() {
    widget.session.addListener(_syncWakelock);
    widget.textureId.addListener(_syncWakelock);
    final streams = widget.player.stream;
    _subscriptions.addAll([
      for (final stream in [
        streams.playing,
        streams.buffering,
        streams.completed,
        streams.tracks,
      ])
        stream.listen((_) => _syncWakelock()),
    ]);
    _syncWakelock();
  }

  void _unbind(_ExoVideoWakelock source) {
    source.session.removeListener(_syncWakelock);
    source.textureId.removeListener(_syncWakelock);
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
  }

  void _syncWakelock() {
    final session = widget.session;
    final state = widget.player.state;
    if (identical(widget.player, session.player) &&
        session.visible &&
        session.ready &&
        !session.paused &&
        !session.audio &&
        widget.textureId.value != null &&
        hasVideoTrack(state.tracks) &&
        !state.completed &&
        (state.playing || state.buffering)) {
      _wakelock.enable();
    } else {
      _wakelock.disable();
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _OutputSize extends StatefulWidget {
  const _OutputSize({
    required this.player,
    required this.controller,
    required this.session,
    required this.mini,
    required this.box,
    required this.child,
  });
  final Player player;
  final VideoController? controller;
  final PlaybackSession session;
  final bool mini;
  final Size box;
  final Widget child;

  @override
  State<_OutputSize> createState() => _OutputSizeState();
}

class _OutputSizeState extends State<_OutputSize> {
  @override
  void initState() {
    super.initState();
    _request();
  }

  void _request() => VideoOutputCoordinator.request(
    widget.player,
    widget.controller,
    widget.session,
    this,
    widget.box,
    mini: widget.mini,
  );

  @override
  void didUpdateWidget(_OutputSize oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.player != widget.player) {
      VideoOutputCoordinator.release(oldWidget.player, this);
    }
    if (oldWidget.player != widget.player ||
        oldWidget.controller != widget.controller ||
        oldWidget.mini != widget.mini ||
        oldWidget.box != widget.box) {
      _request();
    }
  }

  @override
  void dispose() {
    VideoOutputCoordinator.release(widget.player, this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
