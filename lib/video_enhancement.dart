import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:path/path.dart' as path;

import 'playback_preferences.dart';

extension VideoEnhancementShader on VideoEnhancement {
  String? get shader => switch (this) {
    VideoEnhancement.film => 'FSRCNNX_x2_8-0-4-1.glsl',
    VideoEnhancement.anime => 'Anime4K_Upscale_CNN_x2_S.glsl',
    VideoEnhancement.restore => 'FSRCNNX_x2_16-0-4-1_enhance.glsl',
    _ => null,
  };

  double get threshold => switch (this) {
    VideoEnhancement.anime => 1.2,
    VideoEnhancement.film => 1.3,
    VideoEnhancement.restore => 1.4,
    _ => 1,
  };
}

VideoEnhancement resolveVideoEnhancement(
  VideoEnhancement preference, {
  required Size source,
  required Size output,
  required bool enabled,
  bool exo = false,
  bool live = false,
  bool rtxAdapter = false,
  bool android = false,
  String? gamma,
  String? pixelFormat,
  Size? shaderInput,
}) {
  if (!enabled ||
      preference == VideoEnhancement.off ||
      source.isEmpty ||
      output.width <= source.width ||
      output.height <= source.height ||
      gamma == 'pq' ||
      gamma == 'hlg' ||
      gamma == 'st2084') {
    return VideoEnhancement.off;
  }
  if (preference == VideoEnhancement.rtx) {
    return rtxAdapter && !android && !exo
        ? VideoEnhancement.rtx
        : VideoEnhancement.light;
  }
  final hd = source.longestSide <= 1280 && source.shortestSide <= 720;
  final mode = preference == VideoEnhancement.auto
      ? (hd && !live && !exo && !android
            ? VideoEnhancement.film
            : VideoEnhancement.light)
      : preference;
  if (((android || exo) && !hd) || (exo && mode != VideoEnhancement.anime)) {
    return VideoEnhancement.light;
  }
  final input =
      exo || mode.shader == null || shaderInput == null || shaderInput.isEmpty
      ? source
      : shaderInput;
  if (output.width / input.width <= mode.threshold ||
      output.height / input.height <= mode.threshold ||
      (mode != VideoEnhancement.anime &&
          RegExp('rgb|bgr|gbr').hasMatch(pixelFormat ?? ''))) {
    return VideoEnhancement.light;
  }
  return mode;
}

class VideoPerformanceGuard {
  int? _drops;
  int _slowIntervals = 0;
  bool lightOnly = false;
  bool nativeSize = false;

  void resetSamples() {
    _drops = null;
    _slowIntervals = 0;
  }

  bool sample(int? drops, VideoEnhancement mode) {
    final previous = _drops;
    _drops = drops;
    if (previous == null || drops == null || drops - previous < 3) {
      _slowIntervals = 0;
      return false;
    }
    if (++_slowIntervals < 2) return false;
    reduce(mode);
    return true;
  }

  void reduce(VideoEnhancement mode) {
    resetSamples();
    if (mode.shader != null || mode == VideoEnhancement.rtx) {
      lightOnly = true;
    } else {
      nativeSize = true;
    }
  }
}

class VideoShaderDriver {
  VideoShaderDriver({
    required this.read,
    required this.write,
    required this.directory,
    this.command,
    this.androidDirectory,
    this.resolveShader,
  });

  final Future<String> Function(String) read;
  final Future<void> Function(String, String) write;
  final String directory;
  final Future<void> Function(List<String>)? command;
  final Future<String> Function()? androidDirectory;
  final Future<String> Function(String)? resolveShader;
  VideoEnhancement active = VideoEnhancement.off;
  static const _label = '@shijie-vsr';
  String? _rtxScale;
  String get _defaultScale =>
      androidDirectory == null ? 'spline36' : 'bilinear';

  bool _matches(String key, String expected, String actual) {
    if (key != 'glsl-shaders') return actual == expected;
    Set<String> values(String value) => {
      for (final item in value.split(';'))
        if (item.isNotEmpty) item.replaceAll('\\', '/').toLowerCase(),
    };
    return values(expected).containsAll(values(actual)) &&
        values(actual).containsAll(values(expected));
  }

  Future<void> _set(String key, String value) async {
    if (_matches(key, value, await read(key))) return;
    await write(key, value);
    final deadline = DateTime.now().add(const Duration(milliseconds: 500));
    while (true) {
      if (_matches(key, value, await read(key))) return;
      if (DateTime.now().isAfter(deadline)) {
        throw StateError('Video option rejected: $key');
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  Future<bool> _hasRtxFilter() async =>
      await read('hwdec-current') == 'd3d11va' &&
      (await read('vf')).contains('$_label:d3d11vpp');

  Future<bool> hasRtxOutput(int? width, int? height) async {
    if (width == null || height == null || !await _hasRtxFilter()) return false;
    final outputWidth = int.tryParse(await read('video-out-params/w'));
    final outputHeight = int.tryParse(await read('video-out-params/h'));
    return outputWidth != null &&
        outputWidth > width &&
        outputHeight != null &&
        outputHeight > height;
  }

  Future<void> _clearRtx() async {
    if (_rtxScale == null) return;
    if ((await read('vf')).contains('$_label:')) {
      await command!(['vf', 'remove', _label]);
      if ((await read('vf')).contains('$_label:')) {
        throw StateError('Video filter removal rejected');
      }
    }
    _rtxScale = null;
  }

  Future<void> apply(VideoEnhancement mode, {double? scale}) async {
    final factor = mode == VideoEnhancement.rtx
        ? math.min(2.0, scale ?? 1.0).toStringAsFixed(6)
        : null;
    if (active == VideoEnhancement.off && mode == active && _rtxScale == null) {
      return;
    }
    final shader = mode.shader;
    try {
      if (factor != null &&
          factor == _rtxScale &&
          mode == active &&
          await _hasRtxFilter()) {
        return;
      }
      await _clearRtx();
      final file = shader == null
          ? null
          : File(
              resolveShader == null
                  ? path.join(
                      await androidDirectory?.call() ?? directory,
                      shader,
                    )
                  : await resolveShader!(shader),
            );
      if (file != null &&
          (file.path.contains(Platform.isWindows ? ';' : ':') ||
              !await file.exists())) {
        throw StateError('Video shader unavailable');
      }
      await _set('glsl-shaders', file?.path ?? '');
      await _set('dscale', shader == null ? 'bilinear' : 'spline36');
      await _set(
        'scale',
        mode == VideoEnhancement.light
            ? (androidDirectory == null ? 'ewa_lanczossharp' : 'spline36')
            : _defaultScale,
      );
      if (factor != null) {
        if (command == null ||
            double.parse(factor) <= 1 ||
            await read('hwdec-current') != 'd3d11va') {
          throw StateError('RTX requires D3D11 hardware decoding');
        }
        _rtxScale = factor;
        await command!([
          'vf',
          'add',
          '$_label:d3d11vpp=scale=$factor:scaling-mode=nvidia',
        ]);
        if (!(await read('vf')).contains('$_label:d3d11vpp')) {
          throw StateError('RTX filter rejected');
        }
      }
      active = mode;
    } catch (_) {
      active = VideoEnhancement.off;
      await _clearRtx();
      await write('glsl-shaders', '');
      await write('dscale', 'bilinear');
      await write('scale', _defaultScale);
      rethrow;
    }
  }
}
