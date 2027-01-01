import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/settings/backup_actions.dart';
import 'package:duanju_app/webdav_client.dart';
import 'package:duanju_app/webdav_sync.dart';
import 'package:duanju_app/webdav_sync_data.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _BackupRepository extends FakeRepository {
  _BackupRepository(this.store);

  final LocalStore store;
  final modulesWritten = <String, Map<String, String>>{};
  final subscriptions = <Map<String, String>>[];

  @override
  Future<void> moduleWrite(
    String id, {
    required String code,
    required String manifest,
  }) async {
    if (store.locked || !store.profile.admin) {
      throw StateError('admin required');
    }
    modulesWritten[id] = {'manifest': manifest, 'code': code};
  }

  @override
  Future<Map<String, dynamic>> tvboxStatus() async {
    if (store.locked) throw StateError('login required');
    return {'subscriptions': subscriptions};
  }

  @override
  Future<Map<String, dynamic>> tvboxSubscribe(
    String url, {
    String name = '',
  }) async {
    if (store.locked) throw StateError('login required');
    subscriptions.add({'url': url, 'name': name});
    return {};
  }
}

class _FakeWebDavServer {
  _FakeWebDavServer._(this._server, this.username, this.password) {
    _server.listen(_handle);
  }

  final HttpServer _server;
  final String username;
  final String password;
  final Set<String> collections = {'/dav/'};
  final Map<String, ({String content, String etag})> files = {};
  int _rev = 0;
  int getRequests = 0;
  int putRequests = 0;
  int finalPuts = 0;
  int finalMoves = 0;
  int moveConflicts = 0;
  String? lastPutMatch;
  String? concurrentWrite;
  int? moveStatus;
  int? probeStatus;
  int? finalMoveStatus;
  int? finalPutStatus;
  bool collectionConflict = false;
  bool hideCollection = false;
  bool hideEtag = false;
  bool weakGetEtag = false;
  bool headEtag = false;
  bool propfindEtag = false;
  bool wrongPropfindHref = false;
  int propfindPropertyStatus = HttpStatus.ok;
  int versionProbes = 0;
  void Function()? beforeVersionProbe;
  bool rejectStages = false;
  bool missingParentConflict = false;
  bool getConflict = false;
  int guardedReads = 0;
  bool checkConditions = false;
  int conditionErrors = 0;
  bool ignoreMoveCondition = false;
  bool interruptStaging = false;
  bool rejectCleanup = false;
  Future<void> Function()? beforeFinalMove;

  String get baseUrl => 'http://127.0.0.1:${_server.port}/dav/';
  static const syncPath = '/dav/shijie/sync-default.json';

  WebDavConfig config({bool autoSync = false}) => WebDavConfig(
    url: baseUrl,
    username: username,
    password: password,
    autoSync: autoSync,
  );

  SyncSnapshot get snapshot => SyncSnapshot.decode(files[syncPath]!.content);

  static Future<_FakeWebDavServer> start({
    String username = 'alice',
    String password = 'secret',
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    return _FakeWebDavServer._(server, username, password);
  }

  Future<void> close() => _server.close(force: true);

  String _listing(String prefix) {
    final entries = <String>[
      '<d:response><d:href>$prefix</d:href></d:response>',
    ];
    for (final collection in collections) {
      if (collection == prefix || !collection.startsWith(prefix)) continue;
      final rest = collection.substring(prefix.length);
      if (rest.endsWith('/') &&
          !rest.substring(0, rest.length - 1).contains('/')) {
        entries.add('<d:response><d:href>$collection</d:href></d:response>');
      }
    }
    for (final path in files.keys) {
      if (!path.startsWith(prefix)) continue;
      final rest = path.substring(prefix.length);
      if (rest.contains('/')) continue;
      entries.add('<d:response><d:href>$path</d:href></d:response>');
    }
    return '<?xml version="1.0" encoding="utf-8"?>'
        '<d:multistatus xmlns:d="DAV:">${entries.join()}</d:multistatus>';
  }

  bool _authorized(HttpRequest request) {
    final expected =
        'Basic ${base64Encode(utf8.encode('$username:$password'))}';
    return request.headers.value(HttpHeaders.authorizationHeader) == expected;
  }

  void _applyConcurrentWrite(String path) {
    if (concurrentWrite case final other?) {
      concurrentWrite = null;
      files[path] = (content: other, etag: '"v${++_rev}"');
    }
  }

  Future<void> _handle(HttpRequest request) async {
    if (!_authorized(request)) {
      request.response
        ..statusCode = HttpStatus.unauthorized
        ..headers.set(HttpHeaders.wwwAuthenticateHeader, 'Basic realm="dav"');
      await request.response.close();
      return;
    }
    final reqPath = request.uri.path;
    switch (request.method) {
      case 'HEAD':
        versionProbes++;
        beforeVersionProbe?.call();
        final entry = files[reqPath];
        if (!headEtag) {
          request.response.statusCode = HttpStatus.methodNotAllowed;
        } else if (entry == null) {
          request.response.statusCode = HttpStatus.notFound;
        } else {
          request.response.headers.set(HttpHeaders.etagHeader, entry.etag);
        }
        await request.response.close();
      case 'PROPFIND':
        await request.drain<void>();
        if (propfindEtag && files.containsKey(reqPath)) {
          versionProbes++;
          final href = wrongPropfindHref ? '/other.json' : reqPath;
          final tag = files[reqPath]!.etag.replaceAll('"', '&quot;');
          request.response
            ..statusCode = HttpStatus.multiStatus
            ..write(
              '<D:multistatus xmlns:D="DAV:"><D:response>'
              '<D:href>$href</D:href><D:propstat>'
              '<D:prop><D:getetag>$tag</D:getetag></D:prop>'
              '<D:status>HTTP/1.1 $propfindPropertyStatus result</D:status>'
              '</D:propstat></D:response></D:multistatus>',
            );
          await request.response.close();
          return;
        }
        final normalized = reqPath.endsWith('/') ? reqPath : '$reqPath/';
        final exists =
            collections.contains(normalized) &&
            !(hideCollection && normalized != '/dav/');
        request.response.statusCode = exists ? 207 : HttpStatus.notFound;
        if (exists && request.headers.value('depth') == '1') {
          request.response.headers.contentType = ContentType(
            'application',
            'xml',
            charset: 'utf-8',
          );
          request.response.write(_listing(normalized));
        }
        await request.response.close();
      case 'MKCOL':
        final normalized = reqPath.endsWith('/') ? reqPath : '$reqPath/';
        if (collections.contains(normalized)) {
          request.response.statusCode = collectionConflict
              ? HttpStatus.conflict
              : HttpStatus.methodNotAllowed;
          await request.response.close();
          return;
        }
        final trimmed = normalized.substring(0, normalized.length - 1);
        final slash = trimmed.lastIndexOf('/');
        final parent = slash <= 0 ? '/' : '${trimmed.substring(0, slash)}/';
        if (!collections.contains(parent)) {
          request.response.statusCode = HttpStatus.conflict;
          await request.response.close();
          return;
        }
        collections.add(normalized);
        request.response.statusCode = HttpStatus.created;
        await request.response.close();
      case 'GET':
        getRequests++;
        if (request.headers.value(HttpHeaders.ifNoneMatchHeader) != null) {
          guardedReads++;
        }
        if (getConflict ||
            (missingParentConflict && !collections.contains('/dav/shijie/'))) {
          request.response.statusCode = HttpStatus.conflict;
          await request.response.close();
          return;
        }
        final entry = files[reqPath];
        if (entry == null) {
          request.response.statusCode = HttpStatus.notFound;
          await request.response.close();
          return;
        }
        if (request.headers.value(HttpHeaders.ifNoneMatchHeader) ==
            entry.etag) {
          request.response
            ..statusCode = HttpStatus.notModified
            ..headers.set(HttpHeaders.etagHeader, entry.etag);
          await request.response.close();
          return;
        }
        if (weakGetEtag) {
          request.response.headers.set(
            HttpHeaders.etagHeader,
            'W/${entry.etag}',
          );
        } else if (!hideEtag) {
          request.response.headers.set(HttpHeaders.etagHeader, entry.etag);
        }
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(entry.content);
        await request.response.close();
      case 'PUT':
        putRequests++;
        final staging = reqPath.endsWith('.tmp');
        if (!staging) finalPuts++;
        if (checkConditions) {
          final expected = files[reqPath]?.etag;
          if (expected == null
              ? request.headers.value(HttpHeaders.ifNoneMatchHeader) != '*'
              : request.headers.value(HttpHeaders.ifMatchHeader) != expected) {
            conditionErrors++;
          }
        }
        final slash = reqPath.lastIndexOf('/');
        final parent = slash <= 0 ? '/' : '${reqPath.substring(0, slash)}/';
        if (!collections.contains(parent)) {
          request.response.statusCode = HttpStatus.conflict;
          await request.response.close();
          return;
        }
        final body = await request.fold<List<int>>(
          <int>[],
          (all, chunk) => all..addAll(chunk),
        );
        final gzipped =
            request.headers.contentType?.mimeType == 'application/gzip' ||
            (body.length >= 2 && body[0] == 0x1f && body[1] == 0x8b);
        final content = utf8.decode(gzipped ? gzip.decode(body) : body);
        if (staging && interruptStaging) {
          files[reqPath] = (content: '', etag: '"partial"');
          final socket = await request.response.detachSocket(
            writeHeaders: false,
          );
          socket.destroy();
          return;
        }
        if (staging && rejectStages) {
          request.response.statusCode = HttpStatus.conflict;
          await request.response.close();
          return;
        }
        if (!staging) _applyConcurrentWrite(reqPath);
        final current = files[reqPath];
        final expected = request.headers.value(HttpHeaders.ifMatchHeader);
        if (!staging) lastPutMatch = expected;
        final create =
            request.headers.value(HttpHeaders.ifNoneMatchHeader) == '*';
        if (!staging && finalPutStatus != null) {
          request.response.statusCode = finalPutStatus!;
          await request.response.close();
          return;
        }
        if ((expected == '*' && current == null) ||
            (expected != null &&
                expected != '*' &&
                expected != current?.etag) ||
            (create && current != null)) {
          request.response.statusCode = HttpStatus.preconditionFailed;
          await request.response.close();
          return;
        }
        final etag = '"v${++_rev}"';
        files[reqPath] = (content: content, etag: etag);
        request.response
          ..statusCode = HttpStatus.created
          ..headers.set(HttpHeaders.etagHeader, etag);
        await request.response.close();
      case 'MOVE':
        final destination = request.headers.value('Destination')!;
        final target = Uri.parse(destination).path;
        final condition = request.headers.value('If');
        final probe = target.endsWith('.tmp');
        if (checkConditions && !probe) {
          final expected = files[target]?.etag;
          if (expected == null
              ? request.headers.value('Overwrite') != 'F'
              : condition != '<$destination> ([$expected])') {
            conditionErrors++;
          }
        }
        if (!probe) {
          final hook = beforeFinalMove;
          beforeFinalMove = null;
          await hook?.call();
          _applyConcurrentWrite(target);
        }
        final current = files[target];
        final entry = files[reqPath];
        final matches =
            condition == null ||
            ignoreMoveCondition ||
            (current != null &&
                condition == '<$destination> ([${current.etag}])');
        final overwrite = request.headers.value('Overwrite') != 'F';
        if (((probe ? probeStatus : finalMoveStatus) ?? moveStatus)
            case final status?) {
          request.response.statusCode = status;
        } else if (entry == null) {
          request.response.statusCode = HttpStatus.notFound;
        } else if (!matches || (!overwrite && current != null)) {
          if (!probe) moveConflicts++;
          request.response.statusCode = HttpStatus.preconditionFailed;
        } else {
          if (!probe) finalMoves++;
          files[target] = entry;
          files.remove(reqPath);
          request.response
            ..statusCode = current == null
                ? HttpStatus.created
                : HttpStatus.noContent
            ..headers.set(HttpHeaders.etagHeader, entry.etag);
        }
        await request.response.close();
      case 'DELETE':
        request.response.statusCode = rejectCleanup
            ? HttpStatus.forbidden
            : files.remove(reqPath) == null
            ? HttpStatus.notFound
            : HttpStatus.noContent;
        await request.response.close();
      default:
        request.response.statusCode = HttpStatus.methodNotAllowed;
        await request.response.close();
    }
  }
}

Future<LocalStore> _newStore() => openStore(const {}, null, temporaryFiles());

Future<WebDavSyncController> _syncDevice(
  _FakeWebDavServer server, {
  bool autoSync = false,
}) async {
  final controller = WebDavSyncController(
    await openStore(),
    startDelay: const Duration(hours: 1),
    debounceDelay: const Duration(hours: 1),
  );
  addTearDown(controller.dispose);
  await controller.saveConfig(server.config(autoSync: autoSync));
  return controller;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  test(
    'backups and both sync modes work with DAV-only versions and MOVE conflicts',
    () async {
      final server = await _FakeWebDavServer.start();
      addTearDown(server.close);
      final writer = await _syncDevice(server);
      final reader = await _syncDevice(server);
      await writer.store.rememberSearch('first');
      await writer.syncNow();
      server
        ..hideEtag = true
        ..propfindEtag = true;
      final name = WebDavSyncController.fullBackupFileName(
        DateTime(2026, 1, 1),
      );
      final backup = jsonEncode({'test': true});
      await writer.uploadFullBackup(name, backup);
      expect((await reader.listFullBackups()).contains(name), isTrue);
      expect(await reader.downloadFullBackup(name) == backup, isTrue);
      await reader.pullOverwrite();
      expect(reader.store.recentSearches.contains('first'), isTrue);
      expect(server.versionProbes, 0);

      server.finalMoveStatus = HttpStatus.conflict;
      final original = server.files[_FakeWebDavServer.syncPath]!.etag;
      await writer.store.rememberSearch('second');
      await writer.pushOverwrite();
      expect(server.lastPutMatch == original, isTrue);
      await reader.store.rememberSearch('third');
      final merged = await reader.syncNow();
      expect(merged.uploaded && merged.downloaded, isTrue);
      expect(server.snapshot.recentSearches.contains('second'), isTrue);
      expect(server.snapshot.recentSearches.contains('third'), isTrue);
      expect(server.finalPuts, 2);
      expect(server.files.length, 2);
      expect(await writer.downloadFullBackup(name) == backup, isTrue);
    },
  );

  for (final viaHead in [true, false]) {
    test(
      'sync verifies a version from ${viaHead ? 'HEAD' : 'PROPFIND'}',
      () async {
        final server = await _FakeWebDavServer.start();
        addTearDown(server.close);
        final device = await _syncDevice(server);
        await device.syncNow();
        final original = server.files[_FakeWebDavServer.syncPath]!.etag;
        server
          ..hideEtag = true
          ..weakGetEtag = !viaHead
          ..headEtag = viaHead
          ..propfindEtag = !viaHead
          ..moveStatus = HttpStatus.methodNotAllowed;
        await device.syncNow();
        expect(server.versionProbes, 0);
        await device.store.rememberSearch('local');
        final result = await device.syncNow();
        expect(result.uploaded, isTrue);
        expect(server.lastPutMatch == original, isTrue);
        expect(server.snapshot.recentSearches.contains('local'), isTrue);
        expect(server.versionProbes, viaHead ? 1 : 2);
      },
    );
  }

  test('a change before the version probe is merged before writing', () async {
    final server = await _FakeWebDavServer.start();
    addTearDown(server.close);
    final device = await _syncDevice(server);
    await device.syncNow();
    server
      ..hideEtag = true
      ..headEtag = true
      ..beforeVersionProbe = () {
        server.beforeVersionProbe = null;
        server.concurrentWrite = const SyncSnapshot(
          history: [],
          favorites: [],
          followStates: {},
          recentSearches: ['remote'],
        ).encode();
        server._applyConcurrentWrite(_FakeWebDavServer.syncPath);
      };
    await device.store.rememberSearch('local');
    final result = await device.syncNow();
    expect(result.uploaded && result.downloaded, isTrue);
    expect(server.snapshot.recentSearches.contains('remote'), isTrue);
    expect(server.snapshot.recentSearches.contains('local'), isTrue);
    expect(server.versionProbes, 2);
  });

  for (final wrongFile in [true, false]) {
    test(
      'sync rejects a version from ${wrongFile ? 'another file' : 'a failed DAV property'}',
      () async {
        final server = await _FakeWebDavServer.start();
        addTearDown(server.close);
        final device = await _syncDevice(server);
        await device.syncNow();
        final writes = server.putRequests;
        server
          ..weakGetEtag = true
          ..propfindEtag = true
          ..wrongPropfindHref = wrongFile
          ..propfindPropertyStatus = wrongFile
              ? HttpStatus.ok
              : HttpStatus.notFound;
        await device.store.rememberSearch('local');
        await expectLater(device.syncNow(), throwsA(isA<WebDavException>()));
        expect(server.versionProbes, 2);
        expect(server.putRequests, writes);
        expect(server.snapshot.recentSearches.isEmpty, isTrue);
      },
    );
  }

  for (final hasVersion in [true, false]) {
    test(
      'explicit overwrite recovers an existing file after a MOVE conflict (version: $hasVersion)',
      () async {
        final server = await _FakeWebDavServer.start();
        addTearDown(server.close);
        final device = await _syncDevice(server);
        await device.pushOverwrite();
        final original = server.files[_FakeWebDavServer.syncPath]!.etag;
        server
          ..hideEtag = !hasVersion
          ..finalMoveStatus = HttpStatus.conflict;
        await device.store.rememberSearch('local');
        await device.pushOverwrite();
        expect(server.lastPutMatch == (hasVersion ? original : '*'), isTrue);
        expect(server.finalPuts, 1);
        expect(server.files.length, 1);
        expect(server.snapshot.recentSearches.contains('local'), isTrue);
      },
    );
  }

  test('a conflict on an overwrite retry preserves the cloud file', () async {
    final server = await _FakeWebDavServer.start();
    addTearDown(server.close);
    final device = await _syncDevice(server);
    await device.pushOverwrite();
    server
      ..rejectStages = true
      ..finalPutStatus = HttpStatus.conflict;
    await device.store.rememberSearch('local');
    await expectLater(
      device.pushOverwrite(),
      throwsA(
        isA<WebDavException>().having((e) => e.statusCode, 'status', 409),
      ),
    );
    expect(server.finalPuts, 1);
    expect(server.snapshot.recentSearches.isEmpty, isTrue);
    expect(server.files.length, 1);
  });

  test('manual retry does not bypass a changed version', () async {
    final server = await _FakeWebDavServer.start();
    addTearDown(server.close);
    final device = await _syncDevice(server);
    await device.pushOverwrite();
    server
      ..finalMoveStatus = HttpStatus.conflict
      ..hideEtag = true
      ..headEtag = true
      ..beforeVersionProbe = () {
        server.concurrentWrite = const SyncSnapshot(
          history: [],
          favorites: [],
          followStates: {},
          recentSearches: ['other'],
        ).encode();
      };
    await device.store.rememberSearch('mine');
    await expectLater(
      device.pushOverwrite(),
      throwsA(
        isA<WebDavException>().having((e) => e.statusCode, 'status', 412),
      ),
    );
    expect(server.finalPuts, 1);
    expect(server.snapshot.recentSearches.contains('other'), isTrue);
    expect(server.snapshot.recentSearches.contains('mine'), isFalse);
  });

  test('MKCOL conflict requires an existing collection', () async {
    final server = await _FakeWebDavServer.start();
    addTearDown(server.close);
    final client = WebDavClient(server.config());
    await client.testConnection();
    server.collectionConflict = true;
    await client.testConnection();
    server.hideCollection = true;
    await expectLater(
      client.testConnection(),
      throwsA(
        isA<WebDavException>().having((e) => e.statusCode, 'status', 409),
      ),
    );
  });

  test('GET verifies a missing collection without writing to it', () async {
    final server = await _FakeWebDavServer.start();
    addTearDown(server.close);
    server.missingParentConflict = true;
    final client = WebDavClient(server.config());
    final missing = await client.download('a.json', ifNoneMatch: '"old"');
    expect(missing.notFound, isTrue);
    expect(server.guardedReads, 1);
    expect(server.collections.length, 1);
    await client.testConnection();
    server.getConflict = true;
    await expectLater(
      client.download('a.json'),
      throwsA(
        isA<WebDavException>().having((e) => e.statusCode, 'status', 409),
      ),
    );
    expect(server.putRequests, 0);
  });

  test('staging conflicts retry creation with a guarded PUT', () async {
    final server = await _FakeWebDavServer.start();
    addTearDown(server.close);
    server.checkConditions = true;
    server.rejectStages = true;
    final device = await _syncDevice(server);
    final result = await device.syncNow();
    expect(result.uploaded, isTrue);
    expect(server.getRequests, 2);
    expect(server.finalPuts, 1);
    expect(server.conditionErrors, 0);
  });

  test(
    'explicit createOnly survives missing parent and MOVE fallback',
    () async {
      final server = await _FakeWebDavServer.start();
      addTearDown(server.close);
      server.checkConditions = true;
      server.moveStatus = HttpStatus.methodNotAllowed;
      final client = WebDavClient(server.config());
      await client.upload('a.json', '{}', createOnly: true);
      expect(server.conditionErrors, 0);
      expect(server.finalPuts, 1);
      server.checkConditions = false;
      await expectLater(
        client.upload('a.json', '{"x":1}', createOnly: true),
        throwsA(
          isA<WebDavException>().having((e) => e.statusCode, 'status', 412),
        ),
      );
      expect(server.files.values.single.content == '{}', isTrue);
    },
  );

  test('MOVE probe conflict preserves the update condition', () async {
    final server = await _FakeWebDavServer.start();
    addTearDown(server.close);
    server.checkConditions = true;
    final device = await _syncDevice(server);
    await device.syncNow();
    server.probeStatus = HttpStatus.conflict;
    await device.store.rememberSearch('local');
    await device.syncNow();
    expect(server.finalPuts, 1);
    expect(server.conditionErrors, 0);
    expect(server.files.length, 1);
  });

  for (final create in [true, false]) {
    test('MOVE 409 rereads and merges before PUT (create: $create)', () async {
      final server = await _FakeWebDavServer.start();
      addTearDown(server.close);
      server.checkConditions = true;
      final device = await _syncDevice(server);
      if (!create) await device.syncNow();
      final reads = server.getRequests;
      server.finalMoveStatus = HttpStatus.conflict;
      server.concurrentWrite = const SyncSnapshot(
        history: [],
        favorites: [],
        followStates: {},
        recentSearches: ['remote'],
      ).encode();
      await device.store.rememberSearch('local');
      final result = await device.syncNow();
      expect(result.uploaded, isTrue);
      expect(server.getRequests - reads, 2);
      expect(server.finalPuts, 1);
      expect(server.conditionErrors, 0);
      expect(server.snapshot.recentSearches.contains('remote'), isTrue);
      expect(server.snapshot.recentSearches.contains('local'), isTrue);
    });

    test('persistent PUT conflict stays guarded (create: $create)', () async {
      final server = await _FakeWebDavServer.start();
      addTearDown(server.close);
      server.checkConditions = true;
      server.moveStatus = HttpStatus.methodNotAllowed;
      final device = await _syncDevice(server);
      if (!create) await device.syncNow();
      final reads = server.getRequests;
      final writes = server.finalPuts;
      server.finalPutStatus = HttpStatus.conflict;
      await device.store.rememberSearch('local');
      await expectLater(
        device.syncNow(),
        throwsA(
          isA<WebDavException>().having((e) => e.statusCode, 'status', 409),
        ),
      );
      expect(server.getRequests - reads, 3);
      expect(server.finalPuts - writes, 3);
      expect(server.conditionErrors, 0);
      expect(server.files.length, create ? 0 : 1);
    });
  }

  test('conflict never downgrades an update to unguarded PUT', () async {
    final server = await _FakeWebDavServer.start();
    addTearDown(server.close);
    final device = await _syncDevice(server);
    await device.syncNow();
    await device.store.rememberSearch('local');
    server.finalMoveStatus = HttpStatus.conflict;
    server.beforeFinalMove = () async => server.hideEtag = true;
    await expectLater(device.syncNow(), throwsA(isA<WebDavException>()));
    expect(server.finalPuts, 0);
    expect(server.snapshot.recentSearches.isEmpty, isTrue);
  });

  test('unconditional MOVE and PUT conflicts are reported', () async {
    final server = await _FakeWebDavServer.start();
    addTearDown(server.close);
    final device = await _syncDevice(server);
    server.finalMoveStatus = HttpStatus.conflict;
    await expectLater(device.pushOverwrite(), throwsA(isA<WebDavException>()));
    expect(server.finalPuts, 0);
    server.finalMoveStatus = HttpStatus.methodNotAllowed;
    server.finalPutStatus = HttpStatus.conflict;
    await expectLater(device.pushOverwrite(), throwsA(isA<WebDavException>()));
    expect(server.finalPuts, 1);
    expect(server.files.isEmpty, isTrue);
  });

  test(
    'interrupted staging leaves the original and cleans up on restart',
    () async {
      final server = await _FakeWebDavServer.start();
      addTearDown(server.close);
      final first = await _syncDevice(server);
      const foreign = '/dav/shijie/shijie-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.tmp';
      await first.store.rememberSearch('原记录');
      await first.syncNow();
      server.files[foreign] = (content: '', etag: '"foreign"');

      server.interruptStaging = true;
      server.rejectCleanup = true;
      await first.store.rememberSearch('新记录');
      await expectLater(first.syncNow(), throwsA(isA<WebDavException>()));
      expect(server.snapshot.recentSearches, ['原记录']);
      expect(server.files, hasLength(3));

      server.interruptStaging = false;
      server.rejectCleanup = false;
      final restarted = WebDavSyncController(first.store);
      addTearDown(restarted.dispose);
      await restarted.syncNow();
      expect(
        server.files.keys,
        unorderedEquals([_FakeWebDavServer.syncPath, foreign]),
      );
      expect(server.snapshot.recentSearches, ['新记录', '原记录']);
      expect(server.finalPuts, 0);
    },
  );

  test(
    'a failed MOVE keeps the original and does not fall back to PUT',
    () async {
      final server = await _FakeWebDavServer.start();
      addTearDown(server.close);
      final device = await _syncDevice(server);
      await device.store.rememberSearch('原记录');
      await device.pushOverwrite();
      await device.store.rememberSearch('新记录');
      server.moveStatus = HttpStatus.serviceUnavailable;
      await expectLater(
        device.pushOverwrite(),
        throwsA(isA<WebDavException>()),
      );
      expect(server.snapshot.recentSearches, ['原记录']);
      expect(server.files.keys, [_FakeWebDavServer.syncPath]);
      expect(server.finalPuts, 0);
    },
  );

  for (final mode in ['unavailable', 'ignores destination conditions']) {
    test('MOVE $mode falls back to conditional PUT', () async {
      final server = await _FakeWebDavServer.start();
      addTearDown(server.close);
      final device = await _syncDevice(server);
      if (mode == 'unavailable') {
        server.moveStatus = HttpStatus.methodNotAllowed;
      } else {
        server.ignoreMoveCondition = true;
      }
      await device.syncNow();
      final originalEtag = server.files[_FakeWebDavServer.syncPath]!.etag;
      await device.store.rememberSearch('更新');
      await device.syncNow();
      expect(server.lastPutMatch, originalEtag);
      expect(server.files.keys, [_FakeWebDavServer.syncPath]);
      expect(server.snapshot.recentSearches, ['更新']);
    });
  }

  test('empty or damaged sync data pauses auto sync until repaired', () async {
    final server = await _FakeWebDavServer.start();
    addTearDown(server.close);
    final device = await _syncDevice(server, autoSync: true);
    await device.store.rememberSearch('本机记录');
    for (final data in [
      '',
      '{',
      '{}',
      '{"app":"zhenguojian","schema":1,"history":[1],"favorites":[]}',
    ]) {
      server.files[_FakeWebDavServer.syncPath] = (content: data, etag: '"bad"');
      await expectLater(device.syncNow(), throwsA(isA<WebDavDamagedFile>()));
      expect(device.lastError, contains(data.isEmpty ? '为空' : '损坏'));
      expect(device.lastError, contains('用本机覆盖云端'));
      await expectLater(
        device.pullOverwrite(),
        throwsA(isA<WebDavDamagedFile>()),
      );
      expect(device.store.recentSearches, ['本机记录']);
    }
    server.files[_FakeWebDavServer.syncPath] = (
      content: '{"app":"zhenguojian","schema":99,"history":[],"favorites":[]}',
      etag: '"future"',
    );
    await expectLater(
      device.syncNow(),
      throwsA(
        isA<WebDavException>().having(
          (error) => error.message,
          'message',
          '不支持的云端同步文件格式',
        ),
      ),
    );
    final requests = server.getRequests;
    device.onPaused();
    await pumpEventQueue();
    expect(server.getRequests, requests);
    expect(server.putRequests, 0);
    await device.pushOverwrite();
    expect(server.snapshot.recentSearches, ['本机记录']);
    expect(device.lastError, isNull);
    await device.store.rememberSearch('已恢复');
    final resumed = Completer<void>();
    server.beforeFinalMove = () async => resumed.complete();
    device.onPaused();
    await resumed.future.timeout(const Duration(seconds: 2));
    await device.syncNow();
    expect(server.snapshot.recentSearches, ['已恢复', '本机记录']);
  });

  test(
    'exit waits for an active MOVE and blocks queued and new syncs',
    () async {
      addTearDown(WebDavSyncController.cancelExit);
      final server = await _FakeWebDavServer.start();
      addTearDown(server.close);
      final device = await _syncDevice(server);
      final entered = Completer<void>();
      final release = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      server.beforeFinalMove = () {
        entered.complete();
        return release.future;
      };
      final sync = device.syncNow();
      await entered.future.timeout(const Duration(seconds: 2));
      final queued = expectLater(device.syncNow(), throwsStateError);
      var exited = false;
      final exit = WebDavSyncController.prepareForExit().then(
        (_) => exited = true,
      );
      await expectLater(device.syncNow(), throwsStateError);
      expect(exited, isFalse);
      release.complete();
      await sync;
      await queued;
      await exit;
      expect(server.getRequests, 1);
      expect(server.finalMoves, 1);
    },
  );

  test(
    'exit wait has a deadline and cancelling exit allows another sync',
    () async {
      addTearDown(WebDavSyncController.cancelExit);
      final server = await _FakeWebDavServer.start();
      addTearDown(server.close);
      final device = await _syncDevice(server);
      final entered = Completer<void>();
      final release = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      server.beforeFinalMove = () {
        entered.complete();
        return release.future;
      };
      final sync = device.syncNow();
      await entered.future.timeout(const Duration(seconds: 2));
      await WebDavSyncController.prepareForExit(
        timeout: const Duration(milliseconds: 20),
      ).timeout(const Duration(seconds: 1));
      expect(device.syncing, isTrue);
      release.complete();
      await sync;
      WebDavSyncController.cancelExit();
      expect((await device.syncNow()).uploaded, isFalse);
    },
  );

  test(
    'WebDavClient tests connection, creates nested folder, uploads and handles 304',
    () async {
      final server = await _FakeWebDavServer.start();
      addTearDown(server.close);

      final config = WebDavConfig(
        url: server.baseUrl,
        directory: 'guoapp/sub',
        username: 'alice',
        password: 'secret',
      );
      final client = WebDavClient(config);

      await client.testConnection();
      expect(server.collections, contains('/dav/guoapp/'));
      expect(server.collections, contains('/dav/guoapp/sub/'));

      final missing = await client.download('sync-default.json');
      expect(missing.notFound, isTrue);

      final etag = await client.upload('sync-default.json', '{"hello":1}');
      expect(etag, isNotNull);

      final downloaded = await client.download('sync-default.json');
      expect(downloaded.content, '{"hello":1}');
      expect(downloaded.etag, etag);

      final cached = await client.download(
        'sync-default.json',
        ifNoneMatch: etag,
      );
      expect(cached.notModified, isTrue);

      final wrongPass = WebDavClient(config.copyWith(password: 'wrong'));
      await expectLater(
        wrongPass.testConnection(),
        throwsA(
          isA<WebDavException>().having((e) => e.statusCode, 'status', 401),
        ),
      );
    },
  );

  test('WebDavClient lists files with Depth 1 and ignores folders', () async {
    final server = await _FakeWebDavServer.start();
    addTearDown(server.close);
    final client = WebDavClient(
      WebDavConfig(
        url: server.baseUrl,
        directory: 'guoapp',
        username: 'alice',
        password: 'secret',
      ),
    );
    await client.testConnection();
    server.collections.add('/dav/guoapp/sub/');
    await client.upload('sync-default.json', '{"a":1}');
    await client.upload('shijie-backup-2026-12-18.json', '{"b":2}');
    final names = await client.listFiles();
    expect(
      names,
      containsAll(['sync-default.json', 'shijie-backup-2026-12-18.json']),
    );
    expect(names, isNot(contains('sub')));
    expect(names, isNot(contains('guoapp')));
  });

  test(
    'a protected full backup restores modules before applying its login settings',
    () async {
      final server = await _FakeWebDavServer.start();
      addTearDown(server.close);
      final store = await _newStore();
      final sync = WebDavSyncController(
        store,
        startDelay: const Duration(hours: 1),
      );
      addTearDown(sync.dispose);
      await sync.saveConfig(
        WebDavConfig(
          url: server.baseUrl,
          directory: 'shijie',
          username: 'alice',
          password: 'secret',
          autoSync: false,
        ),
      );
      final show = drama('backup');
      await store.toggleFavorite(show);
      const pin = 'fixture-pin';
      await store.saveProfile(
        id: 'default',
        name: 'Backup admin',
        sources: [],
        download: true,
        pin: pin,
      );
      const module = {'manifest': '{"id":"sample"}', 'code': '/* sample */'};
      const subscription = {
        'url': 'https://example.test/tvbox',
        'name': 'sample',
      };
      final content = await store.exportBackup(
        modules: const ['sample'],
        modulePackages: [
          {...module, 'id': 'sample'},
        ],
        subscriptions: const [subscription],
      );
      const first = 'shijie-backup-2026-12-18.json';
      const second = 'shijie-backup-2026-12-19.json';
      await sync.uploadFullBackup(first, content);
      await sync.uploadFullBackup(second, content);
      final client = WebDavClient(sync.config);
      await client.upload('notes.json', '{}');
      await client.upload('sync-default.json', '{}');

      expect(await sync.listFullBackups(), [second, first]);
      expect(await sync.downloadFullBackup(first), content);
      await expectLater(
        sync.downloadFullBackup('notes.json'),
        throwsA(isA<WebDavException>()),
      );
      await expectLater(
        sync.downloadFullBackup('shijie-backup-2099-01-01.json'),
        throwsA(isA<WebDavException>()),
      );

      for (final backup in [content, await sync.downloadFullBackup(second)]) {
        final restored = await _newStore();
        final repository = _BackupRepository(restored);
        final messages = await applyFullBackup(restored, repository, backup);
        expect(messages, ['已恢复 1 个站源模块', '已重新添加 1 条订阅地址']);
        expect(repository.modulesWritten, {'sample': module});
        expect(repository.subscriptions, [subscription]);
        expect(restored.locked, isTrue);

        final native = NativeRepository()..access = restored;
        await expectLater(
          native.moduleWrite('sample', code: '', manifest: ''),
          throwsA(
            isA<AppFailure>().having(
              (failure) => failure.message,
              'message',
              '仅管理员可修改本机资源设置',
            ),
          ),
        );
        await expectLater(
          applyFullBackup(restored, repository, backup),
          throwsStateError,
        );
        await restored.switchProfile('default', pin: pin);
        expect(restored.favorites.map((item) => item.id), contains(show.id));
      }

      final viewer = await openStore(viewerPreferences);
      final repository = _BackupRepository(viewer);
      await expectLater(
        applyFullBackup(viewer, repository, content),
        throwsStateError,
      );
      expect(repository.modulesWritten, isEmpty);
      expect(repository.subscriptions, isEmpty);
    },
  );

  test(
    'legacy manual WebDAV settings migrate into the shared config',
    () async {
      final store = await openStore({
        'webdavUrl': 'https://dav.example.com/dav/',
        'webdavUser': 'alice',
        'webdavPassword': 'secret',
        'webdavPath': 'backups',
      });
      final sync = WebDavSyncController(
        store,
        startDelay: const Duration(hours: 1),
      );
      addTearDown(sync.dispose);

      expect(sync.configured, isTrue);
      expect(sync.config.url, 'https://dav.example.com/dav/');
      expect(sync.config.directory, 'backups');
      expect(sync.config.username, 'alice');
      expect(sync.config.password, 'secret');
      expect(sync.config.autoSync, isFalse);

      await Future<void>.delayed(Duration.zero);
      expect(store.preferences.getString('webdav.config'), isNotNull);
      expect(store.preferences.getString('webdavUrl'), isNull);
      expect(store.preferences.getString('webdavUser'), isNull);
      expect(store.preferences.getString('webdavPassword'), isNull);
      expect(store.preferences.getString('webdavPath'), isNull);
    },
  );

  test(
    'two devices bidirectionally merge follows, unfollows, states and watch history',
    () async {
      final server = await _FakeWebDavServer.start();
      addTearDown(server.close);

      final storeA = await _newStore();
      final storeB = await _newStore();

      final config = WebDavConfig(
        url: server.baseUrl,
        directory: 'guoapp',
        username: 'alice',
        password: 'secret',
        autoSync: false,
      );
      final syncA = WebDavSyncController(storeA);
      final syncB = WebDavSyncController(storeB);
      addTearDown(() {
        syncA.dispose();
        syncB.dispose();
      });

      await syncA.saveConfig(config);
      await syncB.saveConfig(config);

      final drama1 = drama('1', title: '第一部', episodes: 50);
      final drama2 = drama('2', title: '第二部', episodes: 40);
      final drama3 = drama('3', title: '第三部', episodes: 60);

      await storeA.toggleFavorite(drama1);
      await storeA.toggleFavorite(drama2);
      await storeA.saveWatch(
        WatchEntry(
          drama: drama1,
          episode: 3,
          position: 25,
          duration: 100,
          updatedAt: DateTime.utc(2026, 11, 30, 10, 0),
        ),
      );

      final firstUpload = await syncA.syncNow();
      expect(firstUpload.uploaded, isTrue);
      expect(firstUpload.downloaded, isFalse);

      final bPull = await syncB.syncNow();
      expect(bPull.downloaded, isTrue);
      expect(storeB.favorites.map((d) => d.id).toSet(), {drama1.id, drama2.id});
      expect(storeB.watched(drama1.id)?.episode, 3);
      expect(storeB.watched(drama1.id)?.position, 25);

      await storeB.toggleFavorite(drama2);
      await storeB.toggleFavorite(drama3);
      await storeB.refreshDrama(drama('1', title: '第一部', episodes: 58));
      await storeB.markUpdatesRead(drama1.id);
      await storeB.saveWatch(
        WatchEntry(
          drama: drama1,
          episode: 6,
          position: 40,
          duration: 100,
          updatedAt: DateTime.utc(2026, 11, 30, 11, 0),
        ),
      );

      await syncB.syncNow();

      final aMerge = await syncA.syncNow();
      expect(aMerge.downloaded, isTrue);
      expect(storeA.favorites.map((d) => d.id).toSet(), {drama1.id, drama3.id});
      expect(storeA.isFavorite(drama2.id), isFalse);
      expect(storeA.watched(drama1.id)?.episode, 6);
      expect(storeA.watched(drama1.id)?.position, 40);
      expect(storeA.following(drama1.id)?.knownEpisodes, 58);
      expect(storeA.following(drama1.id)?.readEpisodes, 58);

      final backupJson = await storeA.exportBackup();
      expect(backupJson, isNot(contains('secret')));
      expect(backupJson, isNot(contains(server.baseUrl)));
    },
  );

  test('a newer cloud resume position survives a concurrent upload', () async {
    final server = await _FakeWebDavServer.start();
    addTearDown(server.close);
    final store = await _newStore();
    final sync = WebDavSyncController(store);
    addTearDown(sync.dispose);
    final config = WebDavConfig(
      url: server.baseUrl,
      username: 'alice',
      password: 'secret',
    );
    await sync.saveConfig(config);
    await sync.syncNow();
    final show = drama('concurrent', episodes: 10);
    final start = DateTime.utc(2026, 11, 30, 10);
    final newer = WatchEntry(
      drama: show,
      episode: 3,
      position: 1200,
      duration: 1800,
      updatedAt: start.add(const Duration(minutes: 1)),
    );
    await store.saveWatch(
      WatchEntry(
        drama: show,
        episode: 3,
        position: 1180,
        duration: 1800,
        updatedAt: start,
      ),
    );
    server.concurrentWrite = SyncSnapshot(
      history: [newer],
      favorites: const [],
      followStates: const {},
    ).encode();

    final result = await sync.syncNow();
    expect(result.downloaded, isTrue);
    expect(store.watched(show.id)?.episode, 3);
    expect(store.watched(show.id)?.position, 1200);
    final remote = SyncSnapshot.decode(server.files.values.single.content);
    expect(remote.history.single.position, 1200);
    expect(server.moveConflicts, 1);
    expect(server.finalPuts, 0);
  });

  test('pushOverwrite and pullOverwrite replace without merging', () async {
    final server = await _FakeWebDavServer.start();
    addTearDown(server.close);

    final storeA = await _newStore();
    final storeB = await _newStore();
    final syncA = WebDavSyncController(storeA);
    final syncB = WebDavSyncController(storeB);
    addTearDown(() {
      syncA.dispose();
      syncB.dispose();
    });

    final config = WebDavConfig(
      url: server.baseUrl,
      directory: 'guoapp',
      username: 'alice',
      password: 'secret',
      autoSync: false,
    );
    await syncA.saveConfig(config);
    await syncB.saveConfig(config);

    final d1 = drama('1', title: '甲');
    final d2 = drama('2', title: '乙');
    await storeA.toggleFavorite(d1);
    await storeA.rememberSearch('甜宠');
    await storeA.rememberSearch('悬疑');
    await syncA.pushOverwrite();

    await storeB.toggleFavorite(d2);
    await storeB.rememberSearch('古装');
    await syncB.pullOverwrite();
    expect(storeB.favorites.map((d) => d.id).toList(), [d1.id]);
    expect(storeB.recentSearches, ['悬疑', '甜宠']);

    await storeB.forgetSearch('甜宠');
    await storeB.rememberSearch('重生');
    await syncB.syncNow();
    final mergedA = await syncA.syncNow();
    expect(mergedA.downloaded, isTrue);
    expect(storeA.recentSearches, ['重生', '悬疑']);

    await storeA.clearRecentSearches();
    await syncA.syncNow();
    await syncB.syncNow();
    expect(storeB.recentSearches, isEmpty);
  });

  test(
    'overwriting from an old cloud file preserves local search history',
    () async {
      final store = await _newStore();
      await store.rememberSearch('本机搜索');
      final old = SyncSnapshot.decode(
        SyncSnapshot(
          history: const [],
          favorites: const [],
          followStates: const {},
          hasRecentSearches: false,
        ).encode(),
      );

      await store.applySyncSnapshot(old, epoch: store.profileEpoch);
      expect(store.recentSearches, ['本机搜索']);
      expect(
        (await store.exportSyncSnapshot()).meta.searchUpdatedAt,
        contains(recentSearchKey('本机搜索')),
      );
    },
  );

  test('auto sync debounces edits and flushes dirty state on pause', () async {
    final server = await _FakeWebDavServer.start();
    addTearDown(server.close);

    final store = await _newStore();
    final controller = WebDavSyncController(
      store,
      startDelay: const Duration(hours: 1),
      debounceDelay: const Duration(hours: 1),
    );
    addTearDown(() {
      controller.dispose();
    });

    await controller.saveConfig(
      WebDavConfig(
        url: server.baseUrl,
        directory: 'guoapp',
        username: 'alice',
        password: 'secret',
        autoSync: true,
      ),
    );

    await store.saveWatch(watching(drama('1'), episode: 2), quiet: true);
    expect(server.putRequests, 0);

    controller.onPaused();
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(server.files.containsKey('/dav/guoapp/sync-default.json'), isTrue);
    final uploaded = SyncSnapshot.decode(
      server.files['/dav/guoapp/sync-default.json']!.content,
    );
    expect(uploaded.history.single.episode, 2);
  });

  test(
    'WebDavClient follows cross-origin GET 302 without leaking credentials and sends identity encoding',
    () async {
      String? cdnAuth;
      String? cdnIfNoneMatch;
      String? cdnAcceptEncoding;
      var cdnPutHits = 0;

      final cdn = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => cdn.close(force: true));
      cdn.listen((request) async {
        if (request.method == 'PUT') {
          cdnPutHits++;
          request.response.statusCode = HttpStatus.created;
          await request.response.close();
          return;
        }
        if (request.uri.path == '/hop') {
          request.response
            ..statusCode = HttpStatus.found
            ..headers.set(HttpHeaders.locationHeader, '/final');
          await request.response.close();
          return;
        }
        if (request.uri.path == '/unauth') {
          cdnAuth = request.headers.value(HttpHeaders.authorizationHeader);
          request.response
            ..statusCode = HttpStatus.unauthorized
            ..headers.set(
              HttpHeaders.wwwAuthenticateHeader,
              'Digest realm="cdn", nonce="123"',
            );
          await request.response.close();
          return;
        }
        cdnAuth = request.headers.value(HttpHeaders.authorizationHeader);
        cdnIfNoneMatch = request.headers.value(HttpHeaders.ifNoneMatchHeader);
        cdnAcceptEncoding = request.headers.value(
          HttpHeaders.acceptEncodingHeader,
        );
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..headers.set(HttpHeaders.etagHeader, '"cdn-v1"')
          ..write('{"from":"cdn"}');
        await request.response.close();
      });

      String? davAcceptEncoding;
      final dav = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => dav.close(force: true));
      dav.listen((request) async {
        final expected = 'Basic ${base64Encode(utf8.encode('alice:secret'))}';
        if (request.headers.value(HttpHeaders.authorizationHeader) !=
            expected) {
          request.response.statusCode = HttpStatus.unauthorized;
          await request.response.close();
          return;
        }
        if (request.method == 'GET') {
          davAcceptEncoding = request.headers.value(
            HttpHeaders.acceptEncodingHeader,
          );
          final target = request.uri.path.endsWith('/unauth.json')
              ? 'http://127.0.0.1:${cdn.port}/unauth'
              : 'http://127.0.0.1:${cdn.port}/hop';
          request.response
            ..statusCode = HttpStatus.found
            ..headers.set(HttpHeaders.locationHeader, target);
          await request.response.close();
          return;
        }
        if (request.method == 'PUT') {
          request.response
            ..statusCode = HttpStatus.found
            ..headers.set(
              HttpHeaders.locationHeader,
              'http://127.0.0.1:${cdn.port}/upload',
            );
          await request.response.close();
          return;
        }
        request.response.statusCode = HttpStatus.methodNotAllowed;
        await request.response.close();
      });

      final client = WebDavClient(
        WebDavConfig(
          url: 'http://127.0.0.1:${dav.port}/dav/',
          directory: 'guoapp',
          username: 'alice',
          password: 'secret',
        ),
      );

      final result = await client.download(
        'sync-default.json',
        ifNoneMatch: '"stale-etag"',
      );
      expect(result.content, '{"from":"cdn"}');
      expect(result.etag, '"cdn-v1"');
      expect(davAcceptEncoding, 'identity');
      expect(cdnAcceptEncoding, 'identity');
      expect(cdnAuth, isNull);
      expect(cdnIfNoneMatch, isNull);

      await expectLater(
        client.download('unauth.json'),
        throwsA(
          isA<WebDavException>().having((e) => e.statusCode, 'status', 401),
        ),
      );
      expect(cdnAuth, isNull);

      await expectLater(
        client.upload('sync-default.json', '{"local":1}'),
        throwsA(
          isA<WebDavException>().having((e) => e.statusCode, 'status', 302),
        ),
      );
      expect(cdnPutHits, 0);
    },
  );
}
