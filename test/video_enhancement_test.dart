import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_preferences.dart';
import 'package:duanju_app/playback_session.dart';
import 'package:duanju_app/video_enhancement.dart';
import 'package:duanju_app/video_output_coordinator.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show BoxFit;
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as path;

import 'support/fake_player.dart';
import 'support/fakes.dart';

class _Mpv implements NativePlayer {
  final options = <String, String>{};
  final writes = <String>[];
  bool rejectShader = false;
  bool rejectRtx = false;
  final filters = <String>['@other:format'];
  final commands = <List<String>>[];

  @override
  Future<void> command(
    List<String> command, {
    bool waitForInitialization = true,
  }) async {
    commands.add(command);
    if (command[1] == 'remove') {
      filters.removeWhere((entry) => entry.startsWith('${command.last}:'));
    } else if (!rejectRtx) {
      filters.add(command.last);
    }
  }

  @override
  Future<void> setProperty(
    String name,
    String value, {
    bool waitForInitialization = true,
  }) async {
    writes.add(name);
    if (rejectShader && name == 'glsl-shaders' && value.isNotEmpty) return;
    options[name] = value;
  }

  @override
  Future<String> getProperty(
    String name, {
    bool waitForInitialization = true,
  }) async => name == 'vf' ? filters.join(',') : options[name] ?? '';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Texture implements PlatformVideoController {
  @override
  bool hardwareRendering = true;
  @override
  bool get supportsOutputUpscaling => hardwareRendering;
  @override
  bool rtxAdapter = false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Controller implements VideoController {
  _Controller(this.player, {bool initialized = true})
    : notifier = ValueNotifier(initialized ? _Texture() : null);

  @override
  final FakePlayer player;
  @override
  final id = ValueNotifier<int?>(1);
  @override
  final ValueNotifier<PlatformVideoController?> notifier;
  Size? size;
  Future<void> Function()? beforeResize;

  @override
  Future<void> setSize({int? width, int? height}) async {
    await beforeResize?.call();
    size = width == null || height == null
        ? null
        : Size(width.toDouble(), height.toDouble());
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const hd = Size(1280, 720);
  const fullHd = Size(1920, 1080);
  final directory = path.absolute('lib', 'assets', 'video_shaders');

  VideoEnhancement resolve(
    VideoEnhancement mode, {
    Size input = hd,
    Size output = fullHd,
    bool enabled = true,
    String? gamma,
    String? format,
  }) => resolveVideoEnhancement(
    mode,
    source: input,
    output: output,
    enabled: enabled,
    gamma: gamma,
    pixelFormat: format,
  );

  test('旧设置、未知值默认关闭，其他偏好修改后保留增强模式', () {
    for (final value in [null, 'unknown', 42]) {
      final prefs = PlaybackPreferences.fromJson({'videoEnhancement': value});
      expect(prefs.videoEnhancement, VideoEnhancement.off);
      expect(prefs.toJson(), isNot(contains('videoEnhancement')));
    }
    for (final mode in VideoEnhancement.values) {
      final prefs = PlaybackPreferences(
        videoEnhancement: mode,
      ).copyWith(speed: 2);
      expect(
        PlaybackPreferences.fromJson(prefs.toJson()).videoEnhancement,
        mode,
      );
    }
  });

  test('智能模式处理 720p 和竖屏，较高分辨率使用轻量模式', () {
    expect(resolve(VideoEnhancement.auto), VideoEnhancement.film);
    expect(
      resolve(VideoEnhancement.auto, input: hd.flipped, output: fullHd.flipped),
      VideoEnhancement.film,
    );
    expect(
      resolve(VideoEnhancement.auto, input: fullHd, output: fullHd * 2),
      VideoEnhancement.light,
    );
    expect(
      resolve(VideoEnhancement.film, format: 'bgra'),
      VideoEnhancement.light,
    );
  });

  test('直播与点播偏好独立，跨平台不可用模式不自动启用', () {
    final defaults = PlaybackPreferences.fromJson({'videoEnhancement': 'film'});
    expect(defaults.liveVideoEnhancement, VideoEnhancement.off);
    expect(defaults.toJson(), isNot(contains('liveVideoEnhancement')));
    final updated = defaults.copyWith(
      liveVideoEnhancement: VideoEnhancement.rtx,
    );
    final restored = PlaybackPreferences.fromJson(updated.toJson());
    expect(restored.videoEnhancement, VideoEnhancement.film);
    expect(restored.liveVideoEnhancement, VideoEnhancement.rtx);
    final exo = VideoEnhancement.options(exo: true, windows: false);
    expect(exo, [
      VideoEnhancement.off,
      VideoEnhancement.auto,
      VideoEnhancement.light,
      VideoEnhancement.anime,
    ]);
    expect(restored.videoEnhancement.forOptions(exo), VideoEnhancement.off);
    final mpv = VideoEnhancement.options(exo: false, windows: false);
    expect(mpv, contains(VideoEnhancement.restore));
    expect(restored.liveVideoEnhancement.forOptions(mpv), VideoEnhancement.off);
  });

  test('直播和安卓智能模式优先轻量，手机大画面限制模型负载', () {
    for (final android in [false, true]) {
      expect(
        resolveVideoEnhancement(
          VideoEnhancement.auto,
          source: hd,
          output: fullHd,
          enabled: true,
          live: !android,
          android: android,
        ),
        VideoEnhancement.light,
      );
    }
    expect(
      resolveVideoEnhancement(
        VideoEnhancement.anime,
        source: hd,
        output: fullHd,
        enabled: true,
        exo: true,
      ),
      VideoEnhancement.anime,
    );
    expect(
      resolveVideoEnhancement(
        VideoEnhancement.anime,
        source: const Size(1440, 810),
        output: fullHd,
        enabled: true,
        android: true,
      ),
      VideoEnhancement.light,
    );
    expect(
      resolveVideoEnhancement(
        VideoEnhancement.rtx,
        source: hd,
        output: fullHd,
        enabled: true,
      ),
      VideoEnhancement.light,
    );
  });

  test('RTX 与 GLSL 互斥，变更倍率和关闭时保留其他滤镜', () async {
    final mpv = _Mpv()..options['hwdec-current'] = 'd3d11va';
    final driver = VideoShaderDriver(
      read: mpv.getProperty,
      write: mpv.setProperty,
      command: mpv.command,
      directory: directory,
    );
    await driver.apply(VideoEnhancement.film);
    await driver.apply(VideoEnhancement.rtx, scale: 1.5);
    expect(mpv.options['glsl-shaders'], isEmpty);
    expect(
      mpv.filters.last,
      '@shijie-vsr:d3d11vpp=scale=1.500000:scaling-mode=nvidia',
    );
    await driver.apply(VideoEnhancement.rtx, scale: 1.5);
    expect(mpv.commands, hasLength(1));
    await driver.apply(VideoEnhancement.rtx, scale: 2);
    expect(mpv.filters, hasLength(2));
    expect(mpv.filters.last, contains('scale=2.000000'));
    await driver.apply(VideoEnhancement.off);
    expect(mpv.filters, ['@other:format']);
    mpv.rejectRtx = true;
    await expectLater(
      driver.apply(VideoEnhancement.rtx, scale: 2),
      throwsStateError,
    );
    expect(driver.active, VideoEnhancement.off);
    mpv.options['hwdec-current'] = 'no';
    mpv.rejectRtx = false;
    await expectLater(
      driver.apply(VideoEnhancement.rtx, scale: 2),
      throwsStateError,
    );
    expect(mpv.filters, ['@other:format']);
    final guard = VideoPerformanceGuard()..reduce(VideoEnhancement.rtx);
    expect(guard.lightOnly, isTrue);
    expect(guard.nativeSize, isFalse);
  });

  test('同倍率切源后硬解失效时清除 RTX，保留其他滤镜', () async {
    final mpv = _Mpv()..options['hwdec-current'] = 'd3d11va';
    final driver = VideoShaderDriver(
      read: mpv.getProperty,
      write: mpv.setProperty,
      command: mpv.command,
      directory: directory,
    );
    await driver.apply(VideoEnhancement.rtx, scale: 1.5);
    mpv.options['video-out-params/w'] = '1920';
    mpv.options['video-out-params/h'] = '720';
    expect(await driver.hasRtxOutput(1280, 720), isFalse);
    mpv.options['video-out-params/h'] = '1080';
    expect(await driver.hasRtxOutput(1280, 720), isTrue);
    mpv.filters.removeLast();
    expect(await driver.hasRtxOutput(1280, 720), isFalse);
    await driver.apply(VideoEnhancement.rtx, scale: 1.5);
    expect(await driver.hasRtxOutput(1280, 720), isTrue);
    mpv.options['hwdec-current'] = 'no';
    expect(await driver.hasRtxOutput(1280, 720), isFalse);
    await expectLater(
      driver.apply(VideoEnhancement.rtx, scale: 1.5),
      throwsStateError,
    );
    expect(driver.active, VideoEnhancement.off);
    expect(mpv.filters, ['@other:format']);
  });

  test('切集重置缩放器后再次应用轻量增强，只更新有变化的参数', () async {
    final mpv = _Mpv();
    final driver = VideoShaderDriver(
      read: mpv.getProperty,
      write: mpv.setProperty,
      directory: directory,
    );
    await driver.apply(VideoEnhancement.light);
    mpv.options['scale'] = 'spline36';
    mpv.writes.clear();
    await driver.apply(VideoEnhancement.light);
    expect(mpv.options['scale'], 'ewa_lanczossharp');
    expect(mpv.writes, ['scale']);
    await driver.apply(VideoEnhancement.film);
    mpv.writes.clear();
    await driver.apply(VideoEnhancement.anime);
    expect(mpv.writes, ['glsl-shaders']);
  });

  test('上一次调整纹理的失败不影响新选择，尺寸恢复失败时仍关闭增强', () async {
    final store = await openStore();
    final mpv = _Mpv();
    final player = FakePlayer()
      ..platform = mpv
      ..state = const PlayerState(videoParams: VideoParams(w: 1280, h: 720));
    final controller = _Controller(player);
    addTearDown(() => VideoOutputCoordinator.disposeLive(player));
    final resize = Completer<void>();
    controller.beforeResize = () => resize.future;
    var active = VideoEnhancement.off;
    void update(bool visible) => VideoOutputCoordinator.requestLive(
      controller,
      store,
      fullHd,
      BoxFit.contain,
      visible: visible,
      report: (_, mode) => active = mode,
    );
    Future<void> choose(VideoEnhancement mode) => store.setPlaybackPreferences(
      store.playbackPreferences.copyWith(liveVideoEnhancement: mode),
    );
    await choose(VideoEnhancement.light);
    update(true);
    await pumpEventQueue();
    await choose(VideoEnhancement.auto);
    controller.beforeResize = null;
    resize.completeError(StateError('旧请求失败'));
    await pumpEventQueue();
    expect(active, VideoEnhancement.light);
    expect(controller.size, fullHd);
    expect(mpv.options['scale'], 'ewa_lanczossharp');
    controller.beforeResize = () async => throw StateError('无法恢复纹理尺寸');
    update(false);
    await pumpEventQueue();
    expect(active, VideoEnhancement.off);
    expect(mpv.options['scale'], 'spline36');
    expect(
      store.playbackPreferences.liveVideoEnhancement,
      VideoEnhancement.auto,
    );
  });

  test('直播根据实际适应区域和前后台状态切换，换台释放监听', () async {
    final store = await openStore();
    final mpv = _Mpv()..options['hwdec-current'] = 'd3d11va';
    final player = FakePlayer()
      ..platform = mpv
      ..state = const PlayerState(videoParams: VideoParams(w: 1280, h: 720));
    final controller = _Controller(player);
    controller.notifier.value!.rtxAdapter = true;
    var active = VideoEnhancement.off;
    void update(bool visible) => VideoOutputCoordinator.requestLive(
      controller,
      store,
      const Size(1920, 1440),
      BoxFit.contain,
      visible: visible,
      report: (target, mode) => active = mode,
    );
    addTearDown(() => VideoOutputCoordinator.disposeLive(player));
    update(true);
    await store.setPlaybackPreferences(
      store.playbackPreferences.copyWith(
        liveVideoEnhancement: VideoEnhancement.rtx,
      ),
    );
    await pumpEventQueue();
    expect(active, VideoEnhancement.rtx);
    expect(controller.size, fullHd);
    expect(mpv.filters.last, contains('scale=1.500000'));
    update(false);
    await pumpEventQueue();
    expect(active, VideoEnhancement.off);
    expect(controller.size, hd);
    expect(mpv.filters, ['@other:format']);
    mpv.rejectRtx = true;
    update(true);
    await pumpEventQueue();
    expect(active, VideoEnhancement.light);
    expect(
      store.playbackPreferences.liveVideoEnhancement,
      VideoEnhancement.rtx,
    );
    expect(store.playbackPreferences.videoEnhancement, VideoEnhancement.off);
    expect(player.opened, isEmpty);
    VideoOutputCoordinator.disposeLive(player);
    await store.setPlaybackPreferences(const PlaybackPreferences());
    await pumpEventQueue();
    expect(active, VideoEnhancement.light);
  });

  test('未放大、不可见、软件渲染和 HDR 不启用增强', () {
    for (final mode in VideoEnhancement.values) {
      expect(resolve(mode, enabled: false), VideoEnhancement.off);
      expect(resolve(mode, output: hd), VideoEnhancement.off);
      expect(resolve(mode, output: hd / 2), VideoEnhancement.off);
      expect(resolve(mode, gamma: 'pq'), VideoEnhancement.off);
      expect(resolve(mode, gamma: 'hlg'), VideoEnhancement.off);
    }
  });

  test('非方形像素片源按着色器输入像素判断模型是否触发', () {
    const pixels = Size(720, 480);
    const display = Size(640, 480);
    for (final rotated in [false, true]) {
      VideoEnhancement select(Size output) => resolveVideoEnhancement(
        VideoEnhancement.film,
        source: rotated ? display.flipped : display,
        output: rotated ? output.flipped : output,
        shaderInput: rotated ? pixels.flipped : pixels,
        enabled: true,
      );
      expect(select(const Size(896, 672)), VideoEnhancement.light);
      expect(select(const Size(960, 720)), VideoEnhancement.film);
    }
  });

  test('安装的各模型按实际 GLSL 条件触发，阈值处回退轻量模式', () {
    for (final mode in VideoEnhancement.values.where(
      (mode) => mode.shader != null,
    )) {
      final text = File(path.join(directory, mode.shader!)).readAsStringSync();
      final limit = mode.threshold.toStringAsFixed(3);
      final conditions = text
          .split('\n')
          .where((line) => line.startsWith('//!WHEN'));
      expect(conditions, isNotEmpty);
      expect(
        conditions.every((line) => line.split(' $limit >').length == 3),
        isTrue,
      );
      expect(text, contains(' 2 *'));
      expect(
        resolve(mode, output: hd * mode.threshold),
        VideoEnhancement.light,
      );
      expect(resolve(mode), mode);
    }
  });

  test('切换时只加载一个模型并可完全还原缩放参数', () async {
    final mpv = _Mpv();
    final driver = VideoShaderDriver(
      read: mpv.getProperty,
      write: mpv.setProperty,
      directory: directory,
    );
    for (final mode in [
      VideoEnhancement.anime,
      VideoEnhancement.film,
      VideoEnhancement.restore,
    ]) {
      await driver.apply(mode);
      expect(mpv.options['glsl-shaders'], path.join(directory, mode.shader));
      expect(mpv.options['dscale'], 'spline36');
    }
    await driver.apply(VideoEnhancement.light);
    expect(mpv.options['glsl-shaders'], isEmpty);
    expect(mpv.options['scale'], 'ewa_lanczossharp');
    await driver.apply(VideoEnhancement.off);
    expect(mpv.options, {
      'glsl-shaders': '',
      'scale': 'spline36',
      'dscale': 'bilinear',
    });
  });

  test('着色器缺失或 mpv 拒绝参数时清理旧设置', () async {
    for (final missing in [false, true]) {
      final mpv = _Mpv()..rejectShader = !missing;
      final driver = VideoShaderDriver(
        read: mpv.getProperty,
        write: mpv.setProperty,
        directory: missing ? path.join(directory, 'missing') : directory,
      );
      await driver.apply(VideoEnhancement.light);
      await expectLater(driver.apply(VideoEnhancement.film), throwsStateError);
      expect(driver.active, VideoEnhancement.off);
      expect(mpv.options['glsl-shaders'], isEmpty);
      expect(mpv.options['scale'], 'spline36');
    }
  });

  test('mpv 异步处理设置请求时等待属性生效', () async {
    final mpv = _Mpv();
    final pending = <String, String>{};
    final driver = VideoShaderDriver(
      read: (key) async {
        final previous = await mpv.getProperty(key);
        final value = pending.remove(key);
        if (value != null) mpv.options[key] = value;
        return previous;
      },
      write: (key, value) async {
        pending[key] = value;
      },
      directory: directory,
    );
    await driver.apply(VideoEnhancement.light);
    expect(driver.active, VideoEnhancement.light);
    expect(mpv.options['scale'], 'ewa_lanczossharp');
    await driver.apply(VideoEnhancement.off);
    expect(mpv.options['scale'], 'spline36');
    expect(pending, isEmpty);
  });

  test('忽略偶发掉帧和计数重置，持续掉帧时先移除模型再退回片源尺寸', () {
    final guard = VideoPerformanceGuard();
    for (final count in [0, 5, 5, 9, 0, null, 15, 19]) {
      expect(guard.sample(count, VideoEnhancement.film), isFalse);
    }
    expect(guard.sample(23, VideoEnhancement.film), isTrue);
    expect(guard.lightOnly, isTrue);
    expect(guard.nativeSize, isFalse);
    for (final count in [24, 29]) {
      expect(guard.sample(count, VideoEnhancement.light), isFalse);
    }
    expect(guard.sample(33, VideoEnhancement.light), isTrue);
    expect(guard.nativeSize, isTrue);
  });

  test('播放中切换不重开视频，前后台与小窗切换正确恢复尺寸并清理状态', () async {
    final store = await openStore();
    final player = FakePlayer();
    final session = PlaybackSession(
      repository: FakeRepository(),
      store: store,
      detail: dramaDetail(drama('show'), count: 1),
      player: player,
      initialPlan: const PlaybackPlan(url: 'https://media.test/movie.mp4'),
      index: 0,
    );
    addTearDown(session.dispose);
    await pumpEventQueue();
    expect(session.ready, isTrue);
    final mpv = _Mpv();
    player.platform = mpv;
    player.state = player.state.copyWith(
      videoParams: const VideoParams(dw: 1280, dh: 720),
    );
    final controller = _Controller(player);
    final main = Object();
    final mini = Object();
    addTearDown(() async {
      VideoOutputCoordinator.release(player, main);
      VideoOutputCoordinator.release(player, mini);
      await pumpEventQueue();
      player.platform = null;
    });
    VideoOutputCoordinator.request(
      player,
      controller,
      session,
      main,
      fullHd,
      mini: false,
    );
    await session.setVideoEnhancement(VideoEnhancement.light);
    await pumpEventQueue();
    expect(controller.size, fullHd);
    expect(session.activeEnhancement, VideoEnhancement.light);
    expect(store.playbackPreferences.videoEnhancement, VideoEnhancement.light);
    session.setForeground(false);
    await pumpEventQueue();
    expect(controller.size, hd);
    expect(session.activeEnhancement, VideoEnhancement.off);
    session.setForeground(true);
    await pumpEventQueue();
    expect(session.activeEnhancement, VideoEnhancement.light);
    VideoOutputCoordinator.request(
      player,
      controller,
      session,
      mini,
      fullHd,
      mini: true,
    );
    VideoOutputCoordinator.release(player, main);
    await pumpEventQueue();
    expect(session.activeEnhancement, VideoEnhancement.off);
    expect(controller.size, hd);
    VideoOutputCoordinator.release(player, mini);
    await pumpEventQueue();
    expect(controller.size, isNull);
    expect(await mpv.getProperty('glsl-shaders'), isEmpty);
    expect(player.opened, hasLength(1));
  });

  test('原生纹理稍后初始化时继续应用已选择的增强', () async {
    final store = await openStore();
    final player = FakePlayer();
    final session = PlaybackSession(
      repository: FakeRepository(),
      store: store,
      detail: dramaDetail(drama('show'), count: 1),
      player: player,
      initialPlan: const PlaybackPlan(url: 'https://media.test/movie.mp4'),
      index: 0,
    );
    addTearDown(session.dispose);
    await pumpEventQueue();
    expect(session.ready, isTrue);
    final mpv = _Mpv();
    player.platform = mpv;
    player.state = player.state.copyWith(
      videoParams: const VideoParams(dw: 1280, dh: 720),
    );
    final controller = _Controller(player, initialized: false);
    final owner = Object();
    addTearDown(() async {
      VideoOutputCoordinator.release(player, owner);
      await pumpEventQueue();
      player.platform = null;
    });
    VideoOutputCoordinator.request(
      player,
      controller,
      session,
      owner,
      fullHd,
      mini: false,
    );
    await session.setVideoEnhancement(VideoEnhancement.light);
    await pumpEventQueue();
    expect(session.activeEnhancement, VideoEnhancement.off);
    controller.notifier.value = _Texture();
    await pumpEventQueue();
    expect(session.activeEnhancement, VideoEnhancement.light);
  });
}
