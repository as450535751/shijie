import 'dart:convert';
import 'dart:io';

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
}
