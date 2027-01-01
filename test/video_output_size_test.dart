import 'dart:ui';

import 'package:duanju_app/playback_session.dart';
import 'package:duanju_app/video_output_size.dart';
import 'package:flutter/painting.dart' show BoxFit;
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

void main() {
  const hd = Size(1280, 720);
  const fullHd = Size(1920, 1080);
  const small = Size(320, 180);
  const uhd = Size(3840, 2160);

  test('直播按适应、裁切与拉伸计算实际像素，安卓限制为 1080p 或两倍', () {
    const box = Size(1280, 1080);
    expect(fittedVideoBox(hd, box, BoxFit.contain), hd);
    expect(fittedVideoBox(hd, box, BoxFit.cover), fullHd);
    expect(fittedVideoBox(hd, box, BoxFit.fill), box);
    for (final source in [hd, hd.flipped, small, fullHd]) {
      expect(
        videoOutputSize(source, [uhd], allowUpscale: true, android: true),
        source == small
            ? small * 2
            : source == hd.flipped
            ? fullHd.flipped
            : fullHd,
      );
    }
  });

  test('Windows 放大时按实际显示像素输出，切集后可保持相同的目标尺寸', () {
    for (final source in [hd, const Size(1024, 576), fullHd]) {
      expect(videoOutputSize(source, [fullHd], allowUpscale: true), fullHd);
    }
    expect(videoOutputSize(hd, [fullHd], allowUpscale: false), hd);
    expect(videoOutputSize(hd, [small], allowUpscale: false), small);
  });

  test('保留旋转方向、多个视图中最大尺寸及原始比例', () {
    final vertical = videoDisplaySize(
      const VideoParams(dw: 1280, dh: 720, rotate: 90),
    );
    expect(
      videoOutputSize(vertical, [const Size(1080, 1920)], allowUpscale: true),
      const Size(1080, 1920),
    );
    expect(videoOutputSize(hd, [small, fullHd], allowUpscale: true), fullHd);
    expect(videoOutputSize(hd, [small], allowUpscale: true), small);
    expect(videoOutputSize(hd, [const Size(960, 720)], allowUpscale: true), hd);
  });

  test('限制过大的放大请求，忽略无效视图', () {
    expect(
      videoOutputSize(hd, [uhd], allowUpscale: true),
      const Size(2560, 1440),
    );
    expect(videoOutputSize(fullHd, [uhd * 2], allowUpscale: true), uhd);
    expect(
      videoOutputSize(hd, [Size.zero, Size.infinite], allowUpscale: true),
      isNull,
    );
    expect(videoOutputSize(null, [fullHd], allowUpscale: true), isNull);
  });
}
