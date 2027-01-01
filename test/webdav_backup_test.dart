import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/app_build.dart';
import 'package:duanju_app/local_files.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/webdav_client.dart';
import 'package:duanju_app/webdav_sync.dart';
import 'package:duanju_app/webdav_sync_data.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _BackupServer {
  final files = <String, List<int>>{};
  bool supportsMove = true;
  bool discard = false;
  int conflict = HttpStatus.preconditionFailed;
  int hiddenReads = 0;
  int? readError;
  int requests = 0;
  int reads = 0;
  int writes = 0;
  int unguarded = 0;
  int fileDeletes = 0;
  List<int> Function(List<int>)? transform;
  Future<void> Function()? onRead;

  void _write(
    HttpResponse response,
    String name,
    List<int> bytes,
    bool guarded,
  ) {
    if (!guarded) unguarded++;
    if (guarded && files.containsKey(name)) {
      response.statusCode = conflict;
      return;
    }
    if (name.endsWith('.tmp')) {
      files[name] = bytes;
    } else {
      writes++;
      if (!discard) files[name] = transform?.call(bytes) ?? bytes;
    }
    response.statusCode = HttpStatus.created;
  }

  Future<void> handle(HttpRequest request) async {
    requests++;
    final name = request.uri.pathSegments.last;
    final response = request.response;
    final body = await request.fold(
      <int>[],
      (data, part) => data..addAll(part),
    );
    switch (request.method) {
      case 'PUT':
        _write(
          response,
          name,
          body,
          request.headers.value(HttpHeaders.ifNoneMatchHeader) == '*',
        );
      case 'MOVE':
        if (!supportsMove) {
          response.statusCode = HttpStatus.methodNotAllowed;
          break;
        }
        final target = Uri.parse(request.headers.value('Destination')!);
        _write(
          response,
          target.pathSegments.last,
          files[name]!,
          request.headers.value('Overwrite') == 'F',
        );
        if (response.statusCode == HttpStatus.created) files.remove(name);
      case 'DELETE':
        if (!name.endsWith('.tmp')) fileDeletes++;
        files.remove(name);
        response.statusCode = HttpStatus.noContent;
      case 'PROPFIND':
        response.statusCode = HttpStatus.multiStatus;
        response.write('<d:multistatus xmlns:d="DAV:">');
        for (final file in files.keys) {
          response.write(
            '<d:response><d:href>/${Uri.encodeComponent(file)}</d:href></d:response>',
          );
        }
        response.write('</d:multistatus>');
      case 'GET':
        reads++;
        final callback = onRead;
        onRead = null;
        await callback?.call();
        if (readError != null) {
          response.statusCode = readError!;
        } else if (reads <= hiddenReads || !files.containsKey(name)) {
          response.statusCode = HttpStatus.notFound;
        } else {
          response.add(files[name]!);
        }
      default:
        response.statusCode = HttpStatus.methodNotAllowed;
    }
    await response.close();
  }
}

Future<bool> _fails<T extends Object>(
  Future<void> action, [
  bool Function(T)? check,
]) async {
  try {
    await action;
    return false;
  } catch (error) {
    return error is T && (check == null || check(error));
  }
}

Future<bool> _unverified(Future<void> action, {int? status}) =>
    _fails<WebDavException>(
      action,
      (error) =>
          error.message.contains('未验证') &&
          (status == null || error.statusCode == status),
    );

void main() {
  final instant = DateTime(2026, 2, 28, 12, 30, 45, 123, 456);
  const legacy = '$appSlug-backup-2026-02-28.json';
  final makeName = WebDavSyncController.fullBackupFileName;
  final timeOf = WebDavSyncController.fullBackupTime;
  final small = jsonEncode({'version': 1});
  final other = jsonEncode({'version': 2});
  final invalid = [
    'other-backup-2026-02-28.json',
    '$appSlug-backup-zzz.json',
    '$appSlug-backup-2026-02-29.json',
    '$appSlug-backup-2026-02-28T250000.000000Z-${'a' * 12}.json',
    '$appSlug-backup-2026-02-28T120000.000000Z-short.json',
    '$appSlug-backup-../$legacy',
    '$appSlug-backup-..\\$legacy',
    '$legacy.tmp',
  ];

  test(
    'version names preserve UTC microseconds and separate identical clocks',
    () {
      final first = makeName(instant);
      final second = makeName(instant.toUtc());
      expect(first != second, isTrue);
      expect(
        first.startsWith('$appSlug-backup-') && first.endsWith('.json'),
        isTrue,
      );
      expect(first.contains(':'), isFalse);
      expect(timeOf(first) == instant.toUtc(), isTrue);
      expect(timeOf(second) == instant.toUtc(), isTrue);
      expect(timeOf(legacy) == DateTime(2026, 2, 28), isTrue);
      expect(invalid.every((name) => timeOf(name) == null), isTrue);
    },
  );

  test(
    'mixed precision ordering is deterministic at the local day boundary',
    () {
      final midnight = DateTime(2026, 2, 28);
      final previous = makeName(
        midnight.subtract(const Duration(microseconds: 1)),
      );
      final current = makeName(midnight);
      final next = makeName(midnight.add(const Duration(microseconds: 1)));
      final sorted = WebDavSyncController.sortFullBackups([
        ...invalid,
        previous,
        legacy,
        next,
        next,
        current,
      ]);
      expect(listEquals(sorted, [next, current, legacy, previous]), isTrue);
    },
  );

  group('WebDAV full backup', () {
    late _BackupServer server;
    late LocalStore store;
    late WebDavSyncController controller;
    late String name;

    setUp(() async {
      final http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => http.close(force: true));
      server = _BackupServer();
      http.listen(server.handle);
      final root = await Directory.systemTemp.createTemp('backup-test-');
      addTearDown(() => root.delete(recursive: true));
      SharedPreferences.setMockInitialValues({});
      store = await LocalStore.open(
        await SharedPreferences.getInstance(),
        LocalFiles(Directory('${root.path}/data')),
        pinHasher: (_, _) async => '0' * 64,
      );
      addTearDown(store.dispose);
      controller = WebDavSyncController(store);
      addTearDown(controller.dispose);
      final uri = Uri(
        scheme: 'http',
        host: http.address.address,
        port: http.port,
      );
      await controller.saveConfig(
        WebDavConfig(url: uri.toString(), autoSync: false),
      );
      name = makeName(instant);
    });

    test(
      'same-second versions and an old daily file remain separately readable',
      () async {
        final content = await store.exportBackup();
        final newer = makeName(instant.add(const Duration(microseconds: 1)));
        server.files[legacy] = utf8.encode(other);
        for (final unrelated in invalid) {
          server.files[unrelated] = utf8.encode(other);
        }
        await Future.wait([
          controller.uploadFullBackup(name, content),
          controller.uploadFullBackup(newer, small),
        ]);
        expect(server.reads, 2);
        expect(server.writes, 2);
        expect(server.unguarded, 0);
        expect(server.fileDeletes, 0);
        expect(
          server.files[name]!.length < utf8.encode(content).length,
          isTrue,
        );
        final names = await controller.listFullBackups();
        expect(listEquals(names, [newer, name, legacy]), isTrue);
        expect(
          await controller.downloadFullBackup(names.first) == small,
          isTrue,
        );
        expect(await controller.downloadFullBackup(name) == content, isTrue);
        expect(await controller.downloadFullBackup(legacy) == other, isTrue);
        expect(
          controller.lastSyncAt == null && controller.lastError == null,
          isTrue,
        );
      },
    );

    test('independent clients can back up at the exact same instant', () async {
      final root = await Directory.systemTemp.createTemp('backup-peer-');
      addTearDown(() => root.delete(recursive: true));
      SharedPreferences.setMockInitialValues({});
      final peerStore = await LocalStore.open(
        await SharedPreferences.getInstance(),
        LocalFiles(Directory('${root.path}/data')),
      );
      addTearDown(peerStore.dispose);
      final peer = WebDavSyncController(peerStore);
      addTearDown(peer.dispose);
      await peer.saveConfig(controller.config);
      final peerName = makeName(instant.toUtc());
      await Future.wait([
        controller.uploadFullBackup(name, small),
        peer.uploadFullBackup(peerName, other),
      ]);
      expect(server.writes, 2);
      expect(server.files.length, 2);
      expect(server.unguarded, 0);
      final names = await controller.listFullBackups();
      expect(listEquals(names, await peer.listFullBackups()), isTrue);
      expect(await controller.downloadFullBackup(peerName) == other, isTrue);
      expect(await peer.downloadFullBackup(name) == small, isTrue);
    });

    test(
      'unrecognized paths are refused before opening a connection',
      () async {
        for (final file in invalid) {
          expect(
            await _fails<WebDavException>(
              controller.uploadFullBackup(file, small),
            ),
            isTrue,
          );
          expect(
            await _fails<WebDavException>(controller.downloadFullBackup(file)),
            isTrue,
          );
        }
        expect(server.requests, 0);
      },
    );

    for (final move in [true, false]) {
      for (final status in [
        HttpStatus.conflict,
        HttpStatus.preconditionFailed,
      ]) {
        test(
          'create-only ${move ? 'MOVE' : 'PUT'} preserves files on $status',
          () async {
            final target = move ? name : legacy;
            server.supportsMove = move;
            server.conflict = status;
            server.files[target] = utf8.encode(other);
            expect(
              await _fails<WebDavException>(
                controller.uploadFullBackup(target, small),
                (error) => error.statusCode == status,
              ),
              isTrue,
            );
            expect(server.writes, 0);
            expect(server.reads, 0);
            expect(server.fileDeletes, 0);
            expect(server.unguarded, 0);
            expect(server.files.length, 1);
            expect(
              listEquals(server.files[target], utf8.encode(other)),
              isTrue,
            );
          },
        );
      }
    }

    test(
      'a newly created file becomes readable on the third attempt',
      () async {
        server.supportsMove = false;
        server.hiddenReads = 2;
        await controller.uploadFullBackup(name, small);
        expect(server.writes, 1);
        expect(server.unguarded, 0);
        expect(server.reads, 3);
        expect(controller.syncing, isFalse);
      },
    );

    test(
      'a missing write stays unverified without changing normal sync state',
      () async {
        await controller.syncNow();
        server.readError = HttpStatus.forbidden;
        expect(await _fails<WebDavException>(controller.syncNow()), isTrue);
        final lastError = controller.lastError;
        final lastSync = controller.lastSyncAt;
        expect(lastError != null && lastSync != null, isTrue);
        server.readError = null;
        server.files[legacy] = utf8.encode(other);
        server.discard = true;
        final before = server.reads;
        expect(
          await _unverified(controller.uploadFullBackup(name, small)),
          isTrue,
        );
        expect(server.reads - before, 3);
        expect(server.fileDeletes, 0);
        expect(listEquals(server.files[legacy], utf8.encode(other)), isTrue);
        expect(controller.syncing, isFalse);
        expect(
          controller.lastError == lastError &&
              controller.lastSyncAt == lastSync,
          isTrue,
        );
        server.discard = false;
        await controller.uploadFullBackup(name, small);
        expect(
          controller.lastError == lastError &&
              controller.lastSyncAt == lastSync,
          isTrue,
        );
      },
    );

    test(
      'decompressed content is checked even when storage changes encoding',
      () async {
        server.transform = gzip.decode;
        final content = await store.exportBackup();
        await controller.uploadFullBackup(name, content);
        expect(server.reads, 1);
        expect(listEquals(server.files[name], utf8.encode(content)), isTrue);
      },
    );

    test('a truncated compressed file cannot pass verification', () async {
      server.transform = (bytes) => bytes.sublist(0, bytes.length - 4);
      final content = await store.exportBackup();
      expect(
        await _unverified(controller.uploadFullBackup(name, content)),
        isTrue,
      );
      expect(server.reads, 1);
      expect(server.fileDeletes, 0);
      expect(controller.lastError == null, isTrue);
    });

    test(
      'valid replacement JSON and a truncated plaintext body both fail',
      () async {
        server.transform = (_) => utf8.encode(other);
        expect(
          await _unverified(controller.uploadFullBackup(name, small)),
          isTrue,
        );
        server.transform = (bytes) => bytes.sublist(0, bytes.length - 1);
        expect(
          await _unverified(controller.uploadFullBackup(legacy, small)),
          isTrue,
        );
        expect(server.reads, 2);
        expect(server.writes, 2);
        expect(server.fileDeletes, 0);
      },
    );

    test(
      'a denied read is unverified with status and no further attempts',
      () async {
        server.readError = HttpStatus.forbidden;
        expect(
          await _unverified(
            controller.uploadFullBackup(name, small),
            status: HttpStatus.forbidden,
          ),
          isTrue,
        );
        expect(server.reads, 1);
        expect(server.fileDeletes, 0);
        expect(controller.syncing, isFalse);
      },
    );

    test(
      'a configuration change during verification also invalidates queued work',
      () async {
        server.onRead = () => controller.saveConfig(
          controller.config.copyWith(directory: 'other'),
        );
        final current = _unverified(controller.uploadFullBackup(name, small));
        final queued = _fails<StateError>(
          controller.uploadFullBackup(legacy, other),
        );
        expect(await current, isTrue);
        expect(await queued, isTrue);
        expect(server.writes, 1);
        expect(server.reads, 1);
        expect(controller.syncing, isFalse);
      },
    );

    Future<String> addGuest() async {
      await store.saveProfile(
        id: store.profile.id,
        name: 'test',
        sources: const [],
        download: false,
        pin: 'test00',
      );
      await store.saveProfile(
        name: 'guest',
        sources: const [],
        download: false,
      );
      return store.profiles.singleWhere((profile) => !profile.admin).id;
    }

    test(
      'neither a locked administrator nor a guest can use backup operations',
      () async {
        final guest = await addGuest();
        Future<void> checkDenied() async {
          expect(
            await _fails<StateError>(controller.uploadFullBackup(name, small)),
            isTrue,
          );
          expect(
            await _fails<StateError>(controller.listFullBackups()),
            isTrue,
          );
          expect(
            await _fails<StateError>(controller.downloadFullBackup(name)),
            isTrue,
          );
        }

        store.lock();
        expect(store.locked, isTrue);
        await checkDenied();
        await store.switchProfile(guest);
        expect(!store.locked && !store.profile.admin, isTrue);
        await checkDenied();
        expect(server.requests, 0);
      },
    );

    test(
      'a download started by an administrator cannot return data to a guest',
      () async {
        final guest = await addGuest();
        server.files[legacy] = utf8.encode(small);
        server.onRead = () => store.switchProfile(guest);
        expect(
          await _fails<StateError>(controller.downloadFullBackup(legacy)),
          isTrue,
        );
        expect(server.reads, 1);
        expect(controller.syncing, isFalse);
      },
    );
  });
}
