import 'dart:ui';

import 'package:duanju_app/danmaku_style.dart';
import 'package:duanju_app/playback_preferences.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('incognito defaults off and round trips', () {
    const defaults = PlaybackPreferences();
    expect(defaults.incognito, isFalse);
    final changed = defaults.copyWith(incognito: true);
    expect(PlaybackPreferences.fromJson(changed.toJson()).incognito, isTrue);
  });

  test('history limit defaults on and an explicit opt-out round trips', () {
    final old = PlaybackPreferences.fromJson(const {'speed': 1.5});
    expect(old.speed, 1.5);
    expect(old.autoFollow, isFalse);
    expect(old.limitWatchHistory, isTrue);
    expect(const PlaybackPreferences().limitWatchHistory, isTrue);

    final changed = old.copyWith(
      autoFollow: true,
      autoFollowEpisodes: 0,
      autoFollowSeconds: 57,
      limitWatchHistory: false,
      minimumWatchHistorySeconds: 17,
    );
    final restored = PlaybackPreferences.fromJson(changed.toJson());
    expect(restored.toJson(), changed.toJson());
    expect(restored.autoFollowEpisodes, 0);
    expect(restored.autoFollowSeconds, 57);
    expect(restored.minimumWatchHistorySeconds, 17);
  });

  test('Discover completion options default and persist independently', () {
    const defaults = PlaybackPreferences();
    final legacy = PlaybackPreferences.fromJson(const {
      'returnToDiscoveryOnCompletion': false,
    });
    final missing = PlaybackPreferences.fromJson(const {});
    expect(defaults.recommendOnDiscoveryCompletion, isFalse);
    expect(defaults.returnToDiscoveryOnCompletion, isTrue);
    expect(missing.recommendOnDiscoveryCompletion, isFalse);
    expect(missing.returnToDiscoveryOnCompletion, isTrue);
    expect(legacy.recommendOnDiscoveryCompletion, isFalse);
    expect(legacy.returnToDiscoveryOnCompletion, isFalse);

    final changed = legacy.copyWith(recommendOnDiscoveryCompletion: true);
    final restored = PlaybackPreferences.fromJson(changed.toJson());
    expect(restored.recommendOnDiscoveryCompletion, isTrue);
    expect(restored.returnToDiscoveryOnCompletion, isFalse);
    final both = restored.copyWith(returnToDiscoveryOnCompletion: true);
    expect(both.recommendOnDiscoveryCompletion, isTrue);
    expect(both.returnToDiscoveryOnCompletion, isTrue);
  });

  test('old payloads fall back to the danmaku defaults', () {
    final preferences = PlaybackPreferences.fromJson(const {
      'speed': 1.5,
      'quality': 720,
    });
    expect(preferences.speed, 1.5);
    expect(preferences.quality, 720);
    expect(preferences.danmakuScale, 1);
    expect(preferences.danmakuColor, defaultDanmakuColor);
    expect(preferences.danmakuOpacity, 1);
    expect(preferences.danmakuBold, isTrue);
    expect(preferences.danmakuStroke, 0);
    expect(preferences.danmakuShadow, 3);
    expect(preferences.danmakuCoverage, DanmakuCoverage.half);
    expect(preferences.danmakuSpeed, 1);
    expect(preferences.danmakuMerge, DanmakuMerge.ten);
    expect(preferences.danmakuWords, isEmpty);
  });

  test('danmaku values round trip through json', () {
    const preferences = PlaybackPreferences(
      danmakuScale: 1.4,
      danmakuColor: 0xFFFFE066,
      danmakuOpacity: .6,
      danmakuBold: false,
      danmakuStroke: 2,
      danmakuShadow: 6,
      danmakuCoverage: DanmakuCoverage.full,
      danmakuSpeed: 1.5,
      danmakuMerge: DanmakuMerge.thirty,
      danmakuWords: ['剧透', '广告'],
    );
    final restored = PlaybackPreferences.fromJson(preferences.toJson());
    expect(restored.toJson(), preferences.toJson());
    expect(restored.danmakuColor, 0xFFFFE066);
    expect(restored.danmakuCoverage, DanmakuCoverage.full);
    expect(restored.danmakuMerge, DanmakuMerge.thirty);
    expect(restored.danmakuWords, ['剧透', '广告']);
  });

  test('out of range danmaku values are clamped', () {
    final preferences = PlaybackPreferences.fromJson(const {
      'danmakuScale': 9,
      'danmakuOpacity': 0,
      'danmakuStroke': -4,
      'danmakuShadow': 99,
      'danmakuSpeed': 9,
      'danmakuCoverage': 'unknown',
      'danmakuMerge': 'weekly',
      'danmakuColor': 0xFF123456,
    });
    expect(preferences.danmakuScale, danmakuScaleMax);
    expect(preferences.danmakuOpacity, .1);
    expect(preferences.danmakuStroke, danmakuStrokeMin);
    expect(preferences.danmakuShadow, danmakuShadowMax);
    expect(preferences.danmakuSpeed, danmakuSpeedMax);
    expect(preferences.danmakuCoverage, DanmakuCoverage.half);
    expect(preferences.danmakuMerge, DanmakuMerge.ten);
    expect(preferences.danmakuColor, defaultDanmakuColor);
  });

  test('source colors are only used in default color mode', () {
    const source = 0x12AB34;
    const defaults = PlaybackPreferences();
    final automatic = DanmakuStyle.of(
      PlaybackPreferences.fromJson(defaults.toJson()),
    );
    final white = DanmakuStyle.of(defaults.copyWith(danmakuColor: 0xFFFFFFFF));
    final yellow = DanmakuStyle.of(defaults.copyWith(danmakuColor: 0xFFFFE066));
    expect(automatic.colorFor(source), const Color(0xFF12AB34));
    expect(automatic.colorFor(0), const Color(0xFFFFFFFF));
    expect(white.colorFor(source), const Color(0xFFFFFFFF));
    expect(yellow.colorFor(source), const Color(0xFFFFE066));
    expect(automatic, isNot(white));
  });

  test('blocked words are trimmed and deduplicated without a count cap', () {
    expect(normalizeDanmakuWords(null), isEmpty);
    expect(normalizeDanmakuWords('剧透'), isEmpty);
    expect(normalizeDanmakuWords(const [' 剧透 ', '', '剧透', 12]), ['剧透']);
    expect(normalizeDanmakuWords(const ['SB', 'ｓｂ', '!!']), ['SB']);

    final many = [for (var i = 0; i < 500; i++) 'w$i'];
    expect(normalizeDanmakuWords(many), many);

    final long = 'a' * (danmakuWordLength + 1);
    expect(normalizeDanmakuWords([long]), isEmpty);
  });

  test('invalid or off-step speeds still reject the payload', () {
    for (final speed in [0.45, 1.31, 3.05, double.nan, double.infinity]) {
      expect(
        () => PlaybackPreferences.fromJson({'speed': speed}),
        throwsFormatException,
      );
    }
    expect(
      PlaybackPreferences.fromJson(const {'speed': 1.3}).speed,
      1.3,
    );
  });

  test('video fit defaults to auto and round trips through json', () {
    expect(
      PlaybackPreferences.fromJson(const {'speed': 1}).videoFit,
      VideoFit.auto,
    );
    expect(
      PlaybackPreferences.fromJson(const {'videoFit': 'unknown'}).videoFit,
      VideoFit.auto,
    );
    const preferences = PlaybackPreferences(videoFit: VideoFit.ratio4x3);
    expect(
      PlaybackPreferences.fromJson(preferences.toJson()).videoFit,
      VideoFit.ratio4x3,
    );
  });

  test('video fit sizes a 16:9 video inside a 400x400 box', () {
    const box = Size(400, 400);
    const video = Size(1920, 1080);
    Size size(VideoFit fit) => fit.size(box, video, 2);
    expect(size(VideoFit.auto), const Size(400, 225));
    expect(size(VideoFit.stretch), box);
    expect(size(VideoFit.crop).width, closeTo(711.1, .1));
    expect(size(VideoFit.crop).height, 400);
    expect(size(VideoFit.fitWidth), const Size(400, 225));
    expect(size(VideoFit.fitHeight).width, closeTo(711.1, .1));
    expect(size(VideoFit.original), const Size(960, 540));
    expect(size(VideoFit.ratio4x3), const Size(400, 300));
    expect(size(VideoFit.ratio16x9), const Size(400, 225));
  });

  test('video fit sizes a 9:16 video on a tall phone screen', () {
    const box = Size(360, 800);
    const video = Size(1080, 1920);
    Size size(VideoFit fit) => fit.size(box, video, 3);
    expect(size(VideoFit.auto), const Size(360, 640));
    expect(size(VideoFit.crop), const Size(450, 800));
    expect(size(VideoFit.fitWidth), const Size(360, 640));
    expect(size(VideoFit.fitHeight), const Size(450, 800));
    expect(size(VideoFit.original), const Size(360, 640));
    expect(size(VideoFit.ratio4x3), const Size(360, 480));
    expect(size(VideoFit.ratio16x9), const Size(360, 640));
  });

  test('legacy swapped chroma decoder migrates to hardware decoding', () {
    final preferences = PlaybackPreferences.fromJson(const {
      'speed': 1,
      'televisionDecoder': 'hardwareSwapUv',
    });
    expect(preferences.televisionDecoder, TelevisionDecoder.hardware);
    expect(preferences.toJson()['televisionDecoder'], 'hardware');
  });

  test('android player engine defaults to exoplayer and round trips', () {
    expect(
      PlaybackPreferences.fromJson(const {'speed': 1}).androidEngine,
      AndroidPlayerEngine.exoplayer,
    );
    expect(
      PlaybackPreferences.fromJson(const {
        'androidEngine': 'unknown',
      }).androidEngine,
      AndroidPlayerEngine.exoplayer,
    );
    const mpv = PlaybackPreferences(androidEngine: AndroidPlayerEngine.mpv);
    expect(
      PlaybackPreferences.fromJson(mpv.toJson()).androidEngine,
      AndroidPlayerEngine.mpv,
    );
  });

  test('keepPlayingOnExit defaults to false and round trips', () {
    expect(
      PlaybackPreferences.fromJson(const {'speed': 1}).keepPlayingOnExit,
      isFalse,
    );
    const enabled = PlaybackPreferences(keepPlayingOnExit: true);
    expect(
      PlaybackPreferences.fromJson(enabled.toJson()).keepPlayingOnExit,
      isTrue,
    );
  });
}
