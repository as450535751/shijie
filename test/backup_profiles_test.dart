import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/app_language.dart';
import 'package:duanju_app/follow_state.dart';
import 'package:duanju_app/local_files.dart';
import 'package:duanju_app/local_profiles.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_preferences.dart';
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

const _pin = 'test-a';
const _drama = Drama(id: 'demo:a', source: 'demo', title: '示例甲');
const _next = Drama(id: 'demo:b', source: 'demo', title: '示例乙');

WatchEntry _watch(Drama drama) => WatchEntry(
  drama: drama,
  episode: 1,
  position: 8,
  duration: 60,
  updatedAt: DateTime.utc(2026),
);

class _Files extends LocalFiles {
  _Files(super.root);

  String? failRead;
  String? failWrite;

  @override
  Future<List<int>> load(File file) {
    if (path.normalize(file.path) == failRead) {
      failRead = null;
      throw const FileSystemException();
    }
    return super.load(file);
  }

  @override
  Future<void> persist(File file, String content, {bool flush = true}) {
    if (path.normalize(file.path) == failWrite) {
      failWrite = null;
      throw const FileSystemException();
    }
    return super.persist(file, content, flush: flush);
  }
}

class _Preferences extends InMemorySharedPreferencesStore {
  _Preferences() : super.empty();

  bool failSecond = false;
  int changes = 0;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (failSecond && ++changes == 2) {
      failSecond = false;
      return false;
    }
    return super.setValue(valueType, key, value);
  }
}

Future<bool> _rejected(Future<void> action, [String? message]) async {
  try {
    await action;
    return false;
  } on StateError catch (error) {
    return message == null || error.message == tr(message);
  } on FormatException {
    return message == null;
  }
}

void _addUser(Map<String, dynamic> data, String id) {
  (data['profiles'] as List).add(
    LocalProfile(
      id: id,
      name: '示例',
      sources: const ['demo'],
      download: false,
    ).toJson(),
  );
  (data['libraries'] as Map)[id] = {
    'source': 'demo',
    'favorites': [_next.toJson()],
    'history': [_watch(_next).toJson()],
    'recentSearches': ['乙'],
  };
}

void main() {
  late Directory sandbox;
  late _Files files;
  late _Preferences storage;
  late SharedPreferences preferences;
  late LocalStore store;

  setUp(() async {
    SourceSite.install(const [SourceSite('demo', '示例', '')]);
    sandbox = await Directory.systemTemp.createTemp('profiles-');
    files = _Files(Directory(path.join(sandbox.path, 'store')));
    SharedPreferences.setMockInitialValues({});
    SharedPreferencesStorePlatform.instance = storage = _Preferences();
    preferences = await SharedPreferences.getInstance();
    store = await LocalStore.open(preferences, files);
  });

  tearDown(() async {
    store.dispose();
    SourceSite.install(const []);
    SharedPreferences.setMockInitialValues({});
    await sandbox.delete(recursive: true);
  });

  Future<void> reopen() async {
    store.dispose();
    await preferences.reload();
    store = await LocalStore.open(preferences, LocalFiles(files.root));
  }

  Future<void> protect([String pin = _pin]) => store.saveProfile(
    id: 'default',
    name: '管理',
    sources: const [],
    download: true,
    pin: pin,
  );

  Future<String> addLocal() async {
    await store.saveProfile(
      name: '示例',
      sources: const ['demo'],
      download: true,
    );
    return store.profiles.singleWhere((p) => !p.admin).id;
  }

  Future<Map<String, dynamic>> backup() async =>
      jsonDecode(await store.exportBackup()) as Map<String, dynamic>;

  test('旧单用户备份合并后保留本机用户、所有资料和管理员登录保护', () async {
    final old = await store.exportBackup();
    await protect();
    final id = await addLocal();
    await store.switchProfile(id);
    final epoch = store.profileEpoch;
    await store.updateFollowGroups((g) => g.saveName('示例组'), epoch: epoch);
    final group = store.followGroups.names.keys.single;
    await store.toggleFavorite(_drama, groupId: group);
    await store.saveWatch(_watch(_drama));
    await store.saveFollowChecks({
      _drama.id: FollowCheck(DateTime.utc(2026)),
    }, epoch: epoch);
    await store.rememberSearch('甲');
    await store.rememberSearch('丙');
    await store.forgetSearch('丙');
    await store.setPlaybackPreferences(
      const PlaybackPreferences(autoFollow: true, autoFollowEpisodes: 2),
    );
    await store.recordAutoFollow(_next, epoch: epoch, completedEpisode: '1');
    await store.updateLiveLibrary((_) => {'mode': 'demo'});
    await store.writeLiveRecordingIndex(id, epoch, {'count': 1});
    await files.write('users/$id/live_schedule.json', {'plans': []});
    final before = (await store.exportSyncSnapshot()).meta;
    final saved = await files.dump()
      ..removeWhere(
        (k, _) => !k.startsWith('users/$id/') || !k.endsWith('.json'),
      );
    expect(saved.length, 9);
    await store.switchProfile('default', pin: _pin);
    await store.importBackup(old, merge: true);
    expect(store.locked, isTrue);
    await reopen();
    expect(store.profiles.length, 2);
    expect(store.profiles.where((p) => p.admin).length, 1);
    expect(store.profile.admin && store.adminProtected, isTrue);
    expect(store.forceLogin && store.locked, isTrue);
    await store.switchProfile('default', pin: _pin);
    final after = await files.dump();
    expect(saved.entries.every((e) => after[e.key] == e.value), isTrue);
    expect(((await backup())['libraries'] as Map).containsKey(id), isTrue);
    await store.switchProfile(id);
    expect(store.canDownload && store.canBrowse, isTrue);
    expect(store.history.single.drama.id == _drama.id, isTrue);
    expect(store.followGroupOf(_drama.id) == group, isTrue);
    expect(store.followChecks.containsKey(_drama.id), isTrue);
    expect(store.recentSearches.single == '甲', isTrue);
    final meta = (await store.exportSyncSnapshot()).meta;
    expect(jsonEncode(before) == jsonEncode(meta), isTrue);
    expect(meta.searchDeletedAt.length, 1);
    expect(store.liveLibrary['mode'] == 'demo', isTrue);
    final index = await store.readLiveRecordingIndex(id, store.profileEpoch);
    expect(index is Map && index['count'] == 1, isTrue);
    await store.recordAutoFollow(
      _next,
      epoch: store.profileEpoch,
      completedEpisode: '2',
    );
    expect(store.isFavorite(_next.id), isTrue);
  });

  test('同名用户按 ID 分库，仅备份用户不继承残留目录', () async {
    await protect();
    final data = await backup();
    _addUser(data, 'other');
    final id = await addLocal();
    await store.switchProfile(id);
    await store.rememberSearch('甲');
    await store.saveWatch(_watch(_drama));
    await store.switchProfile('default', pin: _pin);
    await files.write('users/other/history.json', [_watch(_drama).toJson()]);
    await files.write('users/other/settings.json', {
      'liveLibrary': {'extra': true},
    });
    await store.importBackup(jsonEncode(data), merge: true);
    await reopen();
    expect(store.profiles.length, 3);
    expect(store.profiles.where((p) => p.name == '示例').length, 2);
    await store.switchProfile(id);
    expect(store.history.single.drama.id == _drama.id, isTrue);
    expect(store.recentSearches.single == '甲' && store.canDownload, isTrue);
    await store.switchProfile('other');
    expect(
      store.canDownload || store.liveLibrary.containsKey('extra'),
      isFalse,
    );
    expect(store.recentSearches.single == '乙', isTrue);
    expect(store.history.single.drama.id == _next.id, isTrue);
    expect(store.isFavorite(_next.id), isTrue);
  });

  test('受保护的同 ID 用户保留本机密码，任一端要求启动登录即锁定', () async {
    await protect('test-b');
    final id = await addLocal();
    final data = await backup();
    await protect();
    await store.saveProfile(
      id: id,
      name: '示例',
      sources: const ['demo'],
      download: true,
      pin: 'test-c',
    );
    await store.setForceLogin(false);
    await store.importBackup(jsonEncode(data), merge: true);
    await reopen();
    expect(store.profiles.length, 2);
    expect(store.forceLogin && store.locked, isTrue);
    await store.switchProfile('default', pin: _pin);
    await store.switchProfile(id, pin: 'test-c');
    expect(store.profile.protected && !store.locked, isTrue);
  });

  test('明确替换移除旧用户，旧备份省略登录设置时按备份管理员保护登录', () async {
    final initial = await store.exportBackup();
    await protect();
    final id = await addLocal();
    await files.write('users/$id/settings.json', {'source': 'demo'});
    final protected = await backup()
      ..remove('forceLogin');
    await store.importBackup(initial, merge: false);
    await reopen();
    expect(store.profiles.length, 1);
    expect(store.locked || store.adminProtected, isFalse);
    expect(await files.read('users/$id/settings.json') == null, isTrue);
    await store.importBackup(jsonEncode(protected), merge: true);
    await reopen();
    expect(store.profiles.length, 2);
    expect(store.adminProtected && store.forceLogin && store.locked, isTrue);
    await store.switchProfile('default', pin: _pin);
  });

  test('损坏恢复验证原管理员并保留替换语义', () async {
    final initial = await store.exportBackup();
    await protect();
    await addLocal();
    final admin = store.profile.toJson();
    await files.write(LocalFiles.marker, {
      'profiles': [admin, admin],
    });
    await reopen();
    expect(store.configurationError != null && store.locked, isTrue);
    expect(await _rejected(store.recoverBackup(initial, pin: '')), isTrue);
    await store.recoverBackup(initial, pin: _pin);
    await reopen();
    expect(store.configurationError == null, isTrue);
    expect(store.profiles.length, 1);
    expect(store.adminProtected || store.locked, isFalse);
  });

  test('用户数量按合并后的唯一 ID 计数，恰好 20 人可合并', () async {
    await protect();
    final data = await backup();
    for (var i = 0; i < 18; i++) {
      _addUser(data, 'demo$i');
    }
    final id = await addLocal();
    await store.importBackup(jsonEncode(data), merge: true);
    await reopen();
    expect(store.profiles.length, 20);
    expect(store.profiles.any((p) => p.id == id), isTrue);
    expect(store.configurationError == null && store.locked, isTrue);
  });

  for (final fault in [
    '超过上限',
    '读取用户资料',
    '写入用户资料',
    '写入设备偏好',
    '资料损坏',
    '资料类型不符',
  ]) {
    test('$fault 时不提交，重开后用户目录和设备偏好保持原状', () async {
      await protect();
      final data = await backup();
      data['devicePreferences'] = {
        'sideBarExpanded': false,
        'playerWide': true,
      };
      await store.setSideBarExpanded(true);
      final id = await addLocal();
      final name = 'users/$id/settings.json';
      await files.write(name, {'source': 'demo'});
      String? message;
      switch (fault) {
        case '超过上限':
          for (var i = 0; i < 19; i++) {
            _addUser(data, 'demo$i');
          }
          message = '合并后将超过 20 个本地用户，已取消恢复';
        case '读取用户资料':
          files.failRead = path.normalize(path.join(files.root.path, name));
          message = '无法读取本机用户资料，已取消恢复';
        case '写入用户资料':
          files.failWrite = path.normalize('${files.root.path}.new/$name.tmp');
        case '写入设备偏好':
          storage.failSecond = true;
        case '资料损坏':
          await File(path.join(files.root.path, name)).writeAsString('[');
          message = '本机用户资料损坏，已取消恢复';
        case '资料类型不符':
          await files.write('users/$id/history.json', {});
          message = '本机用户资料损坏，已取消恢复';
      }
      final before = await files.dump();
      var restored = false;
      final action = store.importBackup(
        jsonEncode(data),
        merge: true,
        restoreSources: (_) async => restored = true,
      );
      expect(await _rejected(action, message), isTrue);
      expect(restored || store.locked || storage.failSecond, isFalse);
      expect(files.failRead == null, isTrue);
      expect(files.failWrite == null && store.sideBarExpanded, isTrue);
      expect(await Directory('${files.root.path}.new').exists(), isFalse);
      expect(await Directory('${files.root.path}.old').exists(), isFalse);
      await reopen();
      expect(store.profiles.length, 2);
      expect(store.profiles.any((p) => p.id == id), isTrue);
      expect(store.adminProtected && store.locked, isTrue);
      expect(mapEquals(before, await files.dump()), isTrue);
      expect(preferences.getBool('sideBarExpanded') == true, isTrue);
      expect(preferences.containsKey('playerWide'), isFalse);
    });
  }

  test('无法区分的用户目录以及无保护多用户备份在提交前拒绝', () async {
    final invalid = await backup();
    _addUser(invalid, 'other');
    await protect();
    final collision = await backup();
    _addUser(collision, 'same');
    _addUser(collision, 'SAME');
    final before = await files.dump();
    for (final data in [invalid, collision]) {
      expect(
        await _rejected(store.importBackup(jsonEncode(data), merge: true)),
        isTrue,
      );
    }
    await reopen();
    expect(mapEquals(before, await files.dump()), isTrue);
    expect(store.profiles.length, 1);
    expect(store.adminProtected && store.locked, isTrue);
  });
}
