import 'dart:async';
import 'dart:convert';
import 'dart:io';

Future<WebSocket> connectPicartoChat(
  HttpClient client,
  String channelName,
) async {
  final channel = channelName.trim();
  if (!RegExp(r'^[A-Za-z0-9_]{1,64}$').hasMatch(channel)) {
    throw const FormatException();
  }
  final token = await _picartoChatToken(client, channel);
  if (token == null) {
    throw StateError('Picarto：频道不存在或未开放公开聊天');
  }
  return WebSocket.connect(
    'wss://chat.picarto.tv/chat/token=$token',
    customClient: client,
    headers: const {
      'Origin': 'https://picarto.tv',
      'Referer': 'https://picarto.tv/',
    },
  ).timeout(const Duration(seconds: 10));
}

void readPicartoChatFrame(
  Object? frame, {
  required void Function(String user, String text) message,
  required void Function() tokenRejected,
}) {
  final raw = switch (frame) {
    String value => value,
    List<int> value => utf8.decode(value, allowMalformed: true),
    _ => null,
  };
  if (raw == null || raw.length > 8192) return;
  final text = raw.trim();
  if (text.isEmpty) return;
  Object? root;
  try {
    root = jsonDecode(text);
  } on FormatException {
    return;
  }
  if (root is! Map) return;
  if (root['success'] == false && root['code']?.toString() == 'JWT_TOKEN') {
    tokenRejected();
    return;
  }
  final type = (root['type'] ?? root['t'])?.toString() ?? '';
  final payload = root['messages'] ?? root['m'];
  if (type == 'stream') return;
  if (root['paginated'] == true || root['p'] == true) return;
  if (type == 'c' || type == 'ct' || type == 'system') {
    if (type == 'system' && root['c']?.toString() == 'b') return;
    if (payload is! List) return;
    for (final line in payload) {
      if (line is! Map) continue;
      final body = line['m'];
      final content = body is String ? body.trim() : '';
      if (content.isEmpty) continue;
      final user = line['n']?.toString().trim() ?? '';
      message(user, content);
    }
  }
}

Future<String?> _picartoChatToken(HttpClient client, String channelName) async {
  final request = await client.postUrl(
    Uri.parse('https://ptvintern.picarto.tv/ptvapi'),
  );
  request.headers.set('Content-Type', 'application/json');
  request.headers.set('Origin', 'https://picarto.tv');
  request.headers.set('Referer', 'https://picarto.tv/');
  request.write(
    jsonEncode({
      'query':
          r'query ($name: String) { generateJwtToken(channel_name: $name) { key } }',
      'variables': {'name': channelName},
    }),
  );
  final response = await request.close().timeout(const Duration(seconds: 10));
  if (response.statusCode != 200) {
    throw HttpException('Picarto token HTTP ${response.statusCode}');
  }
  final bytes = <int>[];
  await for (final chunk in response.timeout(const Duration(seconds: 10))) {
    if (bytes.length + chunk.length > 64 * 1024) throw const FormatException();
    bytes.addAll(chunk);
  }
  final data = jsonDecode(utf8.decode(bytes));
  final generated = data is Map && data['data'] is Map
      ? data['data']['generateJwtToken']
      : null;
  final token = generated is Map ? generated['key'] : null;
  if (token is! String || token.split('.').length != 3) return null;
  return token;
}
