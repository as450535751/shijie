import 'dart:convert';
import 'dart:io';

Stream<({String user, String text})> kuaishouMessages(
  HttpClient client,
  String streamId, {
  required bool Function() active,
  required Future<void> Function(Duration) wait,
  required void Function(bool) onHealthChanged,
}) async* {
  var cursor = '';
  final seen = <String>{};
  var failures = 0;
  bool? healthy;
  while (active()) {
    var delay = 3;
    try {
      final host = failures.isEven
          ? 'livev.m.chenzhongtech.com'
          : 'm.gifshow.com';
      final request = await client.getUrl(
        Uri.https(host, '/wap/live/feed', {
          'liveStreamId': streamId,
          if (cursor.isNotEmpty) 'cursor': cursor,
        }),
      );
      request.headers.set('Referer', 'https://livev.m.chenzhongtech.com/');
      request.headers.set(
        'User-Agent',
        'Mozilla/5.0 (Linux; Android 16; Mobile) AppleWebKit/537.36 Chrome/139.0 Mobile Safari/537.36',
      );
      final response = await request.close().timeout(
        const Duration(seconds: 10),
      );
      final bytes = <int>[];
      await for (final chunk in response.timeout(const Duration(seconds: 10))) {
        if (bytes.length + chunk.length > 1024 * 1024) {
          throw const FormatException();
        }
        bytes.addAll(chunk);
      }
      dynamic data = utf8.decode(bytes);
      for (var i = 0; i < 3 && data is String; i++) {
        data = jsonDecode(data);
      }
      if (data is Map && data['data'] is Map) data = data['data'];
      if (data is! Map || data['result'].toString() != '1') {
        throw const FormatException();
      }
      failures = 0;
      if (healthy != true) {
        healthy = true;
        onHealthChanged(true);
      }
      cursor = data['cursor']?.toString() ?? cursor;
      delay = (int.tryParse('${data['pullCycleSeconds']}') ?? 3).clamp(1, 10);
      for (final item in (data['liveStreamFeeds'] as List? ?? const [])) {
        if (!active()) return;
        if (item is! Map ||
            item['type'].toString().toLowerCase() != 'comment') {
          continue;
        }
        final text = item['content']?.toString() ?? '';
        final user = item['author'] is Map
            ? item['author']['userName']?.toString() ?? ''
            : '';
        if (text.isEmpty ||
            !seen.add(
              item['id']?.toString() ?? '${item['time']}:$user:$text',
            )) {
          continue;
        }
        if (seen.length > 512) seen.remove(seen.first);
        yield (user: user, text: text);
      }
    } catch (_) {
      if (!active()) return;
      if (++failures >= 4) rethrow;
      if (healthy != false) {
        healthy = false;
        onHealthChanged(false);
      }
      delay = 1 << failures;
    }
    if (active()) await wait(Duration(seconds: delay));
  }
}
