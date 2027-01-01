import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/follow_groups.dart';
import 'package:duanju_app/follow_state.dart';
import 'package:duanju_app/local_files.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/webdav_sync_data.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

class _Files extends LocalFiles {
  _Files(super.root);

  String? failRead;
  String? failWrite;
  String? pauseRead;
  final reading = Completer<void>();
  final resume = Completer<void>();

  File file(String name) => File(path.join(root.path, name));

  @override
  Future<List<int>> load(File file) async {
    final name = path.basename(file.path);
    if (name == failRead) throw const FileSystemException();
    if (name == pauseRead && !reading.isCompleted) {
      reading.complete();
      await resume.future;
    }
    return super.load(file);
  }

  @override
  Future<void> persist(File file, String content, {bool flush = true}) {
    if (path.basename(file.path) == failWrite) {
      throw const FileSystemException();
    }
    return super.persist(file, content, flush: flush);
  }
}

class _Preferences extends InMemorySharedPreferencesStore {
  _Preferences() : super.empty();

  int? writesLeft;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    final result = await super.setValue(valueType, key, value);
    if (writesLeft case final remaining?) {
      writesLeft = remaining - 1;
      if (remaining == 1) return false;
    }
    return result;
  }
}

Drama _drama(int id) => Drama(id: 'demo:$id', source: 'demo', title: '示例');

WatchEntry _watch(int id, int time, {int episode = 1}) => WatchEntry(
  drama: _drama(id),
  episode: episode,
  position: episode * 2.0,
  duration: 60,
  updatedAt: DateTime.fromMillisecondsSinceEpoch(time, isUtc: true),
);

Map<String, dynamic> _library(Map data, [String id = 'default']) =>
    data['libraries'][id] as Map<String, dynamic>;

Future<bool> _refused(Future<dynamic> operation) async {
  try {
    await operation;
    return false;
  } on StateError {
    return true;
  } on FormatException {
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late SharedPreferences preferences;
  late _Preferences device;
  late _Files files;
  late LocalStore store;
  late int base;

  Future<LocalStore> open(LocalFiles directory) async {
    final result = await LocalStore.open(preferences, directory);
    addTearDown(result.dispose);
    expect(result.configurationError == null, isTrue);
    return result;
  }

  Future<LocalStore> fresh(String name) =>
      open(_Files(Directory(path.join(temp.path, name))));

  Future<void> seed(LocalStore target, SyncSnapshot snapshot) async {
    expect(
      await target.applySyncSnapshot(snapshot, epoch: target.profileEpoch),
      isTrue,
    );
  }

  Future<LocalStore> roundTrip(LocalStore source) async {
    final content = await source.exportBackup();
    expect(source.validateBackup(content)['schema'] == 1, isTrue);
    final target = await fresh('third');
    await target.importBackup(content);
    return open(target.files);
  }

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('backup-store-');
    addTearDown(() => temp.delete(recursive: true));
    SharedPreferences.setMockInitialValues({});
    device = _Preferences();
    SharedPreferencesStorePlatform.instance = device;
    preferences = await SharedPreferences.getInstance();
    SourceSite.install(const [SourceSite('demo', '示例', '')]);
    addTearDown(() => SourceSite.install(const []));
    files = _Files(Directory(path.join(temp.path, 'local')));
    store = await open(files);
    base = DateTime.now().millisecondsSinceEpoch - 60000;
  });

  test('export forms a single snapshot between two queued writes', () async {
    files.pauseRead = 'history.json';
    final first = store.rememberSearch('a');
    final export = store.exportBackup();
    await files.reading.future;
    final next = store.rememberSearch('b');
    final setting = store.setThemeMode('dark');
    files.resume.complete();
    await first;
    final data = store.validateBackup(await export);
    await Future.wait([next, setting]);
    final library = _library(data);
    final meta = SyncMeta.fromJson(library['syncMeta']);
    expect(listEquals(library['recentSearches'] as List, ['a']), isTrue);
    expect(meta.searchUpdatedAt.keys.single == 'a', isTrue);
    expect(data['themeMode'] == 'system', isTrue);
    expect(store.recentSearches.length, 2);
    expect(store.themeMode == 'dark', isTrue);
  });

  test(
    'newest progress, groups, live data and private local files survive merge',
    () async {
      final other = await fresh('other');
      final a = const FollowGroups.empty().saveName('甲');
      final b = const FollowGroups.empty().saveName('乙');
      final group = a.names.keys.single;
      final id = _drama(1).id;
      for (final target in [store, other]) {
        final local = target == store;
        await seed(
          target,
          SyncSnapshot(
            history: [
              _watch(1, base + (local ? 7 : 3), episode: local ? 2 : 8),
              _watch(2, base + (local ? 1 : 5), episode: local ? 9 : 1),
            ],
            favorites: [_drama(1), _drama(local ? 2 : 3)],
            followStates: {
              id: FollowState(
                knownEpisodes: local ? 7 : 9,
                readEpisodes: local ? 6 : 5,
                groupId: local ? group : b.names.keys.single,
                groupChangedAt: base + (local ? 6 : 3),
              ),
            },
            followGroups: local ? a : b,
            recentSearches: local ? ['A', 'b'] : ['c', 'a'],
            meta: SyncMeta(
              favoriteUpdatedAt: {id: base + (local ? 2 : 1)},
              searchUpdatedAt: local
                  ? {'a': base + 4, 'b': base + 1}
                  : {'a': base + 3, 'c': base + 5},
            ),
          ),
        );
        await target.setSourceGroups([local ? '甲' : '乙']);
        final key = _drama(local ? 2 : 3).id;
        await target.setCreditPoint(
          key,
          intro: true,
          point: const Duration(seconds: 3),
        );
        await target.saveFollowDownloadCursor({key: 1});
        await target.updateLiveLibrary(
          (_) => {
            'favorites': [
              {'source': 'demo', 'id': local ? 'x' : 'y', 'url': 'private'},
            ],
          },
        );
      }
      await store.saveFollowChecks({
        id: FollowCheck(DateTime.now()),
      }, epoch: store.profileEpoch);
      await store.writeLiveRecordingIndex('default', store.profileEpoch, {
        'entries': [],
      });
      await files.write('users/default/autoFollowProgress.json', {
        'demo:9': ['a'],
      });
      final backup = await other.exportBackup();
      for (var i = 0; i < 2; i++) {
        await store.importBackup(backup, merge: true);
      }
      final reopened = await open(files);
      expect(reopened.followChecks.containsKey(id), isTrue);
      expect(
        await reopened.readLiveRecordingIndex('default', reopened.profileEpoch)
            is Map,
        isTrue,
      );
      expect(
        await files.read('users/default/autoFollowProgress.json') is Map,
        isTrue,
      );
      final content = await reopened.exportBackup();
      for (final field in [
        'liveRecordingIndex',
        'autoFollowProgress',
        'followChecks',
        'private',
      ]) {
        expect(content.contains(field), isFalse);
      }
      final restored = await roundTrip(reopened);
      for (final current in [reopened, restored]) {
        final snapshot = await current.exportSyncSnapshot();
        expect(snapshot.history.length, 2);
        expect(
          snapshot.history.first.episode == 2 &&
              snapshot.history.first.position == 4,
          isTrue,
        );
        expect(
          snapshot.history.last.episode == 1 &&
              snapshot.history.last.position == 2,
          isTrue,
        );
        expect(snapshot.favorites.length, 3);
        expect(snapshot.followStates[id]?.knownEpisodes, 9);
        expect(snapshot.followStates[id]?.readEpisodes, 6);
        expect(current.followGroupOf(id) == group, isTrue);
        expect(current.followGroups.names.length, 2);
        expect(current.sourceGroups.length, 2);
        expect(current.followDownloadCursor.length, 2);
        for (final index in [2, 3]) {
          final intro = current.creditsFor(_drama(index).id).intro;
          expect(intro?.inMilliseconds, 3000);
        }
        expect((current.liveLibrary['favorites'] as List).length, 2);
        expect(listEquals(current.recentSearches, ['c', 'A', 'b']), isTrue);
        expect(snapshot.meta.searchUpdatedAt['a'] == base + 4, isTrue);
        expect(snapshot.meta.favoriteUpdatedAt[id] == base + 2, isTrue);
      }
      expect(
        await restored.readLiveRecordingIndex(
              'default',
              restored.profileEpoch,
            ) ==
            null,
        isTrue,
      );
    },
  );

  test(
    'per-user metadata stays isolated for local-only and backup-only users',
    () async {
      await store.saveProfile(
        id: 'default',
        name: '甲',
        sources: [],
        download: true,
        pin: 'sample',
      );
      await store.setForceLogin(false);
      await store.rememberSearch('a');
      final incoming = jsonDecode(await store.exportBackup()) as Map;
      await store.saveProfile(name: '乙', sources: ['demo'], download: true);
      final localId = store.profiles.last.id;
      final extra = store.profiles.last.toJson()..['id'] = 'extra';
      (incoming['profiles'] as List).add(extra);
      incoming['libraries']['extra'] = {
        'source': 'demo',
        'history': [_watch(7, base).toJson()],
        'favorites': [],
        'recentSearches': ['a'],
        'syncMeta': SyncMeta(searchUpdatedAt: {'a': base}).toJson(),
      };
      await store.switchProfile(localId);
      await store.rememberSearch('b');
      final localMeta = (await store.exportSyncSnapshot()).meta;
      final backup = jsonEncode(incoming);
      expect(await _refused(store.exportBackup()), isTrue);
      expect(await _refused(store.importBackup(backup, merge: true)), isTrue);
      await store.switchProfile('default', pin: 'sample');
      await store.importBackup(backup, merge: true);
      final reopened = await open(files);
      final restored = await roundTrip(reopened);
      for (final current in [reopened, restored]) {
        expect(current.profiles.length, 3);
        expect(current.adminProtected, isTrue);
        final data = current.validateBackup(await current.exportBackup());
        expect((data['libraries'] as Map).length, 3);
        expect(
          _library(data)['syncMeta']['searchUpdatedAt']['a'] != base,
          isTrue,
        );
        await current.switchProfile(localId);
        expect(current.recentSearches.single == 'b', isTrue);
        expect(
          mapEquals(
            (await current.exportSyncSnapshot()).meta.searchUpdatedAt,
            localMeta.searchUpdatedAt,
          ),
          isTrue,
        );
        await current.switchProfile('extra');
        expect(current.history.single.drama.id == _drama(7).id, isTrue);
        expect(current.recentSearches.single == 'a', isTrue);
        expect(
          (await current.exportSyncSnapshot()).meta.searchUpdatedAt['a'] ==
              base,
          isTrue,
        );
      }
    },
  );

  test(
    'old backups lack timestamps; explicit replacement ignores local deletions',
    () async {
      final data = jsonDecode(await store.exportBackup()) as Map;
      final library = _library(data);
      library.remove('syncMeta');
      library.remove('settings');
      library.remove('followStates');
      library['history'] = [_watch(1, base).toJson()..remove('updatedAt')];
      library['favorites'] = [_drama(1).toJson()];
      library['recentSearches'] = ['a', 'A'];
      final backup = jsonEncode(data);
      await store.clearRecentSearches();
      await store.clearHistory();
      await store.rememberSearch('b');
      await store.importBackup(backup, merge: true);
      expect(store.recentSearches.single == 'b', isTrue);
      expect(store.history.length, 0);
      await store.importBackup(backup);
      final current = await roundTrip(await open(files));
      expect(current.history.single.updatedAt.year, 2000);
      expect(current.recentSearches.single == 'a', isTrue);
      expect(current.favorites.length, 1);
      expect((await current.exportSyncSnapshot()).meta.isEmpty, isTrue);
    },
  );

  test(
    'updated and deleted records keep their timestamps against an older cloud',
    () async {
      final other = await fresh('other');
      final deleted = _drama(1).id;
      final alive = _drama(2).id;
      final old = SyncSnapshot(
        history: [_watch(1, base + 1), _watch(3, base - 1)],
        favorites: [_drama(1)],
        followStates: const {},
        recentSearches: const ['a'],
        meta: SyncMeta(
          searchClearedAt: base,
          searchUpdatedAt: {'a': base + 1},
          favoriteUpdatedAt: {deleted: base + 1},
        ),
      );
      await seed(store, old);
      await seed(
        other,
        SyncSnapshot(
          history: [_watch(2, base + 4)],
          favorites: [_drama(2)],
          followStates: const {},
          recentSearches: const ['b'],
          meta: SyncMeta(
            searchClearedAt: base,
            searchDeletedAt: {'a': base + 2},
            searchUpdatedAt: {'b': base + 3},
            favoriteDeletedAt: {deleted: base + 2},
            favoriteUpdatedAt: {alive: base + 4},
            historyDeletedAt: {deleted: base + 2},
            historyClearedAt: base,
          ),
        ),
      );
      final backup = await other.exportBackup();
      await store.importBackup(backup, merge: true);
      final target = await roundTrip(await open(files));
      final cloud = SyncSnapshot.decode(old.encode());
      final result = await target.mergeRemoteSyncSnapshot(
        cloud,
        epoch: target.profileEpoch,
        now: DateTime.now(),
      );
      expect(result?.remoteChanged, isTrue);
      for (final current in [store, await open(target.files)]) {
        final snapshot = await current.exportSyncSnapshot();
        expect(snapshot.recentSearches.single == 'b', isTrue);
        expect(snapshot.history.single.drama.id == alive, isTrue);
        expect(snapshot.favorites.single.id == alive, isTrue);
        expect(snapshot.followStates.containsKey(deleted), isFalse);
        expect(snapshot.meta.searchUpdatedAt['b'] == base + 3, isTrue);
        expect(snapshot.meta.searchClearedAt == base, isTrue);
        expect(snapshot.meta.historyClearedAt == base, isTrue);
        expect(snapshot.meta.searchDeletedAt['a'] == base + 2, isTrue);
        expect(snapshot.meta.favoriteDeletedAt[deleted] == base + 2, isTrue);
        expect(snapshot.meta.historyDeletedAt[deleted] == base + 2, isTrue);
      }
    },
  );

  test(
    '300 plus one histories and 100 plus one searches keep the newest through re-export',
    () async {
      final other = await fresh('other');
      await seed(
        store,
        SyncSnapshot(
          history: [for (var i = 0; i < 300; i++) _watch(i, base + i)],
          favorites: const [],
          followStates: const {},
          recentSearches: [for (var i = 0; i < 100; i++) 'q$i'],
          meta: SyncMeta(
            searchUpdatedAt: {for (var i = 0; i < 100; i++) 'q$i': base + i},
          ),
        ),
      );
      await seed(
        other,
        SyncSnapshot(
          history: [_watch(300, base + 300)],
          favorites: const [],
          followStates: const {},
          recentSearches: const ['q100'],
          meta: SyncMeta(searchUpdatedAt: {'q100': base + 100}),
        ),
      );
      await store.importBackup(await other.exportBackup(), merge: true);
      final reopened = await open(files);
      for (final current in [reopened, await roundTrip(reopened)]) {
        final snapshot = await current.exportSyncSnapshot();
        expect(snapshot.history.length, 300);
        expect(
          snapshot.history.indexed.every(
            (row) => row.$2.drama.id == _drama(300 - row.$1).id,
          ),
          isTrue,
        );
        expect(snapshot.recentSearches.length, 100);
        expect(
          snapshot.recentSearches.indexed.every(
            (row) => row.$2 == 'q${100 - row.$1}',
          ),
          isTrue,
        );
        expect(snapshot.meta.searchUpdatedAt.length, 100);
        expect(snapshot.meta.searchUpdatedAt.containsKey('q0'), isFalse);
      }
    },
  );

  test('a deletion frees a slot before the history cap applies', () async {
    await seed(
      store,
      SyncSnapshot(
        history: [for (var i = 0; i < 300; i++) _watch(i, base + i)],
        favorites: const [],
        followStates: const {},
      ),
    );
    final other = await fresh('other');
    await seed(
      other,
      SyncSnapshot(
        history: [_watch(300, base + 300)],
        favorites: const [],
        followStates: const {},
        meta: SyncMeta(historyDeletedAt: {_drama(299).id: base + 301}),
      ),
    );
    await store.importBackup(await other.exportBackup(), merge: true);
    final snapshot = await (await open(files)).exportSyncSnapshot();
    expect(snapshot.history.length, 300);
    expect(snapshot.history.last.drama.id == _drama(0).id, isTrue);
    expect(
      snapshot.history.any((item) => item.drama.id == _drama(299).id),
      isFalse,
    );
  });

  test(
    'favorite overflow aborts; a prior deletion allows exactly 20000',
    () async {
      final data = jsonDecode(await store.exportBackup()) as Map;
      final library = _library(data);
      library['favorites'] = [_drama(webDavMaxFavorites).toJson()];
      data['devicePreferences'] = {'playerWide': true};
      await files.write('users/default/favorites.json', [
        for (var i = 0; i < webDavMaxFavorites; i++)
          {'id': 'demo:$i', 'source': 'demo'},
      ]);
      final before = await files.dump();
      var called = false;
      expect(
        await _refused(
          store.importBackup(
            jsonEncode(data),
            merge: true,
            restoreSources: (_) async => called = true,
          ),
        ),
        isTrue,
      );
      expect(called, isFalse);
      expect(preferences.containsKey('playerWide'), isFalse);
      expect(mapEquals(before, await files.dump()), isTrue);
      final reopened = await open(files);
      expect(reopened.favorites.length, webDavMaxFavorites);
      library['syncMeta'] = SyncMeta(
        favoriteDeletedAt: {_drama(0).id: base},
      ).toJson();
      await reopened.importBackup(jsonEncode(data), merge: true);
      final after = await open(files);
      expect(after.favorites.length, webDavMaxFavorites);
      expect(after.isFavorite(_drama(0).id), isFalse);
      expect(after.isFavorite(_drama(webDavMaxFavorites).id), isTrue);
      final saved = _library(after.validateBackup(await after.exportBackup()));
      expect((saved['followStates'] as Map).length, webDavMaxFavorites);
      expect((saved['favorites'] as List).length, webDavMaxFavorites);
    },
  );

  test(
    'individually valid source groups cannot leave a non-exportable union',
    () async {
      final other = await fresh('other');
      await store.setSourceGroups([for (var i = 0; i < 100; i++) 'g$i']);
      await other.setSourceGroups(['new']);
      final backup = await other.exportBackup();
      final before = await store.exportBackup();
      expect(await _refused(store.importBackup(backup, merge: true)), isTrue);
      expect(await (await open(files)).exportBackup() == before, isTrue);
    },
  );

  test(
    'unsupported inputs fail validation and installation before any writes',
    () async {
      final content = await store.exportBackup();
      final before = await files.dump();
      final invalid = <void Function(Map, Map)>[
        (data, _) => data['libraries'] = {},
        (data, _) => data['devicePreferences'] = {'playerWide': {}},
        (_, library) =>
            library['history'] = [_watch(1, base).toJson()..['drama'] = {}],
        (_, library) =>
            library['history'] = List.filled(301, _watch(1, base).toJson()),
        (_, library) => library['favorites'] = [{}],
        (_, library) => library['followStates'] = {'missing': {}},
        (_, library) => library['syncMeta'] = [],
        (_, library) => library['syncMeta'] = {
          'searchDeletedAt': {'a': -1},
        },
        (_, library) =>
            library['syncMeta'] = {'historyClearedAt': 8640000000000000},
        (_, library) => library['settings']['recentSearches'] = [false],
        (_, library) => library['liveLibrary'] = {'favorites': true},
        (_, library) => library['recentSearches'] = List.filled(101, 'a'),
      ];
      for (final mutate in invalid) {
        final data = jsonDecode(content) as Map;
        mutate(data, _library(data));
        final backup = jsonEncode(data);
        expect(() => store.validateBackup(backup), throwsFormatException);
        expect(await _refused(store.importBackup(backup, merge: true)), isTrue);
      }
      expect(mapEquals(before, await files.dump()), isTrue);
    },
  );

  test(
    'only the supported synchronization fields are exported and persisted',
    () async {
      final data = jsonDecode(await store.exportBackup()) as Map;
      final library = _library(data);
      library['recentSearches'] = ['a'];
      library['syncMeta'] = {
        'searchUpdatedAt': {'a': base, 'b': base},
        'favoriteUpdatedAt': {'missing': base},
        'extra': 'unused',
      };
      await store.importBackup(jsonEncode(data));
      final meta = await files.read('users/default/syncMeta.json') as Map;
      expect(meta.containsKey('extra'), isFalse);
      expect((meta['favoriteUpdatedAt'] as Map).length, 0);
      expect((meta['searchUpdatedAt'] as Map).length, 1);
      final current = await roundTrip(store);
      expect(
        (await current.exportSyncSnapshot()).meta.searchUpdatedAt['a'] == base,
        isTrue,
      );
    },
  );

  for (final name in [
    'history',
    'favorites',
    'settings',
    'syncMeta',
    'followStates',
  ]) {
    test(
      'bad local $name blocks backup and merge without quarantine',
      () async {
        final backup = await store.exportBackup();
        final file = files.file('users/default/$name.json');
        final invalid = switch (name) {
          'history' => [
            {'drama': {}},
          ],
          'favorites' => [
            {'id': ' '},
          ],
          'settings' => {
            'recentSearches': [1],
          },
          'syncMeta' => {'searchClearedAt': 'bad'},
          _ => {
            'demo:1': {'knownEpisodes': -1},
          },
        };
        if (name == 'followStates') {
          await files.write('users/default/favorites.json', [
            _drama(1).toJson(),
          ]);
        }
        await file.writeAsString(jsonEncode(invalid));
        final before = await files.dump();
        expect(await _refused(store.exportBackup()), isTrue);
        expect(await _refused(store.importBackup(backup, merge: true)), isTrue);
        expect(mapEquals(before, await files.dump()), isTrue);
        await store.importBackup(backup);
        expect((await open(files)).configurationError == null, isTrue);
      },
    );
  }

  test(
    'unreadable and previously quarantined local files cannot become empty backups',
    () async {
      await store.rememberSearch('a');
      final backup = await store.exportBackup();
      for (final name in [
        'users.json',
        'settings.json',
        'syncMeta.json',
        'history.json',
      ]) {
        files.failRead = name;
        expect(await _refused(store.exportBackup()), isTrue);
        expect(await _refused(store.importBackup(backup, merge: true)), isTrue);
      }
      files.failRead = null;
      final history = files.file('users/default/history.json');
      await history.writeAsString('{');
      expect(await _refused(store.exportBackup()), isTrue);
      expect(await history.exists(), isTrue);
      final reopened = await open(files);
      expect(await File('${history.path}.corrupt').exists(), isTrue);
      expect(await _refused(reopened.exportBackup()), isTrue);
      expect(
        await _refused(reopened.importBackup(backup, merge: true)),
        isTrue,
      );
      expect(await File('${history.path}.corrupt').exists(), isTrue);
    },
  );

  test(
    'an intact fallback file is still usable when the primary is damaged',
    () async {
      const name = 'users/default/history.json';
      await files.write(name, [_watch(1, base).toJson()]);
      await files.write(name, [_watch(2, base).toJson()]);
      await files.file(name).writeAsString('{');
      final content = await store.exportBackup();
      await store.importBackup(content, merge: true);
      final target = await roundTrip(await open(files));
      expect(target.history.single.drama.id == _drama(1).id, isTrue);
    },
  );

  for (final failure in ['syncMeta.json.tmp', 'users.json.tmp', 'device']) {
    test(
      '$failure failure rolls back files and device preferences; retry works',
      () async {
        await store.rememberSearch('a');
        await store.setPlayerWide(false);
        await store.writeLiveRecordingIndex('default', store.profileEpoch, {
          'entries': [],
        });
        final other = await fresh('other');
        await other.rememberSearch('b');
        final data = jsonDecode(await other.exportBackup()) as Map;
        data['devicePreferences'] = {
          'playerWide': true,
          'sideBarExpanded': false,
        };
        final backup = jsonEncode(data);
        final before = await files.dump();
        final epoch = store.profileEpoch;
        var calls = 0;
        Future<void> install() => store.importBackup(
          backup,
          merge: true,
          restoreSources: (_) async => calls++,
        );
        if (failure == 'device') {
          device.writesLeft = 2;
        } else {
          files.failWrite = failure;
        }
        expect(await _refused(install()), isTrue);
        expect(calls, 0);
        expect(store.profileEpoch, epoch);
        expect(mapEquals(before, await files.dump()), isTrue);
        expect(await Directory('${files.root.path}.new').exists(), isFalse);
        expect(await Directory('${files.root.path}.old').exists(), isFalse);
        await preferences.reload();
        expect(preferences.containsKey('sideBarExpanded'), isFalse);
        expect(preferences.getBool('playerWide'), isFalse);
        expect((await open(files)).recentSearches.single == 'a', isTrue);
        files.failWrite = null;
        device.writesLeft = null;
        await install();
        expect(calls, 1);
        expect(store.profileEpoch, epoch + 1);
        expect((await open(files)).recentSearches.length, 2);
        expect(preferences.getBool('sideBarExpanded'), isFalse);
        expect(preferences.getBool('playerWide'), isTrue);
      },
    );
  }

  for (final exporting in [true, false]) {
    test(
      'admin lock during ${exporting ? 'export' : 'merge'} cancels the operation',
      () async {
        await store.saveProfile(
          id: 'default',
          name: '甲',
          sources: [],
          download: true,
          pin: 'sample',
        );
        final backup = await store.exportBackup();
        final before = await files.dump();
        files.pauseRead = 'history.json';
        final operation = exporting
            ? _refused(store.exportBackup())
            : _refused(store.importBackup(backup, merge: true));
        await files.reading.future;
        store.lock();
        files.resume.complete();
        expect(await operation, isTrue);
        expect(mapEquals(before, await files.dump()), isTrue);
        expect(store.locked, isTrue);
      },
    );
  }

  test(
    'loss of loaded metadata does not turn it into an old-style backup',
    () async {
      final original = await store.exportBackup();
      await store.rememberSearch('a');
      final meta = files.file('users/default/syncMeta.json');
      await meta.rename('${meta.path}.missing');
      expect(await _refused(store.exportBackup()), isTrue);
      expect(await _refused(store.importBackup(original, merge: true)), isTrue);
      expect(store.recentSearches.length, 1);
    },
  );

  test(
    'two valid libraries over the combined byte limit abort before commit',
    () async {
      const name = 'users/default/settings.json';
      final block = List.filled(512, 'x' * 65536);
      final other = await fresh('other');
      await files.write(name, {'old': block});
      await other.files.write(name, {'new': block});
      final before = await files.file(name).length();
      expect((await store.exportBackup()).length < backupMaxBytes, isTrue);
      final backup = await other.exportBackup();
      var called = false;
      await expectLater(
        store.importBackup(
          backup,
          merge: true,
          restoreSources: (_) async => called = true,
        ),
        throwsStateError,
      );
      expect(called, isFalse);
      expect(await files.file(name).length(), before);
      expect((await files.read(name) as Map).keys.single == 'old', isTrue);
    },
  );

  test(
    'a failed source callback leaves the committed data visible and the queue usable',
    () async {
      final other = await fresh('other');
      await other.rememberSearch('a');
      final epoch = store.profileEpoch;
      final backup = await other.exportBackup();
      expect(
        await _refused(
          store.importBackup(
            backup,
            merge: true,
            restoreSources: (_) async => throw StateError('source'),
          ),
        ),
        isTrue,
      );
      expect(store.profileEpoch, epoch + 1);
      expect(store.recentSearches.single == 'a', isTrue);
      await store.rememberSearch('b');
      expect((await roundTrip(await open(files))).recentSearches.length, 2);
    },
  );

  test(
    'restore publishes the new epoch once after sources; stale sync work is skipped',
    () async {
      final other = await fresh('other');
      await other.rememberSearch('a');
      final backup = await other.exportBackup();
      final epoch = store.profileEpoch;
      final entered = Completer<void>();
      final resume = Completer<void>();
      var changes = 0;
      var sync = 0;
      store.addListener(() => changes++);
      store.addSyncListener((_) => sync++);
      final install = store.importBackup(
        backup,
        merge: true,
        restoreSources: (_) async {
          entered.complete();
          await resume.future;
        },
      );
      await entered.future;
      final saved = await files.read('users/default/settings.json') as Map;
      final stale = store.applySyncSnapshot(SyncSnapshot.empty(), epoch: epoch);
      final snapshot = store.exportBackup();
      final oldEpoch = store.profileEpoch;
      final notifications = changes;
      resume.complete();
      await install;
      expect(oldEpoch, epoch);
      expect(notifications, 0);
      expect((saved['recentSearches'] as List).length, 1);
      expect(await stale, isFalse);
      expect(store.profileEpoch, epoch + 1);
      expect(changes, 1);
      expect(sync, 0);
      final library = _library(store.validateBackup(await snapshot));
      expect((library['recentSearches'] as List).length, 1);
    },
  );
}
