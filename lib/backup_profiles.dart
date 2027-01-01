part of 'local_store.dart';

typedef _ParsedBackup = ({
  Map<String, dynamic> data,
  List<LocalProfile> profiles,
  Map<String, _BackupLibrary> libraries,
});

class _BackupLibrary {
  const _BackupLibrary(this.records, this.meta, this.settings);

  final BackupRecords records;
  final SyncMeta meta;
  final Map<String, Object?> settings;

  static List<String> _searches(Object? value) {
    if (value == null) return const [];
    if (value is! List ||
        value.length > webDavMaxRecentSearches ||
        value.any(
          (item) => item is! String || item.runes.length > webDavMaxSearchRunes,
        )) {
      throw FormatException(tr('备份搜索记录无效'));
    }
    return value.cast<String>();
  }

  static void _checkLive(Object? value) {
    if (value == null) return;
    if (value is! Map) throw FormatException(tr('备份设置无效'));
    for (final entry in const {
      'history': liveMaxHistory,
      'favorites': liveMaxFavorites,
      'imports': liveMaxImports,
      'guide': liveMaxGuide,
      'subscriptions': liveMaxSubscriptions,
      'guideSources': liveMaxSubscriptions,
    }.entries) {
      final rows = value[entry.key];
      if (rows == null) continue;
      final channels = const {
        'history',
        'favorites',
        'imports',
      }.contains(entry.key);
      if (rows is! List ||
          rows.length > entry.value ||
          rows.any(
            (item) => item is! Map || channels && liveChannelKey(item) == null,
          )) {
        throw FormatException(tr('备份设置无效'));
      }
    }
  }

  factory _BackupLibrary.parse(Map raw, {bool local = false}) {
    final settings = Map<String, Object?>.from(raw['settings'] as Map? ?? {});
    if (!local && !_validBackupSettings(settings)) {
      throw FormatException(tr('备份设置无效'));
    }
    final live = settings.remove('liveLibrary');
    _checkLive(live);
    if (!local) {
      if (raw['source'] is! String) throw FormatException(tr('备份设置无效'));
      _checkLive(raw['liveLibrary']);
      _searches(settings['recentSearches']);
      for (final key in const [
        'source',
        'playback',
        'downloadPreferences',
        'exploration',
        'recentSearches',
      ]) {
        if (raw[key] != null) settings[key] = raw[key];
      }
    }
    if (!_validBackupSettings(settings) ||
        settings['source'] != null && settings['source'] is! String ||
        settings['credits'] != null && settings['credits'] is! Map ||
        settings['followDownloadCursor'] != null &&
            settings['followDownloadCursor'] is! Map ||
        settings['exploration'] != null && settings['exploration'] is! Map) {
      throw FormatException(tr('备份设置无效'));
    }
    FollowGroups.fromJson(settings['followGroups']);
    settings['recentSearches'] = _searches(settings['recentSearches']);
    PlaybackPreferences.fromJson(
      Map<String, dynamic>.from(settings['playback'] as Map? ?? {}),
    );
    DownloadPreferences.fromJson(
      Map<String, dynamic>.from(settings['downloadPreferences'] as Map? ?? {}),
    );
    final channels = local ? live : raw['liveLibrary'] ?? live;
    if (channels != null) settings['liveLibrary'] = channels;

    if (!local &&
        ((raw['history'] as List).length > webDavMaxHistory ||
            (raw['favorites'] as List).length > webDavMaxFavorites)) {
      throw FormatException(tr('备份记录过多'));
    }
    final records = BackupRecords.fromJson(raw);
    final ids = {for (final drama in records.favorites) drama.id};
    if (ids.any((id) => id.trim().isEmpty) ||
        records.history.any(
          (entry) =>
              entry.drama.id.trim().isEmpty ||
              !entry.position.isFinite ||
              !entry.duration.isFinite,
        )) {
      throw FormatException(tr('不支持的备份格式'));
    }
    final states = raw['followStates'] as Map?;
    if (!local &&
        states != null &&
        states.keys.any((id) => !ids.contains(id))) {
      throw FormatException(tr('备份追剧状态无效'));
    }
    final meta = parseBackupSyncMeta(raw['syncMeta'], favoriteIds: ids);
    return _BackupLibrary(records, meta, settings);
  }

  static _BackupLibrary resolve({
    _BackupLibrary? local,
    _BackupLibrary? backup,
    Map<String, Object?>? replacementLive,
    required DateTime now,
  }) {
    final left = local?.records ?? const BackupRecords();
    final right = backup?.records ?? const BackupRecords();
    final watched = <String, int>{};
    for (final entry in left.history.followedBy(right.history)) {
      final id = entry.drama.id;
      final time = entry.updatedAt.millisecondsSinceEpoch;
      watched[id] = max(watched[id] ?? time, time);
    }
    final sync = mergeBackupSyncMeta(
      now: now,
      favoriteIds: {
        for (final drama in left.favorites.followedBy(right.favorites))
          drama.id,
      },
      historyUpdatedAt: watched,
      localSearches:
          local?.settings['recentSearches'] as List<String>? ?? const [],
      backupSearches:
          backup?.settings['recentSearches'] as List<String>? ?? const [],
      localMeta: local?.meta ?? const SyncMeta(),
      backupMeta: backup?.meta ?? const SyncMeta(),
    );
    BackupRecords active(BackupRecords source) => BackupRecords(
      history: [
        for (final entry in source.history)
          if (sync.activeHistoryIds.contains(entry.drama.id)) entry,
      ],
      favorites: [
        for (final drama in source.favorites)
          if (sync.activeFavoriteIds.contains(drama.id)) drama,
      ],
      followStates: source.followStates,
    );

    final records = mergeBackupRecords(
      active(left),
      active(right),
      localFavoriteUpdatedAt: local?.meta.favoriteUpdatedAt ?? const {},
      backupFavoriteUpdatedAt: backup?.meta.favoriteUpdatedAt ?? const {},
    );
    final settings = <String, Object?>{
      ...?local?.settings,
      ...?backup?.settings,
      'recentSearches': sync.recentSearches,
    };
    if (backup != null) {
      for (final key in const ['credits', 'followDownloadCursor']) {
        if (local?.settings[key] case final Map saved) {
          settings[key] = {...saved, ..._map(backup.settings[key])};
        }
      }
      if (local?.settings['followGroups'] case final Object groups) {
        settings['followGroups'] = FollowGroups.fromJson(groups)
            .merge(FollowGroups.fromJson(backup.settings['followGroups']))
            .toJson();
      }
      if (backup.settings['exploration'] case final Map exploration) {
        settings['exploration'] = ExplorationPreferences.fromJson(
          _map(exploration),
        ).toJson();
      }
      final current = replacementLive ?? _map(local?.settings['liveLibrary']);
      final incoming = _map(backup.settings['liveLibrary']);
      final live = incoming.isEmpty
          ? current
          : mergeLiveLibraryForBackup(
              current,
              incoming,
              replace: local == null,
            );
      settings.remove('liveLibrary');
      if (live.isNotEmpty) settings['liveLibrary'] = live;
    }
    return _BackupLibrary(records, sync.meta, settings);
  }

  Map<String, Object?> toBackup() {
    final portable = Map.of(settings);
    final live = liveBackupSnapshot(_map(portable.remove('liveLibrary')));
    return {
      ...records.toJson(),
      if (!meta.isEmpty) 'syncMeta': meta.toJson(),
      'settings': portable,
      'source': portable['source'] ?? '',
      'playback': portable['playback'] ?? const {},
      'downloadPreferences': portable['downloadPreferences'] ?? const {},
      'exploration': ?portable['exploration'],
      'recentSearches': portable['recentSearches'],
      'liveLibrary': live,
    };
  }
}
