import 'dart:ui' show Size;

import 'package:duanju_app/playback_preferences.dart';
import 'package:duanju_app/video_output_size.dart';
import 'package:duanju_app/video_zoom.dart';
import 'package:flutter/painting.dart' show BoxFit;
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('zoom is local to playback, bounded and resettable', () {
    final video = VideoZoom();
    final live = VideoZoom();
    addTearDown(video.dispose);
    addTearDown(live.dispose);

    const size = Size(640, 360);
    expect(video.apply(size), size);
    video.value = 250;
    expect(video.apply(size), const Size(1280, 720));
    expect(live.apply(size), size);
    live.value = 0;
    expect(live.apply(size), const Size(320, 180));
    video.reset();
    expect(video.apply(size), size);
    expect(live.value, 50);
  });

  test('zoom scales both dimensions after the selected video fit', () {
    final zoom = VideoZoom();
    addTearDown(zoom.dispose);
    const box = Size(480, 360);
    const source = Size(1280, 720);
    for (final (fit, liveFit, base) in [
      (VideoFit.auto, BoxFit.contain, const Size(480, 270)),
      (VideoFit.crop, BoxFit.cover, const Size(640, 360)),
      (VideoFit.stretch, BoxFit.fill, box),
    ]) {
      for (final percent in [75, 100, 101, 125]) {
        zoom.value = percent;
        final expected = base * (percent / 100);
        expect(zoom.apply(fit.size(box, source, 2)), expected);
        expect(zoom.apply(fittedVideoBox(source, box, liveFit)), expected);
        final output = fittedVideoBox(source, zoom.apply(box), liveFit);
        expect(output.width, closeTo(expected.width, 1e-8));
        expect(output.height, closeTo(expected.height, 1e-8));
      }
    }
  });

  test('original video size accounts for pixel density before zoom', () {
    final zoom = VideoZoom()..value = 125;
    addTearDown(zoom.dispose);
    final fitted = VideoFit.original.size(
      const Size(640, 360),
      const Size(720, 1280),
      2,
    );
    expect(zoom.apply(fitted), const Size(450, 800));
  });
}
