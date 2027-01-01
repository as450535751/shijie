import 'dart:async';
import 'dart:io';

import '../../app_language.dart';
import '../../core_bridge.dart';

final _sensitive = RegExp(
  r'://|[\\\r\n]|(?:^|\s)/\S+|(?:\d{1,3}\.){3}\d{1,3}|'
  r'authorization|cookie|bearer\s|(?:token|password|signature|api[_-]?key)["\x27]?\s*[:=]',
  caseSensitive: false,
);

String safeLiveMessage(String message, String fallback, {int limit = 300}) {
  final text = message.trim();
  if (text.isEmpty || _sensitive.hasMatch(text)) return fallback;
  return String.fromCharCodes(text.runes.take(limit));
}

String liveErrorMessage(Object error, String fallback) {
  final message = switch (error) {
    AppFailure(:final message) => message,
    TimeoutException() => tr('请求超时'),
    SocketException() => tr('直播请求连接失败'),
    UnsupportedError(:final message) => message ?? fallback,
    _ => fallback,
  };
  return safeLiveMessage(message, fallback);
}
