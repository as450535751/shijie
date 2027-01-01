import 'dart:async';
import 'dart:convert';
import 'dart:io';

typedef ChzzkChatOpen = ({
  WebSocket socket,
  String join,
  String Function() ping,
});

Future<ChzzkChatOpen> openChzzkChat(
  HttpClient client,
  String chatChannelId,
) async {
  final channel = chatChannelId.trim();
  if (!RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(channel)) {
    throw const FormatException();
  }
  final token = await _chzzkAccessToken(client, channel);
  if (token == null) {
    throw StateError('CHZZK：频道不存在或未开放公开聊天');
  }
  final servers = await _chzzkServers(client);
  if (servers.isEmpty) {
    throw StateError('CHZZK：没有可用的聊天服务器');
  }
  final socket = await WebSocket.connect(
    'wss://${servers.first}/chat',
    customClient: client,
    headers: const {'Origin': 'https://chzzk.naver.com'},
  ).timeout(const Duration(seconds: 10));
  var tid = 1;
  String packet(int cmd, Object? body) => jsonEncode({
    'ver': '3',
    'cmd': cmd,
    'svcid': 'game',
    'cid': channel,
    'bdy': body,
    'tid': tid++,
  });
  return (
    socket: socket,
    join: packet(100, {
      'uid': null,
      'devType': 2001,
      'accTkn': token,
      'auth': 'READ',
    }),
    ping: () => packet(0, null),
  );
}

Iterable<({String user, String text})> chzzkChatMessages(Object? frame) sync* {
  final raw = switch (frame) {
    String value => value,
    List<int> value => utf8.decode(value, allowMalformed: true),
    _ => null,
  };
  if (raw == null || raw.length > 256 * 1024) return;
  final text = raw.trim();
  if (text.isEmpty) return;
  Object? root;
  try {
    root = jsonDecode(text);
  } on FormatException {
    return;
  }
  if (root is! Map) return;
  final cmd = int.tryParse('${root['cmd'] ?? ''}') ?? 0;
  if (cmd != 93101 && cmd != 93102) return;
  final body = root['bdy'];
  final rows = body is List ? body : <Object?>[body];
  for (final row in rows) {
    final message = _chzzkLine(row);
    if (message != null) yield message;
  }
}

({String user, String text})? _chzzkLine(Object? raw) {
  if (raw is! Map) return null;
  final type =
      int.tryParse('${raw['msgTypeCode'] ?? raw['messageTypeCode'] ?? ''}') ??
      1;
  if (type != 1 && type != 10 && type != 11) return null;
  final status = '${raw['msgStatusType'] ?? raw['messageStatusType'] ?? ''}';
  if (status.isNotEmpty && status != 'NORMAL') return null;
  final content = '${raw['msg'] ?? raw['content'] ?? ''}'.trim();
  if (content.isEmpty) return null;
  final profile = _chzzkProfile(raw['profile']);
  final user = profile == null ? '' : '${profile['nickname'] ?? ''}'.trim();
  return (user: user, text: content);
}

Map? _chzzkProfile(Object? value) {
  if (value is Map) return value;
  if (value is String && value.trim().startsWith('{')) {
    try {
      final decoded = jsonDecode(value);
      return decoded is Map ? decoded : null;
    } on FormatException {
      return null;
    }
  }
  return null;
}

Future<String?> _chzzkAccessToken(
  HttpClient client,
  String chatChannelId,
) async {
  final request = await client.getUrl(
    Uri.parse(
      'https://comm-api.game.naver.com/nng_main/v1/chats/access-token?channelId=$chatChannelId&chatType=STREAMING',
    ),
  );
  request.headers.set('User-Agent', _chzzkUserAgent);
  request.headers.set('Origin', 'https://chzzk.naver.com');
  request.headers.set('Referer', 'https://chzzk.naver.com/');
  final response = await request.close().timeout(const Duration(seconds: 10));
  if (response.statusCode != 200) {
    throw HttpException('CHZZK token HTTP ${response.statusCode}');
  }
  final bytes = <int>[];
  await for (final chunk in response.timeout(const Duration(seconds: 10))) {
    if (bytes.length + chunk.length > 64 * 1024) throw const FormatException();
    bytes.addAll(chunk);
  }
  final data = jsonDecode(utf8.decode(bytes));
  final content = data is Map ? data['content'] : null;
  final token = content is Map ? content['accessToken'] : null;
  if (token is! String || token.isEmpty) return null;
  return token;
}

Future<List<String>> _chzzkServers(HttpClient client) async {
  final request = await client.getUrl(
    Uri.parse(
      'https://routing.chat.naver.com/routing/getRouting?serviceId=game',
    ),
  );
  request.headers.set('Origin', 'https://chzzk.naver.com');
  final response = await request.close().timeout(const Duration(seconds: 10));
  if (response.statusCode != 200) {
    throw HttpException('CHZZK routing HTTP ${response.statusCode}');
  }
  final bytes = <int>[];
  await for (final chunk in response.timeout(const Duration(seconds: 10))) {
    if (bytes.length + chunk.length > 64 * 1024) throw const FormatException();
    bytes.addAll(chunk);
  }
  final data = jsonDecode(utf8.decode(bytes));
  final result = data is Map ? data['result'] : null;
  final list = result is Map ? result['sessionServerList'] : null;
  if (list is! List) return const [];
  final servers = <String>[];
  for (final entry in list) {
    final host = entry?.toString().trim().toLowerCase() ?? '';
    if (host.isEmpty || servers.length >= 16) continue;
    if (!host.endsWith('.chat.naver.com')) continue;
    if (!RegExp(r'^[a-z0-9-]+$').hasMatch(host.split('.').first)) continue;
    if (servers.contains(host)) continue;
    servers.add(host);
  }
  return servers;
}

const _chzzkUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36';
