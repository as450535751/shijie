import 'dart:io';

import 'package:duanju_app/app_device.dart';
import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/download_export.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

import 'support/fakes.dart';

class _LocalRepository extends FakeRepository {
  PlaybackPlan? plan;

  @override
  Future<PlaybackPlan?> localPlayback(Drama drama, Episode episode) async =>
      plan;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final job = downloadJob(drama('1', title: '剧/名', episodes: 103), 2);
  final name = '剧_名 第002集.mp4';
  late _LocalRepository repository;

  setUp(() => repository = _LocalRepository());
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test(
    'Windows copies ready MP4s and keeps originals and existing exports',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final root = await Directory.systemTemp.createTemp('shijie-export-test-');
      addTearDown(() => root.delete(recursive: true));
      final source = await File(
        path.join(root.path, 'video.MP4'),
      ).writeAsString('video');
      final output = await Directory(path.join(root.path, 'exports')).create();
      repository.plan = PlaybackPlan(url: source.path, local: true);

      await File(path.join(output.path, name)).writeAsString('existing');
      await Future.wait([
        exportDownload(repository, job, delete: true, directory: output.path),
        exportDownload(repository, job, delete: false, directory: output.path),
      ]);

      expect(
        await File(path.join(output.path, name)).readAsString(),
        'existing',
      );
      for (final suffix in [2, 3]) {
        expect(
          await File(
            path.join(output.path, '剧_名 第002集 ($suffix).mp4'),
          ).readAsString(),
          'video',
        );
      }
      expect(await source.exists(), isTrue);
      expect(await output.list().length, 3);
      expect(repository.controls, isEmpty);

      await expectLater(
        exportDownload(repository, job, delete: true, directory: source.path),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        exportDownload(repository, job, delete: true),
        throwsA(isA<AppFailure>()),
      );
      expect(await source.exists(), isTrue);
      expect(repository.controls, isEmpty);
    },
  );

  test(
    'Windows rejects unready media before touching the destination',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      for (final plan in [
        null,
        const PlaybackPlan(url: 'video.mp4'),
        const PlaybackPlan(
          url: 'video.mp4',
          local: true,
          decryptionKey: 'abcd',
        ),
        const PlaybackPlan(url: 'playlist.m3u8', local: true),
      ]) {
        repository.plan = plan;
        await expectLater(
          exportDownload(repository, job, delete: true),
          throwsA(
            isA<AppFailure>().having(
              (failure) => '$failure',
              'message',
              contains('还没有处理成 mp4'),
            ),
          ),
        );
      }
      expect(repository.controls, isEmpty);
    },
  );

  test('Windows auto export keeps an explicit folder across restart', () async {
    final files = MemoryFiles();
    final store = await openStore(const {}, null, files);
    await store.setAutoExport(true);
    expect(store.windowsAutoExport, isFalse);
    await expectLater(store.setWindowsAutoExport(true), throwsArgumentError);
    await expectLater(
      store.setWindowsAutoExport(true, directory: r'\exports'),
      throwsArgumentError,
    );

    const directory = r'C:\Videos\Exports';
    await store.setWindowsAutoExport(true, directory: directory);
    final restarted = await openStore(const {}, null, files);
    expect(restarted.windowsAutoExport, isTrue);
    expect(restarted.windowsAutoExportDirectory, directory);
    await restarted.setWindowsAutoExport(false);
    expect(restarted.windowsAutoExport, isFalse);
    expect(restarted.windowsAutoExportDirectory, directory);
    expect(restarted.autoExport, isTrue);
  });

  test(
    'Android still exports through the media library before removal',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      repository.plan = const PlaybackPlan(
        url: '/media/video.mp4',
        local: true,
      );
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      var fails = true;
      messenger.setMockMethodCallHandler(AppDevice.channel, (call) async {
        calls.add(call);
        if (fails) throw PlatformException(code: 'denied');
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(AppDevice.channel, null),
      );

      await expectLater(
        exportDownload(repository, job, delete: true),
        throwsA(isA<AppFailure>()),
      );
      expect(repository.controls, isEmpty);

      fails = false;
      await exportDownload(repository, job, delete: true);
      expect(calls.last.method, 'exportVideo');
      expect(calls.last.arguments, {
        'source': '/media/video.mp4',
        'folder': '剧_名',
        'name': name,
      });
      expect(repository.controls, ['remove|${job.id}']);
    },
  );
}
