import 'dart:convert';

import 'package:duanju_app/backup_sync_meta.dart';
import 'package:duanju_app/follow_state.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/webdav_sync_data.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

final _now = DateTime.utc(2026, 6);
final _ms = _now.millisecondsSinceEpoch;

BackupSyncMerge _restore({
  List<String> local = const [],
  List<String> backup = const [],
  SyncMeta localMeta = const SyncMeta(),
  SyncMeta backupMeta = const SyncMeta(),
  Set<String> favorites = const {},
  Map<String, int> history = const {},
}) => mergeBackupSyncMeta(
  favoriteIds: favorites,
  historyUpdatedAt: history,
  localSearches: local,
  backupSearches: backup,
  localMeta: localMeta,
  backupMeta: backupMeta,
  now: _now,
);

SyncMeta _read(Object? value, {Set<String> favorites = const {}}) =>
    parseBackupSyncMeta(value, favoriteIds: favorites);

bool _invalid(void Function() action) {
  try {
    action();
    return false;
  } on FormatException {
    return true;
  }
}

SyncSnapshot _snapshot(BackupSyncMerge data) => SyncSnapshot.decode(
  SyncSnapshot(
    history: const [],
    favorites: const [],
    followStates: const {},
    recentSearches: data.recentSearches,
    meta: data.meta,
    updatedAt: _now,
  ).encode(),
);

void _sameSearches(BackupSyncMerge a, BackupSyncMerge b) {
  expect(listEquals(a.recentSearches, b.recentSearches), isTrue);
  expect(jsonEncode(a.meta) == jsonEncode(b.meta), isTrue);
}

void main() {
  test('normalized searches retain the newest spelling and both sides', () {
    final left = [' a-b ', ' A.B ', 'c', ' '];
    final right = ['d', ' ＡＢ '];
    final localMeta = SyncMeta(searchUpdatedAt: {'ab': _ms - 5, 'c': _ms - 2});
    final backupMeta = SyncMeta(searchUpdatedAt: {'ab': _ms, 'd': _ms - 4});
    final merged = _restore(
      local: left,
      backup: right,
      localMeta: localMeta,
      backupMeta: backupMeta,
    );
    expect(listEquals(merged.recentSearches, ['ＡＢ', 'c', 'd']), isTrue);
    expect(merged.meta.searchUpdatedAt.length, 3);
    expect(merged.meta.searchUpdatedAt['ab'] == _ms, isTrue);
    expect(left.length == 4 && right.length == 2, isTrue);
    expect(localMeta.searchUpdatedAt['ab'] == _ms - 5, isTrue);
    _sameSearches(
      merged,
      _restore(
        local: right,
        backup: left,
        localMeta: backupMeta,
        backupMeta: localMeta,
      ),
    );
  });

  test('equal search times converge in either direction', () {
    final a = SyncMeta(searchUpdatedAt: {'x': _ms, 'z': _ms});
    final b = SyncMeta(searchUpdatedAt: {'x': _ms, 'y': _ms});
    final merged = _restore(
      local: ['x', 'z'],
      backup: ['y', 'X'],
      localMeta: a,
      backupMeta: b,
    );
    _sameSearches(
      merged,
      _restore(
        local: ['y', 'X'],
        backup: ['x', 'z'],
        localMeta: b,
        backupMeta: a,
      ),
    );
    final synced = mergeSyncSnapshots(
      _snapshot(merged),
      SyncSnapshot.empty(),
      now: _now,
    );
    expect(synced.localChanged, isFalse);
  });

  test(
    'old schema keeps untimed local order then backup order on reimport',
    () {
      final old = <String, Object>{
        'recentSearches': ['z', 'B', 'a', '!', 'b'],
      };
      final searches = old['recentSearches'] as List<String>;
      final input = _read(old['syncMeta']);
      final restored = _restore(
        local: ['q', ' Z '],
        backup: searches,
        backupMeta: input,
        favorites: {'d'},
      );
      expect(
        listEquals(restored.recentSearches, ['q', 'Z', 'B', 'a', '!']),
        isTrue,
      );
      expect(restored.activeFavoriteIds.contains('d'), isTrue);
      expect(restored.meta.isEmpty, isTrue);
      _sameSearches(
        restored,
        _restore(
          local: restored.recentSearches,
          backup: searches,
          localMeta: restored.meta,
          backupMeta: input,
          favorites: restored.activeFavoriteIds,
        ),
      );
    },
  );

  test('untimed entries follow dated searches and ignore orphan updates', () {
    final local = _read(
      {
        'searchUpdatedAt': {'t': _ms, 'a': 0, 'z': _ms - 1},
        'favoriteUpdatedAt': {'x': _ms, 'y': 0},
      },
      favorites: {'y'},
    );
    final restored = _restore(
      local: ['a', 'z'],
      backup: ['t', 'b'],
      localMeta: local,
      favorites: {'x', 'y'},
    );
    expect(listEquals(restored.recentSearches, ['z', 'a', 't', 'b']), isTrue);
    expect(restored.meta.searchUpdatedAt.length, 1);
    expect(restored.meta.favoriteUpdatedAt.isEmpty, isTrue);
  });

  test(
    'new searches survive restore and old cloud clear after serialization',
    () {
      final snapshot = <String, Object>{
        'recentSearches': ['A', 'B'],
        'syncMeta': SyncMeta(
          searchClearedAt: _ms - 4,
          searchUpdatedAt: {'a': _ms, 'b': _ms - 4},
        ).toJson(),
      };
      final library = jsonDecode(jsonEncode(snapshot)) as Map<String, dynamic>;
      final restored = _restore(
        backup: (library['recentSearches'] as List).cast<String>(),
        backupMeta: _read(library['syncMeta']),
      );
      final cloud = SyncSnapshot(
        history: const [],
        favorites: const [],
        followStates: const {},
        recentSearches: const ['c'],
        meta: SyncMeta(
          searchUpdatedAt: {'c': _ms - 6},
          searchClearedAt: _ms - 5,
          searchDeletedAt: {'a': _ms - 1},
        ),
      );
      final local = _snapshot(restored);
      for (final result in [
        mergeSyncSnapshots(local, cloud, now: _now),
        mergeSyncSnapshots(cloud, local, now: _now),
      ]) {
        expect(listEquals(result.merged.recentSearches, ['A']), isTrue);
        expect(result.merged.meta.searchUpdatedAt['a'] == _ms, isTrue);
        expect(result.merged.meta.searchClearedAt == _ms - 4, isTrue);
        expect(result.merged.meta.searchDeletedAt.isEmpty, isTrue);
        expect(result.merged.fingerprint == local.fingerprint, isTrue);
      }
    },
  );

  test(
    'latest delete or clear wins ties and prevents stale search revival',
    () {
      final old = SyncMeta(
        searchUpdatedAt: {'x': _ms - 2, 'y': _ms - 3, 'z': _ms - 4},
        searchClearedAt: _ms - 6,
        searchDeletedAt: {'x': _ms - 5, 'w': _ms - 4},
      );
      final changes = _read({
        'searchClearedAt': _ms - 4,
        'searchDeletedAt': {' X ': _ms - 2, 'x': _ms - 3, 'y': _ms - 1},
      });
      final stale = ['x', 'Y', 'z', 'w'];
      final restored = _restore(
        local: stale,
        localMeta: old,
        backupMeta: changes,
      );
      expect(restored.recentSearches.isEmpty, isTrue);
      expect(restored.meta.searchUpdatedAt.isEmpty, isTrue);
      expect(
        mapEquals(restored.meta.searchDeletedAt, changes.searchDeletedAt),
        isTrue,
      );
      final roundTrip = _read(jsonDecode(jsonEncode(restored.meta)));
      _sameSearches(
        restored,
        _restore(localMeta: roundTrip, backup: stale, backupMeta: old),
      );
      final oldCloud = _snapshot(_restore(backup: stale, backupMeta: old));
      final synced = mergeSyncSnapshots(
        _snapshot(restored),
        oldCloud,
        now: _now,
      );
      expect(synced.localChanged, isFalse);
      expect(synced.merged.recentSearches.isEmpty, isTrue);
    },
  );

  test(
    'explicit replacement uses only backup; subsequent newer cloud can win',
    () {
      final local = SyncMeta(searchClearedAt: _ms);
      final backup = SyncMeta(searchUpdatedAt: {'a': _ms - 1});
      final merged = _restore(
        localMeta: local,
        backup: ['a'],
        backupMeta: backup,
      );
      final replaced = _restore(backup: ['a'], backupMeta: backup);
      expect(merged.recentSearches.isEmpty, isTrue);
      expect(replaced.recentSearches.length, 1);
      expect(replaced.meta.searchClearedAt == 0, isTrue);
      final synced = mergeSyncSnapshots(
        _snapshot(replaced),
        _snapshot(merged),
        now: _now,
      );
      expect(synced.merged.recentSearches.isEmpty, isTrue);
    },
  );

  test(
    're-adding removes obsolete tombstones and keeps newer unrelated ones',
    () {
      final restored = _restore(
        local: ['a', 'b'],
        backup: ['c'],
        localMeta: SyncMeta(
          searchUpdatedAt: {'a': _ms},
          searchDeletedAt: {'c': _ms - 3, 'd': _ms - 4},
        ),
        backupMeta: SyncMeta(
          searchUpdatedAt: {'c': _ms - 1},
          searchDeletedAt: {'a': _ms - 2, 'b': _ms - 1, 'd': _ms},
        ),
      );
      expect(listEquals(restored.recentSearches, ['a', 'c']), isTrue);
      expect(
        mapEquals(restored.meta.searchDeletedAt, {'b': _ms - 1, 'd': _ms}),
        isTrue,
      );
      expect(restored.meta.searchUpdatedAt.length, 2);
    },
  );

  test(
    'history and favorite delete, clear and re-add resolve by ID and time',
    () {
      final local = SyncMeta(
        favoriteUpdatedAt: {'a': _ms - 3, 'b': _ms - 2, 'c': _ms},
        favoriteDeletedAt: {'d': _ms - 2, 'e': _ms},
        historyDeletedAt: {'a': _ms - 3, 'b': _ms - 2, 'f': _ms - 6},
        historyClearedAt: _ms - 8,
      );
      final backup = SyncMeta(
        favoriteUpdatedAt: {'a': _ms, 'd': _ms - 1},
        favoriteDeletedAt: {'b': _ms - 2, 'c': _ms - 1, 'e': _ms - 2},
        historyDeletedAt: {'b': _ms, 'c': _ms - 2, 'e': _ms},
        historyClearedAt: _ms - 5,
      );
      final result = _restore(
        localMeta: local,
        backupMeta: backup,
        favorites: {'a', 'b', 'c', 'd', 'g'},
        history: {
          'a': _ms,
          'b': _ms - 1,
          'c': _ms - 2,
          'd': _ms - 5,
          'g': _ms - 4,
        },
      );
      expect(setEquals(result.activeHistoryIds, {'a', 'g'}), isTrue);
      expect(setEquals(result.activeFavoriteIds, {'a', 'c', 'd', 'g'}), isTrue);
      expect(result.meta.historyClearedAt == _ms - 5, isTrue);
      expect(
        mapEquals(result.meta.historyDeletedAt, backup.historyDeletedAt),
        isTrue,
      );
      expect(
        mapEquals(result.meta.favoriteDeletedAt, {'b': _ms - 2, 'e': _ms}),
        isTrue,
      );
      expect(
        mapEquals(result.meta.favoriteUpdatedAt, {
          'a': _ms,
          'c': _ms,
          'd': _ms - 1,
        }),
        isTrue,
      );
    },
  );

  test(
    'restored favorite time preserves group changes and history on next sync',
    () {
      const active = Drama(id: 'a', source: 's', title: 'A');
      const removed = Drama(id: 'b', source: 's', title: 'B');
      final group = 'a' * 32;
      final watch = WatchEntry(
        drama: active,
        episode: 1,
        position: 2,
        duration: 3,
        updatedAt: DateTime.fromMillisecondsSinceEpoch(_ms - 1, isUtc: true),
      );
      final stored = SyncMeta(
        favoriteUpdatedAt: {'a': _ms - 4},
        favoriteDeletedAt: {'b': _ms},
        historyClearedAt: _ms - 4,
      );
      final restored = _restore(
        backupMeta: _read(stored.toJson(), favorites: {'a'}),
        favorites: {'a'},
        history: {'a': watch.updatedAt.millisecondsSinceEpoch},
      );
      final local = SyncSnapshot(
        history: [watch],
        favorites: const [active],
        followStates: {
          'a': FollowState(groupId: group, groupChangedAt: _ms - 2),
        },
        meta: restored.meta,
        updatedAt: _now,
      );
      final cloud = SyncSnapshot(
        history: const [],
        favorites: const [removed],
        followStates: const {},
        meta: SyncMeta(
          favoriteUpdatedAt: {'b': _ms - 2},
          favoriteDeletedAt: {'a': _ms - 6},
          historyDeletedAt: {'a': _ms - 2},
        ),
      );
      final decoded = SyncSnapshot.decode(local.encode());
      final merged = mergeSyncSnapshots(decoded, cloud, now: _now).merged;
      expect(merged.history.length, 1);
      expect(merged.favorites.length, 1);
      expect(merged.followStates['a']?.groupId == group, isTrue);
      expect(merged.meta.favoriteUpdatedAt['a'] == _ms - 4, isTrue);
      expect(merged.meta.historyDeletedAt.isEmpty, isTrue);
      expect(merged.fingerprint == decoded.fingerprint, isTrue);
    },
  );

  test(
    'rank both sides before the search limit and trim timestamps on replay',
    () {
      final local = List.generate(100, (i) => 'a$i');
      final backup = List.generate(100, (i) => 'b$i');
      final incoming = SyncMeta(
        searchUpdatedAt: {for (var i = 0; i < 100; i++) 'b$i': _ms - i * 2},
      );
      final result = _restore(
        local: local,
        backup: backup,
        localMeta: SyncMeta(
          searchUpdatedAt: {
            for (var i = 0; i < 100; i++) 'a$i': _ms - i * 2 - 1,
          },
        ),
        backupMeta: incoming,
      );
      expect(result.recentSearches.length, webDavMaxRecentSearches);
      expect(result.recentSearches.first == 'b0', isTrue);
      expect(result.recentSearches.last == 'a49', isTrue);
      expect(
        setEquals(
          result.meta.searchUpdatedAt.keys.toSet(),
          result.recentSearches.toSet(),
        ),
        isTrue,
      );
      _sameSearches(
        result,
        _restore(
          local: result.recentSearches,
          localMeta: result.meta,
          backup: backup,
          backupMeta: incoming,
        ),
      );
      final legacy = _restore(local: local, backup: backup);
      expect(listEquals(legacy.recentSearches, local), isTrue);
      expect(legacy.meta.searchUpdatedAt.isEmpty, isTrue);
    },
  );

  test(
    'retention prunes expired and excess markers without aging out clears',
    () {
      final cutoff = _ms - const Duration(days: 90).inMilliseconds;
      final changes = _restore(
        localMeta: SyncMeta(
          historyClearedAt: cutoff - 1,
          searchClearedAt: cutoff - 2,
          historyDeletedAt: {'a': cutoff, 'b': cutoff + 1},
          searchDeletedAt: {'x': cutoff - 1},
          favoriteDeletedAt: {for (var i = 0; i < 1001; i++) 'a$i': _ms - i},
        ),
        backupMeta: SyncMeta(
          favoriteDeletedAt: {
            for (var i = 0; i < 1000; i++) 'b$i': _ms - 1001 - i,
          },
        ),
      );
      expect(changes.meta.historyClearedAt == cutoff - 1, isTrue);
      expect(changes.meta.searchClearedAt == cutoff - 2, isTrue);
      expect(changes.meta.searchDeletedAt.isEmpty, isTrue);
      expect(
        mapEquals(changes.meta.historyDeletedAt, {'b': cutoff + 1}),
        isTrue,
      );
      expect(changes.meta.favoriteDeletedAt.length, 2000);
      expect(changes.meta.favoriteDeletedAt.containsKey('b999'), isFalse);
    },
  );

  test('overlapping deletion batches converge at the retention limit', () {
    final a = SyncMeta(
      historyDeletedAt: {for (var i = 0; i < 1500; i++) 'a$i': _ms},
    );
    final b = SyncMeta(
      historyDeletedAt: {for (var i = 0; i < 1500; i++) 'b$i': _ms},
    );
    final first = _restore(localMeta: a, backupMeta: b);
    final reverse = _restore(localMeta: b, backupMeta: a);
    final replay = _restore(localMeta: first.meta, backupMeta: b);
    expect(first.meta.historyDeletedAt.length, 2000);
    expect(
      mapEquals(first.meta.historyDeletedAt, reverse.meta.historyDeletedAt),
      isTrue,
    );
    expect(
      mapEquals(first.meta.historyDeletedAt, replay.meta.historyDeletedAt),
      isTrue,
    );
  });

  test('search length limit counts runes and rejects overlong queries', () {
    final boundary = '😀' * webDavMaxSearchRunes;
    final valid = _restore(backup: [boundary]);
    expect(valid.recentSearches.length, 1);
    expect(_invalid(() => _restore(backup: ['${boundary}a'])), isTrue);
  });

  test('invalid metadata is rejected before restoration', () {
    final malformed = <Object>[
      1,
      {'historyDeletedAt': []},
      {
        'favoriteDeletedAt': {1: 2},
      },
      {
        'favoriteUpdatedAt': {'x': -1},
      },
      {
        'searchUpdatedAt': {' ': 1},
      },
      {
        'searchDeletedAt': {'x' * (webDavMaxSearchRunes + 1): 1},
      },
      {'historyClearedAt': -1},
      {'searchClearedAt': 1.5},
      {'searchClearedAt': 8640000000000000},
      {
        'historyDeletedAt': {'a': 8640000000000000},
      },
      {
        'searchUpdatedAt': {for (var i = 0; i < 1001; i++) 'x$i': 1},
      },
      {
        'favoriteDeletedAt': {for (var i = 0; i < 10001; i++) 'a$i': 1},
      },
    ];
    for (final (i, value) in malformed.indexed) {
      expect(_invalid(() => _read(value)), isTrue, reason: 'metadata check $i');
    }
    expect(_read(null).isEmpty, isTrue);
    expect(_read({'unknown': true}).isEmpty, isTrue);
  });
}
