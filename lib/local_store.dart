import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show max;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';

import 'app_language.dart';
import 'backup_records.dart';
import 'backup_sync_meta.dart';
import 'diary_service.dart';
import 'dock_preferences.dart';
import 'header_preferences.dart';
import 'download_preferences.dart';
import 'exploration_preferences.dart';
import 'explore_layout.dart';
import 'follow_groups.dart';
import 'follow_state.dart';
import 'home_panel_preferences.dart';
import 'interface_skin.dart';
import 'local_files.dart';
import 'local_profiles.dart';
import 'local_snapshot.dart';
import 'live_sync_data.dart';
import 'models.dart';
import 'playback_preferences.dart';
import 'theme_color.dart';
import 'webdav_sync_data.dart';

part 'backup_profiles.dart';

const _usersFile = LocalFiles.marker;
const _maxProfiles = 20;
const _settingsFile = 'settings.json';
const _displayModes = {'auto', 'television', 'phone', 'pad', 'window'};
const _themeModes = {'light', 'dark', 'system'};
const _languages = {'system', 'zh', 'en'};
const downloadLayouts = {'portrait', 'wide', 'waterfall'};
const backupMaxBytes = 64 * 1024 * 1024;
const _backupModuleMaxBytes = 4 * 1024 * 1024;
const _backupManifestMaxBytes = 64 * 1024;
const _backupPreferenceKeys = {
  'sideBarExpanded',
  'playerWide',
  'playerVolume',
  'miniWindow',
  'mainWindow',
  'windowOnTop',
  'miniWindowOnTop',
  'bossKey',
  'bossKeyEnabled',
  'miniEdgeSnap',
  'miniEdgePause',
};
const _webDavRestorePauseKey = 'webDavRestorePausedProfiles';

enum HistoryLayout { portrait, wide, waterfall }

enum ThemeChoice {
  light,
  dark,
  black,
  system;

  bool get pureBlack => this == black;
  String get mode => pureBlack ? 'dark' : name;
}

enum DesktopCardSize {
  small(0.85),
  standard(1),
  large(1.2),
  extraLarge(1.4);

  const DesktopCardSize(this.widthScale);
  final double widthScale;
}

Map<String, String> get coverBlurLaunchModes => {
  'off': tr('关闭'),
  'adult': tr('仅限制级'),
  'all': tr('全部'),
};
const _movedFlags = {
  'followSystemColor': 'followSystemColor',
  'frostedSkin': 'frostedSkin',
  'autoExport': 'exportAfterDownload',
  'deleteAfterAutoExport': 'deleteAfterAutoExport',
  'deleteAfterManualExport': 'deleteAfterManualExport',
  'televisionKeyboard': 'televisionKeyboard',
};
const _movedTexts = {'themeColor', 'interfaceSkin', 'ignoredUpdate'};
const _backupFlags = {
  'exportAfterDownload',
  'deleteAfterAutoExport',
  'deleteAfterManualExport',
  'televisionKeyboard',
  'followTab',
  'historyTab',
  'mineHistory',
  'parseTab',
  'liveTab',
  'exploreBanner',
  'exploreContinueWatching',
  'pureBlack',
  'blurCoversButton',
  'blurCoversOnLaunch',
  'blurAllCovers',
};
String get _blocked => tr('本地用户配置损坏，已锁定访问。原始记录已保留，请重新读取或从备份恢复。');
String get _unreadable =>
    tr('读写本地记录时系统报错，已锁定访问，原有记录已保留。请稍后重新读取；反复出现时请查看日记里的报错内容。');

String _userFile(String id, String name) => 'users/$id/$name.json';

final _interfaceSkins = InterfaceSkin.values.asNameMap();

InterfaceSkin _resolveSkin(Object? name, Object? frosted) =>
    _interfaceSkins[name] ??
    switch (frosted) {
      true => InterfaceSkin.glass,
      false => InterfaceSkin.classic,
      _ => InterfaceSkin.defaultSkin,
    };

Map<String, Object> _skinSettings(InterfaceSkin skin) => {
  'interfaceSkin': skin.name,
  'frostedSkin': skin == InterfaceSkin.glass,
};

bool _validSkinSettings(Map<Object?, Object?> settings) =>
    (!settings.containsKey('interfaceSkin') ||
        settings['interfaceSkin'] is String) &&
    (!settings.containsKey('frostedSkin') || settings['frostedSkin'] is bool);

List<Object?> _list(Object? value) => value is List ? value : const [];
Map<String, Object?> _map(Object? value) =>
    value is Map ? Map<String, Object?>.from(value) : {};
Iterable<Map<String, dynamic>> _rows(Object? value) =>
    _list(value).whereType<Map>().map(Map<String, dynamic>.from);

Map<String, WatchEntry> _decodeHistory(Object? value) {
  final entries = <String, WatchEntry>{};
  for (final row in _rows(value)) {
    try {
      final entry = WatchEntry.fromJson(row);
      entries[entry.drama.id] = entry;
    } catch (_) {}
  }
  return entries;
}

typedef _HistoryRow = ({String json, List<String> tags});

class _HistoryDocument implements LocalJsonDocument {
  _HistoryDocument(this.entries, this.previousRows);

  final List<WatchEntry> entries;
  final Map<WatchEntry, _HistoryRow> previousRows;
  final encodedRows = Map<WatchEntry, _HistoryRow>.identity();

  @override
  List<WatchEntry> toJson() => entries;

  @override
  String encode() {
    final buffer = StringBuffer('[');
    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i];
      final previous = previousRows[entry];
      final tags = entry.drama.tags;
      final row = previous != null && listEquals(previous.tags, tags)
          ? previous
          : (json: jsonEncode(entry), tags: List<String>.of(tags));
      if (i > 0) buffer.write(',');
      buffer.write(row.json);
      encodedRows[entry] = row;
    }
    if (buffer.length > 2 << 20) encodedRows.clear();
    buffer.write(']');
    return buffer.toString();
  }
}

bool _validBackupSettings(Object? value, [int depth = 0]) {
  if (value == null || value is bool) return true;
  if (value is num) return value.isFinite;
  if (value is String) return value.runes.length <= 65536;
  if (depth >= 6) return false;
  if (value is List) {
    return value.length <= 50000 &&
        value.every((item) => _validBackupSettings(item, depth + 1));
  }
  if (value is Map) {
    return value.length <= 50000 &&
        value.entries.every(
          (entry) =>
              entry.key is String &&
              (entry.key as String).length <= 256 &&
              _validBackupSettings(entry.value, depth + 1),
        );
  }
  return false;
}

List<String> _mergeNames(List<String> base, List<String> incoming) {
  final merged = <String>[...incoming];
  for (final name in base) {
    if (!merged.contains(name)) merged.add(name);
  }
  return merged;
}

bool _validBackupDevicePreferences(Object? value) {
  if (value is! Map || value.length > _backupPreferenceKeys.length) {
    return false;
  }
  for (final entry in value.entries) {
    if (!_backupPreferenceKeys.contains(entry.key)) return false;
    if (entry.value == null) continue;
    final valid = switch (entry.key) {
      'miniWindow' || 'mainWindow' || 'bossKey' => entry.value is String,
      'playerVolume' => entry.value is num,
      _ => entry.value is bool,
    };
    if (!valid || !_validBackupSettings(entry.value)) {
      return false;
    }
  }
  return true;
}

class LocalStore extends ChangeNotifier {
  LocalStore._(this.preferences, this.files, this._pinHasher);

  static Future<LocalStore> open(
    SharedPreferences preferences,
    LocalFiles files, {
    Future<String> Function(String, String)? pinHasher,
  }) async {
    final store = LocalStore._(preferences, files, pinHasher ?? hashProfilePin);
    await store._initialize();
    return store;
  }

  final SharedPreferences preferences;
  final LocalFiles files;
  final Future<String> Function(String pin, String salt) _pinHasher;
  final Map<String, WatchEntry> _history = {};
  var _historyRows = Map<WatchEntry, _HistoryRow>.identity();
  final Map<String, Drama> _favorites = {};
  FollowGroups _followGroups = const FollowGroups.empty();
  final Map<String, FollowState> _followStates = {};
  Map<String, FollowCheck> _followChecks = {};
  SyncMeta _syncMeta = const SyncMeta();
  final List<void Function(bool immediate)> _syncListeners = [];
  final _backupRestoring = ValueNotifier(false);
  final _syncUploads = <Future<void>>{};
  Map<String, Object?> _settings = {};
  String? _coverBlurOverride;
  Map<String, Object?> _userSettings = {};
  Future<void> _writes = Future<void>.value();
  List<LocalProfile> _profiles = [];
  String _current = 'default';
  bool? _forceLogin;
  bool _locked = false;
  bool _disposed = false;
  bool _erased = false;
  String? _configurationError;
  int _epoch = 0;
  int _failures = 0;
  DateTime _retryAfter = DateTime(2000);

  Future<void> _initialize() async {
    try {
      await _load();
    } on FileSystemException catch (error) {
      DiaryService.add('[存储] 读写本地记录失败，原有记录已保留：$error');
      _block(_unreadable);
    }
  }

  Future<void> _load() async {
    try {
      if (!await files.exists()) await _migrate();
    } on FileSystemException {
      rethrow;
    } catch (_) {
      _block(_blocked);
      return;
    }
    _settings = await _readMap(_settingsFile);
    _coverBlurOverride = null;
    SourceSite.arrange(sourceOrder);
    try {
      final users = await files.read(_usersFile);
      if (users is! Map) throw FormatException(tr('用户配置无效'));
      _profiles = _readProfiles(users['profiles']);
      _current = users['active'] is String
          ? users['active'] as String
          : 'default';
      _forceLogin = users['forceLogin'] is bool
          ? users['forceLogin'] as bool
          : null;
    } on FileSystemException {
      rethrow;
    } catch (_) {
      _block(_blocked);
      return;
    }
    if (!_profiles.any((profile) => profile.id == _current)) {
      _current = _profiles.firstWhere((profile) => profile.admin).id;
    }
    _configurationError = null;
    _locked = forceLogin && profile.protected;
    await _loadUser();
  }

  Future<void> _migrate() async {
    final snapshot = LocalSnapshot(preferences);
    String? text(String key) => snapshot.getString(key);
    T decoded<T>(String? raw, T fallback) {
      try {
        final value = raw == null ? null : jsonDecode(raw);
        return value is T ? value : fallback;
      } catch (_) {
        return fallback;
      }
    }

    String key(String name, String id) =>
        id == 'default' ? name : 'profile.$id.$name';
    final rawProfiles = text('profiles');
    if (rawProfiles == null &&
        (text('activeProfile') != null ||
            snapshot.values.keys.any((key) => key.startsWith('profile.')))) {
      throw FormatException(tr('已有用户配置缺失'));
    }
    final profiles = rawProfiles == null
        ? [const LocalProfile.defaultAdmin()]
        : _readProfiles(jsonDecode(rawProfiles));
    final contents = <String, Object?>{
      _settingsFile: {
        'displayMode': ?text('displayMode'),
        'themeMode': ?text('themeMode'),
        'sourceSwitches': decoded<Map>(text('sourceSwitches'), {}),
        for (final entry in _movedFlags.entries)
          if (preferences.get(entry.key) case final bool value)
            entry.value: value,
        for (final name in _movedTexts)
          if (preferences.get(name) case final String value) name: value,
      },
      _usersFile: {
        'profiles': [for (final profile in profiles) profile.toJson()],
        'active': text('activeProfile') ?? 'default',
        'forceLogin': ?snapshot.getBool('forceLogin'),
      },
    };
    for (final profile in profiles) {
      final id = profile.id;
      final checks = preferences.get('followChecks.$id');
      contents.addAll({
        _userFile(id, 'history'): readJsonList(text(key('history', id))),
        _userFile(id, 'favorites'): readJsonList(text(key('favorites', id))),
        _userFile(id, 'followStates'): decoded<Map>(
          text(key('followStates', id)),
          {},
        ),
        _userFile(id, 'followChecks'): decoded<Map>(
          checks is String ? checks : null,
          {},
        ),
        _userFile(id, 'settings'): {
          'source': ?text(key('source', id)),
          'playback': decoded<Map>(text(key('playback', id)), {}),
          'downloadPreferences': decoded<Map>(
            text(key('downloadPreferences', id)),
            {},
          ),
          'recentSearches': decoded<List>(text(key('recentSearches', id)), []),
        },
      });
    }
    await files.replaceAll(contents);
    await _removeLegacy();
  }

  Future<void> _removeLegacy() async {
    for (final key in preferences.getKeys().toList()) {
      if (LocalSnapshot.legacy(key) ||
          _movedFlags.containsKey(key) ||
          _movedTexts.contains(key)) {
        await preferences.remove(key);
      }
    }
  }

  Future<Object?> _readFile(String name, {LocalJsonDecoder? decode}) async {
    try {
      return await files.read(name, decode: decode);
    } on FormatException {
      DiaryService.add('[存储] $name 内容无法解析，已改名保留，按空记录继续');
      await files.quarantine(name).catchError((Object _) {});
      return null;
    }
  }

  Future<Map<String, Object?>> _readMap(String name) async =>
      _map(await _readFile(name));

  Future<void> _loadUser() async {
    _history.clear();
    _historyRows.clear();
    _favorites.clear();
    _followGroups = const FollowGroups.empty();
    _followStates.clear();
    _followChecks = {};
    _syncMeta = const SyncMeta();
    _userSettings = {};
    if (_configurationError != null) return;
    final id = _current;
    _userSettings = await _readMap(_userFile(id, 'settings'));
    try {
      _followGroups = FollowGroups.fromJson(_userSettings['followGroups']);
    } on FormatException {
      _userSettings.remove('followGroups');
    }
    final history = await _readFile(
      _userFile(id, 'history'),
      decode: _decodeHistory,
    );
    if (history is Map<String, WatchEntry>) {
      _history.addAll(history);
    }
    for (final row in _rows(await _readFile(_userFile(id, 'favorites')))) {
      try {
        final drama = Drama.fromJson(row);
        _favorites[drama.id] = drama;
      } catch (_) {}
    }
    final states = _map(await _readFile(_userFile(id, 'followStates')));
    for (final drama in _favorites.values) {
      try {
        _followStates[drama.id] = FollowState.fromJson(
          Map<String, dynamic>.from(states[drama.id] as Map),
        );
      } catch (_) {
        _followStates[drama.id] = FollowState.initial(drama);
      }
    }
    final checks = _map(await _readFile(_userFile(id, 'followChecks')));
    for (final entry in checks.entries) {
      try {
        _followChecks[entry.key] = FollowCheck.fromJson(entry.value);
      } catch (_) {}
    }
    try {
      _syncMeta = SyncMeta.fromJson(await _readFile(_userFile(id, 'syncMeta')));
    } catch (_) {
      _syncMeta = const SyncMeta();
    }
  }

  static List<LocalProfile> _readProfiles(dynamic records) {
    final profiles = (records as List)
        .map(
          (row) => LocalProfile.fromJson(Map<String, dynamic>.from(row as Map)),
        )
        .toList();
    if (profiles.isEmpty ||
        profiles.length > _maxProfiles ||
        profiles.map((profile) => profile.id).toSet().length !=
            profiles.length ||
        profiles.where((profile) => profile.admin).length != 1 ||
        (profiles.length > 1 &&
            !profiles.firstWhere((profile) => profile.admin).protected)) {
      throw FormatException(tr('用户配置无效'));
    }
    return profiles;
  }

  void _block(String message) {
    _configurationError = message;
    _locked = true;
    _profiles = [
      LocalProfile(id: 'default', name: tr('配置待恢复'), download: false),
    ];
    _current = 'default';
    _forceLogin = null;
    _history.clear();
    _historyRows.clear();
    _favorites.clear();
    _followGroups = const FollowGroups.empty();
    _followStates.clear();
    _followChecks = {};
    _syncMeta = const SyncMeta();
    _userSettings = {};
    _epoch++;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void addSyncListener(void Function(bool immediate) listener) {
    _syncListeners.add(listener);
  }

  void removeSyncListener(void Function(bool immediate) listener) {
    _syncListeners.remove(listener);
  }

  void _notifySync({required bool immediate}) {
    if (_disposed) return;
    for (final listener in List.of(_syncListeners)) {
      listener(immediate);
    }
  }

  void sourcesChanged() => _notify();

  ({Map<String, int> follows, Map<String, int> history})
  missingSourceRecords() {
    Map<String, int> count(Iterable<String> sources) {
      final counts = <String, int>{};
      for (final source in sources) {
        if (!SourceSite.isAvailable(source)) {
          counts[source] = (counts[source] ?? 0) + 1;
        }
      }
      return counts;
    }

    if (locked) return (follows: const {}, history: const {});
    return (
      follows: count(_favorites.values.map((drama) => drama.source)),
      history: count(_history.values.map((entry) => entry.drama.source)),
    );
  }

  Future<void> _write(String name, Object? value, {bool flush = true}) async {
    try {
      if (flush) {
        await files.write(name, value);
      } else {
        await files.writeUnflushed(name, value);
      }
    } catch (_) {
      throw StateError(tr('未能保存，原有记录已保留；请检查存储空间和权限后重试'));
    }
  }

  String? get configurationError => _configurationError;
  List<LocalProfile> get profiles => List.unmodifiable(_profiles);
  LocalProfile get profile =>
      _profiles.firstWhere((profile) => profile.id == _current);
  bool get locked => _locked || _configurationError != null;
  int get profileEpoch => _epoch;
  ValueListenable<bool> get backupRestoring => _backupRestoring;
  Set<String> get _webDavRestorePausedProfiles =>
      _list(_settings[_webDavRestorePauseKey]).whereType<String>().toSet();
  bool get webDavSyncPausedAfterRestore =>
      _webDavRestorePausedProfiles.contains(_current);

  Future<void> clearWebDavRestorePause({required bool Function() isCurrent}) =>
      _queue(() async {
        if (!isCurrent() || !webDavSyncPausedAfterRestore) return;
        final paused = _webDavRestorePausedProfiles..remove(_current);
        final settings = {
          ..._settings,
          _webDavRestorePauseKey: paused.toList(),
        };
        await _write(_settingsFile, settings);
        _settings = settings;
        _notify();
      });

  Future<T> runSyncUpload<T>(Future<T> Function() upload) async {
    if (_backupRestoring.value) throw StateError(tr('正在恢复备份，暂不能同步'));
    final done = Completer<void>();
    _syncUploads.add(done.future);
    try {
      return await upload();
    } finally {
      _syncUploads.remove(done.future);
      done.complete();
    }
  }

  bool get forceLogin {
    if (_configurationError != null) return true;
    final admin = _profiles.firstWhere((profile) => profile.admin);
    return _forceLogin ?? admin.protected;
  }

  bool get canDownload => !locked && (profile.admin || profile.download);
  bool get canBrowse => !locked && (profile.admin || profile.browse);
  bool get canManageOtherFollows =>
      !locked && profile.admin && _profiles.any((profile) => !profile.admin);
  bool get adminProtected =>
      _profiles.firstWhere((profile) => profile.admin).protected;

  Future<void> verifyAdmin(String pin) => _queue(
    () => _checkPin(_profiles.firstWhere((profile) => profile.admin), pin),
  );

  Future<List<String>> eraseAll(Future<List<String>> Function() wipe) async {
    var leftover = const <String>[];
    await _queue(() async {
      _requireAdmin();
      leftover = await wipe();
      _erased = true;
      await preferences.clear();
    });
    return leftover;
  }

  bool allowsSource(String source) =>
      !locked &&
      (source == linkSourceId ||
          SourceSite.isAvailable(source) &&
              profile.allows(source) &&
              sourceEnabled(source));
  List<SourceSite> get sources =>
      SourceSite.values.where((site) => allowsSource(site.id)).toList();
  Iterable<SourceSite> get catalogSources => sources.where(showInCatalog);

  bool showInCatalog(SourceSite site) =>
      !site.liveOnly &&
      !sourceGroupHidden(site.group) &&
      (site.group != 'netdisk' || _netdiskReady);

  bool _netdiskReady = false;

  void updateNetdiskReady(bool ready) {
    if (_netdiskReady == ready) return;
    _netdiskReady = ready;
    _notify();
  }

  List<SourceSite> get permittedSources => [
    for (final site in SourceSite.values)
      if (!locked && profile.allows(site.id)) site,
  ];

  bool sourceEnabled(String source) => switch (_settings['sourceSwitches']) {
    final Map switches when switches[source] is bool =>
      switches[source] as bool,
    _ => !source.startsWith('tvbox_') || !SourceSite.isAdult(source),
  };

  bool sourceGroupHidden(String group) =>
      switch (_settings['hiddenSourceGroups']) {
        final Map hidden when hidden[group] is bool => hidden[group] as bool,
        _ => false,
      };

  String sourceNetworkMode(String source) =>
      switch (_settings['sourceNetworkModes']) {
        final Map modes when modes[source] is String => modes[source] as String,
        _ => 'follow',
      };

  Future<void> setSourceNetworkMode(String source, String mode) {
    final epoch = _epoch;
    return _queue(() async {
      if (epoch != _epoch) throw StateError('当前用户已变更，请重试');
      final next = {..._map(_settings['sourceNetworkModes'])};
      if (mode == 'follow' || mode.isEmpty) {
        next.remove(source);
      } else {
        next[source] = mode;
      }
      await _saveSettings({..._settings, 'sourceNetworkModes': next});
    });
  }

  /// 用户自定义的分组列表（有序，可新增/重命名/删除）。
  List<String> get sourceGroups => switch (_settings['sourceGroups']) {
    final List list => [
      for (final item in list)
        if (item is String && item.trim().isNotEmpty) item.trim(),
    ],
    _ => const [],
  };

  Map<String, Object?> get _sourceGroupIds => _map(_settings['sourceGroupIds']);

  Future<void> setSourceGroups(List<String> groups) {
    final epoch = _epoch;
    return _queue(() async {
      if (epoch != _epoch) throw StateError('当前用户已变更，请重试');
      final cleaned = {
        for (final name in groups.map((item) => item.trim()))
          if (name.isNotEmpty) name,
      }.toList();
      final previous = sourceGroups;
      final removed = previous
          .where((name) => !cleaned.contains(name))
          .toList();
      final added = cleaned.where((name) => !previous.contains(name)).toList();
      final renamed =
          removed.length == 1 &&
          added.length == 1 &&
          previous.indexOf(removed.single) == cleaned.indexOf(added.single);
      final ids = _sourceGroupIds;
      for (final name in previous) {
        if (!ids.containsValue(name)) ids['legacy:$name'] = name;
      }
      final assignments = _map(_settings['sourceGroupOf']);
      if (renamed) {
        ids.updateAll(
          (_, name) => name == removed.single ? added.single : name,
        );
        assignments.updateAll(
          (_, name) => name == removed.single ? added.single : name,
        );
      } else {
        ids.removeWhere((_, name) => removed.contains(name));
        assignments.removeWhere((_, name) => removed.contains(name));
      }
      for (final (index, name) in cleaned.indexed) {
        if (!ids.containsValue(name)) {
          ids['${DateTime.now().microsecondsSinceEpoch}-$index'] = name;
        }
      }
      await _saveSettings({
        ..._settings,
        'sourceGroups': cleaned,
        'sourceGroupIds': ids,
        'sourceGroupOf': assignments,
      });
    });
  }

  String _catalogGroupName(SourceSite site) {
    final assigned = sourceGroupOf(site.id).trim();
    if (assigned.isNotEmpty) return assigned;
    final backend = site.groupLabel.trim();
    final name = backend.isEmpty ? site.group.trim() : backend;
    return name.length > 8 ? name.substring(0, 8) : name;
  }

  List<String> get explorationSourceGroups => canBrowse
      ? {
          for (final site in catalogSources)
            if (_catalogGroupName(site) case final name when name.isNotEmpty)
              name,
          ...sourceGroups,
        }.toList()
      : const [];

  Iterable<SourceSite> explorationSourceGroupMembers(String name) =>
      !canBrowse || name.isEmpty
      ? const []
      : catalogSources.where((site) => _catalogGroupName(site) == name);

  String? explorationRuleSourceGroup(ExplorationRule rule) {
    if (rule.sourceGroupId.isEmpty) return rule.sourceGroupName;
    return _sourceGroupIds[rule.sourceGroupId] as String? ??
        (rule.sourceGroupId == 'legacy:${rule.sourceGroupName}' &&
                sourceGroups.contains(rule.sourceGroupName) &&
                !_sourceGroupIds.containsValue(rule.sourceGroupName)
            ? rule.sourceGroupName
            : null);
  }

  List<SourceSite> sourcesForExplorationRule(ExplorationRule rule) {
    if (!canBrowse) return const [];
    if (rule.kind == ExplorationRuleKind.sourceGroup) {
      final name = explorationRuleSourceGroup(rule);
      return name == null
          ? const []
          : explorationSourceGroupMembers(name).toList();
    }
    return catalogSources.where((site) => site.id == rule.sourceId).toList();
  }

  bool isExplorationRuleEligible(ExplorationRule rule) =>
      sourcesForExplorationRule(rule).isNotEmpty;

  List<ExplorationGroup> get eligibleExplorationGroups => [
    for (final group in explorationPreferences.groups)
      if (group.rules.any(isExplorationRuleEligible)) group,
  ];

  ExplorationGroup? get eligibleExplorationGroup {
    final groups = eligibleExplorationGroups;
    final selected = explorationPreferences.selectedGroupId;
    return groups.where((group) => group.id == selected).firstOrNull ??
        groups.firstOrNull;
  }

  /// 用户给站源手工指定的分组名；空表示跟随后端。
  String sourceGroupOf(String source) => switch (_settings['sourceGroupOf']) {
    final Map groups when groups[source] is String => groups[source] as String,
    _ => '',
  };

  /// 发现页陈列方式。
  ExploreLayout exploreLayout(String source) {
    final layouts = _map(_settings['sourceExploreLayouts']);
    return ExploreLayout.byName(layouts[source] ?? _settings['exploreLayout']);
  }

  int exploreLayoutColumns(ExploreLayout layout) =>
      switch (_settings[layout.columnsKey]) {
        final int value when value >= 2 && value <= 8 => value,
        final num value when value >= 2 && value <= 8 => value.toInt(),
        _ => 0,
      };

  /// 标题行数；按模块与布局分别记忆，null 表示自动，0 表示隐藏。
  int? exploreTitleLines(String source, ExploreLayout layout) {
    final perSource = _map(_map(_settings['sourceExploreTitleLines'])[source]);
    return switch (perSource[layout.name]) {
      'hidden' => 0,
      final num value
          when value >= 1 && value <= ExploreLayout.maxManualTitleLines =>
        value.toInt(),
      _ => null,
    };
  }

  Future<void> setExploreLayout(String source, ExploreLayout layout) {
    final epoch = _epoch;
    return _queue(() async {
      if (epoch != _epoch) throw StateError('当前用户已变更，请重试');
      await _saveSettings({
        ..._settings,
        'sourceExploreLayouts': {
          ..._map(_settings['sourceExploreLayouts']),
          source: layout.name,
        },
      });
    });
  }

  Future<void> setExploreColumns(ExploreLayout layout, int value) {
    final key = layout.columnsKey;
    if (key == null) return Future.value();
    final epoch = _epoch;
    return _queue(() async {
      if (epoch != _epoch) throw StateError('当前用户已变更，请重试');
      final next = {..._settings};
      if (value >= 2 && value <= 8) {
        next[key] = value;
      } else {
        next.remove(key);
      }
      await _saveSettings(next);
    });
  }

  Future<void> setExploreTitleLines(
    String source,
    ExploreLayout layout,
    int? value,
  ) {
    final epoch = _epoch;
    return _queue(() async {
      if (epoch != _epoch) throw StateError('当前用户已变更，请重试');
      final all = _map(_settings['sourceExploreTitleLines']);
      final perSource = {..._map(all[source])};
      if (value != null &&
          value >= 0 &&
          value <= ExploreLayout.maxManualTitleLines) {
        perSource[layout.name] = value == 0 ? 'hidden' : value;
      } else {
        perSource.remove(layout.name);
      }
      if (perSource.isEmpty) {
        all.remove(source);
      } else {
        all[source] = perSource;
      }
      final next = {..._settings};
      if (all.isEmpty) {
        next.remove('sourceExploreTitleLines');
      } else {
        next['sourceExploreTitleLines'] = all;
      }
      await _saveSettings(next);
    });
  }

  List<String> get moduleMirrors {
    final stored = _settings['moduleMirrors'];
    if (stored is List) return _cleanModuleMirrors(stored);
    return _cleanModuleMirrors([_settings['moduleMirror']]);
  }

  List<String> _cleanModuleMirrors(Iterable<Object?> addresses) => [
    ...{
      for (final address in addresses.whereType<String>())
        if (address.trim().isNotEmpty) address.trim(),
    },
  ];

  bool get introExpanded => _settings['introExpanded'] == true;

  Future<void> setIntroExpanded(bool value) {
    final epoch = _epoch;
    return _queue(() async {
      if (epoch != _epoch) throw StateError('当前用户已变更，请重试');
      await _saveSettings({..._settings, 'introExpanded': value});
    });
  }

  bool get commentsCollapsed => _settings['commentsCollapsed'] == true;

  Future<void> setCommentsCollapsed(bool value) {
    final epoch = _epoch;
    return _queue(() async {
      if (epoch != _epoch) throw StateError('当前用户已变更，请重试');
      await _saveSettings({..._settings, 'commentsCollapsed': value});
    });
  }

  String get officialModuleMirror =>
      switch (_settings['officialModuleMirror']) {
        final String address => address.trim(),
        _ => '',
      };

  Future<void> setOfficialModuleMirror(String address) {
    final epoch = _epoch;
    return _queue(() async {
      _requireAdmin();
      if (epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
      final next = {..._settings};
      final cleaned = address.trim();
      if (cleaned.isEmpty) {
        next.remove('officialModuleMirror');
      } else {
        next['officialModuleMirror'] = cleaned;
      }
      await _saveSettings(next);
    });
  }

  Future<void> setModuleMirrors(List<String> addresses) {
    final epoch = _epoch;
    final cleaned = _cleanModuleMirrors(addresses);
    return _queue(() async {
      _requireAdmin();
      if (epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
      final next = {..._settings, 'moduleMirrors': cleaned};
      next.remove('moduleMirror');
      await _saveSettings(next);
    });
  }

  Future<void> setSourceGroupOf(String source, String group) {
    final epoch = _epoch;
    return _queue(() async {
      if (epoch != _epoch) throw StateError('当前用户已变更，请重试');
      final next = {..._map(_settings['sourceGroupOf'])};
      if (group.trim().isEmpty) {
        next.remove(source);
      } else {
        next[source] = group.trim();
      }
      await _saveSettings({..._settings, 'sourceGroupOf': next});
    });
  }

  Future<void> setSourceEnabled(String source, bool enabled) {
    if (!SourceSite.isAvailable(source)) {
      return Future.error(StateError(tr('站源无效')));
    }
    final epoch = _epoch;
    return _queue(() async {
      _requireAdmin();
      if (epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
      final switches = {..._map(_settings['sourceSwitches']), source: enabled};
      await _saveSettings({..._settings, 'sourceSwitches': switches});
    });
  }

  Future<void> setSourceGroupHidden(String group, bool hidden) {
    final epoch = _epoch;
    return _queue(() async {
      _requireAdmin();
      if (epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
      final next = {..._map(_settings['hiddenSourceGroups']), group: hidden};
      await _saveSettings({..._settings, 'hiddenSourceGroups': next});
    });
  }

  List<String> get sourceOrder =>
      _list(_settings['sourceOrder']).whereType<String>().toList();

  Future<void> setSourceOrder(List<String> order) {
    if (order.any((id) => !validSourceId(id))) {
      return Future.error(StateError(tr('站源无效')));
    }
    final epoch = _epoch;
    return _queue(() async {
      _requireAdmin();
      if (epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
      final merged = {...order, ...sourceOrder}.toList();
      await _saveSettings({..._settings, 'sourceOrder': merged});
    });
  }

  List<String> _restoredModules = const [];

  List<String> takeRestoredModules() {
    final modules = _restoredModules;
    _restoredModules = const [];
    return modules;
  }

  Map<String, FollowCheck> get followChecks => Map.of(_followChecks);

  Future<void> saveFollowChecks(
    Map<String, FollowCheck> checks, {
    required int epoch,
  }) => _queue(() async {
    if (locked || epoch != _epoch) return;
    final kept = {
      for (final entry in checks.entries)
        if (_favorites.containsKey(entry.key)) entry.key: entry.value,
    };
    await _write(_userFile(_current, 'followChecks'), {
      for (final entry in kept.entries) entry.key: entry.value.toJson(),
    });
    _followChecks = kept;
  });

  List<WatchEntry> get history =>
      _history.values
          .where((entry) => allowsSource(entry.drama.source))
          .toList()
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  List<Drama> get favorites => _favorites.values
      .where((drama) => allowsSource(drama.source))
      .toList()
      .reversed
      .toList();
  WatchEntry? watched(String id) {
    final entry = _history[id];
    return entry != null && allowsSource(entry.drama.source) ? entry : null;
  }

  bool isFavorite(String id) =>
      _favorites[id] != null && allowsSource(_favorites[id]!.source);
  FollowState? following(String id) =>
      isFavorite(id) ? _followStates[id] : null;

  FollowGroups get followGroups =>
      locked ? const FollowGroups.empty() : _followGroups;

  String followGroupOf(String id) {
    final group = _followStates[id]?.groupId;
    if (group == null ||
        !_followGroups.names.containsKey(group) ||
        !isFavorite(id)) {
      return '';
    }
    return group;
  }

  Future<void> updateFollowGroups(
    FollowGroups Function(FollowGroups) update, {
    required int epoch,
  }) => _queue(() async {
    if (locked || epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
    final next = update(_followGroups);
    final settings = {..._userSettings, 'followGroups': next.toJson()};
    await _write(_userFile(_current, 'settings'), settings);
    _userSettings = settings;
    _followGroups = next;
    _notify();
    _notifySync(immediate: true);
  });

  Future<void> assignFollowGroups(
    Map<String, String> changes, {
    required int epoch,
    Map<String, String>? previous,
  }) => _queue(() async {
    if (locked || epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
    final states = Map.of(_followStates);
    final now = DateTime.now().millisecondsSinceEpoch;
    var changed = false;
    for (final entry in changes.entries) {
      final id = entry.key;
      final group = entry.value;
      final state = following(id);
      final current = followGroupOf(id);
      if (state == null || previous != null && previous[id] != current) {
        throw StateError(tr('片库已变更，请重新选择'));
      }
      if (group.isNotEmpty && !_followGroups.names.containsKey(group)) {
        throw StateError(tr('分组已变更，请重试'));
      }
      if (group == current) continue;
      states[id] = state.copyWith(
        groupId: group,
        groupChangedAt: max(
          now,
          max(state.groupChangedAt + 1, _syncMeta.favoriteUpdatedAt[id] ?? 0),
        ),
      );
      changed = true;
    }
    if (!changed) return;
    await _saveStates(states);
    _notify();
    _notifySync(immediate: true);
  });

  bool _flag(String key, bool fallback) => switch (_settings[key]) {
    final bool value => value,
    _ => fallback,
  };

  String get displayMode {
    final value = _settings['displayMode'];
    return _displayModes.contains(value) ? value as String : 'auto';
  }

  String get themeMode {
    final value = _settings['themeMode'];
    return _themeModes.contains(value) ? value as String : 'system';
  }

  ThemeChoice get themeChoice => switch (themeMode) {
    'light' => ThemeChoice.light,
    'dark' => pureBlack ? ThemeChoice.black : ThemeChoice.dark,
    _ => ThemeChoice.system,
  };

  String get language {
    final value = _settings['language'];
    return _languages.contains(value) ? value as String : 'zh';
  }

  bool get followSystemColor => _flag('followSystemColor', true);
  ThemeColor get themeColor =>
      ThemeColor.byName(_settings['themeColor']) ?? ThemeColor.orange;
  DesktopCardSize get desktopCardSize => DesktopCardSize.values.firstWhere(
    (size) => size.name == _settings['desktopCardSize'],
    orElse: () => DesktopCardSize.standard,
  );
  bool get sideBarExpanded => preferences.getBool('sideBarExpanded') ?? true;
  bool get playerWide => preferences.getBool('playerWide') ?? false;
  double get playerVolume => preferences.getDouble('playerVolume') ?? 100;
  ({double left, double top, double extent})? get miniWindow {
    final values = preferences
        .getString('miniWindow')
        ?.split(',')
        .map(double.tryParse)
        .toList();
    if (values == null || values.length != 3 || values.contains(null)) {
      return null;
    }
    return (left: values[0]!, top: values[1]!, extent: values[2]!);
  }

  bool get televisionKeyboard => _flag('televisionKeyboard', false);
  bool get followTab => _flag('followTab', true);
  bool get historyTab => _flag('historyTab', true);
  bool get mineHistory => _flag('mineHistory', false);
  bool get parseTab => _flag('parseTab', false);
  bool get liveTab => _flag('liveTab', false);
  String get downloadLayout => switch (_settings['downloadLayout']) {
    final String mode when downloadLayouts.contains(mode) => mode,
    _ => 'portrait',
  };
  bool get exploreBanner => _flag('exploreBanner', true);
  bool get exploreContinueWatching =>
      _flag('exploreContinueWatching', exploreBanner);
  bool get searchWideLayout => _flag('searchWideLayout', false);
  HistoryLayout get historyLayout => switch (_settings['historyLayout']) {
    'portrait' => HistoryLayout.portrait,
    'wide' => HistoryLayout.wide,
    'waterfall' => HistoryLayout.waterfall,
    _ =>
      _flag('historyWideLayout', false)
          ? HistoryLayout.wide
          : HistoryLayout.portrait,
  };

  bool hideExploreGridSubtitle(String source) {
    final hidden = _map(_settings['sourceGridSubtitleHidden']);
    final value = hidden[source];
    if (value is bool) return value;
    return _flag('hideExploreGridSubtitle', true);
  }

  bool get pureBlack => _flag('pureBlack', false);
  bool get frameKeepAlive => _flag('frameKeepAlive', false);
  InterfaceSkin get interfaceSkin =>
      _resolveSkin(_settings['interfaceSkin'], _settings['frostedSkin']);
  bool get frostedSkin => interfaceSkin == InterfaceSkin.glass;
  DockPreferences get dockPreferences => DockPreferences.fromJson(
    Map<String, dynamic>.from(_map(_settings['dock'])),
  );
  HeaderPreferences get headerPreferences => HeaderPreferences.fromJson(
    Map<String, dynamic>.from(_map(_settings['header'])),
  );
  bool get blurCoversButton => _flag('blurCoversButton', false);
  String get blurCoversLaunch => switch (_settings['blurCoversLaunch']) {
    final String mode when coverBlurLaunchModes.containsKey(mode) => mode,
    _ => switch (_settings['blurCoversOnLaunch']) {
      true => 'all',
      false => 'off',
      _ => 'adult',
    },
  };
  bool get blurAllCovers => _flag('blurAllCovers', true);
  String get coverBlurMode =>
      blurCoversButton ? _coverBlurOverride ?? blurCoversLaunch : 'off';
  bool get autoExport => _flag('exportAfterDownload', false);
  String? get windowsAutoExportDirectory =>
      switch (_settings['windowsAutoExportDirectory']) {
        final String directory when _isWindowsExportDirectory(directory) =>
          directory,
        _ => null,
      };
  bool get windowsAutoExport =>
      windowsAutoExportDirectory != null && _flag('windowsAutoExport', false);
  bool get deleteAfterAutoExport => _flag('deleteAfterAutoExport', false);
  bool get deleteAfterManualExport => _flag('deleteAfterManualExport', false);
  int get acceptedTerms => switch (_settings['acceptedTerms']) {
    final int version => version,
    _ => 0,
  };
  String get ignoredUpdate => switch (_settings['ignoredUpdate']) {
    final String version => version,
    _ => '',
  };

  String get source {
    if (locked) return '';
    final value = _userSettings['source'];
    final candidates = catalogSources;
    return candidates.any((site) => site.id == value)
        ? value as String
        : candidates.firstOrNull?.id ?? '';
  }

  /// 站源面板上次停留的分段（''/builtin/tvbox/netdisk）。
  String get sourceGroup => switch (_userSettings['sourceGroup']) {
    final String value => value,
    _ => '',
  };

  ExplorationPreferences get explorationPreferences => locked
      ? const ExplorationPreferences()
      : ExplorationPreferences.fromJson(_map(_userSettings['exploration']));

  HomePanelPreferences get homePanelPreferences =>
      !canBrowse || _disposed || _erased
      ? const HomePanelPreferences.disabled()
      : HomePanelPreferences.fromJson(_userSettings['homePanel']);

  DownloadPreferences get downloadPreferences {
    if (locked) return const DownloadPreferences();
    try {
      return DownloadPreferences.fromJson(
        Map<String, dynamic>.from(_userSettings['downloadPreferences'] as Map),
      );
    } catch (_) {
      return const DownloadPreferences();
    }
  }

  bool get autoSkipCredits =>
      !locked && _userSettings['autoSkipCredits'] == true;

  ({Duration? intro, Duration? outro}) creditsFor(String drama) {
    final saved = locked ? null : _userSettings['credits'];
    final points = saved is Map ? saved[drama] : null;
    Duration? point(String key) {
      final value = points is Map ? points[key] : null;
      return value is int && value > 0 ? Duration(milliseconds: value) : null;
    }

    return (intro: point('intro'), outro: point('outro'));
  }

  Future<void> setAutoSkipCredits(bool value) =>
      _userSetting('autoSkipCredits', value);

  Future<void> setCreditPoint(
    String drama, {
    required bool intro,
    Duration? point,
  }) {
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
      final saved = _map(_userSettings['credits']);
      final points = _map(saved[drama]);
      final key = intro ? 'intro' : 'outro';
      if (point == null) {
        points.remove(key);
      } else {
        points[key] = point.inMilliseconds;
      }
      if (points.isEmpty) {
        saved.remove(drama);
      } else {
        saved[drama] = points;
      }
      final settings = {..._userSettings, 'credits': saved};
      await _write(_userFile(_current, 'settings'), settings);
      _userSettings = settings;
      _notify();
    });
  }

  PlaybackPreferences get playbackPreferences {
    if (locked) return const PlaybackPreferences();
    try {
      return PlaybackPreferences.fromJson(
        Map<String, dynamic>.from(_userSettings['playback'] as Map),
      );
    } catch (_) {
      return const PlaybackPreferences();
    }
  }

  List<String> get recentSearches {
    if (locked) return const [];
    return _list(
      _userSettings['recentSearches'],
    ).whereType<String>().take(webDavMaxRecentSearches).toList();
  }

  Future<void> _saveSettings(
    Map<String, Object?> settings, {
    bool resetCoverBlur = false,
  }) async {
    await _write(_settingsFile, settings);
    _settings = settings;
    if (resetCoverBlur) _coverBlurOverride = null;
    SourceSite.arrange(sourceOrder);
    _notify();
  }

  Future<void> _setting(String key, Object value) =>
      _queue(() => _saveSettings({..._settings, key: value}));

  Future<void> _userSetting(String key, Object value) =>
      _updateUserSetting(key, () => value);

  Future<void> _updateUserSetting(String key, Object Function() update) {
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
      final settings = {..._userSettings, key: update()};
      await _write(_userFile(_current, 'settings'), settings);
      _userSettings = settings;
      _notify();
    });
  }

  Map<String, Object?> get liveLibrary =>
      locked ? const {} : _map(_userSettings['liveLibrary']);

  void _checkRecordingOwner(String userId, int epoch) {
    if (_disposed ||
        _erased ||
        _current != userId ||
        epoch != _epoch ||
        !canBrowse ||
        !canDownload) {
      throw StateError(tr('当前用户已变更，请重试'));
    }
  }

  Future<Object?> readLiveRecordingIndex(String userId, int epoch) async {
    Object? index;
    await _queue(() async {
      _checkRecordingOwner(userId, epoch);
      index = await files.read(_userFile(userId, 'liveRecordingIndex'));
    });
    _checkRecordingOwner(userId, epoch);
    return index;
  }

  Future<void> writeLiveRecordingIndex(
    String userId,
    int epoch,
    Object? value,
  ) => _queue(() async {
    _checkRecordingOwner(userId, epoch);
    await _write(_userFile(userId, 'liveRecordingIndex'), value);
  });

  Future<void> updateLiveLibrary(
    Map<String, Object?> Function(Map<String, Object?>) update,
  ) {
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) throw StateError('当前用户已变更，请重试');
      final previous = liveLibrary;
      final next = update({...previous});
      final settings = {..._userSettings, 'liveLibrary': next};
      await _write(_userFile(_current, 'settings'), settings);
      _userSettings = settings;
      _notify();
      if (const [
        'favorites',
        'imports',
        'history',
        'channelOrganization',
      ].any((key) => !identical(next[key], previous[key]))) {
        _notifySync(immediate: false);
      }
    });
  }

  int _nextSearchTimestamp() {
    final latest = [
      _syncMeta.searchClearedAt,
      ..._syncMeta.searchUpdatedAt.values,
      ..._syncMeta.searchDeletedAt.values,
    ].fold(0, (previous, value) => value > previous ? value : previous);
    final now = DateTime.now().millisecondsSinceEpoch;
    return now > latest ? now : latest + 1;
  }

  Future<void> _writeRecentSearches(
    List<String> searches,
    SyncMeta meta,
  ) async {
    final settings = {..._userSettings, 'recentSearches': searches};
    await _write(_userFile(_current, 'settings'), settings);
    await _saveSyncMeta(meta, searches: searches);
    _userSettings = settings;
    _notify();
    _notifySync(immediate: true);
  }

  Future<void> rememberSearch(String text) {
    final query = text.trim();
    if (query.isEmpty || query.runes.length > webDavMaxSearchRunes) {
      return Future.value();
    }
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) return;
      final key = recentSearchKey(query);
      final entries = [
        query,
        ...recentSearches.where((entry) => recentSearchKey(entry) != key),
      ].take(webDavMaxRecentSearches).toList();
      final deleted = Map<String, int>.of(_syncMeta.searchDeletedAt)
        ..remove(key);
      await _writeRecentSearches(
        entries,
        _syncMeta.copyWith(
          searchUpdatedAt: {
            ..._syncMeta.searchUpdatedAt,
            key: _nextSearchTimestamp(),
          },
          searchDeletedAt: deleted,
        ),
      );
    });
  }

  Future<void> clearRecentSearches() {
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
      await _writeRecentSearches(
        const [],
        _syncMeta.copyWith(
          searchUpdatedAt: const {},
          searchDeletedAt: const {},
          searchClearedAt: _nextSearchTimestamp(),
        ),
      );
    });
  }

  Future<void> forgetSearch(String query) {
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
      final current = recentSearches;
      final key = recentSearchKey(query);
      final entries = current
          .where((entry) => recentSearchKey(entry) != key)
          .toList();
      if (entries.length == current.length) return;
      final updated = Map<String, int>.of(_syncMeta.searchUpdatedAt)
        ..remove(key);
      await _writeRecentSearches(
        entries,
        _syncMeta.copyWith(
          searchUpdatedAt: updated,
          searchDeletedAt: {
            ..._syncMeta.searchDeletedAt,
            key: _nextSearchTimestamp(),
          },
        ),
      );
    });
  }

  Future<void> setForceLogin(bool value) => _queue(() async {
    _requireAdmin();
    await _saveUsers(_profiles, _current, value);
    _forceLogin = value;
    _notify();
  });

  Future<void> setSource(String value) {
    if (!allowsSource(value)) {
      return Future.error(StateError(tr('当前用户没有此站源权限')));
    }
    return _userSetting('source', value);
  }

  Future<void> setSourceGroup(String value) =>
      _userSetting('sourceGroup', value);

  Future<void> setDisplayMode(String value) => _displayModes.contains(value)
      ? _setting('displayMode', value)
      : Future.value();
  Future<void> setThemeMode(String value) => _themeModes.contains(value)
      ? _setting('themeMode', value)
      : Future.value();

  Future<void> setThemeChoice(ThemeChoice choice) => _queue(() async {
    if (themeMode == choice.mode && pureBlack == choice.pureBlack) return;
    await _saveSettings({
      ..._settings,
      'themeMode': choice.mode,
      'pureBlack': choice.pureBlack,
    });
  });

  Future<void> setLanguage(String value) =>
      _languages.contains(value) ? _setting('language', value) : Future.value();
  Future<void> setFollowSystemColor(bool value) =>
      _setting('followSystemColor', value);
  Future<void> setThemeColor(ThemeColor value) =>
      _setting('themeColor', value.name);
  Future<void> setDesktopCardSize(DesktopCardSize size) =>
      _setting('desktopCardSize', size.name);
  Future<void> setSideBarExpanded(bool value) => _queue(() async {
    await preferences.setBool('sideBarExpanded', value);
    _notify();
  });
  Future<void> setPlayerWide(bool value) => _queue(() async {
    await preferences.setBool('playerWide', value);
    _notify();
  });
  Future<void> setPlayerVolume(double value) =>
      _queue(() => preferences.setDouble('playerVolume', value));
  Future<void> setMiniWindow(
    ({double left, double top, double extent}) value,
  ) => _queue(
    () => preferences.setString(
      'miniWindow',
      '${value.left},${value.top},${value.extent}',
    ),
  );
  Future<void> setTelevisionKeyboard(bool value) =>
      _setting('televisionKeyboard', value);
  Future<void> setFollowTab(bool value) => _setting('followTab', value);
  Future<void> setHistoryTab(bool value) => _setting('historyTab', value);
  Future<void> setMineHistory(bool value) => _setting('mineHistory', value);
  Future<void> setParseTab(bool value) => _setting('parseTab', value);
  Future<void> setLiveTab(bool value) => _setting('liveTab', value);
  Future<void> setDownloadLayout(String value) =>
      downloadLayouts.contains(value)
      ? _setting('downloadLayout', value)
      : Future.value();
  Future<void> setExploreBanner(bool value) => _queue(
    () => _saveSettings({
      ..._settings,
      'exploreBanner': value,
      'exploreContinueWatching': exploreContinueWatching,
    }),
  );
  Future<void> setExploreContinueWatching(bool value) =>
      _setting('exploreContinueWatching', value);
  Future<void> setSearchWideLayout(bool value) =>
      _setting('searchWideLayout', value);
  Future<void> setHistoryLayout(HistoryLayout value) =>
      _setting('historyLayout', value.name);
  Future<void> setHideExploreGridSubtitle(String source, bool value) {
    final epoch = _epoch;
    return _queue(() async {
      if (epoch != _epoch) throw StateError('当前用户已变更，请重试');
      final hidden = _map(_settings['sourceGridSubtitleHidden']);
      final next = {...hidden, source: value};
      await _saveSettings({..._settings, 'sourceGridSubtitleHidden': next});
    });
  }

  Future<void> setPureBlack(bool value) => _setting('pureBlack', value);
  Future<void> setFrameKeepAlive(bool value) =>
      _setting('frameKeepAlive', value);
  Future<void> setInterfaceSkin(InterfaceSkin skin) {
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
      final fields = _skinSettings(skin);
      if (fields.entries.every(
        (entry) => _settings[entry.key] == entry.value,
      )) {
        return;
      }
      await _saveSettings({..._settings, ...fields});
    });
  }

  Future<void> setFrostedSkin(bool value) =>
      setInterfaceSkin(value ? InterfaceSkin.glass : InterfaceSkin.classic);
  Future<void> setDockPreferences(DockPreferences value) =>
      _setting('dock', value.toJson());
  Future<void> updateDockPreferences(
    DockPreferences Function(DockPreferences) update,
  ) {
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
      final next = update(dockPreferences);
      await _saveSettings({..._settings, 'dock': next.toJson()});
    });
  }

  Future<void> setVisibleDockOrder(List<String> order) {
    final visible = order.toSet();
    return updateDockPreferences((prefs) {
      final names = visible.toList();
      var index = 0;
      final next = [
        for (final name in prefs.order.toSet())
          if (visible.contains(name)) names[index++] else name,
        ...names.skip(index),
      ];
      return prefs.copyWith(order: next);
    });
  }

  Future<void> setHeaderPreferences(HeaderPreferences value) =>
      _setting('header', value.toJson());
  Future<void> _setCoverBlurSetting(String key, Object value) => _queue(
    () => _saveSettings({..._settings, key: value}, resetCoverBlur: true),
  );

  Future<void> setBlurCoversButton(bool value) =>
      _setCoverBlurSetting('blurCoversButton', value);
  Future<void> setBlurCoversLaunch(String value) =>
      coverBlurLaunchModes.containsKey(value)
      ? _setCoverBlurSetting('blurCoversLaunch', value)
      : Future.value();
  Future<void> setBlurAllCovers(bool value) => _setting('blurAllCovers', value);

  void toggleCoverBlur() {
    if (!blurCoversButton) return;
    _coverBlurOverride = coverBlurMode == 'off' ? 'all' : 'off';
    _notify();
  }

  Future<void> setAutoExport(bool value) =>
      _setting('exportAfterDownload', value);
  static bool _isWindowsExportDirectory(String directory) =>
      path.windows.isAbsolute(directory) &&
      !path.windows.isRootRelative(directory);

  Future<void> setWindowsAutoExport(bool enabled, {String? directory}) =>
      _queue(() async {
        final destination = directory ?? windowsAutoExportDirectory;
        if ((destination != null && !_isWindowsExportDirectory(destination)) ||
            (enabled && destination == null)) {
          throw ArgumentError(tr('没有选择保存位置'));
        }
        await _saveSettings({
          ..._settings,
          'windowsAutoExport': enabled,
          'windowsAutoExportDirectory': ?destination,
        });
      });

  Future<void> setDeleteAfterAutoExport(bool value) =>
      _setting('deleteAfterAutoExport', value);
  Future<void> setDeleteAfterManualExport(bool value) =>
      _setting('deleteAfterManualExport', value);
  Future<void> setAcceptedTerms(int version) =>
      _setting('acceptedTerms', version);
  Future<void> setIgnoredUpdate(String version) =>
      _setting('ignoredUpdate', version);
  Future<void> setPlaybackPreferences(PlaybackPreferences value) {
    PlaybackPreferences.fromJson(value.toJson());
    return _userSetting('playback', value.toJson());
  }

  Future<void> setDiscoveryCompletionPreferences({
    bool? recommend,
    bool? returnAutomatically,
  }) => _updateUserSetting(
    'playback',
    () => playbackPreferences
        .copyWith(
          recommendOnDiscoveryCompletion: recommend,
          returnToDiscoveryOnCompletion: returnAutomatically,
        )
        .toJson(),
  );

  Map<String, int> get followDownloadCursor => {
    if (!locked)
      for (final entry in _map(_userSettings['followDownloadCursor']).entries)
        if (entry.value case final int count when count >= 0) entry.key: count,
  };

  Future<void> saveFollowDownloadCursor(Map<String, int> values) =>
      _userSetting('followDownloadCursor', values);

  Future<void> updateHomePanelPreferences(
    HomePanelPreferences Function(HomePanelPreferences current) change,
  ) async {
    final epoch = _epoch;
    final user = _current;
    bool active() =>
        !_disposed &&
        !_erased &&
        epoch == _epoch &&
        user == _current &&
        canBrowse;
    void checkAccess() {
      if (!active()) throw StateError(tr('当前用户已变更，请重试'));
    }

    checkAccess();
    await _queue(() async {
      checkAccess();
      final current = homePanelPreferences;
      final next = change(current);
      checkAccess();
      if (next.cards.length > HomePanelPreferences.maxCards) {
        throw StateError(
          tr('最多可添加 {0} 张卡片，隐藏的卡片也计入上限。', [HomePanelPreferences.maxCards]),
        );
      }
      final normalized = HomePanelPreferences.fromJson(next.toJson());
      if (normalized.cards.length != next.cards.length) {
        throw StateError(tr('首页配置无效'));
      }
      final previous = {for (final card in current.cards) card.id: card};
      final requiredSources = <String>{};
      for (final (index, card) in normalized.cards.indexed) {
        final original = next.cards[index];
        if (original.id != card.id || !original.sameTarget(card)) {
          throw StateError(tr('首页配置无效'));
        }
        final old = previous[card.id];
        if (old == null ||
            !old.sameTarget(card) ||
            old.categoryLabel != card.categoryLabel ||
            old.title != card.title ||
            old.style != card.style ||
            old.layout != card.layout ||
            old.direction != card.direction) {
          requiredSources.add(card.sourceId);
        }
      }
      bool sourcesAvailable() =>
          requiredSources.isEmpty ||
          catalogSources
              .map((site) => site.id)
              .toSet()
              .containsAll(requiredSources);
      if (!sourcesAvailable()) throw StateError(tr('站源无效'));
      final value = normalized.toJson();
      if (!_validBackupSettings(value, 1)) {
        throw StateError(tr('首页配置无效'));
      }
      final before = _userSettings;
      final settings = {...before, 'homePanel': value};
      final file = _userFile(user, 'settings');
      await _write(file, settings);
      if (!active() || !sourcesAvailable()) {
        await _write(file, before);
        checkAccess();
        throw StateError(tr('站源无效'));
      }
      _userSettings = settings;
      _notify();
    });
    checkAccess();
  }

  Future<void> setExplorationEnabled(bool enabled) =>
      updateExplorationPreferences(
        (current) => current.copyWith(
          enabled: enabled,
          launchOnStartup: enabled && current.launchOnStartup,
        ),
      );

  Future<void> setExplorationPreferences(ExplorationPreferences value) =>
      updateExplorationPreferences((_) => value);

  Future<void> updateExplorationPreferences(
    ExplorationPreferences Function(ExplorationPreferences current) update,
  ) {
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
      final next = update(explorationPreferences);
      final ids = _sourceGroupIds;
      final groups = [
        for (final group in next.groups)
          ExplorationGroup(
            id: group.id,
            name: group.name,
            rules: [
              for (final rule in group.rules)
                if (rule.kind == ExplorationRuleKind.sourceGroup &&
                    rule.sourceGroupId.isEmpty &&
                    sourceGroups.contains(rule.sourceGroupName))
                  ExplorationRule(
                    kind: rule.kind,
                    sourceGroupName: rule.sourceGroupName,
                    sourceGroupId:
                        ids.entries
                            .where(
                              (entry) => entry.value == rule.sourceGroupName,
                            )
                            .firstOrNull
                            ?.key ??
                        'legacy:${rule.sourceGroupName}',
                    displayName: rule.displayName,
                  )
                else
                  rule,
            ],
          ),
      ];
      final normalized = ExplorationPreferences.fromJson(
        next.copyWith(groups: groups).toJson(),
      );
      final settings = {..._userSettings, 'exploration': normalized.toJson()};
      await _write(_userFile(_current, 'settings'), settings);
      if (epoch != _epoch) return;
      _userSettings = settings;
      _notify();
    });
  }

  Future<void> setDownloadPreferences(DownloadPreferences value) {
    DownloadPreferences.fromJson(value.toJson());
    return _userSetting('downloadPreferences', value.toJson());
  }

  Future<void> _saveStates(Map<String, FollowState> states) async {
    await _write(_userFile(_current, 'followStates'), {
      for (final entry in states.entries) entry.key: entry.value.toJson(),
    });
    _followStates
      ..clear()
      ..addAll(states);
  }

  Future<void> _saveFavorites(Map<String, Drama> favorites) async {
    await _write(_userFile(_current, 'favorites'), [
      for (final drama in favorites.values) drama.toJson(),
    ]);
    _favorites
      ..clear()
      ..addAll(favorites);
  }

  Future<void> _saveHistory(
    Iterable<WatchEntry> entries, {
    bool flush = true,
  }) async {
    final rows = entries.toList();
    final document = rows.length >= 128
        ? _HistoryDocument(rows, _historyRows)
        : null;
    await _write(
      _userFile(_current, 'history'),
      document ?? [for (final entry in rows) entry.toJson()],
      flush: flush,
    );
    _historyRows =
        document?.encodedRows ?? Map<WatchEntry, _HistoryRow>.identity();
    _history
      ..clear()
      ..addEntries(rows.map((entry) => MapEntry(entry.drama.id, entry)));
  }

  Future<void> _saveSyncMeta(SyncMeta meta, {List<String>? searches}) async {
    final pruned = meta.prune(
      activeFavoriteIds: _favorites.keys.toSet(),
      activeSearchKeys: (searches ?? recentSearches)
          .map(recentSearchKey)
          .toSet(),
    );
    await _write(_userFile(_current, 'syncMeta'), pruned.toJson());
    _syncMeta = pruned;
  }

  Future<void> toggleFavorite(Drama drama, {String groupId = ''}) {
    final epoch = _epoch;
    return _queue(() async {
      if (drama.source == linkSourceId ||
          !allowsSource(drama.source) ||
          epoch != _epoch) {
        return;
      }
      await _changeFavorite(
        drama,
        following: !_favorites.containsKey(drama.id),
        groupId: groupId,
      );
    });
  }

  Future<void> recordAutoFollow(
    Drama drama, {
    required int epoch,
    String? completedEpisode,
    Duration watched = Duration.zero,
  }) => _queue(() async {
    if (epoch != _epoch ||
        drama.source == linkSourceId ||
        !allowsSource(drama.source) ||
        _favorites.containsKey(drama.id) ||
        _syncMeta.favoriteDeletedAt.containsKey(drama.id)) {
      return;
    }
    final playback = playbackPreferences;
    if (!playback.autoFollow) return;
    if (playback.autoFollowSeconds > 0 &&
        watched >= Duration(seconds: playback.autoFollowSeconds)) {
      await _changeFavorite(drama, following: true);
      return;
    }
    if (completedEpisode == null || playback.autoFollowEpisodes <= 0) return;

    final file = _userFile(_current, 'autoFollowProgress');
    final progress = await _readMap(file);
    final episodes = _list(progress[drama.id]).whereType<String>().toSet();
    final changed = episodes.add(completedEpisode);
    if (episodes.length >= playback.autoFollowEpisodes) {
      await _changeFavorite(drama, following: true);
      if (progress.remove(drama.id) != null) await _write(file, progress);
    } else if (changed) {
      progress.remove(drama.id);
      progress[drama.id] = episodes.toList();
      while (progress.length > 300) {
        progress.remove(progress.keys.first);
      }
      await _write(file, progress);
    }
  });

  Future<void> _changeFavorite(
    Drama drama, {
    required bool following,
    String groupId = '',
  }) async {
    final entries = Map.of(_favorites);
    final states = Map.of(_followStates);
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final favUpdated = Map<String, int>.of(_syncMeta.favoriteUpdatedAt);
    final favDeleted = Map<String, int>.of(_syncMeta.favoriteDeletedAt);
    if (following) {
      if (entries.length >= 20000) throw StateError(tr('追剧数量已达上限，请先整理追剧'));
      entries[drama.id] = drama;
      states[drama.id] = FollowState.initial(drama);
      if (_followGroups.names.containsKey(groupId)) {
        states[drama.id] = states[drama.id]!.copyWith(
          groupId: groupId,
          groupChangedAt: nowMs,
        );
      }
      favUpdated[drama.id] = nowMs;
      favDeleted.remove(drama.id);
      for (final entry in states.entries.toList()) {
        if (entry.key == drama.id) continue;
        final pruned = entry.value.removeSeriesSeason(drama.id);
        if (!identical(pruned, entry.value)) states[entry.key] = pruned;
      }
    } else {
      entries.remove(drama.id);
      states.remove(drama.id);
      favUpdated.remove(drama.id);
      favDeleted[drama.id] = nowMs;
    }
    await _saveStates(states);
    await _saveFavorites(entries);
    await _saveSyncMeta(
      _syncMeta.copyWith(
        favoriteUpdatedAt: favUpdated,
        favoriteDeletedAt: favDeleted,
      ),
    );
    _notify();
    _notifySync(immediate: true);
  }

  Future<Set<String>> profilesFollowing(String dramaId) async {
    await _writes.catchError((Object _) {});
    _requireAdmin();
    final followed = <String>{};
    for (final profile in _profiles) {
      if (profile.admin) continue;
      for (final row in _rows(
        await _readFile(_userFile(profile.id, 'favorites')),
      )) {
        try {
          if (Drama.fromJson(row).id == dramaId) {
            followed.add(profile.id);
            break;
          }
        } catch (_) {}
      }
    }
    return followed;
  }

  Future<void> setFavoriteForProfile(
    String profileId,
    Drama drama, {
    required bool following,
  }) => _queue(() async {
    _requireAdmin();
    final target = _profiles
        .where((profile) => !profile.admin && profile.id == profileId)
        .firstOrNull;
    if (target == null) throw StateError(tr('用户不存在'));
    if (following &&
        (!SourceSite.isAvailable(drama.source) ||
            !sourceEnabled(drama.source) ||
            !target.allows(drama.source))) {
      throw StateError(tr('该用户未开放此站源'));
    }
    final entries = <String, Drama>{};
    for (final row in _rows(
      await _readFile(_userFile(target.id, 'favorites')),
    )) {
      try {
        final item = Drama.fromJson(row);
        entries[item.id] = item;
      } catch (_) {}
    }
    final rawStates = _map(
      await _readFile(_userFile(target.id, 'followStates')),
    );
    final states = <String, FollowState>{};
    for (final item in entries.values) {
      try {
        states[item.id] = FollowState.fromJson(
          Map<String, dynamic>.from(rawStates[item.id] as Map),
        );
      } catch (_) {
        states[item.id] = FollowState.initial(item);
      }
    }
    SyncMeta meta;
    try {
      meta = SyncMeta.fromJson(
        await _readFile(_userFile(target.id, 'syncMeta')),
      );
    } catch (_) {
      meta = const SyncMeta();
    }
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final favUpdated = Map<String, int>.of(meta.favoriteUpdatedAt);
    final favDeleted = Map<String, int>.of(meta.favoriteDeletedAt);
    if (following) {
      if (!entries.containsKey(drama.id) && entries.length >= 20000) {
        throw StateError(tr('追剧数量已达上限，请先整理追剧'));
      }
      entries[drama.id] = drama;
      states.putIfAbsent(drama.id, () => FollowState.initial(drama));
      favUpdated[drama.id] = nowMs;
      favDeleted.remove(drama.id);
      for (final entry in states.entries.toList()) {
        if (entry.key == drama.id) continue;
        final pruned = entry.value.removeSeriesSeason(drama.id);
        if (!identical(pruned, entry.value)) states[entry.key] = pruned;
      }
    } else {
      entries.remove(drama.id);
      states.remove(drama.id);
      favUpdated.remove(drama.id);
      favDeleted[drama.id] = nowMs;
    }
    final pruned = meta
        .copyWith(favoriteUpdatedAt: favUpdated, favoriteDeletedAt: favDeleted)
        .prune(activeFavoriteIds: entries.keys.toSet());
    await _write(_userFile(target.id, 'followStates'), {
      for (final entry in states.entries) entry.key: entry.value.toJson(),
    });
    await _write(_userFile(target.id, 'favorites'), [
      for (final item in entries.values) item.toJson(),
    ]);
    await _write(_userFile(target.id, 'syncMeta'), pruned.toJson());
  });

  Future<void> removeFavorites(Set<String> ids) {
    final epoch = _epoch;
    return _queue(() async {
      if (epoch != _epoch) return;
      final removed = {
        for (final id in ids)
          if (_favorites[id] case final drama? when allowsSource(drama.source))
            id,
      };
      if (removed.isEmpty) return;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final favUpdated = Map<String, int>.of(_syncMeta.favoriteUpdatedAt)
        ..removeWhere((id, _) => removed.contains(id));
      final favDeleted = Map<String, int>.of(_syncMeta.favoriteDeletedAt);
      for (final id in removed) {
        favDeleted[id] = nowMs;
      }
      await _saveStates(
        Map.of(_followStates)..removeWhere((id, _) => removed.contains(id)),
      );
      await _saveFavorites(
        Map.of(_favorites)..removeWhere((id, _) => removed.contains(id)),
      );
      await _saveSyncMeta(
        _syncMeta.copyWith(
          favoriteUpdatedAt: favUpdated,
          favoriteDeletedAt: favDeleted,
        ),
      );
      _notify();
      _notifySync(immediate: true);
    });
  }

  Future<void> markUpdatesRead(String id) {
    final epoch = _epoch;
    return _queue(() async {
      if (!isFavorite(id) || epoch != _epoch) return;
      await _saveStates(
        Map.of(_followStates)..[id] = _followStates[id]!.markRead(),
      );
      _notify();
      _notifySync(immediate: true);
    });
  }

  Future<void> observeFollowSeasons(
    String id,
    List<DramaSeason> seasons, {
    bool? baseline,
  }) => observeFollowSeasonsBatch({id: seasons}, baseline: baseline);

  Future<void> observeFollowSeasonsBatch(
    Map<String, List<DramaSeason>> batches, {
    bool? baseline,
  }) {
    final epoch = _epoch;
    final copied = Map<String, List<DramaSeason>>.of(batches);
    return _queue(() async {
      if (locked || epoch != _epoch) return;
      final states = Map.of(_followStates);
      final favoriteIds = _favorites.keys.toSet();
      final watchedIds = _history.keys.toSet();
      var changed = false;
      for (final entry in copied.entries) {
        final favorite = _favorites[entry.key];
        final current = states[entry.key];
        if (favorite == null ||
            current == null ||
            !allowsSource(favorite.source)) {
          continue;
        }
        final updated = current.observeSeasons(
          anchorId: entry.key,
          seasons: entry.value,
          favoriteIds: favoriteIds,
          watchedIds: watchedIds,
          baseline: baseline,
        );
        if (!identical(updated, current)) {
          states[entry.key] = updated;
          changed = true;
        }
      }
      if (!changed) return;
      await _saveStates(states);
      _notify();
      _notifySync(immediate: false);
    });
  }

  Future<void> saveWatch(WatchEntry entry, {bool quiet = false}) {
    final epoch = _epoch;
    return _queue(() async {
      if (entry.drama.source == linkSourceId ||
          !allowsSource(entry.drama.source) ||
          epoch != _epoch) {
        return;
      }
      final id = entry.drama.id;
      final latest = _history.values.firstOrNull;
      final previous = _history[id];
      if (previous != null && entry.updatedAt.isBefore(previous.updatedAt)) {
        return;
      }
      final current = previous == null
          ? entry
          : WatchEntry(
              drama: previous.drama.merge(entry.drama),
              episode: entry.episode,
              position: entry.position,
              duration: entry.duration > 0 || previous.episode != entry.episode
                  ? entry.duration
                  : previous.duration,
              updatedAt: entry.updatedAt,
              singleEpisode: entry.singleEpisode ?? previous.singleEpisode,
            );
      final sorted = [
        for (final other in _history.values)
          if (other.drama.id != id) other,
        current,
      ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      await _saveHistory(sorted.take(300), flush: !quiet);
      if (_syncMeta.historyDeletedAt.containsKey(id)) {
        final historyDeleted = Map<String, int>.of(_syncMeta.historyDeletedAt)
          ..remove(id);
        await _saveSyncMeta(
          _syncMeta.copyWith(historyDeletedAt: historyDeleted),
        );
      }
      var changed =
          !quiet ||
          latest == null ||
          latest.drama.id != id ||
          latest.episode != current.episode ||
          jsonEncode(latest.drama) != jsonEncode(current.drama);
      var states = _followStates;
      if (states[id] case final following?) {
        final state = following.observe(current.drama);
        if (!identical(state, following)) {
          states = Map.of(states)..[id] = state;
        }
        final favorite = _favorites[id]!;
        final merged = favorite.merge(current.drama);
        if (jsonEncode(merged) != jsonEncode(favorite)) {
          await _saveFavorites(Map.of(_favorites)..[id] = merged);
          changed = true;
        }
      }
      for (final item in states.entries.toList()) {
        if (item.key == id) continue;
        final marked = item.value.markSeriesSeasonRead(id);
        if (!identical(marked, item.value)) {
          if (identical(states, _followStates)) states = Map.of(states);
          states[item.key] = marked;
        }
      }
      if (!identical(states, _followStates)) {
        await _saveStates(states);
        changed = true;
      }
      if (changed) _notify();
      _notifySync(immediate: !quiet);
    });
  }

  Future<void> clearHistory() {
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) return;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final clearedAt = nowMs > _syncMeta.historyClearedAt
          ? nowMs
          : _syncMeta.historyClearedAt;
      await _saveHistory(const []);
      await _saveSyncMeta(
        _syncMeta.copyWith(
          historyClearedAt: clearedAt,
          historyDeletedAt: const {},
        ),
      );
      _notify();
      _notifySync(immediate: true);
    });
  }

  Future<void> removeHistory(Set<String> ids) {
    final epoch = _epoch;
    return _queue(() async {
      if (epoch != _epoch) return;
      final removed = {
        for (final id in ids)
          if (_history[id] case final entry?
              when allowsSource(entry.drama.source))
            id,
      };
      if (removed.isEmpty) return;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final historyDeleted = Map<String, int>.of(_syncMeta.historyDeletedAt);
      for (final id in removed) {
        historyDeleted[id] = nowMs;
      }
      await _saveHistory(
        _history.values.where((entry) => !removed.contains(entry.drama.id)),
      );
      await _saveSyncMeta(_syncMeta.copyWith(historyDeletedAt: historyDeleted));
      _notify();
      _notifySync(immediate: true);
    });
  }

  Future<void> refreshDrama(Drama drama) => refreshDramas([drama]);

  Future<void> refreshDramas(Iterable<Drama> dramas) {
    final epoch = _epoch;
    final updates = dramas.toList();
    return _queue(() async {
      if (locked || epoch != _epoch) return;
      var favorites = _favorites;
      var history = _history;
      var states = _followStates;
      for (final drama in updates) {
        if (!allowsSource(drama.source)) continue;
        if (favorites[drama.id] case final favorite?) {
          final merged = favorite.merge(drama);
          if (jsonEncode(merged) != jsonEncode(favorite)) {
            if (identical(favorites, _favorites)) favorites = Map.of(favorites);
            favorites[drama.id] = merged;
          }
          final previous = states[drama.id]!;
          final next = previous.observe(merged);
          if (!identical(previous, next)) {
            if (identical(states, _followStates)) states = Map.of(states);
            states[drama.id] = next;
          }
        }
        if (history[drama.id] case final watched?) {
          final merged = watched.drama.merge(drama);
          if (jsonEncode(merged) != jsonEncode(watched.drama)) {
            if (identical(history, _history)) history = Map.of(history);
            history[drama.id] = WatchEntry(
              drama: merged,
              episode: watched.episode,
              position: watched.position,
              duration: watched.duration,
              updatedAt: watched.updatedAt,
              singleEpisode: watched.singleEpisode,
            );
          }
        }
      }
      final statesChanged = !identical(states, _followStates);
      final favoritesChanged = !identical(favorites, _favorites);
      final historyChanged = !identical(history, _history);
      if (!favoritesChanged && !historyChanged && !statesChanged) return;
      if (statesChanged) await _saveStates(states);
      if (favoritesChanged) await _saveFavorites(favorites);
      if (historyChanged) await _saveHistory(history.values);
      _notify();
      _notifySync(immediate: false);
    });
  }

  Future<SyncSnapshot> exportSyncSnapshot() async {
    await _writes.catchError((Object _) {});
    if (locked) throw StateError(tr('当前用户已锁定，无法同步'));
    return _syncSnapshot();
  }

  SyncSnapshot _syncSnapshot() {
    final history = _history.values.toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    final live = liveLibrary;
    return SyncSnapshot(
      history: history,
      favorites: _favorites.values.toList(),
      followStates: Map<String, FollowState>.of(_followStates),
      followGroups: _followGroups.hasChanges ? _followGroups : null,
      recentSearches: recentSearches,
      meta: _syncMeta,
      updatedAt: DateTime.now(),
      liveLibrary: liveSyncSnapshot(live),
      hasLive: hasLiveSyncData(live),
    );
  }

  Future<SyncMergeResult?> mergeRemoteSyncSnapshot(
    SyncSnapshot remote, {
    required int epoch,
    required DateTime now,
    bool Function()? isCurrent,
  }) async {
    SyncMergeResult? result;
    await _queue(() async {
      if (locked || epoch != _epoch || isCurrent?.call() == false) return;
      final merged = mergeSyncSnapshots(_syncSnapshot(), remote, now: now);
      if (merged.localChanged) await _writeSyncSnapshot(merged.merged);
      result = merged;
    });
    return result;
  }

  Future<bool> applySyncSnapshot(
    SyncSnapshot snapshot, {
    required int epoch,
    bool Function()? isCurrent,
  }) async {
    var applied = false;
    await _queue(() async {
      if (locked || epoch != _epoch || isCurrent?.call() == false) return;
      await _writeSyncSnapshot(snapshot, replaceLive: true);
      applied = true;
    });
    return applied;
  }

  Future<void> _writeSyncSnapshot(
    SyncSnapshot snapshot, {
    bool replaceLive = false,
  }) async {
    final favorites = {for (final drama in snapshot.favorites) drama.id: drama};
    final states = <String, FollowState>{
      for (final drama in snapshot.favorites)
        drama.id: snapshot.followStates[drama.id] ?? FollowState.initial(drama),
    };
    if (snapshot.followGroups == null && _followGroups.hasChanges) {
      for (final id in states.keys) {
        final local = _followStates[id];
        if (local != null && states[id]!.groupChangedAt == 0) {
          states[id] = states[id]!.copyWith(
            groupId: local.groupId,
            groupChangedAt: local.groupChangedAt,
          );
        }
      }
    }
    final history = snapshot.history.toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    final searches = snapshot.hasRecentSearches
        ? snapshot.recentSearches
        : recentSearches;
    final meta = snapshot.hasRecentSearches
        ? snapshot.meta
        : snapshot.meta.copyWith(
            searchUpdatedAt: _syncMeta.searchUpdatedAt,
            searchDeletedAt: _syncMeta.searchDeletedAt,
            searchClearedAt: _syncMeta.searchClearedAt,
          );
    final prunedMeta = meta.prune(
      activeFavoriteIds: favorites.keys.toSet(),
      activeSearchKeys: searches.map(recentSearchKey).toSet(),
    );
    final currentLive = _map(_userSettings['liveLibrary']);
    final live = snapshot.hasLive
        ? restoreLiveSync(
            currentLive,
            snapshot.liveLibrary,
            replace: replaceLive,
          )
        : currentLive;
    final liveChanged =
        snapshot.hasLive && jsonEncode(live) != jsonEncode(currentLive);
    final groups = snapshot.followGroups ?? _followGroups;
    final groupsChanged = jsonEncode(groups) != jsonEncode(_followGroups);
    final settings = {
      ..._userSettings,
      'recentSearches': searches,
      if (snapshot.hasLive) 'liveLibrary': live,
      if (groupsChanged) 'followGroups': groups.toJson(),
    };
    await _write(_userFile(_current, 'followStates'), {
      for (final entry in states.entries) entry.key: entry.value.toJson(),
    });
    await _write(_userFile(_current, 'favorites'), [
      for (final drama in favorites.values) drama.toJson(),
    ]);
    await _write(_userFile(_current, 'history'), [
      for (final entry in history.take(webDavMaxHistory)) entry.toJson(),
    ]);
    if (!listEquals(searches, recentSearches) || liveChanged || groupsChanged) {
      await _write(_userFile(_current, 'settings'), settings);
    }
    await _write(_userFile(_current, 'syncMeta'), prunedMeta.toJson());
    _followStates
      ..clear()
      ..addAll(states);
    _favorites
      ..clear()
      ..addAll(favorites);
    _history
      ..clear()
      ..addEntries(
        history
            .take(webDavMaxHistory)
            .map((entry) => MapEntry(entry.drama.id, entry)),
      );
    _userSettings = settings;
    if (groupsChanged) _followGroups = groups;
    _syncMeta = prunedMeta;
    _notify();
  }

  void _requireAdmin() {
    if (locked || !profile.admin) throw StateError(tr('仅管理员可以修改此设置'));
  }

  Future<void> _checkPin(LocalProfile target, String pin) async {
    if (DateTime.now().isBefore(_retryAfter)) {
      throw StateError(tr('密码输入过于频繁，请稍后再试'));
    }
    if (!await checkProfilePin(target, pin)) {
      _failures++;
      if (_failures >= 3) {
        _retryAfter = DateTime.now().add(
          Duration(seconds: (_failures * 2).clamp(0, 30)),
        );
      }
      throw StateError(tr('密码不正确'));
    }
    _failures = 0;
  }

  Future<void> _saveUsers(
    List<LocalProfile> profiles,
    String active,
    bool? forceLogin,
  ) => _write(_usersFile, {
    'profiles': [for (final profile in profiles) profile.toJson()],
    'active': active,
    'forceLogin': ?forceLogin,
  });

  Future<void> switchProfile(String id, {String pin = ''}) => _queue(() async {
    if (_configurationError != null) throw StateError(_configurationError!);
    final target = _profiles.firstWhere((profile) => profile.id == id);
    await _checkPin(target, pin);
    await _saveUsers(_profiles, id, _forceLogin);
    _current = id;
    _locked = false;
    try {
      await _loadUser();
    } on FileSystemException catch (error) {
      DiaryService.add('[存储] 读写本地记录失败，原有记录已保留：$error');
      _block(_unreadable);
    }
    _epoch++;
    _notify();
  });
  void lock() {
    if (!profile.protected) return;
    _locked = true;
    _epoch++;
    _notify();
  }

  Future<void> saveProfile({
    String? id,
    required String name,
    required List<String> sources,
    required bool download,
    bool browse = true,
    String? pin,
  }) => _queue(() async {
    _requireAdmin();
    final old = _profiles.where((profile) => profile.id == id).firstOrNull;
    final targetId = old?.id ?? randomProfileToken();
    final cleanName = name.trim();
    if (cleanName.isEmpty || cleanName.length > 40) {
      throw StateError(tr('用户名需要 1 至 40 个字符'));
    }
    if (sources.any((source) => !validSourceId(source))) {
      throw StateError(tr('站源无效'));
    }
    if (targetId != 'default' &&
        !_profiles.firstWhere((profile) => profile.admin).protected) {
      throw StateError(tr('请先为管理员设置密码，再创建或修改其他用户'));
    }
    if (old == null && _profiles.length >= _maxProfiles) {
      throw StateError(tr('最多支持 20 个本地用户'));
    }
    var salt = old?.salt ?? '', hash = old?.pinHash ?? '';
    if (pin != null) {
      if (pin.isEmpty) {
        if (targetId == 'default' && _profiles.length > 1) {
          throw StateError(tr('存在其他用户时不能取消管理员密码'));
        }
        salt = '';
        hash = '';
      } else {
        if (pin.length < 6 || pin.length > 128) {
          throw StateError(tr('密码需要 6 至 128 个字符'));
        }
        salt = randomProfileToken();
        hash = await _pinHasher(pin, salt);
      }
    }
    _requireAdmin();
    final updated = LocalProfile(
      id: targetId,
      name: cleanName,
      useDefaultName: old?.useDefaultName == true && old?.name == cleanName,
      admin: targetId == 'default',
      sources: sources.toSet().toList(),
      download: download,
      browse: targetId == 'default' ? true : browse,
      salt: salt,
      pinHash: hash,
    );
    final profiles =
        [
          for (final profile in _profiles)
            if (profile.id != targetId) profile,
          updated,
        ]..sort(
          (a, b) => a.admin
              ? -1
              : b.admin
              ? 1
              : a.name.compareTo(b.name),
        );
    await _saveUsers(profiles, _current, _forceLogin);
    _profiles = profiles;
    _notify();
  });
  Future<void> deleteProfile(String id) => _queue(() async {
    _requireAdmin();
    if (id == 'default') throw StateError(tr('不能删除管理员'));
    final profiles = _profiles.where((profile) => profile.id != id).toList();
    await _saveUsers(profiles, _current, _forceLogin);
    _profiles = profiles;
    await files.remove('users/$id').catchError((Object _) {});
    _notify();
  });

  Map<String, Object?> _backupDevicePreferences() => {
    for (final key in _backupPreferenceKeys)
      if (preferences.get(key) case final value?)
        if (value is String ||
            value is bool ||
            value is int ||
            value is double ||
            value is List<String>)
          key: value,
  };

  Future<bool> _saveDevicePreference(String key, Object? value) =>
      switch (value) {
        String() => preferences.setString(key, value),
        bool() => preferences.setBool(key, value),
        int() => preferences.setInt(key, value),
        double() => preferences.setDouble(key, value),
        List() => preferences.setStringList(key, value.cast<String>()),
        null => preferences.remove(key),
        _ => throw ArgumentError.value(key),
      };

  Future<String> exportBackup({
    Iterable<String> modules = const [],
    Iterable<Map<String, String>> modulePackages = const [],
    Iterable<Map<String, String>> subscriptions = const [],
  }) async {
    String? result;
    await _queue(() async {
      _requireAdmin();
      final now = DateTime.now();
      final libraries = <String, Object?>{};
      await _readBackupData(() async {
        await _checkBackupConfiguration();
        for (final profile in _profiles) {
          final local = await _readBackupLibrary(profile.id);
          libraries[profile.id] = _BackupLibrary.resolve(
            local: local,
            now: now,
          ).toBackup();
        }
      }, exporting: true);
      _requireAdmin();
      result = _encodeBackup(libraries, {
        'subscriptions': [
          for (final subscription in subscriptions)
            {
              'url': subscription['url'] ?? '',
              'name': subscription['name'] ?? '',
            },
        ],
        'modules': modules.where(validSourceId).toSet().toList(),
        'modulePackages': [
          for (final package in modulePackages)
            {
              'id': package['id'] ?? '',
              'manifest': package['manifest'] ?? '',
              'code': package['code'] ?? '',
            },
        ],
      });
    });
    if (result == null) throw StateError(tr('当前用户已变更，请重试'));
    return result!;
  }

  String _encodeBackup(
    Map<String, Object?> libraries,
    Map<String, Object?> sources,
  ) {
    final skin = _skinSettings(interfaceSkin);
    final data = <String, dynamic>{
      'schema': 1,
      'app': 'zhenguojian',
      'profiles': _profiles.map((profile) => profile.toJson()).toList(),
      'displayMode': displayMode,
      'themeMode': themeMode,
      'language': language,
      'followSystemColor': followSystemColor,
      'themeColor': themeColor.name,
      'pureBlack': pureBlack,
      ...skin,
      'dock': dockPreferences.toJson(),
      'header': headerPreferences.toJson(),
      'exploreBanner': exploreBanner,
      'exploreContinueWatching': exploreContinueWatching,
      'followTab': followTab,
      'historyTab': historyTab,
      'parseTab': parseTab,
      'liveTab': liveTab,
      'downloadLayout': downloadLayout,
      'blurCoversButton': blurCoversButton,
      'blurCoversLaunch': blurCoversLaunch,
      'blurAllCovers': blurAllCovers,
      'forceLogin': forceLogin,
      'exportAfterDownload': autoExport,
      'deleteAfterAutoExport': deleteAfterAutoExport,
      'deleteAfterManualExport': deleteAfterManualExport,
      'televisionKeyboard': televisionKeyboard,
      'sourceSwitches': _map(_settings['sourceSwitches']),
      'sourceOrder': sourceOrder,
      'sourceGroups': sourceGroups,
      'sourceGroupIds': _sourceGroupIds,
      'sourceGroupOf': _map(_settings['sourceGroupOf']),
      'settings': {..._settings, ...skin}..remove(_webDavRestorePauseKey),
      'moduleMirrors': moduleMirrors,
      'officialModuleMirror': officialModuleMirror,
      'devicePreferences': {
        ..._backupDevicePreferences(),
        for (final entry in _map(sources['devicePreferences']).entries)
          if (entry.value != null) entry.key: entry.value,
      },
      for (final key in const ['subscriptions', 'modules', 'modulePackages'])
        key: sources[key] ?? const [],
      'libraries': libraries,
    };
    _validateBackupData(data);
    final content = jsonEncode(data);
    if (utf8.encode(content).length > backupMaxBytes) {
      throw StateError(tr('备份超过 64 MiB 保存上限，请先整理记录；尚未写出备份文件'));
    }
    return content;
  }

  Map<String, dynamic> validateBackup(String content) =>
      _parseBackup(content).data;

  _ParsedBackup _parseBackup(String content) {
    if (utf8.encode(content).length > backupMaxBytes) {
      throw FormatException(tr('备份文件过大'));
    }
    final Object? data;
    try {
      data = jsonDecode(content);
    } on FormatException {
      throw FormatException(tr('不支持的备份格式'));
    }
    try {
      return _validateBackupData(data as Map<String, dynamic>);
    } on TypeError {
      throw FormatException(tr('不支持的备份格式'));
    }
  }

  _ParsedBackup _validateBackupData(Map<String, dynamic> data) {
    if (data['schema'] != 1 || data['app'] != 'zhenguojian') {
      throw FormatException(tr('不支持的备份格式'));
    }
    if (data['profiles'] is! List) {
      throw FormatException(tr('不支持的备份格式'));
    }
    final profiles = _readProfiles(data['profiles']);
    if (profiles.map((p) => p.id.toLowerCase()).toSet().length !=
        profiles.length) {
      throw FormatException(tr('用户配置无效'));
    }
    if (!_validSkinSettings(data) ||
        data.containsKey('themeMode') &&
            !_themeModes.contains(data['themeMode'])) {
      throw FormatException(tr('备份主题设置无效'));
    }
    if (data.containsKey('language') &&
        !_languages.contains(data['language'])) {
      throw FormatException(tr('备份语言设置无效'));
    }
    if (data.containsKey('followSystemColor') &&
            data['followSystemColor'] is! bool ||
        data.containsKey('themeColor') &&
            ThemeColor.byName(data['themeColor']) == null) {
      throw FormatException(tr('备份主题色设置无效'));
    }
    if (data.containsKey('downloadLayout') &&
        (data['downloadLayout'] is! String ||
            !downloadLayouts.contains(data['downloadLayout']))) {
      throw FormatException(tr('备份下载布局无效'));
    }
    if (data.containsKey('blurCoversLaunch') &&
        !coverBlurLaunchModes.containsKey(data['blurCoversLaunch'])) {
      throw FormatException(tr('备份封面模糊设置无效'));
    }
    if (data.containsKey('dock') &&
        !DockPreferences.isValidBackupJson(data['dock'])) {
      throw FormatException(tr('备份底栏设置无效'));
    }
    if (data.containsKey('header') &&
        !HeaderPreferences.isValidBackupJson(data['header'])) {
      throw FormatException(tr('备份顶栏设置无效'));
    }
    if (data.containsKey('forceLogin') && data['forceLogin'] is! bool) {
      throw FormatException(tr('备份登录设置无效'));
    }
    if (_backupFlags.any(
      (key) => data.containsKey(key) && data[key] is! bool,
    )) {
      throw FormatException(tr('备份设置无效'));
    }
    if (data['sourceSwitches'] case final Object switches) {
      if (switches is! Map ||
          switches.length > 100 ||
          switches.entries.any(
            (entry) =>
                entry.key is! String ||
                !validSourceId(entry.key as String) ||
                entry.value is! bool,
          )) {
        throw FormatException(tr('备份站源设置无效'));
      }
    }
    if (data['sourceOrder'] case final Object order) {
      if (order is! List ||
          order.any((id) => id is! String || !validSourceId(id))) {
        throw FormatException(tr('备份站源顺序无效'));
      }
    }
    for (final key in ['sourceGroups']) {
      if (data[key] case final Object groups) {
        if (groups is! List ||
            groups.length > 100 ||
            groups.any((name) => name is! String || name.trim().isEmpty)) {
          throw const FormatException('备份分组列表无效');
        }
      }
    }
    if (data['sourceGroupIds'] case final Object ids) {
      final groups = _list(data['sourceGroups']);
      if (ids is! Map ||
          ids.entries.any(
            (entry) => entry.key is! String || !groups.contains(entry.value),
          )) {
        throw FormatException(tr('备份站源分组无效'));
      }
    }
    for (final key in ['sourceGroupOf']) {
      if (data[key] case final Object groups) {
        if (groups is! Map ||
            groups.length > 1000 ||
            groups.entries.any(
              (entry) =>
                  entry.key is! String ||
                  entry.value is! String ||
                  entry.value.trim().isEmpty,
            )) {
          throw const FormatException('备份分组归属无效');
        }
      }
    }
    if (data['modules'] case final Object modules) {
      if (modules is! List ||
          modules.length > 100 ||
          modules.any((id) => id is! String || !validSourceId(id))) {
        throw FormatException(tr('备份模块列表无效'));
      }
    }
    if (data['settings'] case final Object settings) {
      if (settings is! Map ||
          !_validSkinSettings(settings) ||
          !_validBackupSettings(settings)) {
        throw FormatException(tr('备份设置无效'));
      }
    }
    if (data['moduleMirrors'] case final Object mirrors) {
      if (mirrors is! List ||
          mirrors.length > 20 ||
          mirrors.any((mirror) => mirror is! String || mirror.length > 4096)) {
        throw FormatException(tr('备份模块仓库设置无效'));
      }
    }
    if (data['officialModuleMirror'] case final Object mirror) {
      if (mirror is! String || mirror.length > 4096) {
        throw FormatException(tr('备份模块仓库设置无效'));
      }
    }
    if (data['devicePreferences'] case final Object preferences
        when !_validBackupDevicePreferences(preferences)) {
      throw FormatException(tr('备份系统设置无效'));
    }
    if (data['subscriptions'] case final Object subscriptions) {
      if (subscriptions is! List ||
          subscriptions.length > 200 ||
          subscriptions.any(
            (item) =>
                item is! Map ||
                item['url'] is! String ||
                (item['url'] as String).trim().isEmpty ||
                (item['url'] as String).length > 4096 ||
                (item.containsKey('name') && item['name'] is! String),
          )) {
        throw FormatException(tr('备份订阅列表无效'));
      }
    }
    if (data['modulePackages'] case final Object packages) {
      if (packages is! List ||
          packages.length > 100 ||
          packages.any(
            (item) =>
                item is! Map ||
                item['id'] is! String ||
                !validSourceId(item['id'] as String) ||
                item['manifest'] is! String ||
                item['code'] is! String ||
                (item['manifest'] as String).codeUnits.length >
                    _backupManifestMaxBytes ||
                (item['code'] as String).codeUnits.length >
                    _backupModuleMaxBytes,
          )) {
        throw FormatException(tr('备份站源模块无效'));
      }
    }
    final libraries = data['libraries'] as Map;
    if (libraries.length != profiles.length) {
      throw FormatException(tr('用户配置无效'));
    }
    return (
      data: data,
      profiles: profiles,
      libraries: {
        for (final profile in profiles)
          profile.id: _BackupLibrary.parse(libraries[profile.id] as Map),
      },
    );
  }

  List<LocalProfile> _mergeBackupProfiles(List<LocalProfile> incoming) {
    final users = {
      for (final profile in incoming) profile.id: profile.toJson(),
    };
    for (final local in _profiles) {
      final user = users[local.id];
      if (user == null) {
        users[local.id] = local.toJson();
      } else if (local.protected) {
        user['salt'] = local.salt;
        user['pinHash'] = local.pinHash;
      }
    }
    if (users.length > _maxProfiles) {
      throw StateError(tr('合并后将超过 20 个本地用户，已取消恢复'));
    }
    if (users.keys.map((id) => id.toLowerCase()).toSet().length !=
        users.length) {
      throw StateError(tr('用户标识仅大小写不同，无法安全合并，已取消恢复'));
    }
    return _readProfiles(users.values.toList());
  }

  static T _requireProfileData<T extends Object>(Object? value) {
    if (value is! T) throw const FormatException();
    return value;
  }

  static Object _requireRecordingIndex(Object? value) {
    if (value is Map || value is List) return value!;
    throw const FormatException();
  }

  Future<T> _readBackupData<T>(
    Future<T> Function() read, {
    bool exporting = false,
  }) async {
    try {
      return await read();
    } on FileSystemException {
      if (!exporting) throw StateError(tr('无法读取本机用户资料，已取消恢复'));
    } on FormatException {
      if (!exporting) throw StateError(tr('本机用户资料损坏，已取消恢复'));
    } on TypeError {
      if (!exporting) throw StateError(tr('本机用户资料损坏，已取消恢复'));
    }
    throw StateError(tr('无法完整读取本机用户资料，已停止备份'));
  }

  Future<Object?> _readBackupFile(
    String name, {
    LocalJsonDecoder decode = _requireProfileData<Map>,
  }) async {
    final value = await files.read(name, decode: decode);
    if (value == null) {
      final file = path.join(files.root.path, name);
      if (await File('$file.corrupt').exists() ||
          await File('$file.bak.corrupt').exists() ||
          await Directory(file).exists()) {
        throw const FormatException();
      }
    }
    return value;
  }

  bool _hasLoadedData(String name) => switch (name) {
    'history' => _history.isNotEmpty,
    'favorites' => _favorites.isNotEmpty,
    'syncMeta' => !_syncMeta.isEmpty,
    'settings' =>
      _userSettings.keys.any((key) => key != 'recentSearches') ||
          recentSearches.isNotEmpty,
    _ => false,
  };

  Future<void> _checkBackupConfiguration() async {
    final users = await _readBackupFile(_usersFile);
    final settings = await _readBackupFile(_settingsFile);
    if (users is! Map ||
        jsonEncode(_readProfiles(users['profiles'])) != jsonEncode(_profiles) ||
        users['forceLogin'] != _forceLogin ||
        jsonEncode(settings ?? const {}) != jsonEncode(_settings)) {
      throw const FormatException();
    }
  }

  Future<_BackupLibrary> _readBackupLibrary(
    String id, {
    Map<String, Object?>? contents,
    bool localOnly = false,
  }) async {
    final raw = <String, Object?>{};
    for (final name in const [
      'settings',
      'history',
      'favorites',
      'followStates',
      'syncMeta',
    ]) {
      final file = _userFile(id, name);
      final list = name == 'history' || name == 'favorites';
      final value = await _readBackupFile(
        file,
        decode: list ? _requireProfileData<List> : _requireProfileData<Map>,
      );
      if (value == null && id == _current && _hasLoadedData(name)) {
        throw const FormatException();
      }
      if (localOnly && value != null) contents![file] = value;
      raw[name] = value ?? (list ? const [] : const {});
    }
    final library = _BackupLibrary.parse(raw, local: true);
    if (contents == null) return library;
    for (final name in [
      'followChecks',
      'autoFollowProgress',
      'liveRecordingIndex',
      if (localOnly) 'live_schedule',
    ]) {
      final file = _userFile(id, name);
      final value = await _readBackupFile(
        file,
        decode: name == 'liveRecordingIndex'
            ? _requireRecordingIndex
            : _requireProfileData<Map>,
      );
      if (value != null) contents[file] = value;
    }
    return library;
  }

  Future<void> _installBackup(
    _ParsedBackup parsed, {
    bool merge = false,
    Future<void> Function(Map<String, dynamic>)? restoreSources,
  }) async {
    _backupRestoring.value = true;
    try {
      if (_syncUploads.isNotEmpty) await Future.wait(_syncUploads.toList());
      await _replaceFromBackup(
        parsed,
        merge: merge,
        restoreSources: restoreSources,
      );
    } finally {
      if (!_disposed) _backupRestoring.value = false;
    }
  }

  Future<void> _replaceFromBackup(
    _ParsedBackup parsed, {
    bool merge = false,
    Future<void> Function(Map<String, dynamic>)? restoreSources,
  }) async {
    if (merge) await _readBackupData(_checkBackupConfiguration);
    final data = parsed.data;
    final backupProfiles = parsed.profiles;
    final profiles = merge
        ? _mergeBackupProfiles(backupProfiles)
        : backupProfiles;
    final backupLogin = data['forceLogin'] as bool?;
    final backupAdmin = backupProfiles.singleWhere((p) => p.admin);
    final login = merge
        ? forceLogin || (backupLogin ?? backupAdmin.protected)
        : backupLogin;
    final settings = _map(data['settings']);
    final paused = _webDavRestorePausedProfiles;
    final skin = _resolveSkin(
      data['interfaceSkin'] ?? settings['interfaceSkin'],
      data['frostedSkin'] ?? settings['frostedSkin'],
    );
    if (settings['historyWideLayout'] case final bool wide
        when !settings.containsKey('historyLayout')) {
      settings['historyLayout'] = wide ? 'wide' : 'portrait';
    }
    final legacyBanner = data['exploreBanner'] ?? settings['exploreBanner'];
    if (legacyBanner is bool &&
        data['exploreContinueWatching'] is! bool &&
        settings['exploreContinueWatching'] is! bool) {
      settings['exploreContinueWatching'] = legacyBanner;
    }
    final contents = <String, Object?>{
      _settingsFile: {
        ..._settings,
        ...settings,
        _webDavRestorePauseKey: [
          for (final profile in profiles)
            if (parsed.libraries.containsKey(profile.id) ||
                paused.contains(profile.id))
              profile.id,
        ],
        ..._skinSettings(skin),
        'displayMode': _displayModes.contains(data['displayMode'])
            ? data['displayMode']
            : 'auto',
        if (data['themeMode'] case final String mode) 'themeMode': mode,
        if (data['language'] case final String language) 'language': language,
        if (data['followSystemColor'] case final bool follow)
          'followSystemColor': follow,
        if (ThemeColor.byName(data['themeColor']) case final color?)
          'themeColor': color.name,
        for (final key in _backupFlags)
          if (data[key] case final bool value) key: value,
        if (data['sourceSwitches'] case final Map switches)
          'sourceSwitches': switches,
        if (data['sourceOrder'] case final List order) 'sourceOrder': order,
        if (data['sourceGroups'] case final List groups)
          'sourceGroups': merge
              ? _mergeNames(sourceGroups, groups.cast<String>())
              : groups,
        'sourceGroupIds': {
          if (merge) ..._sourceGroupIds,
          ..._map(data['sourceGroupIds']),
        },
        if (data['sourceGroupOf'] case final Map assigned)
          'sourceGroupOf': merge
              ? {..._map(_settings['sourceGroupOf']), ...assigned}
              : assigned,
        if (data['moduleMirrors'] case final List mirrors)
          'moduleMirrors': mirrors,
        if (data['officialModuleMirror'] case final String mirror)
          'officialModuleMirror': mirror,
        if (data['downloadLayout'] case final String mode)
          'downloadLayout': mode,
        if (data['blurCoversLaunch'] case final String mode)
          'blurCoversLaunch': mode
        else if (data['blurCoversOnLaunch'] case final bool launch)
          'blurCoversLaunch': launch ? 'all' : 'off',
        if (data['dock'] case final Map dock)
          'dock': DockPreferences.fromJson(
            Map<String, dynamic>.from(dock),
          ).toJson(),
        if (data['header'] case final Map header)
          'header': HeaderPreferences.fromJson(
            Map<String, dynamic>.from(header),
          ).toJson(),
      },
      _usersFile: {
        'profiles': [for (final profile in profiles) profile.toJson()],
        'active': backupAdmin.id,
        'forceLogin': ?login,
      },
    };
    final now = DateTime.now();
    final libraries = <String, Object?>{};
    for (final profile in profiles) {
      final id = profile.id;
      final backup = parsed.libraries[id];
      _BackupLibrary? local;
      Map<String, Object?>? replacementLive;
      if (_profiles.any((p) => p.id == id)) {
        if (merge) {
          local = await _readBackupData(
            () => _readBackupLibrary(
              id,
              contents: contents,
              localOnly: backup == null,
            ),
          );
        } else {
          try {
            final previous = await files.read(_userFile(id, 'settings'));
            if (previous is Map) {
              replacementLive = _map(previous['liveLibrary']);
            }
          } on FormatException {
            replacementLive = const {};
          }
        }
      }
      final library = _BackupLibrary.resolve(
        local: local,
        backup: backup,
        replacementLive: replacementLive,
        now: now,
      );
      final portable = library.toBackup();
      libraries[id] = portable;
      if (backup == null) continue;
      contents.addAll({
        for (final name in const ['history', 'favorites', 'followStates'])
          _userFile(id, name): portable[name],
        _userFile(id, 'syncMeta'): library.meta.toJson(),
        _userFile(id, 'settings'): library.settings,
        if (local == null) _userFile(id, 'followChecks'): const {},
      });
    }
    final preview = LocalStore._(preferences, files, _pinHasher)
      .._settings = _map(contents[_settingsFile])
      .._profiles = profiles
      .._forceLogin = login;
    try {
      preview._encodeBackup(libraries, data);
    } finally {
      preview.dispose();
    }
    final previousPreferences = <String, Object?>{};
    final recovering = _configurationError != null;
    try {
      await files.replaceAll(
        contents,
        beforeCommit: () async {
          if (!recovering) _requireAdmin();
          for (final entry in _map(data['devicePreferences']).entries) {
            final value = entry.value;
            if (value == null) continue;
            final key = entry.key;
            previousPreferences[key] = preferences.get(key);
            final next = key == 'playerVolume'
                ? (value as num).toDouble()
                : value;
            if (!await _saveDevicePreference(key, next)) {
              throw StateError(key);
            }
          }
          if (!recovering) _requireAdmin();
        },
      );
    } catch (_) {
      for (final entry in previousPreferences.entries.toList().reversed) {
        try {
          if (await _saveDevicePreference(entry.key, entry.value)) continue;
        } catch (_) {}
        DiaryService.add('[存储] 恢复备份失败，未能还原设备设置：${entry.key}');
      }
      throw StateError(tr('未能恢复备份，请检查存储空间和权限后重试'));
    }
    try {
      await restoreSources?.call(data);
    } finally {
      try {
        await _removeLegacy();
      } catch (_) {
        DiaryService.add('[存储] 备份已恢复，未能清理旧版配置');
      }
      await _initialize();
      _restoredModules = [
        if (data['modules'] case final List modules) ...modules.cast<String>(),
      ];
      _epoch++;
      _notify();
    }
  }

  Future<void> importBackup(
    String content, {
    bool merge = false,
    Future<void> Function(Map<String, dynamic>)? restoreSources,
  }) => _queue(() async {
    _requireAdmin();
    await _installBackup(
      _parseBackup(content),
      merge: merge,
      restoreSources: restoreSources,
    );
  });

  Future<LocalProfile?> _originalAdmin() async {
    Object? records;
    try {
      final users = await files.read(_usersFile);
      if (users is Map) records = users['profiles'];
    } catch (_) {}
    if (records == null) {
      try {
        final raw = preferences.getString(LocalSnapshot.storageKey);
        final values = raw == null
            ? null
            : (jsonDecode(raw) as Map)['values'] as Map;
        records = jsonDecode(
          (values?['profiles'] as String?) ??
              preferences.getString('profiles') ??
              '[]',
        );
      } catch (_) {}
    }
    for (final row in _list(records)) {
      if (row is Map && row['admin'] == true) {
        try {
          return LocalProfile.fromJson(Map<String, dynamic>.from(row));
        } catch (_) {}
      }
    }
    return null;
  }

  Future<void> recoverBackup(String content, {required String pin}) =>
      _queue(() async {
        if (_configurationError == null) throw StateError(tr('请从设置中恢复备份'));
        final parsed = _parseBackup(content);
        final originalAdmin = await _originalAdmin();
        final backupAdmin = parsed.profiles.firstWhere(
          (profile) => profile.admin,
        );
        final verifier = originalAdmin?.protected == true
            ? originalAdmin!
            : backupAdmin;
        if (!verifier.protected) {
          throw StateError(tr('无法验证管理员身份，请使用包含管理员密码的备份恢复'));
        }
        await _checkPin(verifier, pin);
        await _installBackup(parsed);
      });

  Future<String> exportRecoveryData() async {
    if (_configurationError == null) throw StateError(tr('请从设置中导出备份'));
    final recovery = await files.dump();
    final localOnly = RegExp(
      r'^users/[^/]+/(liveRecordingIndex|live_schedule)\.json(?:\.|$)',
    );
    final userSettings = RegExp(r'^users/[^/]+/settings\.json(?:\.|$)');
    recovery.removeWhere((name, _) => localOnly.hasMatch(name));
    for (final name in recovery.keys.where(userSettings.hasMatch).toList()) {
      try {
        final settings = jsonDecode(recovery[name]!);
        if (settings is Map && settings.containsKey('liveLibrary')) {
          settings['liveLibrary'] = liveBackupSnapshot(
            _map(settings['liveLibrary']),
          );
          recovery[name] = jsonEncode(settings);
        }
      } on FormatException {
        recovery.remove(name);
      }
    }
    return jsonEncode({
      'app': 'zhenguojian',
      'recovery': true,
      'values': {
        for (final key in preferences.getKeys())
          if (LocalSnapshot.legacy(key)) key: preferences.get(key),
      },
      'files': recovery,
    });
  }

  Future<void> reload() => _queue(() async {
    final previousProfiles = _configurationError == null
        ? jsonEncode(_profiles)
        : null;
    final previousId = _current;
    final previousLocked = locked;
    await preferences.reload();
    await _initialize();
    if (_configurationError == null &&
        previousProfiles == jsonEncode(_profiles) &&
        previousId == _current) {
      _locked = previousLocked;
    } else {
      _epoch++;
    }
    _notify();
  });

  Future<void> _queue(Future<void> Function() action) {
    _writes = _writes
        .catchError((Object _) {})
        .then((_) => _erased ? null : action());
    return _writes;
  }

  @override
  void dispose() {
    _disposed = true;
    _backupRestoring.dispose();
    _syncListeners.clear();
    super.dispose();
  }
}
