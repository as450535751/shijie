import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/local_files.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/webdav_client.dart';
import 'package:duanju_app/webdav_sync.dart';
import 'package:duanju_app/webdav_sync_data.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _config = WebDavConfig(url: 'http://127.0.0.1:1', autoSync: false);
const _strong = '"v1"';
const _pin = '357921';
const _delay = Duration(milliseconds: 25);

class _Files extends LocalFiles {
  _Files(super.root);

  bool failRestore = false;
  Future<void> Function()? holdSearchWrite;

  @override
  Future<void> write(String name, Object? value) async {
    if (name == 'users/default/settings.json') await holdSearchWrite?.call();
    await super.write(name, value);
  }

  @override
  Future<void> replaceAll(
    Map<String, Object?> files, {
    Future<void> Function()? beforeCommit,
  }) async {
    if (failRestore) throw const FileSystemException('fixture');
    await super.replaceAll(files, beforeCommit: beforeCommit);
  }
}

class _Dav extends WebDavClient {
  _Dav() : super(_config);

  var remote = const WebDavDownload(notFound: true);
  Future<WebDavDownload> Function()? read;
  Future<String?> Function()? verify;
  Future<String?> Function()? write;
  final requests = <String>[];
  final validators = <String?>[];
  final uploads = <({String? version, bool create, bool overwrite})>[];
  final readStarted = Completer<void>();
  final writeStarted = Completer<void>();

  @override
  Future<WebDavDownload> download(
    String fileName, {
    String? ifNoneMatch,
    int maxBytes = webDavMaxSyncBytes,
  }) async {
    requests.add(fileName);
    validators.add(ifNoneMatch);
    if (!readStarted.isCompleted) readStarted.complete();
    return read != null ? await read!() : remote;
  }

  @override
  Future<String?> verifiedSyncEtag(String fileName, String content) async =>
      await verify?.call();

  @override
  Future<String?> upload(
    String fileName,
    String content, {
    String? ifMatch,
    bool createOnly = false,
    bool onlyIfMissing = false,
    bool explicitOverwrite = false,
    int maxBytes = webDavMaxSyncBytes,
  }) async {
    uploads.add((
      version: ifMatch,
      create: onlyIfMissing || createOnly,
      overwrite: explicitOverwrite,
    ));
    if (!writeStarted.isCompleted) writeStarted.complete();
    final version = write != null ? await write!() : _strong;
    remote = WebDavDownload(content: content, etag: version);
    return version;
  }
}

Future<_Files> _files() async {
  final dir = await Directory.systemTemp.createTemp('backup_sync_test_');
  addTearDown(() => dir.delete(recursive: true));
  return _Files(Directory('${dir.path}/store'));
}

Future<LocalStore> _open(LocalFiles files) async {
  final store = await LocalStore.open(
    await SharedPreferences.getInstance(),
    files,
  );
  addTearDown(store.dispose);
  return store;
}

WebDavSyncController _controller(
  LocalStore store,
  _Dav dav, {
  WebDavClient Function(WebDavConfig)? factory,
  Duration startDelay = _delay,
}) {
  final controller = WebDavSyncController(
    store,
    startDelay: startDelay,
    debounceDelay: _delay,
    clientFactory: factory ?? (_) => dav,
  );
  addTearDown(controller.dispose);
  return controller;
}

Future<String> _backup() async {
  final copy = await _open(await _files());
  await copy.rememberSearch('restored');
  return copy.exportBackup();
}

WebDavDownload _remote({String? etag = _strong}) {
  final now = DateTime.now();
  return WebDavDownload(
    etag: etag,
    content: SyncSnapshot(
      history: const [],
      favorites: const [],
      followStates: const {},
      recentSearches: const ['cloud'],
      meta: SyncMeta(searchUpdatedAt: {'cloud': now.millisecondsSinceEpoch}),
    ).encode(),
  );
}

Future<void> _protectAdmin(LocalStore store) => store.saveProfile(
  id: 'default',
  name: 'Admin',
  sources: const [],
  download: true,
  pin: _pin,
);

Future<void> _waitForTimer() => Future<void>.delayed(_delay * 4);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({'webdav.lastSyncAt': 1}));

  test(
    'restore cancels timers and lifecycle sync until manual success',
    () async {
      final store = await _open(await _files());
      final dav = _Dav()..remote = _remote();
      final controller = _controller(store, dav);
      final backup = await _backup();
      final entered = Completer<void>();
      final finish = Completer<void>();
      await controller.saveConfig(_config);
      await controller.setAutoSync(true);
      final restore = store.importBackup(
        backup,
        merge: true,
        restoreSources: (_) {
          entered.complete();
          return finish.future;
        },
      );
      await entered.future;
      controller.onResumed();
      controller.onPaused();
      await _waitForTimer();
      expect(dav.requests.isEmpty, isTrue);
      finish.complete();
      await restore;
      expect(controller.autoSyncPausedAfterRestore, isTrue);
      expect(controller.config.autoSync, isTrue);
      expect(store.recentSearches.contains('restored'), isTrue);
      await store.rememberSearch('edit');
      await controller.setAutoSync(false);
      await controller.setAutoSync(true);
      await controller.saveConfig(_config.copyWith(autoSync: true));
      controller.onResumed();
      controller.onPaused();
      await _waitForTimer();
      expect(dav.requests.isEmpty, isTrue);
      final exported = jsonDecode(await store.exportBackup()) as Map;
      expect(
        (exported['settings'] as Map).containsKey(
          'webDavRestorePausedProfiles',
        ),
        isFalse,
      );
      final result = await controller.syncNow();
      expect(result.downloaded && result.uploaded, isTrue);
      expect(controller.autoSyncPausedAfterRestore, isFalse);
      await store.rememberSearch('next');
      await _waitForTimer();
      expect(dav.requests.length >= 2, isTrue);
    },
  );

  test('in-flight download and queued sync do not cross a restore', () async {
    final store = await _open(await _files());
    final oldResponse = Completer<WebDavDownload>();
    final dav = _Dav()..read = () => oldResponse.future;
    final controller = _controller(store, dav);
    await controller.saveConfig(_config);
    final active = controller.syncNow();
    await dav.readStarted.future;
    final waiting = controller.syncNow();
    await store.importBackup(await _backup());
    oldResponse.complete(_remote());
    for (final result in [await active, await waiting]) {
      expect(result.skipped, isTrue);
      expect(result.downloaded || result.uploaded, isFalse);
      expect(result.message.startsWith('同步完成'), isFalse);
    }
    expect(dav.requests.length, 1);
    expect(dav.uploads.isEmpty, isTrue);
    expect(setEquals(store.recentSearches.toSet(), {'restored'}), isTrue);
    expect(controller.lastSyncAt, isNull);
  });

  test(
    'restore invalidates an in-flight version probe before upload',
    () async {
      final store = await _open(await _files());
      final probeStarted = Completer<void>();
      final version = Completer<String?>();
      final dav = _Dav()
        ..remote = _remote(etag: null)
        ..verify = () {
          probeStarted.complete();
          return version.future;
        };
      final controller = _controller(store, dav);
      await controller.saveConfig(_config);
      await store.rememberSearch('local');
      final active = controller.syncNow();
      await probeStarted.future;
      await store.importBackup(await _backup());
      version.complete(_strong);
      expect((await active).skipped, isTrue);
      expect(dav.uploads.isEmpty, isTrue);
      expect(setEquals(store.recentSearches.toSet(), {'restored'}), isTrue);
    },
  );

  test('restore waits for issued uploads but stops their retries', () async {
    final store = await _open(await _files());
    final pending = Completer<String?>();
    final dav = _Dav()..write = () => pending.future;
    final controller = _controller(store, dav);
    final backup = await _backup();
    final restoring = Completer<void>();
    final committed = Completer<void>();
    store.backupRestoring.addListener(() {
      if (store.backupRestoring.value) restoring.complete();
    });
    await controller.saveConfig(_config);
    final active = controller.syncNow();
    await dav.writeStarted.future;
    final restore = store.importBackup(
      backup,
      restoreSources: (_) async => committed.complete(),
    );
    await restoring.future;
    expect(committed.isCompleted, isFalse);
    pending.completeError(const WebDavException('fixture', statusCode: 409));
    expect((await active).skipped, isTrue);
    await restore;
    expect(committed.isCompleted, isTrue);
    expect(dav.requests.length, 1);
    expect(dav.uploads.length, 1);
    expect(controller.autoSyncPausedAfterRestore, isTrue);
  });

  test(
    'precommit failure releases guard and restarts automatic sync',
    () async {
      final files = await _files();
      final store = await _open(files);
      final dav = _Dav();
      final controller = _controller(store, dav, startDelay: _delay * 4);
      final backup = await _backup();
      await controller.saveConfig(_config);
      await controller.setAutoSync(true);
      files.failRestore = true;
      await expectLater(store.importBackup(backup), throwsStateError);
      expect(store.backupRestoring.value, isFalse);
      expect(controller.autoSyncPausedAfterRestore, isFalse);
      expect(store.recentSearches.isEmpty, isTrue);
      await dav.writeStarted.future.timeout(const Duration(seconds: 3));
      expect(dav.uploads.single.create, isTrue);
    },
  );

  test(
    'source failure after commit still leaves the restored profile paused',
    () async {
      final store = await _open(await _files());
      final controller = _controller(store, _Dav());
      await expectLater(
        store.importBackup(
          await _backup(),
          restoreSources: (_) async {
            throw StateError('fixture');
          },
        ),
        throwsStateError,
      );
      expect(store.backupRestoring.value, isFalse);
      expect(controller.autoSyncPausedAfterRestore, isTrue);
      expect(store.recentSearches.contains('restored'), isTrue);
    },
  );

  test(
    'pause persists on reopen and leaves a local-only user eligible',
    () async {
      final files = await _files();
      final initial = await _open(files);
      await _protectAdmin(initial);
      final backup = await initial.exportBackup();
      await initial.saveProfile(
        name: 'Guest',
        sources: const [],
        download: false,
      );
      final guest = initial.profiles
          .singleWhere((profile) => !profile.admin)
          .id;
      await initial.importBackup(backup, merge: true);

      final store = await _open(files);
      final dav = _Dav();
      final controller = _controller(store, dav);
      expect(store.locked, isTrue);
      await store.switchProfile('default', pin: _pin);
      await controller.saveConfig(_config);
      await controller.setAutoSync(true);
      expect(controller.autoSyncPausedAfterRestore, isTrue);
      controller.onResumed();
      await _waitForTimer();
      expect(dav.requests.isEmpty, isTrue);

      await store.switchProfile(guest);
      expect(controller.autoSyncPausedAfterRestore, isFalse);
      await dav.writeStarted.future.timeout(const Duration(seconds: 3));
      expect(dav.requests.single == 'sync-$guest.json', isTrue);
      await store.switchProfile('default', pin: _pin);
      expect(controller.autoSyncPausedAfterRestore, isTrue);
      await controller.pushOverwrite();
      expect(dav.uploads.last.overwrite, isTrue);
      expect(controller.autoSyncPausedAfterRestore, isFalse);
      expect((await _open(files)).webDavSyncPausedAfterRestore, isFalse);
    },
  );

  test('damaged-store recovery stays paused after unlock', () async {
    final files = await _files();
    final original = await _open(files);
    await _protectAdmin(original);
    await original.rememberSearch('restored');
    final backup = await original.exportBackup();
    await files.write(LocalFiles.marker, const {});
    final store = await _open(files);
    expect(store.configurationError, isNotNull);
    final dav = _Dav()..remote = _remote();
    final controller = _controller(store, dav);
    await store.recoverBackup(backup, pin: _pin);
    await store.switchProfile('default', pin: _pin);
    await controller.saveConfig(_config);
    await controller.setAutoSync(true);
    controller.onResumed();
    await _waitForTimer();
    expect(dav.requests.isEmpty, isTrue);
    expect(store.recentSearches.contains('restored'), isTrue);
    await controller.pullOverwrite();
    expect(controller.autoSyncPausedAfterRestore, isFalse);
    expect(setEquals(store.recentSearches.toSet(), {'cloud'}), isTrue);
  });

  test(
    'missing strong ETag reports partial and keeps dirty retry state',
    () async {
      final store = await _open(await _files());
      final dav = _Dav();
      final controller = _controller(store, dav);
      await controller.saveConfig(_config.copyWith(autoSync: true));
      await store.rememberSearch('local');
      await controller.syncNow();
      final lastGood = controller.lastSyncAt;
      dav.remote = _remote(etag: 'W/"v2"');
      await expectLater(
        controller.syncNow(),
        throwsA(
          isA<WebDavPartialSyncException>().having(
            (error) => error.cause is WebDavException,
            'preserves cause',
            isTrue,
          ),
        ),
      );
      expect(dav.uploads.length, 1);
      expect(
        setEquals(store.recentSearches.toSet(), {'cloud', 'local'}),
        isTrue,
      );
      expect(controller.lastSyncAt == lastGood, isTrue);
      expect(controller.lastSyncWasPartial, isTrue);
      expect(controller.lastError?.contains('未上传'), isTrue);
      dav.remote = _remote();
      controller.onResumed();
      await _waitForTimer();
      expect(dav.uploads.length, 2);
      expect(dav.validators[2], isNull);
      expect(controller.lastError, isNull);
    },
  );

  for (final code in [409, 412]) {
    test(
      'persistent HTTP $code retains partial state until successful retry',
      () async {
        final store = await _open(await _files());
        final dav = _Dav()
          ..remote = _remote()
          ..write = () async =>
              throw WebDavException('fixture', statusCode: code);
        final controller = _controller(store, dav);
        await controller.saveConfig(_config);
        await store.importBackup(await _backup());
        await expectLater(
          controller.syncNow(),
          throwsA(
            isA<WebDavPartialSyncException>().having(
              (error) => error.statusCode,
              'preserves status',
              code,
            ),
          ),
        );
        expect(dav.requests.length, 3);
        expect(dav.uploads.length, 3);
        expect(
          dav.uploads.every((upload) => upload.version == _strong),
          isTrue,
        );
        expect(
          setEquals(store.recentSearches.toSet(), {'restored', 'cloud'}),
          isTrue,
        );
        expect(controller.autoSyncPausedAfterRestore, isTrue);
        expect(controller.lastSyncAt, isNull);
        dav.write = null;
        final retry = await controller.syncNow();
        expect(retry.uploaded, isTrue);
        expect(retry.downloaded, isFalse);
        expect(controller.autoSyncPausedAfterRestore, isFalse);
      },
    );
  }

  test('upload-only failure does not claim a local merge', () async {
    final store = await _open(await _files());
    final dav = _Dav()
      ..write = () async =>
          throw const WebDavException('fixture', statusCode: 507);
    final controller = _controller(store, dav);
    await controller.saveConfig(_config);
    await store.rememberSearch('local');
    await expectLater(
      controller.syncNow(),
      throwsA(
        isA<WebDavException>().having(
          (error) => error is WebDavPartialSyncException,
          'partial result',
          isFalse,
        ),
      ),
    );
    expect(controller.lastSyncAt, isNull);
    expect(controller.lastSyncWasPartial, isFalse);
  });

  test(
    'damage on conflict retry holds auto sync and preserves partial cause',
    () async {
      final store = await _open(await _files());
      final dav = _Dav()
        ..remote = _remote()
        ..write = () async =>
            throw const WebDavException('fixture', statusCode: 409);
      dav.read = () async =>
          dav.requests.length == 1 ? dav.remote : throw WebDavDamagedFile();
      final controller = _controller(store, dav);
      await controller.saveConfig(_config.copyWith(autoSync: true));
      await store.rememberSearch('local');
      await expectLater(
        controller.syncNow(),
        throwsA(
          isA<WebDavPartialSyncException>().having(
            (error) => error.cause is WebDavDamagedFile,
            'preserves damaged-file cause',
            isTrue,
          ),
        ),
      );
      controller.onResumed();
      controller.onPaused();
      await _waitForTimer();
      expect(dav.requests.length, 2);
      expect(dav.uploads.length, 1);
    },
  );

  test(
    'config change skips pending work and normal sync uses the new target',
    () async {
      final store = await _open(await _files());
      final pending = Completer<WebDavDownload>();
      final old = _Dav()..read = () => pending.future;
      final next = _Dav();
      final controller = _controller(
        store,
        old,
        factory: (config) => config.directory == 'next' ? next : old,
      );
      await controller.saveConfig(_config);
      final active = controller.syncNow();
      await old.readStarted.future;
      final waiting = controller.syncNow();
      await controller.saveConfig(_config.copyWith(directory: 'next'));
      pending.complete(_remote());
      expect((await active).skipped, isTrue);
      expect((await waiting).skipped, isTrue);
      expect(old.uploads.isEmpty && next.requests.isEmpty, isTrue);
      expect(store.recentSearches.isEmpty, isTrue);
      expect(controller.lastSyncAt, isNull);
      expect((await controller.syncNow()).uploaded, isTrue);
      expect(next.requests.length, 1);
    },
  );

  test('queued local merge rechecks the config before writing', () async {
    final files = await _files();
    final store = await _open(files);
    final dav = _Dav()..remote = _remote();
    final controller = _controller(store, dav);
    await controller.saveConfig(_config);
    final writing = Completer<void>();
    final release = Completer<void>();
    files.holdSearchWrite = () {
      writing.complete();
      return release.future;
    };
    final localEdit = store.rememberSearch('local');
    await writing.future;
    final active = controller.syncNow();
    await dav.readStarted.future;
    await controller.saveConfig(_config.copyWith(directory: 'next'));
    files.holdSearchWrite = null;
    release.complete();
    await localEdit;
    expect((await active).skipped, isTrue);
    expect(setEquals(store.recentSearches.toSet(), {'local'}), isTrue);
    expect(dav.uploads.isEmpty, isTrue);
  });

  test(
    'account switch isolates in-flight work and persisted success times',
    () async {
      final files = await _files();
      final store = await _open(files);
      await _protectAdmin(store);
      await store.saveProfile(
        name: 'Guest',
        sources: const [],
        download: false,
      );
      final guest = store.profiles.singleWhere((profile) => !profile.admin).id;
      final dav = _Dav();
      final controller = _controller(store, dav);
      await controller.saveConfig(_config);
      expect(controller.lastSyncAt, isNull);
      await controller.syncNow();
      final adminTime = controller.lastSyncAt;
      final late = Completer<WebDavDownload>();
      final reading = Completer<void>();
      dav.read = () {
        reading.complete();
        return late.future;
      };
      final active = controller.syncNow();
      await reading.future;
      await store.switchProfile(guest);
      late.complete(_remote());
      expect((await active).skipped, isTrue);
      expect(store.recentSearches.isEmpty, isTrue);
      expect(controller.lastSyncAt, isNull);
      final reopened = _controller(await _open(files), _Dav());
      expect(reopened.lastSyncAt, isNull);
      await store.switchProfile('default', pin: _pin);
      expect(controller.lastSyncAt == adminTime, isTrue);
      await controller.clearConfig();
      expect(controller.lastSyncAt, isNull);
    },
  );
}
