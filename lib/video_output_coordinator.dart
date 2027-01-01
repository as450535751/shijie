import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/painting.dart' show BoxFit;
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import 'android_exo_player.dart';
import 'diary_service.dart';
import 'local_store.dart';
import 'picture_in_picture.dart';
import 'playback_preferences.dart';
import 'playback_session.dart';
import 'video_enhancement.dart';
import 'video_output_size.dart';

class VideoOutputCoordinator {
  static final _outputs = <Player, VideoOutputCoordinator>{};

  static void request(
    Player player,
    VideoController? controller,
    PlaybackSession session,
    Object owner,
    Size box, {
    required bool mini,
  }) {
    final output = _outputs[player] ??= VideoOutputCoordinator._(
      player,
      controller,
      session.store,
      session.reportVideoEnhancement,
      session: session,
    );
    output._views[owner] = (box: box, mini: mini);
    output._syncSession();
    output._schedule();
  }

  static void requestLive(
    VideoController controller,
    LocalStore store,
    Size box,
    BoxFit fit, {
    required bool visible,
    required void Function(Player, VideoEnhancement) report,
  }) {
    final player = controller.player;
    final output = _outputs[player] ??= VideoOutputCoordinator._(
      player,
      controller,
      store,
      report,
    );
    final previous = output._views[controller];
    if (previous?.box == box &&
        output._fit == fit &&
        output._liveVisible == visible) {
      return;
    }
    output._views[controller] = (box: box, mini: false);
    output._liveVisible = visible;
    output._fit = fit;
    output._syncSession();
    output._schedule(immediate: !visible);
  }

  static void disposeLive(Player player) => _outputs[player]?._dispose();

  static void suspendLive(Player player) {
    final output = _outputs[player];
    if (output == null || output.session != null) return;
    output._liveVisible = false;
    output._syncSession();
  }

  static void release(Player player, Object owner) {
    final output = _outputs[player];
    if (output == null) return;
    output._views.remove(owner);
    output._schedule(immediate: true);
  }

  VideoOutputCoordinator._(
    this.player,
    this.controller,
    this.store,
    this.report, {
    this.session,
  }) {
    final platform = player.platform;
    if (platform is NativePlayer) {
      _driver = VideoShaderDriver(
        read: platform.getProperty,
        write: platform.setProperty,
        command: platform.command,
        androidDirectory: Platform.isAndroid
            ? AndroidExoPlayer.shaderDirectory
            : null,
        resolveShader: Platform.isWindows || Platform.isAndroid
            ? null
            : _resolveShader,
        directory: path.join(
          path.dirname(Platform.resolvedExecutable),
          'data',
          'video_shaders',
        ),
      );
      _logs = player.stream.log.listen(_onLog);
    } else if (platform is AndroidExoPlayer) {
      _exo = platform;
      platform.enhancement.addListener(_onExoMode);
    }
    _params = player.stream.videoParams.listen((_) => _schedule());
    controller?.id.addListener(_schedule);
    controller?.notifier.addListener(_onTextureReady);
    session?.addListener(_syncSession);
    store.addListener(_syncSettings);
    PictureInPicture.instance.addListener(_syncSession);
    _syncSettings();
    _syncSession();
  }

  final Player player;
  final VideoController? controller;
  final PlaybackSession? session;
  final LocalStore store;
  final void Function(Player, VideoEnhancement) report;
  BoxFit _fit = BoxFit.contain;
  bool _liveVisible = false;
  AndroidExoPlayer? _exo;
  bool get _android => Platform.isAndroid || _exo != null;
  String get _platformName {
    if (_android) return 'Android';
    if (Platform.isIOS) return 'iOS';
    if (Platform.isMacOS) return 'macOS';
    if (Platform.isLinux) return 'Linux';
    if (Platform.isWindows) return 'Windows';
    return 'Native';
  }

  final _views = <Object, ({Size box, bool mini})>{};
  late final StreamSubscription<VideoParams> _params;
  StreamSubscription<PlayerLog>? _logs;
  VideoShaderDriver? _driver;
  var _preference = VideoEnhancement.off;
  var _target = VideoEnhancement.off;
  var _guard = VideoPerformanceGuard();
  int _generation = -1;
  bool _eligible = false;
  bool _disposed = false;
  Timer? _timer;
  Timer? _monitor;
  Future<void> _pending = Future.value();

  void _syncSettings() {
    final preference =
        session?.videoEnhancement ??
        store.playbackPreferences.liveVideoEnhancement.forOptions(
          VideoEnhancement.options(exo: false),
        );
    if (_preference == preference) return;
    _preference = preference;
    _resetEnhancement();
    _schedule(immediate: true);
  }

  void _resetEnhancement() {
    _stopMonitor();
    _target = VideoEnhancement.off;
    _guard = VideoPerformanceGuard();
  }

  void _syncSession() {
    final current = session;
    final eligible =
        !PictureInPicture.instance.shown &&
        (current == null
            ? _liveVisible
            : identical(player, current.player) && current.canEnhanceVideo);
    final generation = current?.videoGeneration ?? 0;
    if (_generation == generation && _eligible == eligible) return;
    if (_generation != generation) {
      _generation = generation;
      _resetEnhancement();
    }
    _eligible = eligible;
    _schedule(immediate: true);
  }

  void _schedule({bool immediate = false}) {
    if (_disposed) return;
    if (!immediate && _timer?.isActive == true && _urgent) return;
    _timer?.cancel();
    _urgent = immediate || _views.isEmpty;
    _timer = Timer(
      _urgent ? Duration.zero : const Duration(milliseconds: 300),
      () => _pending = _pending.then((_) => _apply()),
    );
  }

  bool _urgent = false;

  void _onTextureReady() => _schedule(immediate: true);

  void _onExoMode() {
    final mode = _exo!.enhancement.value;
    report(player, mode);
    if (mode == VideoEnhancement.light && _target == VideoEnhancement.anime) {
      _guard.reduce(_target);
      _target = mode;
      _schedule(immediate: true);
    }
    if (mode == VideoEnhancement.off) _stopMonitor();
  }

  Future<void> _apply() async {
    if (_disposed) return;
    final guard = _guard;
    final controller = this.controller;
    final texture = controller?.notifier.value;
    final exo = _exo;
    final params = player.state.videoParams;
    final source = videoDisplaySize(params);
    final mainViews = _views.values.where((view) => !view.mini);
    var enabled =
        _eligible &&
        mainViews.isNotEmpty &&
        (exo?.canEnhance ?? (texture?.supportsOutputUpscaling == true)) &&
        (!_android || _preference != VideoEnhancement.off) &&
        !guard.nativeSize;
    if (enabled && _android && _driver != null) {
      try {
        final decoder = await _driver!.read('hwdec-current');
        enabled = decoder.startsWith('mediacodec');
      } catch (_) {
        enabled = false;
      }
      if (_disposed || guard != _guard) return;
    }
    final size = videoOutputSize(
      source,
      (mainViews.isEmpty ? _views.values : mainViews).map(
        (view) => session == null && source != null
            ? fittedVideoBox(source, view.box, _fit)
            : view.box,
      ),
      allowUpscale: enabled,
      android: _android,
    );
    final upscale =
        enabled &&
        size != null &&
        source != null &&
        size.width > source.width &&
        size.height > source.height;
    final pixels = Size((params.w ?? 0).toDouble(), (params.h ?? 0).toDouble());
    final target = upscale
        ? resolveVideoEnhancement(
            guard.lightOnly ? VideoEnhancement.light : _preference,
            source: source,
            output: size,
            enabled: enabled,
            exo: exo != null,
            live: session == null,
            android: _android,
            rtxAdapter:
                _preference == VideoEnhancement.rtx &&
                texture?.rtxAdapter == true,
            gamma: params.gamma,
            pixelFormat: params.hwPixelformat ?? params.pixelformat,
            shaderInput: (params.rotate ?? 0) % 180 == 90
                ? pixels.flipped
                : pixels,
          )
        : VideoEnhancement.off;
    _target = target;
    try {
      if (controller != null &&
          texture != null &&
          (!_android || texture.supportsOutputUpscaling)) {
        final renderSize = _android && target == VideoEnhancement.off
            ? null
            : size;
        try {
          await controller.setSize(
            width: renderSize?.width.toInt(),
            height: renderSize?.height.toInt(),
          );
        } catch (error) {
          if (target != VideoEnhancement.off) rethrow;
          DiaryService.add(
            '[Play] $_platformName 恢复视频尺寸失败：${error.runtimeType}',
          );
        }
      }
      if (_disposed || guard != _guard || _target != target) return;
      if ((_driver?.active ?? exo?.enhancement.value) != target) {
        guard.resetSamples();
      }
      if (exo != null) {
        if (target != VideoEnhancement.off || exo.enhancement.value != target) {
          await exo.setEnhancement(target, size);
        }
      } else {
        await _driver?.apply(
          target,
          scale: upscale ? size.width / source.width : null,
        );
      }
      if (_disposed || guard != _guard || _target != target) return;
      final active =
          exo?.enhancement.value ?? _driver?.active ?? VideoEnhancement.off;
      report(player, active);
      if (upscale && (!_android || active != VideoEnhancement.off)) {
        _monitor ??= Timer.periodic(
          const Duration(seconds: 2),
          (_) => _sample(),
        );
      } else {
        _stopMonitor();
      }
    } catch (error) {
      if (_disposed || guard != _guard || _target != target) return;
      _stopMonitor();
      if (target != VideoEnhancement.off) {
        _reduce('应用失败 ${error.runtimeType}');
      } else {
        report(player, exo?.enhancement.value ?? _driver?.active ?? target);
      }
    } finally {
      if (_views.isEmpty && size == null && !_disposed) _dispose();
    }
  }

  Future<String> _resolveShader(String shader) async {
    final directory = Directory(
      path.join((await getTemporaryDirectory()).path, 'shijie-video-shaders'),
    );
    final file = File(path.join(directory.path, shader));
    if (!await file.exists()) {
      final data = await rootBundle.load('lib/assets/video_shaders/$shader');
      await directory.create(recursive: true);
      await file.writeAsBytes(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        flush: true,
      );
    }
    return file.path;
  }

  void _onLog(PlayerLog log) {
    if (_target == VideoEnhancement.off) return;
    final message = '${log.prefix} ${log.text}';
    if (_target == VideoEnhancement.rtx &&
        RegExp(
          'd3d11vpp|RTX Super Resolution',
          caseSensitive: false,
        ).hasMatch(message) &&
        (log.level == 'error' ||
            log.level == 'fatal' ||
            RegExp(
              'failed|unsupported|not supported',
              caseSensitive: false,
            ).hasMatch(message))) {
      _reduce('RTX 视频处理不可用');
      return;
    }
    if (log.level != 'error' && log.level != 'fatal') return;
    if (_android &&
        (_target == VideoEnhancement.film ||
            _target == VideoEnhancement.restore) &&
        log.prefix.startsWith('vo/gpu') &&
        log.text.contains('texture could not be created')) {
      _reduce('模型纹理不可用');
      return;
    }
    if (RegExp(
      r'shader|glsl|spir-v|hlsl',
      caseSensitive: false,
    ).hasMatch(message)) {
      _reduce('着色器错误');
    }
  }

  void _reduce(String reason) {
    _guard.reduce(_target);
    DiaryService.add('[Play] $_platformName 画质增强降级：$reason');
    _target = VideoEnhancement.off;
    _schedule(immediate: true);
  }

  Future<void> _sample() async {
    final guard = _guard;
    final state = player.state;
    if (!state.playing || state.buffering || !_eligible) {
      guard.resetSamples();
      return;
    }
    try {
      final target = _target;
      final exo = _exo;
      final drops = exo == null
          ? int.tryParse(await _driver!.read('frame-drop-count'))
          : (await exo.videoDiagnostics())?['droppedFrames'] as int?;
      if (_disposed || _monitor == null || guard != _guard) return;
      if (target != _target) return;
      if (target == VideoEnhancement.rtx) {
        final input = state.videoParams;
        final enlarged = await _driver!.hasRtxOutput(input.w, input.h);
        if (_disposed || _target != target || guard != _guard) return;
        if (!enlarged) {
          _reduce('RTX 未输出放大画面');
          return;
        }
      }
      if (guard.sample(drops, target)) {
        DiaryService.add('[Play] $_platformName 画质增强降级：持续掉帧');
        _schedule(immediate: true);
      }
    } catch (_) {
      guard.resetSamples();
    }
  }

  void _stopMonitor() {
    _monitor?.cancel();
    _monitor = null;
    _guard.resetSamples();
  }

  void _dispose() {
    _disposed = true;
    _outputs.remove(player);
    _timer?.cancel();
    _stopMonitor();
    unawaited(_params.cancel());
    unawaited(_logs?.cancel());
    controller?.id.removeListener(_schedule);
    controller?.notifier.removeListener(_onTextureReady);
    _exo?.enhancement.removeListener(_onExoMode);
    session?.removeListener(_syncSession);
    store.removeListener(_syncSettings);
    PictureInPicture.instance.removeListener(_syncSession);
  }
}
