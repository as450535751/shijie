import 'dart:async';

import 'package:flutter/foundation.dart';

import 'live_insights_models.dart';
import 'live_network_info.dart';

typedef LivePlaybackReader = Future<LivePlaybackReading> Function();
typedef LiveTrafficReader = Future<LiveTrafficReading> Function();
typedef LiveNetworkReader = Future<LiveNetworkStatus> Function();

class LiveInsightsSampler extends ChangeNotifier {
  LiveInsightsSampler({
    required this.playbackReader,
    this.trafficReader,
    this.networkReader,
    this.isUsable,
    this.interval = const Duration(seconds: 1),
    this.networkRefreshInterval = const Duration(seconds: 5),
    DateTime Function()? clock,
  }) : _clock = clock ?? _monotonicClock() {
    if (interval <= Duration.zero) {
      throw ArgumentError.value(interval, 'interval');
    }
    if (networkRefreshInterval <= Duration.zero) {
      throw ArgumentError.value(
        networkRefreshInterval,
        'networkRefreshInterval',
      );
    }
  }

  final LivePlaybackReader playbackReader;
  final LiveTrafficReader? trafficReader;
  final LiveNetworkReader? networkReader;
  final bool Function()? isUsable;
  final Duration interval;
  final Duration networkRefreshInterval;
  final DateTime Function() _clock;
  late final _networkInfo = LiveNetworkInfo();

  static DateTime Function() _monotonicClock() {
    final start = DateTime.now();
    final elapsed = Stopwatch()..start();
    return () => start.add(elapsed.elapsed);
  }

  LiveInsightsState _state = const LiveInsightsState.empty();
  Timer? _timer;
  Future<LiveInsightsState>? _sampling;
  DateTime? _lastSampleAt;
  DateTime? _lastNetworkAt;
  DateTime? _lastTrafficAt;
  int? _trafficBaseline;
  int? _lastTrafficBytes;
  double? _lastRate;
  double _estimatedBytes = 0;
  LiveNetworkType? _lastTrafficNetwork;
  int? _mobileBytes;
  int? _wifiBytes;
  int _networkRevision = 0;
  int _transportRevision = 0;
  String? _sessionKey;
  int _generation = 0;
  bool _disposed = false;

  LiveInsightsState get state => _state;
  bool get running => _timer != null;
  String? get sessionKey => _sessionKey;
  bool get _active => !_disposed && (isUsable?.call() ?? true);

  void start({String? sessionKey}) {
    if (!_active) return;
    if (sessionKey != null && sessionKey != _sessionKey) {
      reset(sessionKey: sessionKey);
    } else {
      _sessionKey ??= sessionKey;
    }
    if (_timer != null) return;
    _timer = Timer.periodic(interval, (_) {
      unawaited(sample());
    });
    unawaited(sample(force: true));
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    _generation++;
    _sampling = null;
    _lastTrafficAt = null;
    _lastTrafficNetwork = null;
    _lastRate = null;
    _lastSampleAt = null;
    _lastNetworkAt = null;
    _state = LiveInsightsState(
      sampledAt: null,
      playback: null,
      network: _state.network,
    );
    if (!_disposed) notifyListeners();
  }

  void reset({String? sessionKey}) {
    if (_disposed) return;
    _generation++;
    _sampling = null;
    _resetTraffic();
    _lastNetworkAt = null;
    _lastSampleAt = null;
    _sessionKey = sessionKey;
    _state = LiveInsightsState(
      sampledAt: null,
      playback: null,
      network: _state.network,
    );
    notifyListeners();
  }

  void updateNetwork(LiveNetworkStatus status) {
    if (!_active) return;
    _networkRevision++;
    _lastNetworkAt = _clock();
    if (status == _state.network) return;
    if (status.type != _state.network.type ||
        status.connected != _state.network.connected) {
      _transportRevision++;
      _lastTrafficNetwork = null;
    }
    _state = _state.withNetwork(status);
    notifyListeners();
  }

  Future<LiveInsightsState> sample({bool force = false}) {
    if (!_active) {
      if (running || _state.hasPlayback || _state.hasTraffic) stop();
      return Future.value(_state);
    }
    final now = _clock();
    final last = _lastSampleAt;
    if (!force &&
        last != null &&
        !now.isBefore(last) &&
        now.difference(last) < interval) {
      return Future.value(_state);
    }
    final ongoing = _sampling;
    if (ongoing != null) return ongoing;
    final generation = _generation;
    late final Future<LiveInsightsState> future;
    future = _sample(generation).whenComplete(() {
      if (identical(_sampling, future)) _sampling = null;
    });
    _sampling = future;
    return future;
  }

  Future<LiveInsightsState> _sample(int generation) async {
    final startedAt = _clock();
    final revision = _networkRevision;
    final transportRevision = _transportRevision;
    final playbackFuture = _readPlayback();
    final trafficFuture = _readTraffic();
    final networkFuture = _readNetwork(startedAt);
    final playback = (await playbackFuture)?.sanitized;
    final traffic = await trafficFuture;
    final network = await networkFuture;
    if (_disposed || generation != _generation) return _state;
    if (!_active) {
      stop();
      return _state;
    }

    final newNetwork = network != null && revision == _networkRevision;
    if (newNetwork) _lastNetworkAt = startedAt;
    final currentNetwork = newNetwork ? network : _state.network;
    final trafficResult = _updateTraffic(
      traffic,
      startedAt,
      transportRevision == _transportRevision ? currentNetwork : null,
    );
    _lastSampleAt = startedAt;
    _state = LiveInsightsState(
      sampledAt: playback?.sampledAt ?? startedAt,
      playback: playback,
      network: currentNetwork,
      sampledNetwork: currentNetwork.monitorsNetwork ? null : currentNetwork,
      sessionBytes: trafficResult.sessionBytes,
      mobileBytes: trafficResult.sessionBytes == null ? null : _mobileBytes,
      wifiBytes: trafficResult.sessionBytes == null ? null : _wifiBytes,
      speedBytesPerSecond: trafficResult.speedBytesPerSecond,
      trafficSource: trafficResult.source,
      error: playback == null ? 'playback-unavailable' : null,
    );
    notifyListeners();
    return _state;
  }

  Future<LivePlaybackReading?> _readPlayback() async {
    try {
      return await playbackReader().timeout(const Duration(seconds: 2));
    } catch (_) {
      return null;
    }
  }

  Future<LiveTrafficReading> _readTraffic() async {
    final reader = trafficReader;
    if (reader == null) return const LiveTrafficReading.unavailable();
    try {
      return await reader().timeout(const Duration(seconds: 2));
    } catch (_) {
      return const LiveTrafficReading.unavailable();
    }
  }

  Future<LiveNetworkStatus?> _readNetwork(DateTime now) async {
    final reader = networkReader;
    if (reader == null &&
        (!running ||
            trafficReader == null ||
            !LiveNetworkInfo.canReadNetwork)) {
      return null;
    }
    final last = _lastNetworkAt;
    final refresh = reader == null && !_state.network.monitorsNetwork
        ? interval
        : networkRefreshInterval;
    if (last != null && now.difference(last) < refresh) {
      return null;
    }
    try {
      final read = reader ?? _networkInfo.current;
      return await read().timeout(const Duration(seconds: 2));
    } catch (_) {
      return const LiveNetworkStatus.unknown();
    }
  }

  void _resetTraffic() {
    _trafficBaseline = null;
    _lastTrafficBytes = null;
    _lastTrafficAt = null;
    _lastRate = null;
    _estimatedBytes = 0;
    _lastTrafficNetwork = null;
    _mobileBytes = null;
    _wifiBytes = null;
  }

  void _attributeBytes(int bytes, LiveNetworkStatus? network) {
    if (network == null) return;
    if (network.isCellular) {
      _mobileBytes = (_mobileBytes ?? 0) + bytes;
      _wifiBytes ??= 0;
    } else if (network.isWifi) {
      _wifiBytes = (_wifiBytes ?? 0) + bytes;
      if (network.canIdentifyCellular) _mobileBytes ??= 0;
    }
  }

  ({int? sessionBytes, double? speedBytesPerSecond, LiveMetricSource source})
  _updateTraffic(
    LiveTrafficReading reading,
    DateTime now,
    LiveNetworkStatus? network,
  ) {
    final total = reading.totalBytes;
    final rate = reading.bytesPerSecond;
    final validRate =
        rate != null && rate.isFinite && rate >= 0 && rate <= 1e15;
    if (!validRate && (total == null || total < 0)) {
      _lastTrafficAt = null;
      _lastRate = null;
      _lastTrafficNetwork = null;
      return (
        sessionBytes: null,
        speedBytesPerSecond: null,
        source: LiveMetricSource.unavailable,
      );
    }
    final changedSource = (total != null) != (_trafficBaseline != null);
    final rolledBack = total != null && total < (_lastTrafficBytes ?? 0);
    if (changedSource || rolledBack) {
      _resetTraffic();
    }
    final previousAt = _lastTrafficAt;
    final elapsed = previousAt == null
        ? Duration.zero
        : now.difference(previousAt);
    final continuous = elapsed > Duration.zero && elapsed <= interval * 3;
    final seconds = elapsed.inMicroseconds / Duration.microsecondsPerSecond;
    final type = network != null && network.connected ? network.type : null;
    final stableNetwork = continuous && type == _lastTrafficNetwork
        ? network
        : null;
    _lastTrafficAt = now;
    _lastTrafficNetwork = type;
    if (validRate) {
      final lastRate = _lastRate;
      _lastRate = rate;
      if (lastRate != null && continuous) {
        final before = _estimatedBytes.round();
        _estimatedBytes += (lastRate + rate) * .5 * seconds;
        _attributeBytes(_estimatedBytes.round() - before, stableNetwork);
      }
      return (
        sessionBytes: _estimatedBytes > 0 || (lastRate != null && continuous)
            ? _estimatedBytes.round()
            : null,
        speedBytesPerSecond: rate,
        source: LiveMetricSource.estimated,
      );
    }
    final counter = total!;
    final previous = _lastTrafficBytes;
    final baseline = _trafficBaseline ??= counter;
    _lastTrafficBytes = counter;
    final delta = counter - (previous ?? counter);
    _attributeBytes(delta, previous == null ? network : stableNetwork);
    return (
      sessionBytes: counter - baseline,
      speedBytesPerSecond: continuous ? delta / seconds : null,
      source: LiveMetricSource.exact,
    );
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    stop();
    _sessionKey = null;
    _resetTraffic();
    _state = const LiveInsightsState.empty();
    super.dispose();
  }
}
