import 'package:flutter/widgets.dart';

import '../../video_zoom.dart';

class VideoViewport extends StatelessWidget {
  const VideoViewport({
    super.key,
    required this.zoom,
    required this.mini,
    required this.fit,
    required this.builder,
  });

  final VideoZoom zoom;
  final bool mini;
  final Size Function(Size box) fit;
  final Widget Function(Size scaledBox, Size scaledVideo) builder;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final box = constraints.biggest;
      final fitted = box.isFinite && !box.isEmpty ? fit(box) : box;
      return ListenableBuilder(
        listenable: zoom,
        builder: (_, _) {
          final scaledBox = mini ? box : zoom.apply(box);
          final scaledVideo = mini ? fitted : zoom.apply(fitted);
          return ClipRect(
            child: OverflowBox(
              alignment: Alignment.center,
              minWidth: scaledVideo.width,
              maxWidth: scaledVideo.width,
              minHeight: scaledVideo.height,
              maxHeight: scaledVideo.height,
              child: builder(scaledBox, scaledVideo),
            ),
          );
        },
      );
    },
  );
}
