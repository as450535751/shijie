import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../../app_device.dart';
import 'live_insights_models.dart';

class LiveNetworkInfo {
  LiveNetworkInfo({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('duanju/live_network');

  final MethodChannel _channel;
  ValueChanged<LiveNetworkStatus>? _onChanged;
  bool _started = false;

  static bool get canReadNetwork =>
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;

  Future<LiveNetworkStatus> current() async {
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      return await AppDevice.usingWifi()
          ? const LiveNetworkStatus(
              type: LiveNetworkType.wifi,
              connected: true,
              monitorsNetwork: false,
              canIdentifyCellular: false,
            )
          : const LiveNetworkStatus.unknown();
    }
    if (defaultTargetPlatform != TargetPlatform.android) {
      return const LiveNetworkStatus.unknown();
    }
    try {
      final data = await _channel.invokeMapMethod<String, dynamic>('current');
      return _decode(data);
    } catch (_) {
      return const LiveNetworkStatus.unknown();
    }
  }

  Future<LiveNetworkStatus> start(
    ValueChanged<LiveNetworkStatus> onChanged,
  ) async {
    if (defaultTargetPlatform != TargetPlatform.android) {
      final status = await current();
      if (status.isWifi) onChanged(status);
      return status;
    }
    _onChanged = onChanged;
    if (!_started) {
      _channel.setMethodCallHandler(_handleCall);
      _started = true;
    }
    try {
      final data = await _channel.invokeMapMethod<String, dynamic>('start');
      final status = _decode(data);
      onChanged(status);
      return status;
    } catch (_) {
      const status = LiveNetworkStatus.unknown();
      onChanged(status);
      return status;
    }
  }

  Future<void> stop() async {
    if (!_started) return;
    _started = false;
    _onChanged = null;
    try {
      await _channel.invokeMethod<void>('stop');
    } catch (_) {}
    _channel.setMethodCallHandler(null);
  }

  Future<Object?> _handleCall(MethodCall call) async {
    if (call.method == 'changed') {
      _onChanged?.call(_decode(call.arguments));
    }
    return null;
  }

  LiveNetworkStatus _decode(Object? value) {
    if (value is! Map) return const LiveNetworkStatus.unknown();
    final kind = switch (value['kind']) {
      'wifi' => LiveNetworkType.wifi,
      'cellular' => LiveNetworkType.cellular,
      'ethernet' => LiveNetworkType.ethernet,
      'vpn' => LiveNetworkType.vpn,
      'other' => LiveNetworkType.other,
      'offline' => LiveNetworkType.offline,
      _ => LiveNetworkType.unknown,
    };
    final connected = value['connected'] == true;
    final metered = value['metered'];
    return LiveNetworkStatus(
      type: kind,
      connected: connected,
      metered: metered is bool ? metered : null,
      screenOff: value['screenOff'] is bool ? value['screenOff'] as bool : null,
      monitorsNetwork: value['monitorsNetwork'] == true,
      canIdentifyCellular: kind != LiveNetworkType.unknown,
    );
  }
}
