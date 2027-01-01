import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core_bridge.dart';
import '../../../local_store.dart';
import '../../../models.dart';
import '../live_library.dart';
import 'mpv_timeshift.dart';
import 'timeshift_memory.dart';
import 'timeshift_window.dart';

enum TimeshiftMode { normal, lowLatency, recording, restricted }

enum TimeshiftNotice {
  expired,
  seekFailed,
  playbackFailed,
  cacheDenied,
  cacheFailed,
  lowMemory,
  preferenceFailed,
}

bool matchesTimeshiftMedia(LiveMedia active, LiveMedia? authorized) {
  if (authorized == null || active.url.isEmpty) return false;
  return [authorized, ...authorized.variants].any(
    (item) =>
        active.url == item.url &&
        active.audioOnly == item.audioOnly &&
        active.quality == item.quality &&
        mapEquals(active.headers, item.headers),
  );
}

bool _candidate(LiveChannel channel, LiveMedia media) {
  final uri = Uri.tryParse(media.url);
  if (channel.room.liveStatus == false ||
      uri == null ||
      uri.host.isEmpty ||
      !const {'http', 'https', 'rtmp', 'rtmps'}.contains(uri.scheme)) {
    return false;
  }
  return !RegExp(
    r'\.(m3u8?|mpd|ism|isml)(/|$)|(?:^|[/_.-])(drm|widevine|fairplay|playready)([/_.-]|$)',
    caseSensitive: false,
  ).hasMatch(uri.path);
}

class LiveTimeshiftController extends ChangeNotifier {
  LiveTimeshiftController({
    required this._store,
    required int profileEpoch,
    required LiveChannel channel,
    required LiveMedia media,
    required this._engine,
    required this._current,
    required this._mode,
    required this._reopenLive,
    required this._onUserPaused,
    required this._onReleaseRequired,
    AppRepository? repository,
    String quality = '',
    Future<bool> Function()? authorizeCache,
    this._availableBytes = timeshiftAvailableBytes,
    Duration Function()? clock,
    Future<void> Function(Duration)? delay,
  }) : _epoch = profileEpoch,
       _source = channel.source,
       channelKey = channel.key,
       _candidateMedia = _candidate(channel, media),
       _delay = delay ?? Future<void>.delayed,
       _authorizeCache =
           authorizeCache ??
           (repository == null ||
                   channel.source == importedLiveSource ||
                   channel.url.isNotEmpty
               ? null
               : () async => matchesTimeshiftMedia(
                   media,
                   await repository.liveRecordingMedia(
                     channel.source,
                     channel.room.id,
                     quality: quality,
                   ),
                 )) {
    final elapsed = Stopwatch()..start();
    _clock = clock ?? () => elapsed.elapsed;
    _store.addListener(_accessChanged);
  }

  static const _prefs = 'liveTimeshiftPrefs';
  final LocalStore _store;
  final int _epoch;
  final String _source;
  final String channelKey;
  final MpvTimeshift _engine;
  final bool Function() _current;
  final TimeshiftMode Function() _mode;
  final bool _candidateMedia;
  final Future<bool> Function() _reopenLive;
  final ValueChanged<bool> _onUserPaused;
  final VoidCallback _onReleaseRequired;
  final Future<bool> Function()? _authorizeCache;
  final FutureOr<int> Function() _availableBytes;
  final Future<void> Function(Duration) _delay;
  late final Duration Function() _clock;

  Timer? _timer;
  Future<void>? _closing;
  bool _polling = false;
  int? _command;
  bool _authorizing = false;
  bool _transport = false;
  bool _paused = false;
  bool _expiredPause = false;
  bool _disconnected = false;
  bool _delayed = false;
  bool _pressure = false;
  bool _measured = false;
  int _revision = 0;
  Duration _floor = Duration.zero;
  Duration? _pausePoint;
  Duration? _pausedAt;
  TimeshiftLimit? _limit;
  TimeshiftWindow? _window;
  TimeshiftNotice? _notice;

  bool get active =>
      _closing == null &&
      _store.profileEpoch == _epoch &&
      !_store.locked &&
      (_source == importedLiveSource || _store.allowsSource(_source)) &&
      _current();
  TimeshiftMode get mode =>
      active && _candidateMedia ? _mode() : TimeshiftMode.restricted;
  bool get _normal => mode == TimeshiftMode.normal && !_disconnected;
  bool get busy => _command != null;
  bool get userPaused => _paused;
  bool get suspendWatchdog => _paused || _transport;
  bool get _pauseExpired {
    final pausedAt = _pausedAt;
    final limit = _limit;
    return _expiredPause ||
        (pausedAt != null &&
            limit != null &&
            _clock() - pausedAt >= limit.buffer.duration);
  }

  TimeshiftWindow? get window => _normal && !_pauseExpired ? _window : null;
  TimeshiftNotice? get notice => active ? _notice : null;
  TimeshiftBuffer get buffer => _limit?.buffer ?? TimeshiftBuffer.off;
  bool get canReturn =>
      active &&
      (_delayed ||
          _disconnected ||
          _pausePoint != null ||
          (window?.behind ?? Duration.zero) >= TimeshiftStep.ten.amount);
  bool canRewind(TimeshiftStep step) => !busy && window?.target(step) != null;
  bool get _mayCache =>
      _normal && _store.canDownload && _authorizeCache != null && !_pressure;
  bool get canRequestBuffer =>
      _mayCache && _engine.memoryOnly && _measured && window != null;

  TimeshiftBuffer get lastChoice {
    final prefs = active ? _store.liveLibrary[_prefs] : null;
    final minutes = prefs is Map ? prefs['lastMinutes'] : null;
    return minutes is int
        ? TimeshiftBuffer.values
                  .where((b) => b.minutes == minutes)
                  .firstOrNull ??
              TimeshiftBuffer.off
        : TimeshiftBuffer.off;
  }

  Future<void> prepareForOpen() async {
    if (!_mayCache) return;
    try {
      await _engine.prepareForOpen();
    } catch (_) {
      if (active) _notice = TimeshiftNotice.cacheFailed;
    }
  }

  void start() {
    if (!active || _timer != null || !_candidateMedia) return;
    _timer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => unawaited(refresh()),
    );
    unawaited(refresh());
  }

  void _accessChanged() {
    if (!active) {
      unawaited(_invalidate());
    } else if (!_mayCache && _limit != null) {
      unawaited(_drop(TimeshiftNotice.cacheDenied));
    }
  }

  bool _valid(int revision) => revision == _revision && active;

  void cancelAuthorization() {
    if (!_authorizing || !active) return;
    _revision++;
    _command = null;
    _authorizing = false;
    notifyListeners();
  }

  Future<void> _invalidate() {
    final releasePlayer = _closing == null && _current();
    final future = close();
    if (releasePlayer) _onReleaseRequired();
    return future;
  }

  TimeshiftWindow? _visible(TimeshiftSample sample) {
    final floor = _limit?.floor ?? Duration.zero;
    if (floor > _floor) _floor = floor;
    _measured = sample.totalBytes != null && sample.forwardBytes != null;
    return sample.window(floor: _floor);
  }

  Future<void> _drop(TimeshiftNotice? reason, {bool pressure = false}) async {
    if (_limit case final limit?) {
      if (_pauseExpired) _expiredPause = true;
      if (limit.floor > _floor) _floor = limit.floor;
      final position = _window?.position;
      if (position != null && position > _floor) _floor = position;
      if (_pausePoint != null && (pressure || _pausePoint! < _floor)) {
        _expiredPause = true;
      }
    }
    _limit = null;
    _window = null;
    _notice = reason;
    try {
      await _engine.release(pressure: pressure);
    } catch (_) {
      if (active) await _invalidate();
    }
  }

  Future<bool> _hasSpace(TimeshiftBuffer choice) async {
    final extra = (choice.backBytes - buffer.backBytes).clamp(
      0,
      choice.backBytes,
    );
    final remaining = await Future.sync(
      _availableBytes,
    ).timeout(const Duration(seconds: 1), onTimeout: () => 0);
    final forward = buffer == TimeshiftBuffer.off
        ? TimeshiftBuffer.maxForwardBytes
        : 0;
    return remaining >= TimeshiftBuffer.reserveBytes + extra + forward;
  }

  Future<TimeshiftSample?> _sample() async {
    try {
      return await _engine.sample().timeout(const Duration(seconds: 2));
    } catch (_) {
      return null;
    }
  }

  Future<void> refresh() async {
    if (!active) return _invalidate();
    if (busy || _polling) return;
    final revision = _revision;
    _polling = true;
    try {
      final sample = _normal ? await _sample() : null;
      if (!_valid(revision)) return;
      final limit = _limit;
      if (!_normal || sample == null) {
        if (limit == null) {
          _window = null;
        } else {
          await _drop(_normal ? TimeshiftNotice.cacheFailed : null);
        }
        return;
      }
      if (limit != null) {
        if (!_mayCache) return await _drop(TimeshiftNotice.cacheDenied);
        final enough = await _hasSpace(buffer);
        if (!_valid(revision) || _limit != limit) return;
        if (!enough) return await memoryPressure();
        final bytes = limit.update(sample, _clock());
        if (bytes == null) return await _drop(TimeshiftNotice.expired);
        final applied = await _engine.limit(
          limit.buffer,
          bytes,
          () => _valid(revision) && _mayCache && _limit == limit,
        );
        if (!_valid(revision)) return;
        if (!applied) return await _drop(TimeshiftNotice.cacheFailed);
      }
      _window = _visible(sample);
      if (_paused && !_expiredPause) _pausePoint ??= _window?.position;
      if (_pauseExpired ||
          (_pausePoint != null && _window?.contains(_pausePoint!) != true)) {
        _expiredPause = true;
        _notice = TimeshiftNotice.expired;
      }
    } catch (_) {
      if (_valid(revision)) await _drop(TimeshiftNotice.cacheFailed);
    } finally {
      _polling = false;
      if (_valid(revision)) notifyListeners();
    }
  }

  Future<bool> _run(
    Future<bool> Function(int revision) action, {
    required TimeshiftNotice failure,
    bool transport = true,
  }) async {
    if (!active || (busy && !(_authorizing && transport))) return false;
    final revision = ++_revision;
    _command = revision;
    _authorizing = false;
    _transport = transport;
    _notice = null;
    notifyListeners();
    try {
      return _valid(revision) && await action(revision);
    } catch (_) {
      if (_valid(revision)) {
        if (transport) {
          _notice = failure;
        } else {
          await _drop(failure);
        }
      }
      return false;
    } finally {
      if (_command == revision) {
        _authorizing = false;
        _transport = false;
        _command = null;
        if (active) notifyListeners();
      }
    }
  }

  Future<bool> chooseBuffer(TimeshiftBuffer choice) => _run(
    (revision) async {
      if (choice == TimeshiftBuffer.off) {
        await _drop(null);
      } else {
        if (!canRequestBuffer) {
          _notice = TimeshiftNotice.cacheDenied;
          return false;
        }
        _authorizing = true;
        final enough = await _hasSpace(choice);
        if (!_valid(revision) || !_mayCache) return false;
        if (!enough) {
          _notice = TimeshiftNotice.lowMemory;
          return false;
        }
        final granted = await _authorizeCache!().timeout(
          const Duration(seconds: 5),
        );
        if (!_valid(revision)) return false;
        _authorizing = false;
        if (!granted || !_mayCache) {
          await _drop(TimeshiftNotice.cacheDenied);
          return false;
        }
        final sample = await _sample();
        if (!_valid(revision)) return false;
        if (sample == null || _visible(sample) == null || !_mayCache) {
          await _drop(TimeshiftNotice.expired);
          return false;
        }
        final stillEnough = await _hasSpace(choice);
        if (!_valid(revision)) return false;
        if (!stillEnough) {
          await memoryPressure();
          return false;
        }
        final next = TimeshiftLimit(choice, sample, _clock());
        final bytes = next.update(sample, _clock());
        bool valid() => _valid(revision) && _mayCache;
        final applied =
            bytes != null &&
            valid() &&
            await _engine.limit(choice, bytes, valid);
        if (!_valid(revision)) return false;
        if (!applied || !valid()) {
          await _drop(TimeshiftNotice.cacheFailed);
          return false;
        }
        _limit = next;
        _window = _visible(sample);
      }
      if (!_valid(revision)) return false;
      try {
        await _store.updateLiveLibrary((data) {
          if (!_valid(revision)) throw StateError('stale');
          return {
            ...data,
            _prefs: {'lastMinutes': choice.minutes},
          };
        });
      } catch (_) {
        if (_valid(revision)) _notice = TimeshiftNotice.preferenceFailed;
      }
      return _valid(revision);
    },
    failure: TimeshiftNotice.cacheFailed,
    transport: false,
  );

  Future<TimeshiftWindow?> _fresh(int revision) async {
    if (!_normal) return null;
    final sample = await _sample();
    if (!_valid(revision) || !_normal || sample == null) return null;
    final limit = _limit;
    if (limit != null && limit.update(sample, _clock()) == null) {
      await _drop(TimeshiftNotice.expired);
      return null;
    }
    return _visible(sample);
  }

  Future<bool> _seek(Duration target, int revision) async {
    if (!_valid(revision) || !_normal) return false;
    _window = null;
    _delayed = true;
    await _engine.seek(target).timeout(const Duration(seconds: 2));
    for (var i = 0; i < 8 && _valid(revision) && _normal; i++) {
      await _delay(const Duration(milliseconds: 125));
      if (!_valid(revision)) return false;
      final fresh = await _fresh(revision);
      if (fresh != null &&
          fresh.contains(target) &&
          (fresh.position - target).abs() <=
              const Duration(milliseconds: 1500)) {
        _window = fresh;
        if (_paused) {
          _pausePoint = fresh.position;
          _expiredPause = false;
        }
        return true;
      }
    }
    if (_valid(revision)) _notice = TimeshiftNotice.seekFailed;
    return false;
  }

  Future<bool> rewind(TimeshiftStep step) => _run((revision) async {
    if (_pauseExpired) return false;
    final fresh = await _fresh(revision);
    if (!_valid(revision)) return false;
    final target = fresh?.target(step);
    if (target == null) {
      _window = fresh;
      _notice = TimeshiftNotice.expired;
      return false;
    }
    return _seek(target, revision);
  }, failure: TimeshiftNotice.seekFailed);

  Future<bool> _live(int revision) async {
    if (!_valid(revision)) return false;
    await _drop(null);
    if (!_valid(revision)) return false;
    final opened = await _reopenLive();
    if (_valid(revision)) {
      if (opened) {
        _disconnected = _delayed = _paused = _expiredPause = false;
        _pausePoint = null;
        _pausedAt = null;
        _floor = Duration.zero;
        _onUserPaused(false);
      } else {
        _notice = TimeshiftNotice.playbackFailed;
      }
    }
    return opened;
  }

  Future<bool> goLive() async {
    if (!canReturn && window == null) return false;
    return _run(_live, failure: TimeshiftNotice.playbackFailed);
  }

  Future<bool> setPaused(bool paused) => _run((revision) async {
    if (!paused && (_disconnected || _pauseExpired)) return _live(revision);
    final point = _pausePoint;
    if (!paused && point != null) {
      final fresh = await _fresh(revision);
      if (!_valid(revision)) return false;
      if (fresh == null || !fresh.contains(point)) return _live(revision);
      if ((fresh.position - point).abs() > const Duration(milliseconds: 500) &&
          !await _seek(point, revision)) {
        return _live(revision);
      }
      _delayed = true;
    }
    if (!_valid(revision)) return false;
    await _engine.setPaused(paused);
    if (!_valid(revision)) return false;
    _paused = paused;
    _expiredPause = false;
    _pausePoint = paused && window != null ? _engine.position() : null;
    _pausedAt = paused ? _clock() : null;
    _onUserPaused(paused);
    return true;
  }, failure: TimeshiftNotice.playbackFailed);

  bool disconnected() {
    if (!active) return false;
    _revision++;
    _disconnected = true;
    unawaited(_drop(TimeshiftNotice.expired));
    notifyListeners();
    return _paused;
  }

  Future<void> memoryPressure() async {
    if (!active) return;
    _pressure = true;
    if (_limit == null && (!busy || _transport)) {
      notifyListeners();
      return;
    }
    if (!_transport) _revision++;
    await _drop(TimeshiftNotice.lowMemory, pressure: true);
    if (active) notifyListeners();
  }

  Future<void> close() {
    if (_closing != null) return _closing!;
    _timer?.cancel();
    _store.removeListener(_accessChanged);
    _revision++;
    _window = null;
    _limit = null;
    _pausePoint = null;
    _pausedAt = null;
    _paused = _delayed = _disconnected = false;
    return _closing = _engine.release().catchError((Object _) {});
  }

  @override
  void dispose() {
    unawaited(close());
    super.dispose();
  }
}
