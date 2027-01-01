import 'dart:math';

import 'app_language.dart';
import 'webdav_sync_data.dart';

const _maxBackupTombstones = 2000;

SyncMeta parseBackupSyncMeta(Object? raw, {required Set<String> favoriteIds}) {
  final meta = SyncMeta.fromJson(raw);

  int timestamp(int value) {
    if (value >= 8640000000000000) {
      throw FormatException(tr('同步时间戳值无效'));
    }
    return value;
  }

  Map<String, int> times(Map<String, int> values, {bool search = false}) {
    final result = <String, int>{};
    for (final entry in values.entries) {
      final key = search ? recentSearchKey(entry.key) : entry.key;
      if (key.trim().isEmpty ||
          search && key.runes.length > webDavMaxSearchRunes) {
        throw FormatException(tr('同步时间戳键无效'));
      }
      final time = timestamp(entry.value);
      if (time > (result[key] ?? 0)) result[key] = time;
    }
    return result;
  }

  return SyncMeta(
    favoriteUpdatedAt: times(meta.favoriteUpdatedAt)
      ..removeWhere((id, _) => !favoriteIds.contains(id)),
    favoriteDeletedAt: times(meta.favoriteDeletedAt),
    historyDeletedAt: times(meta.historyDeletedAt),
    historyClearedAt: timestamp(meta.historyClearedAt),
    searchUpdatedAt: times(meta.searchUpdatedAt, search: true),
    searchDeletedAt: times(meta.searchDeletedAt, search: true),
    searchClearedAt: timestamp(meta.searchClearedAt),
  );
}

typedef BackupSyncMerge = ({
  List<String> recentSearches,
  SyncMeta meta,
  Set<String> activeFavoriteIds,
  Set<String> activeHistoryIds,
});

typedef _Search = ({String query, int time, int order});

BackupSyncMerge mergeBackupSyncMeta({
  required Set<String> favoriteIds,
  required Map<String, int> historyUpdatedAt,
  List<String> localSearches = const [],
  List<String> backupSearches = const [],
  SyncMeta localMeta = const SyncMeta(),
  SyncMeta backupMeta = const SyncMeta(),
  DateTime? now,
}) {
  final searches = <String, _Search>{};
  void collect(List<String> queries, SyncMeta meta) {
    final seen = <String>{};
    for (final text in queries) {
      final query = text.trim();
      if (query.isEmpty) continue;
      if (query.runes.length > webDavMaxSearchRunes) {
        throw FormatException(tr('备份搜索记录无效'));
      }
      final key = recentSearchKey(query);
      if (!seen.add(key)) continue;
      final time = meta.searchUpdatedAt[key] ?? 0;
      final previous = searches[key];
      if (previous == null ||
          time > previous.time ||
          time > 0 &&
              time == previous.time &&
              query.compareTo(previous.query) < 0) {
        searches[key] = (query: query, time: time, order: searches.length);
      }
    }
  }

  collect(localSearches, localMeta);
  collect(backupSearches, backupMeta);
  final favoriteUpdatedAt = <String, int>{};
  for (final id in favoriteIds) {
    final time = max(
      localMeta.favoriteUpdatedAt[id] ?? 0,
      backupMeta.favoriteUpdatedAt[id] ?? 0,
    );
    if (time > 0) favoriteUpdatedAt[id] = time;
  }

  final markers = SyncMeta(
    favoriteDeletedAt: _deletions(
      localMeta.favoriteDeletedAt,
      backupMeta.favoriteDeletedAt,
      favoriteUpdatedAt,
    ),
    historyDeletedAt: _deletions(
      localMeta.historyDeletedAt,
      backupMeta.historyDeletedAt,
      historyUpdatedAt,
    ),
    historyClearedAt: max(
      localMeta.historyClearedAt,
      backupMeta.historyClearedAt,
    ),
    searchDeletedAt: _deletions(
      localMeta.searchDeletedAt,
      backupMeta.searchDeletedAt,
      {for (final entry in searches.entries) entry.key: entry.value.time},
    ),
    searchClearedAt: max(localMeta.searchClearedAt, backupMeta.searchClearedAt),
  ).prune(now: now);

  final activeFavoriteIds = favoriteIds.difference(
    markers.favoriteDeletedAt.keys.toSet(),
  );
  favoriteUpdatedAt.removeWhere((id, _) => !activeFavoriteIds.contains(id));
  final activeHistoryIds = {
    for (final entry in historyUpdatedAt.entries)
      if (!markers.historyDeletedAt.containsKey(entry.key) &&
          (markers.historyClearedAt == 0 ||
              entry.value > markers.historyClearedAt))
        entry.key,
  };
  final ranked =
      searches.entries.where((entry) {
        return !markers.searchDeletedAt.containsKey(entry.key) &&
            (markers.searchClearedAt == 0 ||
                entry.value.time > markers.searchClearedAt);
      }).toList()..sort((a, b) {
        final byTime = b.value.time.compareTo(a.value.time);
        if (byTime != 0) return byTime;
        return a.value.time == 0
            ? a.value.order.compareTo(b.value.order)
            : a.value.query.compareTo(b.value.query);
      });
  final kept = ranked.take(webDavMaxRecentSearches);
  return (
    recentSearches: [for (final entry in kept) entry.value.query],
    meta: markers.copyWith(
      favoriteUpdatedAt: favoriteUpdatedAt,
      searchUpdatedAt: {
        for (final entry in kept)
          if (entry.value.time > 0) entry.key: entry.value.time,
      },
    ),
    activeFavoriteIds: activeFavoriteIds,
    activeHistoryIds: activeHistoryIds,
  );
}

Map<String, int> _deletions(
  Map<String, int> local,
  Map<String, int> backup,
  Map<String, int> updates,
) {
  final result = <String, int>{};
  for (final id in {...local.keys, ...backup.keys}) {
    final time = max(local[id] ?? 0, backup[id] ?? 0);
    if (time > 0 && time >= (updates[id] ?? 0)) result[id] = time;
  }
  if (result.length <= _maxBackupTombstones) return result;
  final newest = result.entries.toList()
    ..sort((a, b) {
      final byTime = b.value.compareTo(a.value);
      return byTime != 0 ? byTime : a.key.compareTo(b.key);
    });
  return Map.fromEntries(newest.take(_maxBackupTombstones));
}
