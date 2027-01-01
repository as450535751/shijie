import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:duanju_app/app_build.dart';
import 'package:duanju_app/backup_codec.dart';
import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/local_files.dart';
import 'package:duanju_app/local_profiles.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/source_modules.dart';
import 'package:duanju_app/ui/settings/backup_actions.dart';
import 'package:duanju_app/webdav_client.dart';
import 'package:duanju_app/webdav_sync.dart';
import 'package:duanju_app/webdav_sync_data.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

final class _File extends PlatformFile {
  _File(this.bytes, {this.name = 'demo.json'}) : size = bytes.length;

  final List<int> bytes;
  @override
  final String name;
  int? size;
  var reads = 0;
  var repeat = 1;

  @override
  int? lengthSync() => size;

  @override
  Future<int?> length() async => size;

  @override
  Stream<Uint8List> readAsByteStream() async* {
    final middle = bytes.length ~/ 2;
    final first = Uint8List.fromList(bytes.sublist(0, middle));
    final last = Uint8List.fromList(bytes.sublist(middle));
    for (var i = 0; i < repeat; i++) {
      reads++;
      yield first;
      yield last;
    }
  }

  @override
  Never get uri => throw UnsupportedError('uri');
  @override
  Never get xFile => throw UnsupportedError('xFile');
  @override
  Never readAsBytes() => throw UnsupportedError('unbounded read');
}

class _Picker extends FilePickerPlatform {
  _File? selected;
  PlatformException? failure;
  final names = <String>[];
  Future<Uri?> Function(Uint8List)? save;

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    if (failure case final error?) throw error;
    return selected;
  }

  @override
  Future<Uri?> saveFile({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    Function(FilePickerStatus)? onFileSaving,
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    names.add(fileName);
    if (failure case final error?) throw error;
    return save?.call(bytes);
  }
}

class _Sources extends AppRepository {
  var incompleteModules = false;
  var incompleteSubscriptions = false;
  var moduleWrites = 0;
  var subscriptionWrites = 0;
  Future<void> Function()? onRead;

  @override
  Future<List<SourceModule>> modules() async {
    await onRead?.call();
    return incompleteModules
        ? const [SourceModule(id: 'demo', name: 'demo')]
        : const [];
  }

  @override
  Future<Map<String, dynamic>> tvboxStatus() async => {
    'subscriptions': [],
    'count': incompleteSubscriptions ? 1 : 0,
  };

  @override
  Future<void> moduleWrite(
    String id, {
    required String code,
    required String manifest,
  }) async {
    moduleWrites++;
    throw const FormatException('sample');
  }

  @override
  Future<Map<String, dynamic>> tvboxSubscribe(
    String url, {
    String name = '',
  }) async {
    subscriptionWrites++;
    return {'ok': false};
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Files extends LocalFiles {
  _Files(super.root);
  var rejectCommit = false;

  @override
  Future<void> replaceAll(
    Map<String, Object?> files, {
    Future<void> Function()? beforeCommit,
  }) {
    if (rejectCommit) throw const FileSystemException();
    return super.replaceAll(files, beforeCommit: beforeCommit);
  }
}

class _Cloud {
  final files = <String, List<int>>{};
  var replaceOnRead = false;
  var reads = 0;
  var writes = 0;

  Future<WebDavSyncController> connect(LocalStore store) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      final name = request.uri.pathSegments.last;
      final response = request.response;
      switch (request.method) {
        case 'PUT':
          writes++;
          files[name] = await request.fold<List<int>>(
            [],
            (b, c) => b..addAll(c),
          );
          response.statusCode = HttpStatus.created;
        case 'MOVE':
          final target = Uri.parse(request.headers.value('Destination')!);
          files[target.pathSegments.last] = files.remove(name)!;
          response.statusCode = HttpStatus.created;
        case 'GET':
          reads++;
          if (!files.containsKey(name)) {
            response.statusCode = HttpStatus.notFound;
          } else {
            response.add(
              replaceOnRead ? utf8.encode(jsonEncode({})) : files[name]!,
            );
          }
        case 'PROPFIND':
          response.statusCode = HttpStatus.multiStatus;
          for (final key in files.keys) {
            response.write('<href>/$key</href>');
          }
        default:
          response.statusCode = HttpStatus.methodNotAllowed;
      }
      await response.close();
    });
    final controller = WebDavSyncController(store);
    addTearDown(controller.dispose);
    await controller.saveConfig(
      WebDavConfig(
        url: Uri(
          scheme: 'http',
          host: server.address.address,
          port: server.port,
        ).toString(),
        autoSync: false,
      ),
    );
    return controller;
  }
}

Map<String, Object?> _legacy() => {
  'app': 'zhenguojian',
  'schema': 1,
  'profiles': [const LocalProfile.defaultAdmin().toJson()],
  'themeMode': 'dark',
  'libraries': {
    'default': {'history': [], 'favorites': [], 'source': ''},
  },
};

Future<Object> _failure(FutureOr<Object?> Function() action) async {
  try {
    await action();
  } catch (error) {
    return error;
  }
  fail('expected rejection');
}

void main() {
  late Directory root;
  late _Files files;
  late LocalStore store;
  late _Sources sources;
  late _Picker picker;
  late _Cloud cloud;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('entry-');
    addTearDown(() => root.delete(recursive: true));
    files = _Files(Directory.fromUri(root.uri.resolve('local')));
    SharedPreferences.setMockInitialValues({});
    store = await LocalStore.open(await SharedPreferences.getInstance(), files);
    addTearDown(store.dispose);
    expect(!store.locked && store.profile.admin, isTrue);
    sources = _Sources();
    cloud = _Cloud();
    final previous = FilePickerPlatform.instance;
    addTearDown(() => FilePickerPlatform.instance = previous);
    FilePickerPlatform.instance = picker = _Picker();
  });

  test(
    'compressed cloud bytes and direct download both restore through validation',
    () async {
      final controller = await cloud.connect(store);
      await store.setThemeMode('dark');
      final name = await uploadBackupFile(controller, sources);
      expect(cloud.reads, 1);
      final bytes = cloud.files[name]!;
      final remote = await controller.downloadFullBackup(name);
      expect(utf8.decode(gzip.decode(bytes)) == remote, isTrue);
      await store.setThemeMode('light');
      picker.selected = _File(bytes, name: name);
      final local = (await pickBackupFile(store))!;
      expect(local.name == name && local.profiles == 1, isTrue);
      expect(store.themeMode == 'light', isTrue);
      final first = await local.restore(sources, confirm: () async => true);
      expect(first?.length, 1);
      expect(store.themeMode == 'dark', isTrue);
      await store.setThemeMode('light');
      final downloaded = BackupSelection(store, name, remote);
      final second = await downloaded.restore(
        sources,
        confirm: () async => true,
      );
      expect(second?.length, 1);
      final reopened = await LocalStore.open(store.preferences, files);
      addTearDown(reopened.dispose);
      expect(reopened.themeMode == 'dark', isTrue);
    },
  );

  test(
    'plain legacy JSON without optional fields remains restorable',
    () async {
      picker.selected = _File(utf8.encode(jsonEncode(_legacy())));
      final backup = (await pickBackupFile(store))!;
      expect(backup.profiles, 1);
      expect(backup.modules + backup.subscriptions, 0);
      await backup.restore(sources, confirm: () async => true);
      expect(store.themeMode == 'dark', isTrue);
    },
  );

  test(
    'file picker cancellation and both confirmation exits leave data untouched',
    () async {
      expect(await pickBackupFile(store) == null, isTrue);
      expect(await saveLocalBackup(store, sources) == null, isTrue);
      final epoch = store.profileEpoch;
      final before = await store.exportBackup();
      final content = await store.exportBackup(
        subscriptions: [
          {'url': 'demo'},
        ],
      );
      final backup = BackupSelection(store, 'demo.json', content);
      for (final choice in <bool?>[false, null]) {
        final result = await backup.restore(
          sources,
          confirm: () async => choice,
        );
        expect(result == null, isTrue);
      }
      expect(sources.subscriptionWrites, 0);
      expect(
        store.profileEpoch == epoch && await store.exportBackup() == before,
        isTrue,
      );
    },
  );

  test(
    'invalid JSON, wrong root and unsupported schema fail before confirmation',
    () async {
      final wrong = _legacy()..['schema'] = 2;
      final epoch = store.profileEpoch;
      for (final text in ['sample', jsonEncode([]), jsonEncode(wrong)]) {
        picker.selected = _File(utf8.encode(text));
        final error = await _failure(() => pickBackupFile(store));
        expect(error is FormatException || error is TypeError, isTrue);
        expect(backupFailureMessage(error).contains('sample'), isFalse);
        final remote = await _failure(
          () => BackupSelection(store, 'demo.json', text),
        );
        expect(error.runtimeType == remote.runtimeType, isTrue);
      }
      expect(store.profileEpoch, epoch);
    },
  );

  test('empty, truncated and invalid encoded inputs are rejected', () async {
    final zipped = gzip.encode(utf8.encode(jsonEncode(_legacy())));
    for (final bytes in <List<int>>[
      [],
      zipped.sublist(0, zipped.length - 2),
      [255],
    ]) {
      picker.selected = _File(bytes);
      final error = await _failure(() => pickBackupFile(store));
      expect(error is BackupDecodeException, isTrue);
    }
  });

  test(
    'unknown and oversized metadata stop the read; incomplete streams fail',
    () async {
      final file = _File(utf8.encode(jsonEncode(_legacy())));
      picker.selected = file;
      for (final size in [null, -1, backupMaxBytes + 1]) {
        file.size = size;
        expect(
          await _failure(() => pickBackupFile(store)) is AppFailure,
          isTrue,
        );
      }
      expect(file.reads, 0);
      file.size = file.bytes.length + 1;
      expect(
        await _failure(() => pickBackupFile(store)) ==
            BackupDecodeException.damaged,
        isTrue,
      );
    },
  );

  test(
    'file growth after the size check aborts without consuming the rest',
    () async {
      final file = _File(utf8.encode(jsonEncode(_legacy())))..repeat = 5;
      picker.selected = file;
      final error = await _failure(() => pickBackupFile(store));
      expect(error == BackupDecodeException.damaged, isTrue);
      expect(file.reads, 2);
    },
  );

  test('an understated stream is stopped at the input limit', () async {
    final file = _File(Uint8List(1024 * 1024))
      ..size = backupMaxBytes
      ..repeat = 70;
    picker.selected = file;
    final error = await _failure(() => pickBackupFile(store));
    expect(error == BackupDecodeException.tooLarge, isTrue);
    expect(file.reads, 65);
  });

  test('compressed content cannot exceed the expanded limit', () async {
    picker.selected = _File(gzip.encode(Uint8List(backupMaxBytes + 1)));
    final error = await _failure(() => pickBackupFile(store));
    expect(error == BackupDecodeException.tooLarge, isTrue);
  });

  test(
    'missing manager and unexpected provider failures omit provider details',
    () async {
      picker.failure = PlatformException(
        code: 'explorer_not_found',
        message: 'sample',
      );
      final error = await _failure(() => pickBackupFile(store));
      expect(error is AppFailure, isTrue);
      expect(backupFailureMessage(error).contains('sample'), isFalse);
      picker.failure = PlatformException(code: 'demo', message: 'sample');
      final failed = await _failure(() => saveLocalBackup(store, sources));
      expect(backupFailureMessage(failed).contains('sample'), isFalse);
    },
  );

  test(
    'local export versions the suggestion and verifies the chosen destination',
    () async {
      final target = File.fromUri(root.uri.resolve('manual.json'));
      picker.save = (bytes) async => (await target.writeAsBytes(bytes)).uri;
      final first = await saveLocalBackup(store, sources);
      await store.setThemeMode('dark');
      final second = await saveLocalBackup(store, sources);
      expect(first != null && first == second, isTrue);
      expect(picker.names.toSet().length, 2);
      expect(
        picker.names.every(
          (name) => WebDavSyncController.fullBackupTime(name)?.isUtc == true,
        ),
        isTrue,
      );
      expect(await target.readAsString() == await store.exportBackup(), isTrue);
      picker.save = (bytes) async =>
          (await target.writeAsBytes(bytes.sublist(1))).uri;
      final truncated = await saveLocalBackup(store, sources);
      expect(truncated != null && truncated != first, isTrue);
      picker.save = (_) async => Uri(scheme: 'content', path: 'demo');
      expect(await saveLocalBackup(store, sources) == truncated, isTrue);
    },
  );

  test(
    'cloud list and cache agree on versions including the old daily file',
    () async {
      final controller = await cloud.connect(store);
      final legacy = '$appSlug-backup-2001-01-01.json';
      cloud.files[legacy] = utf8.encode(jsonEncode(_legacy()));
      cloud.files['other.json'] = [];
      final before = await controller.listFullBackups();
      expect(before.length == 1 && before.single == legacy, isTrue);
      final a = await uploadBackupFile(controller, sources);
      final b = await uploadBackupFile(controller, sources);
      final after = await controller.listFullBackups();
      final cached = WebDavSyncController.sortFullBackups([...before, a, b, a]);
      expect(after.length, 3);
      expect(after.last == legacy && after.first == cached.first, isTrue);
      expect(
        after.indexed.every((entry) => cached[entry.$1] == entry.$2),
        isTrue,
      );
      final old = await controller.downloadFullBackup(legacy);
      await BackupSelection(
        store,
        legacy,
        old,
      ).restore(sources, confirm: () async => true);
      expect(store.themeMode == 'dark', isTrue);
    },
  );

  test(
    'upload cannot return a verified name when cloud readback differs',
    () async {
      final controller = await cloud.connect(store);
      cloud.replaceOnRead = true;
      final error = await _failure(() => uploadBackupFile(controller, sources));
      expect(error is WebDavException, isTrue);
      expect(backupFailureMessage(error).contains('未验证'), isTrue);
      expect(cloud.writes, 1);
      expect(cloud.reads, 1);
    },
  );

  test(
    'strict collection stops local and cloud export before any write',
    () async {
      final controller = await cloud.connect(store);
      for (final modules in [true, false]) {
        sources.incompleteModules = modules;
        sources.incompleteSubscriptions = !modules;
        final local = await _failure(() => saveLocalBackup(store, sources));
        final remote = await _failure(
          () => uploadBackupFile(controller, sources),
        );
        expect(local is AppFailure && remote is AppFailure, isTrue);
        expect(
          backupFailureMessage(local) == backupFailureMessage(remote),
          isTrue,
        );
      }
      expect(picker.names.length + cloud.writes, 0);
    },
  );

  test(
    'a changed server during export does not receive the collected backup',
    () async {
      final controller = await cloud.connect(store);
      sources.onRead = () =>
          controller.saveConfig(controller.config.copyWith(directory: 'next'));
      final error = await _failure(() => uploadBackupFile(controller, sources));
      expect(error is AppFailure, isTrue);
      expect(cloud.writes, 0);
    },
  );

  test(
    'a profile change invalidates both pending export and confirmation',
    () async {
      sources.onRead = () => store.switchProfile(store.profile.id);
      final error = await _failure(() => saveLocalBackup(store, sources));
      expect(error is AppFailure, isTrue);
      expect(picker.names.length, 0);
      final backup = BackupSelection(store, 'demo.json', jsonEncode(_legacy()));
      final rejected = await _failure(
        () => backup.restore(
          sources,
          confirm: () async {
            await store.switchProfile(store.profile.id);
            return true;
          },
        ),
      );
      expect(rejected is AppFailure, isTrue);
      expect(store.themeMode != 'dark', isTrue);
    },
  );

  test(
    'source failures preserve restored data and both feedback categories',
    () async {
      await store.setThemeMode('dark');
      final content = await store.exportBackup(
        modules: ['demo'],
        modulePackages: [
          {'id': 'demo', 'code': 'sample', 'manifest': 'test'},
        ],
        subscriptions: [
          {'url': 'demo'},
        ],
      );
      await store.setThemeMode('light');
      picker.selected = _File(gzip.encode(utf8.encode(content)));
      final backup = (await pickBackupFile(store))!;
      expect(backup.modules == 1 && backup.subscriptions == 1, isTrue);
      final results = (await backup.restore(
        sources,
        confirm: () async => true,
      ))!;
      expect(results.length, 3);
      expect(
        results.every((m) => !m.contains('sample') && !m.contains('demo')),
        isTrue,
      );
      expect(
        sources.moduleWrites == 1 && sources.subscriptionWrites == 1,
        isTrue,
      );
      expect(store.themeMode == 'dark', isTrue);
    },
  );

  test(
    'commit failure cannot report success or start source recovery',
    () async {
      final content = await store.exportBackup(
        subscriptions: [
          {'url': 'demo'},
        ],
      );
      final backup = BackupSelection(store, 'demo.json', content);
      final epoch = store.profileEpoch;
      files.rejectCommit = true;
      final error = await _failure(
        () => backup.restore(sources, confirm: () async => true),
      );
      expect(error is StateError, isTrue);
      expect(sources.subscriptionWrites, 0);
      expect(store.profileEpoch, epoch);
    },
  );

  test(
    'locked profiles cannot pick, export or confirm a regular restore',
    () async {
      final controller = await cloud.connect(store);
      await store.saveProfile(
        id: store.profile.id,
        name: 'demo',
        sources: [],
        download: true,
        pin: 'demo42',
      );
      final selection = BackupSelection(
        store,
        'demo.json',
        jsonEncode(_legacy()),
      );
      store.lock();
      var confirmations = 0;
      final errors = [
        await _failure(() => pickBackupFile(store)),
        await _failure(() => saveLocalBackup(store, sources)),
        await _failure(() => uploadBackupFile(controller, sources)),
        await _failure(
          () => selection.restore(
            sources,
            confirm: () async {
              confirmations++;
              return true;
            },
          ),
        ),
      ];
      expect(errors.every((error) => error is AppFailure), isTrue);
      expect(confirmations + picker.names.length + cloud.writes, 0);
      expect(store.locked && store.configurationError == null, isTrue);
    },
  );

  test(
    'local readback catches same-length replacement and missing output',
    () async {
      final target = File.fromUri(root.uri.resolve('manual.json'));
      picker.save = (bytes) async => (await target.writeAsBytes(bytes)).uri;
      final verified = await saveLocalBackup(store, sources);
      picker.save = (bytes) async {
        final different = Uint8List.fromList(bytes);
        different[0] ^= 1;
        return (await target.writeAsBytes(different)).uri;
      };
      final mismatch = await saveLocalBackup(store, sources);
      expect(mismatch != null && mismatch != verified, isTrue);
      picker.save = (_) async => root.uri.resolve('absent.json');
      expect(await saveLocalBackup(store, sources) == mismatch, isTrue);
    },
  );

  for (final compressed in [false, true]) {
    test(
      'broken configuration requires verified replacement, compressed: $compressed',
      () async {
        const pin = 'demo42';
        await store.saveProfile(
          id: store.profile.id,
          name: 'demo',
          sources: [],
          download: true,
          pin: pin,
        );
        await store.setThemeMode('dark');
        final bytes = utf8.encode(
          compressed
              ? await store.exportBackup()
              : jsonEncode({
                  ..._legacy(),
                  'profiles': [store.profile.toJson()],
                }),
        );
        final broken = LocalFiles(
          Directory.fromUri(root.uri.resolve('broken')),
        );
        await broken.write(LocalFiles.marker, {'profiles': []});
        final target = await LocalStore.open(store.preferences, broken);
        addTearDown(target.dispose);
        expect(target.locked && target.configurationError != null, isTrue);
        picker.selected = _File(compressed ? gzip.encode(bytes) : bytes);
        final backup = (await pickBackupFile(target))!;
        final denied = await _failure(
          () => backup.restore(sources, confirm: () async => true),
        );
        expect(denied is AppFailure, isTrue);
        final error = await _failure(() => backup.recover('wrong'));
        expect(
          error is AppFailure && target.configurationError != null,
          isTrue,
        );
        await backup.recover(pin);
        expect(
          target.configurationError == null && target.profile.protected,
          isTrue,
        );
        expect(target.themeMode == 'dark', isTrue);
      },
    );
  }
}
