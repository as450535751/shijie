import 'package:media_kit/media_kit.dart';

import 'timeshift_window.dart';

class MpvTimeshift {
  MpvTimeshift({
    required this.read,
    required this.write,
    required this.position,
    required this.seek,
    required this.setPaused,
  });

  static MpvTimeshift? forPlayer(Player player) {
    final native = player.platform;
    if (native is! NativePlayer) return null;
    return MpvTimeshift(
      read: native.getProperty,
      write: native.setProperty,
      position: () => player.state.position,
      seek: (target) => native.command([
        'seek',
        (target.inMicroseconds / Duration.microsecondsPerSecond)
            .toStringAsFixed(6),
        'absolute+exact',
      ]),
      setPaused: (paused) => paused ? player.pause() : player.play(),
    );
  }

  final Future<String> Function(String key) read;
  final Future<void> Function(String key, String value) write;
  final Duration Function() position;
  final Future<void> Function(Duration target) seek;
  final Future<void> Function(bool paused) setPaused;
  static const _back = 'demuxer-max-back-bytes';
  static const _ahead = 'cache-secs';

  bool _memoryOnly = false;
  final _original = <String, String>{};
  final _applied = <String, int>{};
  final _attempted = <String, int>{};
  Future<void> _writes = Future.value();

  bool get memoryOnly => _memoryOnly;

  Future<void> prepareForOpen() async {
    if (await read('idle-active') != 'yes') return;
    await write('cache-on-disk', 'no');
    _memoryOnly =
        await read('cache-on-disk') == 'no' &&
        await read('idle-active') == 'yes';
  }

  Future<TimeshiftSample?> sample() async {
    if (await read('demuxer-via-network') != 'yes' ||
        !const {
          'flv',
          'live_flv',
          'mpegts',
          'mp3',
          'aac',
          'ogg',
        }.contains(await read('file-format')) ||
        (await read('seekable') != 'yes' &&
            await read('partially-seekable') != 'yes') ||
        await read('seeking') != 'no') {
      return null;
    }
    final raw = await read('demuxer-cache-state');
    return TimeshiftSample.fromMpv(raw, position());
  }

  Future<T> _enqueue<T>(Future<T> Function() action) {
    final operation = _writes.then((_) => action());
    _writes = operation.then<void>((_) {}, onError: (Object _) {});
    return operation;
  }

  Future<bool> limit(
    TimeshiftBuffer choice,
    int bytes,
    bool Function() valid,
  ) => _enqueue(() async {
    if (!valid() ||
        !_memoryOnly ||
        choice == TimeshiftBuffer.off ||
        bytes < 0 ||
        bytes > choice.backBytes) {
      return false;
    }
    final forward = int.tryParse(await read('demuxer-max-bytes'));
    if (forward == null ||
        forward <= 0 ||
        forward > TimeshiftBuffer.maxForwardBytes ||
        await read('cache-on-disk') != 'no') {
      return false;
    }
    final next = {_back: bytes, _ahead: choice.duration.inSeconds};
    for (final MapEntry(:key, :value) in next.entries) {
      final before = await read(key);
      final current = num.tryParse(before);
      if (!valid() || current == null || !current.isFinite || current < 0) {
        return false;
      }
      if (_applied.containsKey(key) && current != _applied[key]) return false;
      if (current == value) continue;
      _original.putIfAbsent(key, () => before);
      _attempted[key] = value;
      await write(key, '$value');
      final observed = num.tryParse(await read(key));
      if (observed != value) return false;
      _applied[key] = value;
    }
    return valid();
  });

  Future<void> release({bool pressure = false}) => _enqueue(() async {
    var failed = false;
    for (final MapEntry(:key, :value) in _original.entries) {
      try {
        final current = num.tryParse(await read(key));
        if (current == null || !current.isFinite) {
          failed = true;
        } else if (current == _applied[key] || current == _attempted[key]) {
          final reset = pressure && key == _back ? '0' : value;
          await write(key, reset);
          if (num.tryParse(await read(key)) != num.parse(reset)) failed = true;
        }
      } catch (_) {
        failed = true;
      }
    }
    _original.clear();
    _applied.clear();
    _attempted.clear();
    if (failed) throw StateError('timeshift reset');
  });
}
