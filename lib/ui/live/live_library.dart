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
  });

  final String source;
  final String sourceName;
  final LiveRoom room;
  final String url;
  final String group;
  final String guideId;
  final Map<String, String> headers;
  String get key => '$source:${room.id}';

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
        ),
  ];

  Map<String, Object?> toJson() => {
    'source': source,
    'sourceName': sourceName,
    'id': room.id,
    'name': room.name,
    'logo': room.logo,
    'url': url,
    'group': group,
    'guideId': guideId,
    'headers': headers,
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
  for (final raw in const LineSplitter().convert(text)) {
    final line = raw.trim();
    if (line.startsWith('#EXTINF:')) {
      metadata = {
        for (final match in attribute.allMatches(line))
          match[1]!.toLowerCase(): match[2]!.trim(),
      };
      title = descriptor.firstMatch(line)?[1]?.trim() ?? '';
      headers = {};
    } else if (metadata != null && line.startsWith('#EXTVLCOPT:')) {
      final option = line.substring('#EXTVLCOPT:'.length);
      final equals = option.indexOf('=');
      if (equals < 0) continue;
      final name = switch (option.substring(0, equals).toLowerCase()) {
        'http-user-agent' => 'User-Agent',
        'http-referrer' || 'http-referer' => 'Referer',
        _ => null,
      };
      if (name != null) headers[name] = option.substring(equals + 1).trim();
    } else if (metadata != null && line.isNotEmpty && !line.startsWith('#')) {
      final info = metadata;
      metadata = null;
      Uri? uri;
      try {
        uri = liveHttpUri(line, base);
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
        group: info['group-title'] ?? '',
        guideId: info['tvg-id'] ?? '',
        headers: headers,
      );
    }
  }
  return channels.values.toList();
}

class LiveProgramme {
  const LiveProgramme(this.channel, this.title, this.start, this.stop);
  final String channel;
  final String title;
  final DateTime start;
  final DateTime stop;

  Map<String, Object?> toJson() => {
    'channel': channel,
    'title': title,
    'start': start.millisecondsSinceEpoch,
    'stop': stop.millisecondsSinceEpoch,
  };

  static List<LiveProgramme> read(Object? items) => [
    if (items is List)
      for (final item in items.whereType<Map<String, dynamic>>())
        LiveProgramme(
          item['channel'] as String,
          item['title'] as String,
          DateTime.fromMillisecondsSinceEpoch(item['start'] as int),
          DateTime.fromMillisecondsSinceEpoch(item['stop'] as int),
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

List<LiveProgramme> parseLiveGuide(String text, {required DateTime now}) {
  final root = XmlDocument.parse(text).rootElement;
  if (root.localName != 'tv') throw const FormatException('请选择 XMLTV 节目单');
  final until = now.add(const Duration(days: 7));
  final programmes = <LiveProgramme>[];
  for (final node in root.findElements('programme')) {
    final channel = node.getAttribute('channel')?.trim() ?? '';
    final title = node.getElement('title')?.innerText.trim() ?? '';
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
    programmes.add(LiveProgramme(channel, title, start, stop));
  }
  return programmes..sort((a, b) => a.start.compareTo(b.start));
}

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
