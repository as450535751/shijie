import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:xml/xml.dart';

import '../../models.dart';

const importedLiveSource = 'local:iptv';
const liveImportLimit = 16 * 1024 * 1024;

class LiveChannel {
  const LiveChannel(
    this.source,
    this.sourceName,
    this.room, {
    this.url = '',
    this.group = '',
    this.guideId = '',
    this.headers = const {},
    this.subscription = '',
  });

  final String source;
  final String sourceName;
  final LiveRoom room;
  final String url;
  final String group;
  final String guideId;
  final Map<String, String> headers;
  final String subscription;
  String get key => '$source:${room.id}';

  LiveChannel withSubscription(String value) => LiveChannel(
    source,
    sourceName,
    room,
    url: url,
    group: group,
    guideId: guideId,
    headers: headers,
    subscription: value,
  );

  LiveChannel edited({
    String? name,
    String? group,
    String? url,
    String? guideId,
  }) => LiveChannel(
    source,
    sourceName,
    LiveRoom(
      id: room.id,
      name: name ?? room.name,
      logo: room.logo,
      cover: room.cover,
      nick: room.nick,
      avatar: room.avatar,
      watching: room.watching,
      popularity: room.popularity,
      area: room.area,
      liveStatus: room.liveStatus,
      shareUrl: room.shareUrl,
    ),
    url: url ?? this.url,
    group: group ?? this.group,
    guideId: guideId ?? this.guideId,
    headers: headers,
    subscription: subscription,
  );

  static List<LiveChannel> read(Object? items) => [
    if (items is List)
      for (final item in items.whereType<Map<String, dynamic>>())
        LiveChannel(
          item['source'] as String,
          item['sourceName'] as String,
          LiveRoom.fromJson(item),
          url: item['url'] as String? ?? '',
          group: item['group'] as String? ?? '',
          guideId: item['guideId'] as String? ?? '',
          headers:
              (item['headers'] as Map?)?.cast<String, String>() ?? const {},
          subscription: item['subscription'] as String? ?? '',
        ),
  ];

  Map<String, Object?> toJson() => {
    'source': source,
    'sourceName': sourceName,
    ...room.toJson(),
    'url': url,
    'group': group,
    'guideId': guideId,
    'headers': headers,
    if (subscription.isNotEmpty) 'subscription': subscription,
  };
}

Uri? liveHttpUri(String value, [Uri? base]) {
  final uri = base?.resolve(value) ?? Uri.tryParse(value);
  return uri != null &&
          (uri.scheme == 'https' || uri.scheme == 'http') &&
          uri.host.isNotEmpty
      ? uri
      : null;
}

List<LiveChannel> parseLivePlaylist(String text, {Uri? base}) {
  final channels = <String, LiveChannel>{};
  final attribute = RegExp(r'([\w-]+)="([^"]*)"');
  final descriptor = RegExp(r'^(?:[^",]|"[^"]*")*,(.*)$');
  Map<String, String>? metadata;
  var headers = <String, String>{};
  var title = '';
  var groupOverride = '';
  Map<String, String> kodiHeaders() => {
    for (final entry in headers.entries)
      if (entry.key.toLowerCase() != 'cookie') entry.key: entry.value,
  };
  void addHeader(String name, String value) {
    final clean = value.trim();
    if (clean.isEmpty) return;
    final normalized = switch (name.trim().toLowerCase()) {
      'user-agent' || 'http-user-agent' => 'User-Agent',
      'referer' || 'referrer' || 'http-referrer' || 'http-referer' => 'Referer',
      'origin' || 'http-origin' => 'Origin',
      _ => '',
    };
    if (normalized.isEmpty) return;
    headers.removeWhere((key, _) => key.toLowerCase() == normalized.toLowerCase());
    headers[normalized] = clean;
  }

  void addHeaderPairs(String value) {
    final parts = <String>[];
    for (final part in value.split(RegExp(r'[&|]'))) {
      if (part.contains('=')) {
        parts.add(part);
        continue;
      }
      var decoded = part;
      try {
        decoded = Uri.decodeComponent(part);
      } catch (_) {}
      if (decoded.contains('=')) {
        parts.addAll(decoded.split(RegExp(r'[&|]')));
      }
    }
    for (final part in parts) {
      final equals = part.indexOf('=');
      if (equals <= 0) continue;
      final name = Uri.decodeComponent(part.substring(0, equals).trim());
      final raw = part.substring(equals + 1).trim();
      String decoded = raw;
      try {
        decoded = Uri.decodeComponent(raw);
      } catch (_) {}
      addHeader(name, decoded);
    }
  }

  String cleanUrl(String value) {
    final pipe = value.indexOf('|');
    if (pipe < 0) return value.trim();
    addHeaderPairs(value.substring(pipe + 1));
    return value.substring(0, pipe).trim();
  }

  for (final raw in const LineSplitter().convert(text)) {
    final line = raw.trim();
    if (line.startsWith('#EXTINF:')) {
      metadata = {
        for (final match in attribute.allMatches(line))
          match[1]!.toLowerCase(): match[2]!.trim(),
      };
      title = descriptor.firstMatch(line)?[1]?.trim() ?? '';
      headers = {};
      groupOverride = '';
    } else if (metadata != null && line.startsWith('#EXTVLCOPT:')) {
      final option = line.substring('#EXTVLCOPT:'.length);
      final equals = option.indexOf('=');
      if (equals < 0) continue;
      addHeader(option.substring(0, equals), option.substring(equals + 1));
    } else if (metadata != null && line.startsWith('#EXTGRP:')) {
      groupOverride = line.substring('#EXTGRP:'.length).trim();
    } else if (metadata != null && line.startsWith('#KODIPROP:')) {
      final option = line.substring('#KODIPROP:'.length);
      final equals = option.indexOf('=');
      if (equals <= 0) continue;
      final key = option.substring(0, equals).trim().toLowerCase();
      final value = option.substring(equals + 1).trim();
      if (key == 'inputstream.adaptive.stream_headers') addHeaderPairs(value);
      if (key == 'inputstream.adaptive.manifest_headers') addHeaderPairs(value);
    } else if (metadata != null && line.isNotEmpty && !line.startsWith('#')) {
      final info = metadata;
      metadata = null;
      Uri? uri;
      try {
        uri = liveHttpUri(cleanUrl(line), base);
      } on FormatException {
        continue;
      }
      if (uri == null) continue;
      final url = uri.toString();
      final id = sha256.convert(utf8.encode(url)).toString();
      final name = title.isNotEmpty ? title : info['tvg-name'] ?? uri.host;
      channels[id] = LiveChannel(
        importedLiveSource,
        '导入频道',
        LiveRoom(id: id, name: name, logo: info['tvg-logo'] ?? ''),
        url: url,
        group: info['group-title']?.isNotEmpty == true
            ? info['group-title']!
            : groupOverride,
        guideId: info['tvg-id'] ?? '',
        headers: kodiHeaders(),
      );
    }
  }
  return channels.values.toList();
}

class LiveProgramme {
  const LiveProgramme(
    this.channel,
    this.title,
    this.start,
    this.stop, {
    this.desc = '',
    this.source = '',
  });
  final String channel;
  final String title;
  final DateTime start;
  final DateTime stop;
  final String desc;
  final String source;

  Map<String, Object?> toJson() => {
    'channel': channel,
    'title': title,
    'start': start.millisecondsSinceEpoch,
    'stop': stop.millisecondsSinceEpoch,
    if (desc.isNotEmpty) 'desc': desc,
    if (source.isNotEmpty) 'source': source,
  };

  static List<LiveProgramme> read(Object? items) => [
    if (items is List)
      for (final item in items.whereType<Map<String, dynamic>>())
        LiveProgramme(
          item['channel'] as String,
          item['title'] as String,
          DateTime.fromMillisecondsSinceEpoch(item['start'] as int),
          DateTime.fromMillisecondsSinceEpoch(item['stop'] as int),
          desc: item['desc'] as String? ?? '',
          source: item['source'] as String? ?? '',
        ),
  ];
}

DateTime? _xmltvTime(String? input) {
  if (input == null) return null;
  final match = RegExp(
    r'^(\d{4})(\d\d)(\d\d)(\d\d)(\d\d)(\d\d)(?:\s+([+-])(\d\d)(\d\d))?$',
  ).firstMatch(input.trim());
  if (match == null) return null;
  int part(int index) => int.parse(match[index]!);
  final utc = DateTime.utc(
    part(1),
    part(2),
    part(3),
    part(4),
    part(5),
    part(6),
  );
  return (match[7] == null
          ? utc
          : utc.subtract(
              Duration(
                minutes: (part(8) * 60 + part(9)) * (match[7] == '-' ? -1 : 1),
              ),
            ))
      .toLocal();
}

List<LiveProgramme> parseLiveGuide(
  String text, {
  required DateTime now,
  String source = '',
  int days = 7,
}) {
  final root = XmlDocument.parse(text).rootElement;
  if (root.localName != 'tv') throw const FormatException('请选择 XMLTV 节目单');
  final until = now.add(Duration(days: days));
  final programmes = <LiveProgramme>[];
  for (final node in root.findElements('programme')) {
    final channel = node.getAttribute('channel')?.trim() ?? '';
    final title = node.getElement('title')?.innerText.trim() ?? '';
    final desc = node.getElement('desc')?.innerText.trim() ?? '';
    final start = _xmltvTime(node.getAttribute('start'));
    final stop = _xmltvTime(node.getAttribute('stop'));
    if (channel.isEmpty ||
        title.isEmpty ||
        start == null ||
        stop == null ||
        !stop.isAfter(start) ||
        !stop.isAfter(now) ||
        !start.isBefore(until)) {
      continue;
    }
    programmes.add(
      LiveProgramme(
        channel,
        title,
        start,
        stop,
        desc: desc,
        source: source,
      ),
    );
  }
  return programmes..sort((a, b) => a.start.compareTo(b.start));
}

List<LiveProgramme> mergeLiveProgrammes(
  Iterable<LiveProgramme> existing,
  String source,
  Iterable<LiveProgramme> incoming, {
  DateTime? now,
}) {
  final after = (now ?? DateTime.now()).millisecondsSinceEpoch;
  final byKey = <String, LiveProgramme>{};
  for (final item in existing) {
    if (source.isNotEmpty && item.source == source) continue;
    if (item.stop.millisecondsSinceEpoch <= after) continue;
    byKey['${item.source}|${item.channel}|${item.start.millisecondsSinceEpoch}|${item.title}'] = item;
  }
  for (final item in incoming) {
    if (item.stop.millisecondsSinceEpoch <= after) continue;
    byKey['${item.source}|${item.channel}|${item.start.millisecondsSinceEpoch}|${item.title}'] = item;
  }
  return byKey.values.toList()..sort((a, b) => a.start.compareTo(b.start));
}

String buildLivePlaylist(Iterable<LiveChannel> channels) {
  final out = StringBuffer('#EXTM3U\n');
  for (final channel in channels) {
    final room = channel.room;
    final attrs = <String>[
      if (channel.guideId.isNotEmpty) 'tvg-id="${channel.guideId.replaceAll('"', "'")}"',
      if (room.logo.isNotEmpty) 'tvg-logo="${room.logo.replaceAll('"', "'")}"',
      if (channel.group.isNotEmpty)
        'group-title="${channel.group.replaceAll('"', "'")}"',
    ];
    out.writeln('#EXTINF:-1${attrs.isNotEmpty ? ' ${attrs.join(' ')}' : ''},${room.name}');
    for (final entry in channel.headers.entries) {
      final name = entry.key.toLowerCase();
      if (name == 'user-agent') {
        out.writeln('#EXTVLCOPT:http-user-agent=${entry.value}');
      } else if (name == 'referer') {
        out.writeln('#EXTVLCOPT:http-referrer=${entry.value}');
      } else if (name == 'origin') {
        out.writeln('#EXTVLCOPT:http-origin=${entry.value}');
      }
    }
    out.writeln(channel.url);
  }
  return out.toString();
}

Map<String, dynamic> liveSubscriptionRecord({
  required String id,
  required String name,
  String url = '',
  required int updatedAt,
  int count = 0,
  bool autoRefresh = true,
  int intervalHours = 12,
}) => {
  'id': id,
  'name': name,
  if (url.isNotEmpty) 'url': url,
  'updatedAt': updatedAt,
  'count': count,
  'autoRefresh': autoRefresh,
  'intervalHours': intervalHours,
};

List<Map<String, dynamic>> readLiveSubscriptions(Object? raw) => [
  for (final item in raw is List ? raw : const [])
    if (item is Map && item['id'] is String)
      Map<String, dynamic>.from(item),
];

List<Map<String, dynamic>> readLiveGuideSources(Object? raw) => [
  for (final item in raw is List ? raw : const [])
    if (item is Map && item['id'] is String)
      Map<String, dynamic>.from(item),
];

Future<List<int>> readLiveImport(Stream<List<int>> stream) async {
  final bytes = <int>[];
  await for (final chunk in stream) {
    if (bytes.length + chunk.length > liveImportLimit) {
      throw const FormatException('文件超过 16 MB');
    }
    bytes.addAll(chunk);
  }
  return bytes;
}

Future<({String text, Uri base})> fetchLiveImportUri(Uri uri) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
  try {
    var base = uri;
    final request = await client
        .getUrl(uri)
        .timeout(const Duration(seconds: 15));
    final response = await request.close().timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) {
      throw HttpException('HTTP ${response.statusCode}');
    }
    for (final redirect in response.redirects) {
      base = base.resolveUri(redirect.location);
    }
    final bytes = await readLiveImport(
      response,
    ).timeout(const Duration(seconds: 30));
    return (text: decodeLiveImport(bytes), base: base);
  } finally {
    client.close(force: true);
  }
}

String decodeLiveImport(List<int> bytes) {
  if (bytes.length >= 2 && bytes[0] == 0x1f && bytes[1] == 0x8b) {
    final output = _LimitedImportSink();
    gzip.decoder
        .startChunkedConversion(output)
        .addSlice(bytes, 0, bytes.length, true);
    bytes = output.bytes;
  }
  return utf8.decode(bytes).replaceFirst('\uFEFF', '');
}

class _LimitedImportSink implements Sink<List<int>> {
  final bytes = <int>[];

  @override
  void add(List<int> data) {
    if (bytes.length + data.length > liveImportLimit) {
      throw const FormatException('节目单解压后超过 16 MB');
    }
    bytes.addAll(data);
  }

  @override
  void close() {}
}
