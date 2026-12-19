import 'dart:convert';

import 'package:duanju_app/live_sync_data.dart';
import 'package:duanju_app/webdav_sync_data.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

Map<String, dynamic> _channel(String source, String id, String name) => {
  'source': source,
  'sourceName': '测试',
  'id': id,
  'name': name,
};

void main() {
  test('full backup keeps live library and old backups do not erase it', () async {
    final source = await openStore();
    final favorite = _channel('bililive', '100', '收藏的直播间');
    final imported = _channel('local:iptv', '200', '导入频道');
    await source.updateLiveLibrary(
      (data) => {
        ...data,
        'favorites': [favorite],
        'imports': [imported],
        'guide': [
          {
            'channel': 'news',
            'title': '新闻',
            'start': 1000,
            'stop': 2000,
          },
        ],
        'subscriptions': [
          {
            'id': 'sub-1',
            'name': '我的源',
            'url': 'https://example.test/list.m3u',
            'updatedAt': 1,
            'count': 1,
          },
        ],
      },
    );
    final content = await source.exportBackup(modules: const ['hongguo']);
    final target = await openStore();
    await target.importBackup(content, merge: true);
    expect(target.liveLibrary['favorites'], [favorite]);
    expect(target.liveLibrary['imports'], [imported]);
    expect(target.liveLibrary['guide'], hasLength(1));
    expect(target.liveLibrary['subscriptions'], hasLength(1));

    final preserved = await openStore();
    final existing = _channel('huyalive', '9', '本机保留');
    await preserved.updateLiveLibrary(
      (data) => {
        ...data,
        'favorites': [existing],
      },
    );
    final backup = jsonDecode(content) as Map<String, dynamic>;
    for (final library in (backup['libraries'] as Map).values) {
      (library as Map).remove('liveLibrary');
    }
    await preserved.importBackup(jsonEncode(backup), merge: true);
    expect(preserved.liveLibrary['favorites'], [existing]);
  });

  test('WebDAV sync snapshots merge live favorites, history and imports', () {
    final local = SyncSnapshot(
      history: const [],
      favorites: const [],
      followStates: const {},
      hasLive: true,
      liveLibrary: {
        'favorites': [_channel('bililive', '1', 'A')],
        'history': [_channel('bililive', '2', 'B')],
        'imports': [_channel('local:iptv', '3', 'C')],
      },
    );
    final decoded = SyncSnapshot.decode(local.encode());
    expect(decoded.hasLive, isTrue);
    expect(
      canonicalLiveChannels(decoded.liveLibrary['favorites']).single['name'],
      'A',
    );
    final remote = SyncSnapshot(
      history: const [],
      favorites: const [],
      followStates: const {},
      hasLive: true,
      liveLibrary: {
        'favorites': [_channel('bililive', '4', 'D')],
        'history': [_channel('bililive', '2', 'B')],
        'imports': [_channel('local:iptv', '5', 'E')],
      },
    );
    final merged = mergeSyncSnapshots(
      local,
      remote,
      now: DateTime.utc(2026, 12, 19),
    ).merged;
    expect(
      canonicalLiveChannels(merged.liveLibrary['favorites'])
          .map((item) => item['id'])
          .toSet(),
      {'1', '4'},
    );
    expect(
      canonicalLiveChannels(merged.liveLibrary['history'])
          .map((item) => item['id'])
          .toSet(),
      {'2'},
    );
    expect(
      canonicalLiveChannels(merged.liveLibrary['imports'])
          .map((item) => item['id'])
          .toSet(),
      {'3', '5'},
    );
    final mergedOld = mergeSyncSnapshots(
      local,
      SyncSnapshot.empty(),
      now: DateTime.utc(2026, 12, 19),
    );
    expect(mergedOld.merged.hasLive, isTrue);
    expect(mergedOld.localChanged, isFalse);
    expect(mergedOld.remoteChanged, isTrue);
  });
}
