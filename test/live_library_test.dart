import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/live/live_library.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('M3U preserves metadata and headers and deduplicates stream URLs', () {
    final channels = parseLivePlaylist('''
#EXTM3U
#EXTINF:-1 tvg-id="news" group-title="新闻,本地",新闻台,高清
#EXTVLCOPT:http-referrer=https://example.test/
#EXTVLCOPT:http-user-agent=Test Player
streams/news.m3u8
#EXTINF:-1,其他台
https://example.test/list/other.m3u8
#EXTINF:-1,本地文件
file:///tmp/video.ts
''', base: Uri.parse('https://example.test/list/index.m3u'));
    expect(channels.map((item) => item.room.name), ['新闻台,高清', '其他台']);
    final news = channels.first;
    expect(news.url, 'https://example.test/list/streams/news.m3u8');
    expect(news.group, '新闻,本地');
    expect(news.guideId, 'news');
    expect(news.headers, {
      'Referer': 'https://example.test/',
      'User-Agent': 'Test Player',
    });
    expect(LiveChannel.read([news.toJson()]).single.key, news.key);
    final repeated = parseLivePlaylist('''
#EXTINF:-1,甲
https://example.test/stream
#EXTINF:-1,乙
https://example.test/stream
''');
    expect(repeated, hasLength(1));
  });

  test(
    'XMLTV normalizes time zones and retains current and upcoming programmes',
    () {
      const xml = '''
<tv>
  <programme channel="news" start="20261130100000 +0800" stop="20261130110000 +0800">
    <title>新闻 &amp; 天气</title>
  </programme>
  <programme channel="news" start="20261129000000 +0800" stop="20261129010000 +0800">
    <title>旧节目</title>
  </programme>
  <programme channel="news" start="20261130110000 +0800" stop="20261130120000 +0800">
    <title>下一档</title>
  </programme>
</tv>
''';
      final decoded = decodeLiveImport(gzip.encode(utf8.encode(xml)));
      final programmes = parseLiveGuide(
        decoded,
        now: DateTime.utc(2026, 11, 30, 2, 30),
      );
      expect(programmes.map((item) => item.title), ['新闻 & 天气', '下一档']);
      expect(programmes.first.start.toUtc(), DateTime.utc(2026, 11, 30, 2));
    },
  );

  test('M3U parses EXTGRP, KODIPROP and pipe headers', () {
    final channels = parseLivePlaylist('''
#EXTM3U
#EXTINF:-1,地方台
#EXTGRP:地方
#KODIPROP:inputstream.adaptive.stream_headers=User-Agent%3DKodiPlayer%26Referer%3Dhttps%3A%2F%2Fkodi.test%2F
https://media.example/live.ts|User-Agent=PipePlayer|Origin=https%3A%2F%2Forigin.test
''');
    expect(channels, hasLength(1));
    final channel = channels.single;
    expect(channel.room.name, '地方台');
    expect(channel.group, '地方');
    expect(channel.url, 'https://media.example/live.ts');
    expect(channel.headers['User-Agent'], 'PipePlayer');
    expect(channel.headers['Referer'], 'https://kodi.test/');
    expect(channel.headers['Origin'], 'https://origin.test');
    expect(channel.headers.containsKey('Cookie'), isFalse);
  });

  test('M3U export keeps group, guide id and request headers', () {
    final original = LiveChannel(
      importedLiveSource,
      '导入频道',
      const LiveRoom(id: 'abc', name: '新闻台', logo: 'https://img/logo.png'),
      url: 'https://media.example/news.m3u8',
      group: '新闻',
      guideId: 'news',
      headers: const {
        'User-Agent': 'TestPlayer',
        'Referer': 'https://ref.example/',
      },
    );
    final text = buildLivePlaylist([original]);
    expect(text, contains('tvg-id="news"'));
    expect(text, contains('group-title="新闻"'));
    expect(text, contains('#EXTVLCOPT:http-user-agent=TestPlayer'));
    expect(text, contains('#EXTVLCOPT:http-referrer=https://ref.example/'));
    final roundTrip = parseLivePlaylist(text).single;
    expect(roundTrip.room.name, '新闻台');
    expect(roundTrip.group, '新闻');
    expect(roundTrip.guideId, 'news');
    expect(roundTrip.headers, original.headers);
  });

  test('XMLTV keeps descriptions and merges guide sources', () {
    const xml = '''
<tv>
  <programme channel="news" start="20261130100000 +0800" stop="20261130110000 +0800">
    <title>新闻</title>
    <desc>今日要闻</desc>
  </programme>
</tv>
''';
    final now = DateTime.utc(2026, 11, 30, 2, 30);
    final first = parseLiveGuide(xml, now: now, source: 'a');
    expect(first.single.desc, '今日要闻');
    expect(first.single.source, 'a');
    final merged = mergeLiveProgrammes(
      [
        ...first,
        LiveProgramme('other', '旧来源节目', now, now.add(const Duration(hours: 1)), source: 'b'),
      ],
      'b',
      [
        LiveProgramme('news', '新节目', now, now.add(const Duration(hours: 2)), source: 'b'),
      ],
      now: now,
    );
    expect(merged.map((item) => item.title), ['新闻', '新节目']);
  });
}
