import 'dart:async';

import 'package:flutter/foundation.dart';

import '../insights/live_insights.dart';

class LiveNetworkBinding {
  LiveNetworkBinding({LiveNetworkInfo? info})
    : _info = info ?? LiveNetworkInfo();

  static final shared = LiveNetworkBinding();
  final LiveNetworkInfo _info;
  final _listeners = <ValueChanged<LiveNetworkStatus>>{};
  Future<void> _pending = Future.value();
  int _revision = 0;
  int _reading = 0;

  Future<void> listen(ValueChanged<LiveNetworkStatus> changed) {
    if (!_listeners.add(changed)) return _pending;
    if (_listeners.length > 1) return refresh();
    final revision = ++_revision;
    return _pending = _pending.then((_) async {
      if (_revision != revision) return;
      await _info.start((value) {
        if (_revision == revision) _notify(value);
      });
    });
  }

  void _notify(LiveNetworkStatus status) {
    _reading++;
    for (final listener in _listeners.toList()) {
      if (_listeners.contains(listener)) listener(status);
    }
  }

  Future<void> refresh() async {
    final revision = _revision;
    final reading = ++_reading;
    final status = await _info.current();
    if (_revision == revision && _reading == reading) _notify(status);
  }

  Future<void> remove(ValueChanged<LiveNetworkStatus> changed) {
    if (!_listeners.remove(changed) || _listeners.isNotEmpty) return _pending;
    ++_revision;
    return _pending = _pending.then((_) => _info.stop());
  }
}
