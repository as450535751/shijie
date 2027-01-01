import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/backup_sources.dart';
import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/local_files.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/source_modules.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _detail = 'fake_detail';

String _url(String key) => Uri.https('unit.invalid', '/$key').toString();

Map<String, String> _sub(String key) => {'url': _url(key), 'name': key};

Map<String, String> _package(String id) => {
  'id': id,
  'manifest': jsonEncode({'id': id}),
  'code': _detail,
};

bool _safe(String text) =>
    text.isNotEmpty &&
    !text.contains(_detail) &&
    !text.contains('unit.invalid');

Future<bool> _stopped(Future<Object> result) async {
  try {
    await result;
    return false;
  } on AppFailure catch (failure) {
    return _safe(failure.toString());
  } catch (_) {
    return false;
  }
}

class _Repository extends AppRepository {
  bool enabled = true;
  bool failStatus = false;
  bool failList = false;
  Map<String, dynamic>? status;
  int reads = 0;
  final subscriptions = <String, String>{};
  final attempts = <String>[];
  final replies = <String, Map<String, dynamic>>{};
  final installed = <String>[];
  final files = <String, Map<String, String>>{};
  final written = <String>[];

  @override
  bool get supportsSourceManagement => enabled;

  Map<String, dynamic> _state() => {
    'count': subscriptions.length,
    'url': subscriptions.keys.firstOrNull ?? '',
    'subscriptions': [
      for (final entry in subscriptions.entries)
        {'url': entry.key, 'name': entry.value},
    ],
  };

  @override
  Future<Map<String, dynamic>> tvboxStatus() async {
    reads++;
    if (failStatus) throw StateError(_detail);
    if (!enabled) return super.tvboxStatus();
    return status ?? _state();
  }

  @override
  Future<Map<String, dynamic>> tvboxSubscribe(
    String url, {
    String name = '',
  }) async {
    attempts.add(url);
    if (url == _url('bad')) throw StateError(_detail);
    if (replies[url] case final reply?) return reply;
    subscriptions[url] = name;
    return _state();
  }

  @override
  Future<List<SourceModule>> modules() async {
    if (failList) throw StateError(_detail);
    return [for (final id in installed) SourceModule(id: id, name: id)];
  }

  @override
  Future<Map<String, String>> moduleRead(String id) async =>
      files[id] ?? (throw StateError(_detail));

  @override
  Future<void> moduleWrite(
    String id, {
    required String code,
    required String manifest,
  }) async {
    if (id == _detail) throw StateError(_detail);
    written.add(id);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<LocalStore> _store() async {
  final root = await Directory.systemTemp.createTemp('sources-');
  addTearDown(() => root.delete(recursive: true));
  SharedPreferences.setMockInitialValues({});
  final store = await LocalStore.open(
    await SharedPreferences.getInstance(),
    LocalFiles(Directory('${root.path}/store')),
  );
  addTearDown(store.dispose);
  return store;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'collects complete modules and only subscription address and name',
    () async {
      final store = await _store();
      final repo = _Repository()
        ..installed.add('one')
        ..files['one'] = _package('one')
        ..status = {
          'count': 2,
          'url': _url('a'),
          'subscriptions': [
            {..._sub('a'), 'extra': _detail},
            {'url': ' ${_url('b')} '},
          ],
        };
      final data = store.validateBackup(await exportFullBackup(store, repo));
      final packages = data['modulePackages'] as List;
      final subs = data['subscriptions'] as List;
      expect((data['modules'] as List).length, 1);
      expect(packages.length, 1);
      expect(packages.first['code'] == _detail, isTrue);
      expect(subs.length, 2);
      expect((subs.first as Map).length, 2);
      expect(subs.first['name'] == 'a', isTrue);
      expect(subs.last['url'] == _url('b') && subs.last['name'] == '', isTrue);
    },
  );

  test('empty list and unsupported repository both allow export', () async {
    final store = await _store();
    for (final enabled in [true, false]) {
      final repo = _Repository()..enabled = enabled;
      final data = store.validateBackup(await exportFullBackup(store, repo));
      expect((data['subscriptions'] as List).length, 0);
      expect((data['modulePackages'] as List).length, 0);
      expect(repo.reads, 1);
    }
  });

  test('subscription read failure stops export without raw details', () async {
    final store = await _store();
    final repo = _Repository()..failStatus = true;
    expect(await _stopped(readBackupSubscriptions(repo)), isTrue);
    expect(await _stopped(exportFullBackup(store, repo)), isTrue);
  });

  test('missing or contradictory subscription status stops export', () async {
    final repo = _Repository();
    for (final status in <Map<String, dynamic>>[
      {},
      {'count': 0},
      {'subscriptions': null},
      {'subscriptions': {}},
      {'subscriptions': [], 'count': 1},
      {'subscriptions': [], 'count': '0'},
      {'subscriptions': [], 'url': _url('a')},
      {'subscriptions': [], 'supportedCount': 1},
      {'subscriptions': [], 'skippedCount': 1},
      {'subscriptions': [], 'error': _detail},
      {'subscriptions': [], 'ok': false},
    ]) {
      repo.status = status;
      expect(await _stopped(readBackupSubscriptions(repo)), isTrue);
    }
  });

  test('one broken subscription prevents exporting a partial list', () async {
    final repo = _Repository();
    for (final row in [
      null,
      1,
      {},
      {'url': 1},
      {'url': ' '},
      {..._sub('b'), 'name': null},
    ]) {
      repo.status = {
        'subscriptions': [_sub('a'), row],
      };
      expect(await _stopped(readBackupSubscriptions(repo)), isTrue);
    }
  });

  test('module listing and package read failures stop export safely', () async {
    final store = await _store();
    final repo = _Repository()..failList = true;
    expect(await _stopped(exportFullBackup(store, repo)), isTrue);
    repo
      ..failList = false
      ..installed.addAll(['one', 'two'])
      ..files['one'] = _package('one');
    expect(await _stopped(exportFullBackup(store, repo)), isTrue);
    expect(repo.reads, 0);
  });

  test(
    'incomplete module files and duplicate ids cannot be exported',
    () async {
      final repo = _Repository()..installed.add('one');
      for (final files in <Map<String, String>>[
        {'manifest': _detail},
        {'code': _detail},
        {..._package('one'), 'code': ' '},
        {..._package('one'), 'manifest': ''},
      ]) {
        repo.files['one'] = files;
        expect(await _stopped(readBackupModules(repo)), isTrue);
      }
      repo
        ..files['one'] = _package('one')
        ..installed.add('one');
      expect(await _stopped(readBackupModules(repo)), isTrue);
    },
  );

  test(
    'restore keeps local names and adds each trimmed address once',
    () async {
      final repo = _Repository()
        ..subscriptions[_url('a')] = 'local'
        ..subscriptions[_url('other')] = 'other';
      final data = {
        'subscriptions': [
          {'url': ' ${_url('a')} '},
          _sub('b'),
          {'url': ' ${_url('b')} ', 'name': 'second'},
        ],
      };
      await restoreBackupSubscriptions(repo, data);
      await restoreBackupSubscriptions(repo, data);
      expect(repo.attempts.length, 1);
      expect(repo.subscriptions.length, 3);
      expect(repo.subscriptions[_url('a')] == 'local', isTrue);
      expect(repo.subscriptions[_url('b')] == 'b', isTrue);
    },
  );

  test(
    'failed attempts are deduplicated and later additions continue',
    () async {
      final repo = _Repository()
        ..subscriptions[_url('a')] = 'local'
        ..replies[_url('b')] = {'error': _detail}
        ..replies[_url('c')] = {'subscriptions': []};
      final message = await restoreBackupSubscriptions(repo, {
        'subscriptions': ['a', 'bad', 'bad', 'b', 'c', 'd'].map(_sub).toList(),
      });
      expect(repo.attempts.length, 4);
      expect(repo.subscriptions.length, 2);
      expect(repo.subscriptions.containsKey(_url('d')), isTrue);
      expect(_safe(message ?? ''), isTrue);
      expect(message?.contains('3'), isTrue);
    },
  );

  test('disabled or incomplete status skips all subscription writes', () async {
    for (final repo in [
      _Repository()..enabled = false,
      _Repository()..status = {},
      _Repository()..status = {'subscriptions': [], 'count': 1},
      _Repository()
        ..status = {
          'subscriptions': [_sub('a'), null],
        },
    ]) {
      final message = await restoreBackupSubscriptions(repo, {
        'subscriptions': [_sub('a'), _sub('a'), _sub('b')],
      });
      expect(repo.attempts.length, 0);
      expect(_safe(message ?? '') && message!.contains('2'), isTrue);
    }
  });

  test(
    'status exception after commit preserves settings and modules',
    () async {
      final store = await _store();
      await store.setThemeMode('dark');
      final content = await store.exportBackup(
        modules: ['one'],
        modulePackages: [_package('one')],
        subscriptions: [_sub('a')],
      );
      await store.setThemeMode('light');
      final repo = _Repository()..failStatus = true;
      final messages = await applyFullBackup(store, repo, content);
      expect(store.themeMode == 'dark', isTrue);
      expect(repo.written.length, 1);
      expect(repo.attempts.length, 0);
      expect(messages.length, 3);
      expect(messages.every(_safe), isTrue);
    },
  );

  test('both sources report partial results without exposing inputs', () async {
    final store = await _store();
    final content = await store.exportBackup(
      modules: [_detail, 'one'],
      modulePackages: [_package(_detail), _package('one')],
      subscriptions: [_sub('bad'), _sub('a')],
    );
    final repo = _Repository();
    final messages = await applyFullBackup(store, repo, content);
    expect(repo.written.length, 1);
    expect(repo.subscriptions.length, 1);
    expect(messages.length, 3);
    expect(messages.every(_safe), isTrue);
    expect(
      messages.skip(1).every((m) => '1'.allMatches(m).length == 2),
      isTrue,
    );
  });

  test('invalid backup fails before any source or setting changes', () async {
    final store = await _store();
    await store.setThemeMode('dark');
    final data = store.validateBackup(
      await store.exportBackup(
        modulePackages: [_package('one')],
        subscriptions: [_sub('a')],
      ),
    );
    data['subscriptions'] = [_sub('a'), null];
    await store.setThemeMode('light');
    final repo = _Repository();
    var rejected = false;
    try {
      await applyFullBackup(store, repo, jsonEncode(data));
    } on FormatException {
      rejected = true;
    }
    expect(rejected, isTrue);
    expect(store.themeMode == 'light', isTrue);
    expect(repo.reads, 0);
    expect(repo.written.length, 0);
  });

  test('empty and legacy backups do not require source access', () async {
    final store = await _store();
    final content = await store.exportBackup();
    final data = store.validateBackup(content)
      ..remove('modulePackages')
      ..remove('modules')
      ..remove('subscriptions');
    final repo = _Repository()..failStatus = true;
    for (final backup in [content, jsonEncode(data)]) {
      final messages = await applyFullBackup(store, repo, backup);
      expect(messages.length, 0);
    }
    expect(repo.reads, 0);
    expect(repo.written.length, 0);
  });

  test(
    'legacy module references and empty files are reported, not installed',
    () async {
      final store = await _store();
      final content = await store.exportBackup(
        modules: ['old', 'blank'],
        modulePackages: [
          {..._package('blank'), 'code': ''},
        ],
      );
      final repo = _Repository();
      final messages = await applyFullBackup(store, repo, content);
      expect(repo.written.length, 0);
      expect(store.takeRestoredModules().length, 2);
      expect(messages.length, 2);
      expect(messages.last.contains('2'), isTrue);
    },
  );
}
