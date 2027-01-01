import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'models.dart';

class ResourceSettings {
  const ResourceSettings({
    this.proxyMode = 'auto',
    this.proxyUrl = '',
    this.catalogConcurrency = 3,
    this.downloadConcurrency = 2,
    this.downloadSpeedLimit = 0,
    this.downloadBySource = false,
    this.filterHlsAds = true,
    this.warning = '',
    this.systemProxyStatus = '',
    this.sourceProxies = const {},
  });
  final String proxyMode, proxyUrl, warning, systemProxyStatus;
  final int catalogConcurrency, downloadConcurrency, downloadSpeedLimit;
  final bool downloadBySource, filterHlsAds;
  final Map<String, SourceProxy> sourceProxies;

  factory ResourceSettings.fromJson(Map<String, dynamic> data) =>
      ResourceSettings(
        proxyMode: data['proxyMode'] as String? ?? 'auto',
        proxyUrl: data['proxyUrl'] as String? ?? '',
        catalogConcurrency: intValue(data['catalogConcurrency']),
        downloadConcurrency: intValue(data['downloadConcurrency']),
        downloadSpeedLimit: intValue(data['downloadSpeedLimit']).clamp(0, 100),
        downloadBySource: data['downloadBySource'] == true,
        filterHlsAds: data['filterHlsAds'] != false,
        warning: data['warning'] as String? ?? '',
        systemProxyStatus: data['systemProxyStatus'] as String? ?? '',
        sourceProxies: {
          for (final MapEntry(:key, :value)
              in (data['sourceProxies'] as Map? ?? const {}).entries)
            if (key is String && value is Map)
              key: SourceProxy(
                value['mode'] as String? ?? 'auto',
                value['url'] as String? ?? '',
              ),
        },
      );

  ResourceSettings copyWith({
    String? proxyMode,
    String? proxyUrl,
    int? catalogConcurrency,
    int? downloadConcurrency,
    int? downloadSpeedLimit,
    bool? downloadBySource,
    bool? filterHlsAds,
    Map<String, SourceProxy>? sourceProxies,
  }) => ResourceSettings(
    proxyMode: proxyMode ?? this.proxyMode,
    proxyUrl: proxyUrl ?? this.proxyUrl,
    catalogConcurrency: catalogConcurrency ?? this.catalogConcurrency,
    downloadConcurrency: downloadConcurrency ?? this.downloadConcurrency,
    downloadSpeedLimit: downloadSpeedLimit ?? this.downloadSpeedLimit,
    downloadBySource: downloadBySource ?? this.downloadBySource,
    filterHlsAds: filterHlsAds ?? this.filterHlsAds,
    warning: warning,
    systemProxyStatus: systemProxyStatus,
    sourceProxies: sourceProxies ?? this.sourceProxies,
  );

  ResourceSettings withSourceProxy(String group, SourceProxy? proxy) =>
      copyWith(
        sourceProxies: {
          for (final entry in sourceProxies.entries)
            if (entry.key != group) entry.key: entry.value,
          group: ?proxy,
        },
      );

  ResourceSettings withSourceProxies(
    Iterable<String> groups, {
    String mode = 'follow',
    String address = '',
  }) {
    final proxies = {...sourceProxies};
    for (final group in groups) {
      if (mode == 'follow') {
        proxies.remove(group);
      } else {
        proxies[group] = SourceProxy(mode, address);
      }
    }
    return copyWith(sourceProxies: proxies);
  }

  Map<String, dynamic> toJson() => {
    'proxyMode': proxyMode,
    'proxyUrl': proxyUrl,
    'catalogConcurrency': catalogConcurrency,
    'downloadConcurrency': downloadConcurrency,
    'downloadSpeedLimit': downloadSpeedLimit,
    'downloadBySource': downloadBySource,
    'filterHlsAds': filterHlsAds,
    'sourceProxies': {
      for (final MapEntry(:key, :value) in sourceProxies.entries)
        key: {'mode': value.mode, if (value.mode == 'manual') 'url': value.url},
    },
  };
}

class SourceProxy {
  const SourceProxy(this.mode, [this.url = '']);
  final String mode, url;
}

class SystemProxyMonitor with WidgetsBindingObserver {
  SystemProxyMonitor._(
    this._update, {
    required this.interval,
    required this._debounceDuration,
    required this._readProxy,
    required this._resetNetwork,
    required this._networkChanged,
  });

  static const _defaultInterval = Duration(seconds: 60);
  static const _initialWait = Duration(seconds: 1);
  static const _readTimeout = Duration(seconds: 3);
  static const _proxyChanges = MethodChannel('duanju/system_proxy');
  static const _networkChanges = MethodChannel('duanju/network');
  static SystemProxyMonitor? _current;

  final Future<bool> Function(Map<String, dynamic>) _update;
  final Future<Map<String, dynamic>?> Function()? _readProxy;
  final Future<void> Function(String reason)? _resetNetwork;
  final Future<void> Function({required bool background})? _networkChanged;
  final Duration interval;
  final Duration _debounceDuration;
  final _initialRefresh = Completer<void>();
  final _desktop = switch (defaultTargetPlatform) {
    TargetPlatform.windows ||
    TargetPlatform.linux ||
    TargetPlatform.macOS => true,
    _ => false,
  };
  AppLifecycleState? _state;
  Timer? _timer;
  Timer? _debounce;
  bool _reading = false;
  bool _pending = false;
  String? _resetReason;

  bool get _foreground =>
      _current == this &&
      (_state == null ||
          _state == AppLifecycleState.resumed ||
          (_desktop && _state == AppLifecycleState.inactive));

  static Future<Map<String, dynamic>?> _defaultReadProxy() =>
      const MethodChannel(
        'duanju/device',
      ).invokeMapMethod<String, dynamic>('systemProxy');

  static Future<void> start(
    Future<bool> Function(Map<String, dynamic>) update, {
    required Future<void> Function(String reason) resetNetwork,
    Future<void> Function({required bool background})? networkChanged,
  }) async {
    final readsProxy = switch (defaultTargetPlatform) {
      TargetPlatform.android ||
      TargetPlatform.iOS ||
      TargetPlatform.macOS => true,
      _ => false,
    };
    final monitor = SystemProxyMonitor._(
      update,
      interval: _defaultInterval,
      debounceDuration: const Duration(milliseconds: 250),
      readProxy: readsProxy ? _defaultReadProxy : null,
      resetNetwork: resetNetwork,
      networkChanged: networkChanged,
    ).._start();
    if (defaultTargetPlatform == TargetPlatform.android) {
      unawaited(
        _networkChanges.invokeMethod<void>('start').catchError((Object _) {}),
      );
    }
    if (readsProxy && monitor._foreground) {
      await monitor._initialRefresh.future.timeout(
        _initialWait,
        onTimeout: () {},
      );
    }
  }

  @visibleForTesting
  static SystemProxyMonitor startForTesting(
    Future<Object?> Function(Map<String, dynamic>) update, {
    Duration interval = _defaultInterval,
    Future<Map<String, dynamic>?> Function()? readProxy,
    Future<void> Function(String reason)? resetNetwork,
    Future<void> Function({required bool background})? networkChanged,
  }) => SystemProxyMonitor._(
    (proxy) async => await update(proxy) == true,
    interval: interval,
    debounceDuration: Duration.zero,
    readProxy: readProxy ?? _defaultReadProxy,
    resetNetwork: resetNetwork,
    networkChanged: networkChanged,
  ).._start();

  void _start() {
    stop();
    _current = this;
    WidgetsBinding.instance.addObserver(this);
    _networkChanges.setMethodCallHandler(_onChange);
    if (defaultTargetPlatform == TargetPlatform.android) {
      _proxyChanges.setMethodCallHandler(_onChange);
    }
    _state = WidgetsBinding.instance.lifecycleState;
    if (_foreground && _readProxy != null) {
      _startTimer();
      unawaited(refresh());
    }
  }

  static void stop() {
    final current = _current;
    if (current == null) return;
    _current = null;
    _networkChanges.setMethodCallHandler(null);
    _proxyChanges.setMethodCallHandler(null);
    current._pause();
    WidgetsBinding.instance.removeObserver(current);
  }

  @visibleForTesting
  bool get polling => _timer?.isActive ?? false;

  void _startTimer() {
    if (_readProxy == null) return;
    _timer ??= Timer.periodic(interval, (_) {
      if (!_reading && !_pending) unawaited(refresh());
    });
  }

  void _pause() {
    _timer?.cancel();
    _timer = null;
    _debounce?.cancel();
    _debounce = null;
    if (!_initialRefresh.isCompleted) _initialRefresh.complete();
  }

  Future<void> _onChange(MethodCall call) async {
    if (call.method != 'changed' || _current != this) return;
    _resetReason = 'network_changed';
    if (!_foreground) {
      await _networkChanged?.call(background: true).catchError((Object _) {});
      return;
    }
    _scheduleRefresh();
  }

  void _scheduleRefresh() {
    _pending = true;
    _debounce?.cancel();
    _debounce = Timer(_debounceDuration, () {
      _debounce = null;
      unawaited(refresh());
    });
  }

  Future<void> refresh() async {
    if (!_foreground) return;
    _pending = true;
    if (_reading || _debounce != null) return;
    _reading = true;
    try {
      while (_foreground && _pending && _debounce == null) {
        _pending = false;
        var changed = false;
        try {
          final proxy = await _readProxy?.call().timeout(_readTimeout);
          if (!_foreground || _pending) continue;
          if (proxy != null) changed = await _update(proxy);
        } catch (_) {}
        if (!_foreground || _pending) continue;
        if (!_initialRefresh.isCompleted) _initialRefresh.complete();
        final reason = _resetReason;
        _resetReason = null;
        if (reason == null) continue;
        if (!changed) {
          try {
            await _resetNetwork?.call(reason);
          } catch (_) {}
        }
        if (reason == 'network_changed' && _current == this && !_pending) {
          try {
            await _networkChanged?.call(background: !_foreground);
          } catch (_) {}
        }
      }
    } finally {
      _reading = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_current != this || state == _state) return;
    final wasForeground = _foreground;
    final previous = _state;
    _state = state;
    if (!_foreground) {
      _pause();
    } else if (!wasForeground) {
      _startTimer();
      if (!_desktop ||
          previous == AppLifecycleState.hidden ||
          previous == AppLifecycleState.paused) {
        _resetReason ??= 'resumed';
      }
      if (_resetReason != null || _readProxy != null) _scheduleRefresh();
    } else if (previous == AppLifecycleState.inactive &&
        _readProxy != null &&
        !_pending &&
        !_reading) {
      _scheduleRefresh();
    }
  }
}
