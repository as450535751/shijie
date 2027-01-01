import 'dart:math';

import 'app_language.dart';
import 'follow_state.dart';
import 'models.dart';
import 'webdav_sync_data.dart' show webDavMaxFavorites, webDavMaxHistory;

class BackupRecords {
  const BackupRecords({
    this.history = const [],
    this.favorites = const [],
    this.followStates = const {},
  });

  final List<WatchEntry> history;
  final List<Drama> favorites;
  final Map<String, FollowState> followStates;

  factory BackupRecords.fromJson(Map<Object?, Object?> library) {
    Map<String, dynamic> row(Object? value) =>
        Map<String, dynamic>.from(value as Map);

    try {
      final states = library['followStates'] as Map? ?? const {};
      final favorites = [
        for (final item in library['favorites'] as List)
          Drama.fromJson(row(item)),
      ];
      return BackupRecords(
        history: [
          for (final item in library['history'] as List)
            WatchEntry.fromJson(row(item)),
        ],
        favorites: favorites,
        followStates: {
          for (final id in {for (final drama in favorites) drama.id})
            if (states.containsKey(id))
              id: FollowState.fromJson(row(states[id])),
        },
      );
    } on TypeError {
      throw FormatException(tr('不支持的备份格式'));
    }
  }

  Map<String, Object> toJson() => {
    'history': [for (final entry in history) entry.toJson()],
    'favorites': [for (final drama in favorites) drama.toJson()],
    'followStates': {
      for (final drama in favorites)
        if (followStates[drama.id] case final state?) drama.id: state.toJson(),
    },
  };
}

BackupRecords mergeBackupRecords(
  BackupRecords local,
  BackupRecords backup, {
  Map<String, int> localFavoriteUpdatedAt = const {},
  Map<String, int> backupFavoriteUpdatedAt = const {},
}) {
  final left = _indexFavorites(local.favorites);
  final right = _indexFavorites(backup.favorites);
  final ids = {...left.keys, ...right.keys};
  if (ids.length > webDavMaxFavorites) {
    throw StateError(tr('追剧数量已达上限，请先整理追剧'));
  }

  final history = _mergeHistory(local.history.followedBy(backup.history));
  final watched = {for (final entry in history) entry.drama.id};
  final favorites = <Drama>[];
  final dated = <({Drama drama, int addedAt})>[];
  final states = <String, FollowState>{};
  for (final id in ids) {
    final a = left[id];
    final b = right[id];
    final localAt = a == null ? 0 : localFavoriteUpdatedAt[id] ?? 0;
    final backupAt = b == null ? 0 : backupFavoriteUpdatedAt[id] ?? 0;
    final addedAt = max(localAt, backupAt);
    final drama = a == null || b == null
        ? (a ?? b)!
        : _mergeFavorite(a, b, localAt: localAt, backupAt: backupAt);
    if (addedAt > 0) {
      dated.add((drama: drama, addedAt: addedAt));
    } else {
      favorites.add(drama);
    }
    states[id] = _mergeFollowState(
      drama,
      a == null ? null : local.followStates[id],
      b == null ? null : backup.followStates[id],
      addedAt: addedAt,
      favorites: ids,
      watched: watched,
    );
  }
  dated.sort((a, b) {
    final order = a.addedAt.compareTo(b.addedAt);
    return order != 0 ? order : a.drama.id.compareTo(b.drama.id);
  });
  favorites.addAll(dated.map((item) => item.drama));
  return BackupRecords(
    history: history,
    favorites: favorites,
    followStates: states,
  );
}

Map<String, Drama> _indexFavorites(List<Drama> entries) {
  final byId = <String, Drama>{};
  for (final drama in entries) {
    if (drama.id.trim().isEmpty) throw FormatException(tr('不支持的备份格式'));
    final previous = byId[drama.id];
    byId[drama.id] = previous == null ? drama : _mergeFavorite(previous, drama);
  }
  return byId;
}

Drama _mergeFavorite(Drama a, Drama b, {int localAt = 0, int backupAt = 0}) {
  final preferBackup =
      backupAt > localAt || backupAt == localAt && b.episodes > a.episodes;
  return preferBackup ? a.merge(b) : b.merge(a);
}

int _compareProgress(WatchEntry a, WatchEntry b) {
  final time = a.updatedAt.compareTo(b.updatedAt);
  if (time != 0) return time;
  final episode = a.episode.compareTo(b.episode);
  return episode != 0 ? episode : a.position.compareTo(b.position);
}

List<WatchEntry> _mergeHistory(Iterable<WatchEntry> entries) {
  final byId = <String, WatchEntry>{};
  for (final entry in entries) {
    final id = entry.drama.id;
    if (id.trim().isEmpty ||
        !entry.position.isFinite ||
        !entry.duration.isFinite) {
      throw FormatException(tr('不支持的备份格式'));
    }
    final previous = byId[id];
    if (previous == null) {
      byId[id] = entry;
      continue;
    }
    final (chosen, other) = _compareProgress(entry, previous) > 0
        ? (entry, previous)
        : (previous, entry);
    byId[id] = WatchEntry(
      drama: other.drama.merge(chosen.drama),
      episode: chosen.episode,
      position: chosen.position,
      duration: chosen.duration,
      updatedAt: chosen.updatedAt,
      singleEpisode: chosen.singleEpisode ?? other.singleEpisode,
    );
  }
  final sorted = byId.values.toList()
    ..sort((a, b) {
      final time = b.updatedAt.compareTo(a.updatedAt);
      return time != 0 ? time : a.drama.id.compareTo(b.drama.id);
    });
  return sorted.take(webDavMaxHistory).toList();
}

FollowState _mergeFollowState(
  Drama drama,
  FollowState? local,
  FollowState? backup, {
  required int addedAt,
  required Set<String> favorites,
  required Set<String> watched,
}) {
  if (local == null && backup == null) {
    if (drama.episodes > 1000000) throw FormatException(tr('备份追剧状态无效'));
    return FollowState.initial(drama);
  }
  final a = local ?? const FollowState();
  final b = backup ?? const FollowState();
  final group =
      a.groupChangedAt > b.groupChangedAt ||
          a.groupChangedAt == b.groupChangedAt &&
              a.groupId.compareTo(b.groupId) < 0
      ? a
      : b;
  final keepGroup = group.groupChangedAt >= addedAt;
  final seasons = <String, SeriesSeasonNotice>{};
  for (final notice in a.seriesSeasons.values.followedBy(
    b.seriesSeasons.values,
  )) {
    if (favorites.contains(notice.id)) continue;
    final old = seasons[notice.id];
    final current = old != null && old.season >= notice.season ? old : notice;
    seasons[notice.id] =
        old?.read == true || notice.read || watched.contains(notice.id)
        ? current.markRead()
        : current;
  }
  if (seasons.length > 200) throw FormatException(tr('系列剧提醒无效'));
  return FollowState(
    knownEpisodes: max(a.knownEpisodes, b.knownEpisodes),
    readEpisodes: a.readEpisodes == null || b.readEpisodes == null
        ? a.readEpisodes ?? b.readEpisodes
        : max(a.readEpisodes!, b.readEpisodes!),
    groupId: keepGroup ? group.groupId : '',
    groupChangedAt: keepGroup ? group.groupChangedAt : 0,
    seasonsSeeded: a.seasonsSeeded || b.seasonsSeeded,
    seriesSeasons: seasons,
  );
}
