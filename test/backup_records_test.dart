import 'dart:convert';

import 'package:duanju_app/backup_records.dart';
import 'package:duanju_app/follow_state.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';

const _a = Drama(id: 'a:1', source: 'a', title: 'Demo', episodes: 8);
const _b = Drama(id: 'b:1', source: 'b', title: 'Demo', episodes: 3);
const _c = Drama(id: 'c:1', source: 'c', title: 'Demo');
final _first = 'a' * 32;
final _second = 'b' * 32;

WatchEntry _watch(
  Drama drama,
  int time, {
  int episode = 1,
  double position = 5,
  double duration = 60,
  bool? singleEpisode,
}) => WatchEntry(
  drama: drama,
  episode: episode,
  position: position,
  duration: duration,
  updatedAt: DateTime.fromMillisecondsSinceEpoch(time, isUtc: true),
  singleEpisode: singleEpisode,
);

Drama _drama(int index) => Drama(id: 'd:$index', source: 'd', title: 'Demo');

SeriesSeasonNotice _notice(String id, {bool read = false, int season = 2}) =>
    SeriesSeasonNotice(
      id: id,
      title: 'Demo',
      season: season,
      unit: '季',
      read: read,
    );

BackupRecords _roundTrip(BackupRecords data) =>
    BackupRecords.fromJson(jsonDecode(jsonEncode(data)) as Map);

bool _rejects<T>(void Function() action) {
  try {
    action();
  } catch (error) {
    return error is T;
  }
  return false;
}

void main() {
  group('观看进度', () {
    test('旧备份不能覆盖本机新进度，较新的备份也能更新本机', () {
      final older = BackupRecords(
        history: [
          _watch(_a, 1, episode: 3, position: 50, singleEpisode: false),
        ],
      );
      final newer = BackupRecords(
        history: [_watch(_a, 2, episode: 10, position: 8, duration: 80)],
      );
      for (final (local, backup) in [(newer, older), (older, newer)]) {
        final entry = mergeBackupRecords(local, backup).history.single;
        expect(entry.episode == 10 && entry.position == 8, isTrue);
        expect(entry.duration == 80 && entry.singleEpisode == false, isTrue);
        expect(entry.updatedAt == newer.history.single.updatedAt, isTrue);
      }
    });

    test('允许回看前一集和同一集从头播放', () {
      final local = BackupRecords(
        history: [_watch(_a, 1, episode: 10), _watch(_b, 1, position: 40)],
      );
      final backup = BackupRecords(
        history: [_watch(_a, 2, episode: 3), _watch(_b, 3, position: 0)],
      );
      final rows = mergeBackupRecords(local, backup).history;
      expect(rows.first.drama.id == _b.id && rows.first.position == 0, isTrue);
      expect(rows.last.drama.id == _a.id && rows.last.episode == 3, isTrue);
    });

    test('同一时间先比较集号再比较播放位置，输入交换结果一致', () {
      final left = BackupRecords(
        history: [_watch(_b, 1, position: 8), _watch(_a, 1, episode: 2)],
      );
      final right = BackupRecords(
        history: [_watch(_a, 1, position: 20), _watch(_b, 1, position: 15)],
      );
      final merged = mergeBackupRecords(left, right);
      expect(merged.history.first.episode == 2, isTrue);
      expect(merged.history.last.position == 15, isTrue);
      expect(
        jsonEncode(merged) == jsonEncode(mergeBackupRecords(right, left)),
        isTrue,
      );
    });

    test('同一端重复记录也取最新，跨站同名保留，等时按完整 ID 排序', () {
      final input = BackupRecords(
        history: [
          _watch(_b, 3),
          _watch(_a, 3, episode: 2),
          _watch(_a, 1, episode: 8),
          _watch(_c, 2),
        ],
      );
      final rows = mergeBackupRecords(input, const BackupRecords()).history;
      expect(rows.length, 3);
      expect(rows.first.episode == 2 && rows.first.drama.id == _a.id, isTrue);
      expect(rows[1].drama.id == _b.id && rows.last.drama.id == _c.id, isTrue);
    });

    test('进度完全相同保留本机时长，重复导入稳定', () {
      final local = BackupRecords(history: [_watch(_a, 1, duration: 90)]);
      final backup = BackupRecords(history: [_watch(_a, 1, duration: 0)]);
      final result = mergeBackupRecords(local, backup);
      expect(result.history.single.duration == 90, isTrue);
      expect(
        jsonEncode(mergeBackupRecords(result, backup)) == jsonEncode(result),
        isTrue,
      );
    });

    test('已有 300 条再导入一条更早的记录，保留原有 300 条', () {
      final full = BackupRecords(
        history: [for (var i = 0; i < 300; i++) _watch(_drama(i), 301 - i)],
      );
      final older = BackupRecords(history: [_watch(_a, 1)]);
      final merged = _roundTrip(mergeBackupRecords(full, older));
      expect(merged.history.length, 300);
      expect(jsonEncode(merged) == jsonEncode(full), isTrue);
    });

    test('先去重再裁到最新 300 条，重复合并不挤掉有效记录', () {
      final local = BackupRecords(
        history: [for (var i = 0; i < 300; i++) _watch(_drama(i), i + 1)],
      );
      final backup = BackupRecords(
        history: [_watch(_drama(0), 302), _watch(_a, 301)],
      );
      final result = mergeBackupRecords(local, backup);
      expect(result.history.length, 300);
      expect(result.history.first.drama.id == _drama(0).id, isTrue);
      expect(result.history[1].drama.id == _a.id, isTrue);
      expect(result.history.last.drama.id == _drama(2).id, isTrue);
      final repeated = mergeBackupRecords(_roundTrip(result), backup);
      expect(jsonEncode(repeated) == jsonEncode(result), isTrue);
    });

    test('主动恢复只看记录，不套用云端删除和清空标记', () {
      final data = BackupRecords.fromJson({
        'history': [_watch(_a, 0).toJson()],
        'favorites': [_a.toJson()],
        'syncMeta': {
          'historyClearedAt': 10,
          'historyDeletedAt': {_a.id: 20},
          'favoriteDeletedAt': {_a.id: 30},
        },
      });
      final result = mergeBackupRecords(const BackupRecords(), data);
      expect(result.history.length, 1);
      expect(result.favorites.length, 1);
      expect(result.toJson().containsKey('syncMeta'), isFalse);
    });
  });

  group('追剧与分组', () {
    test('两端独有追剧都保留，缺省状态初始化，孤立状态不能串到另一端', () {
      final local = BackupRecords(
        favorites: const [_a, _a],
        followStates: {
          _a.id: const FollowState(knownEpisodes: 8, readEpisodes: 2),
          _b.id: const FollowState(knownEpisodes: 9),
          _c.id: const FollowState(),
        },
      );
      final backup = const BackupRecords(favorites: [_b]);
      final merged = mergeBackupRecords(local, backup);
      expect(merged.favorites.length, 2);
      expect(merged.followStates.length, 2);
      expect(merged.followStates[_a.id]?.readEpisodes == 2, isTrue);
      expect(merged.followStates[_b.id]?.readEpisodes == _b.episodes, isTrue);
      expect(merged.followStates.containsKey(_c.id), isFalse);
    });

    test('旧格式同一端重复追剧合并非空资料，保留较完整的集数', () {
      const extra = Drama(
        id: 'a:1',
        source: 'a',
        title: '',
        description: 'Demo',
      );
      const backup = BackupRecords(favorites: [_a, extra]);
      final result = mergeBackupRecords(const BackupRecords(), backup);
      final drama = result.favorites.single;
      expect(drama.episodes == _a.episodes && drama.title == _a.title, isTrue);
      expect(drama.description == extra.description, isTrue);
    });

    test('新追剧资料补全旧字段，已知集数与已读集数分开合并', () {
      const updated = Drama(id: 'a:1', source: 'a', title: 'New');
      final local = BackupRecords(
        favorites: const [_a],
        followStates: {
          _a.id: const FollowState(knownEpisodes: 8, readEpisodes: 7),
        },
      );
      final backup = BackupRecords(
        favorites: const [updated],
        followStates: {
          _a.id: const FollowState(knownEpisodes: 12, readEpisodes: 5),
        },
      );
      final result = mergeBackupRecords(
        local,
        backup,
        localFavoriteUpdatedAt: {_a.id: 1},
        backupFavoriteUpdatedAt: {_a.id: 2},
      );
      final drama = result.favorites.single;
      expect(
        drama.title == updated.title && drama.episodes == _a.episodes,
        isTrue,
      );
      final state = result.followStates[_a.id]!;
      expect(state.knownEpisodes == 12 && state.readEpisodes == 7, isTrue);
    });

    BackupRecords grouped(String group, int time) => BackupRecords(
      favorites: const [_a],
      followStates: {_a.id: FollowState(groupId: group, groupChangedAt: time)},
    );

    test('较新的分组与主动移出都生效，分组时间相同按 ID 决定', () {
      final old = grouped(_first, 1);
      final moved = grouped(_second, 2);
      final removed = grouped('', 3);
      for (final (left, right) in [(old, moved), (moved, old)]) {
        final state = mergeBackupRecords(left, right).followStates[_a.id]!;
        expect(state.groupId == _second && state.groupChangedAt == 2, isTrue);
      }
      final result = _roundTrip(mergeBackupRecords(moved, removed));
      final cleared = result.followStates[_a.id]!;
      expect(cleared.groupId.isEmpty && cleared.groupChangedAt == 3, isTrue);
      final tie = mergeBackupRecords(moved, grouped(_first, 2));
      expect(tie.followStates[_a.id]?.groupId == _first, isTrue);
    });

    test('重新追剧后忽略更早的分组，同一时刻加入的分组有效', () {
      final local = grouped(_first, 3);
      const backup = BackupRecords(favorites: [_a]);
      FollowState restore(int time) => mergeBackupRecords(
        local,
        backup,
        backupFavoriteUpdatedAt: {_a.id: time},
      ).followStates[_a.id]!;
      expect(restore(4).groupChangedAt == 0, isTrue);
      expect(restore(3).groupId == _first, isTrue);
    });

    test('合并季提醒，排除已追剧，标记已看，保留任一端的已读状态', () {
      final local = BackupRecords(
        favorites: const [_a],
        followStates: {
          _a.id: FollowState(
            seasonsSeeded: true,
            seriesSeasons: {
              _a.id: _notice(_a.id),
              _b.id: _notice(_b.id),
              _c.id: _notice(_c.id),
              'd:1': _notice('d:1', read: true),
            },
          ),
        },
      );
      final backup = BackupRecords(
        history: [_watch(_c, 1)],
        favorites: const [_a, _b],
        followStates: {
          _a.id: FollowState(
            seriesSeasons: {
              'd:1': _notice('d:1', season: 3),
              'd:2': _notice('d:2'),
            },
          ),
        },
      );
      final before = jsonEncode([local, backup]);
      final result = _roundTrip(mergeBackupRecords(local, backup));
      final state = result.followStates[_a.id]!;
      expect(state.seasonsSeeded, isTrue);
      expect(state.seriesSeasons.length, 3);
      expect(state.seriesSeasons[_c.id]?.read, isTrue);
      expect(state.seriesSeasons['d:1']?.season == 3, isTrue);
      expect(state.seriesSeasons['d:1']?.read, isTrue);
      expect(state.seriesSeasons['d:2']?.read, isFalse);
      expect(jsonEncode([local, backup]) == before, isTrue);
    });

    test('无时间按原顺序，有时间按加入时间与 ID 排序，往返后重复导入稳定', () {
      final local = BackupRecords(favorites: [_b, _drama(1), _c]);
      final backup = BackupRecords(favorites: [_drama(0), _a, _b]);
      final times = {_a.id: 2, _b.id: 2, _c.id: 1};
      BackupRecords restore(BackupRecords input) => mergeBackupRecords(
        input,
        backup,
        localFavoriteUpdatedAt: times,
        backupFavoriteUpdatedAt: times,
      );
      final result = restore(local);
      final expected = [_drama(1), _drama(0), _c, _a, _b];
      expect(result.favorites.length, expected.length);
      expect(
        result.favorites.indexed.every((e) => e.$2.id == expected[e.$1].id),
        isTrue,
      );
      expect(
        jsonEncode(restore(_roundTrip(result))) == jsonEncode(result),
        isTrue,
      );
    });
  });

  group('落盘边界', () {
    test('追剧去重后恰好 20000 条可用，再多一条拒绝整个合并', () {
      final local = BackupRecords(favorites: List.generate(20000, _drama));
      final overlap = BackupRecords(favorites: [_drama(1)]);
      final result = mergeBackupRecords(local, overlap);
      expect(result.favorites.length, 20000);
      expect(result.followStates.length, 20000);
      expect(
        _rejects<StateError>(
          () => mergeBackupRecords(local, const BackupRecords(favorites: [_a])),
        ),
        isTrue,
      );
      expect(local.favorites.length, 20000);
    });

    test('两份合法的季提醒合并后不可重新读取时提前拒绝', () {
      BackupRecords library(int start, int end) => BackupRecords(
        favorites: const [_a],
        followStates: {
          _a.id: FollowState(
            seriesSeasons: {
              for (var i = start; i < end; i++) 'd:$i': _notice('d:$i'),
            },
          ),
        },
      );
      final local = _roundTrip(library(0, 200));
      final backup = _roundTrip(library(200, 201));
      expect(
        _rejects<FormatException>(() => mergeBackupRecords(local, backup)),
        isTrue,
      );
    });

    test('无效记录和损坏的活动状态不能静默跳过', () {
      expect(
        _rejects<FormatException>(
          () => BackupRecords.fromJson({
            'history': [null],
            'favorites': [],
          }),
        ),
        isTrue,
      );
      expect(
        _rejects<FormatException>(
          () => BackupRecords.fromJson({
            'history': [],
            'favorites': [_a.toJson()],
            'followStates': {
              _a.id: {'knownEpisodes': -1},
            },
          }),
        ),
        isTrue,
      );
      final invalid = BackupRecords(
        history: [_watch(_a, 1, position: double.nan)],
      );
      expect(
        _rejects<FormatException>(
          () => mergeBackupRecords(const BackupRecords(), invalid),
        ),
        isTrue,
      );
    });
  });
}
