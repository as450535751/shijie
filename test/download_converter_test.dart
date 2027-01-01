import 'dart:async';
import 'dart:io';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/diary_service.dart';
import 'package:duanju_app/download_converter.dart';
import 'package:duanju_app/download_export.dart';
import 'package:duanju_app/download_overview.dart';
import 'package:duanju_app/download_preferences.dart';
import 'package:duanju_app/media_pipeline.dart';
import 'package:duanju_app/models.dart';
import 'package:ffmpeg_kit_flutter_new_min_gpl/level.dart';
import 'package:ffmpeg_kit_flutter_new_min_gpl/session_state.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

import 'support/fakes.dart';

class _ConvertingRepository extends FakeRepository {
  final begun = <String>[];
  final finished = <String>[];
  final finishedDurations = <String, int>{};
  final cachedDanmaku = <(String, int)>[];
  final failingBegins = <String>{};
  final startedLinks = <String>[];
  bool failDanmakuCache = false;
  DownloadJob? linkDownload;
  String? localFile;

  @override
  Future<int> startLinkDownload(LinkMediaInfo media) async {
    startedLinks.add(media.url);
    final job = linkDownload;
    if (job == null) return 0;
    jobs = [...jobs!, job];
    return 1;
  }

  @override
  Future<PlaybackPlan?> localPlayback(Drama drama, Episode episode) async {
    final file = localFile;
    return file != null &&
            jobs!.any(
              (job) => job.episode.number == episode.number && job.completed,
            )
        ? PlaybackPlan(url: file, local: true)
        : null;
  }

  @override
  Future<DownloadConversion> beginConversion(String id) async {
    begun.add(id);
    if (failingBegins.contains(id)) throw AppFailure('下载文件不完整');
    return (
      input: id.endsWith(':1') ? '/work/$id/media.mp4' : '/work/$id/index.m3u8',
      key: id.endsWith(':1') ? 'abcd' : '',
      output: '/work/$id/.convert.mp4',
    );
  }

  @override
  Future<void> finishConversion(
    String id,
    String result, {
    int durationMs = 0,
  }) async {
    finished.add('$id|$result');
    finishedDurations[id] = durationMs;
    if (result != 'done') return;
    jobs = [
      for (final job in jobs!)
        job.id == id
            ? downloadJob(job.drama, job.episode.number, created: job.created)
            : job,
    ];
  }

  @override
  Future<int> cacheDownloadDanmaku(String id, {int durationMs = 0}) async {
    cachedDanmaku.add((id, durationMs));
    if (failDanmakuCache) throw AppFailure('限流');
    return 12;
  }
}

class _Executor implements MediaExecutor {
  final runs = <List<String>>[];
  final progress = <void Function(double)?>[];
  Completer<void>? running;
  int cancels = 0;
  List<Map<String, String>> streams = [
    {'codec_type': 'video', 'codec_name': 'h264'},
  ];

  @override
  Future<MediaProbe> probe(String file) async => MediaProbe({
    'format': {'duration': '12'},
    'streams': streams,
  });

  @override
  Future<void> run(
    List<String> arguments, {
    double duration = 0,
    void Function(double)? progress,
  }) {
    runs.add(arguments);
    this.progress.add(progress);
    return (running = Completer<void>()).future;
  }

  @override
  Future<void> cancel() async {
    cancels++;
    final current = running;
    if (current != null && !current.isCompleted) {
      current.completeError(AppFailure('已取消本地媒体处理'));
    }
  }

  void finish([Object? error]) {
    final current = running!;
    error == null ? current.complete() : current.completeError(error);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final show = drama('a', title: '剧甲');

  test(
    'probes local HLS when the plugin completion event is missing',
    () async {
      const channel = MethodChannel('flutter.arthenica.com/ffmpeg_kit');
      const events = MethodChannel('flutter.arthenica.com/ffmpeg_kit_event');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(events, (_) async => null);
      List<Object?>? arguments;
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'ffprobeSession':
            arguments = call.arguments['arguments'] as List<Object?>;
            return {'sessionId': 1};
          case 'abstractSessionGetState':
            return SessionState.completed.index;
          case 'abstractSessionGetReturnCode':
            return 0;
          case 'abstractSessionGetAllLogs':
            return [
              {
                'sessionId': 1,
                'level': Level.avLogError,
                'message': 'decoder diagnostic',
              },
              {
                'sessionId': 1,
                'level': Level.avLogStderr,
                'message': '{"format":{"duration":"12.0"},',
              },
              {
                'sessionId': 1,
                'level': Level.avLogStderr,
                'message':
                    '"streams":[{"codec_type":"video","codec_name":"h264"}]}',
              },
            ];
          default:
            return null;
        }
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
        messenger.setMockMethodCallHandler(events, null);
      });

      final probe = await FFmpegExecutor().probe('/work/index.m3u8');
      expect(probe.duration, 12);
      expect(probe.videoCodec, 'h264');
      expect(arguments, containsAllInOrder(['-extension_picky', '0', '-i']));
    },
  );

  Future<(DownloadOverview, DownloadConverter)> start(
    _ConvertingRepository repository,
    _Executor executor,
  ) async {
    final overview = DownloadOverview(
      repository,
      await openStore(),
      interval: const Duration(hours: 1),
    );
    addTearDown(overview.dispose);
    final converter = DownloadConverter(
      repository,
      overview,
      executor: executor,
    );
    addTearDown(converter.dispose);
    await pumpEventQueue();
    return (overview, converter);
  }

  test('converts finished downloads one at a time in queue order', () async {
    final repository = _ConvertingRepository()
      ..jobs = [
        downloadJob(show, 2, state: 'converting', created: 1),
        downloadJob(show, 1, state: 'converting', created: 1),
        downloadJob(show, 3, state: 'downloading', progress: .4, created: 2),
      ];
    final executor = _Executor();
    final (_, converter) = await start(repository, executor);

    expect(repository.begun, ['hongguo:a:1']);
    expect(executor.runs.single, [
      '-decryption_key',
      'abcd',
      '-i',
      '/work/hongguo:a:1/media.mp4',
      '-map',
      '0:v:0?',
      '-map',
      '0:a:0?',
      '-c',
      'copy',
      '-movflags',
      '+faststart',
      '/work/hongguo:a:1/.convert.mp4',
    ]);
    executor.progress.single!(.5);
    expect(converter.progressOf('hongguo:a:1'), closeTo(.35, 1e-9));
    expect(converter.progressOf('hongguo:a:2'), isNull);

    executor.finish();
    await pumpEventQueue();
    expect(repository.finished, ['hongguo:a:1|done']);
    expect(repository.begun, ['hongguo:a:1', 'hongguo:a:2']);
    expect(executor.runs.last.take(5), [
      '-allowed_extensions',
      'ALL',
      '-extension_picky',
      '0',
      '-i',
    ]);
  });

  test('audio-only chapters convert without a video track', () async {
    final repository = _ConvertingRepository()
      ..jobs = [downloadJob(show, 1, state: 'converting', created: 1)];
    final executor = _Executor()
      ..streams = [
        {'codec_type': 'audio', 'codec_name': 'opus'},
      ];
    await start(repository, executor);

    executor.finish();
    await pumpEventQueue();
    expect(repository.finished, ['hongguo:a:1|done']);
  });

  test('output without any media track fails', () async {
    final repository = _ConvertingRepository()
      ..jobs = [downloadJob(show, 1, state: 'converting', created: 1)];
    final executor = _Executor()..streams = [];
    await start(repository, executor);

    executor.finish();
    await pumpEventQueue();
    expect(repository.finished, ['hongguo:a:1|failed']);
  });

  test('a failed conversion falls back to transcoding', () async {
    final repository = _ConvertingRepository()
      ..jobs = [downloadJob(show, 1, state: 'converting')];
    final executor = _Executor();
    await start(repository, executor);

    executor.finish(AppFailure('本地媒体处理失败（1），原分集已保留。'));
    await pumpEventQueue();
    expect(executor.runs, hasLength(2));
    expect(executor.runs.last, contains('libx264'));
    expect(repository.finished, isEmpty);
    expect(DiaryService.entries.last, contains('直接复制失败，改用转码'));

    executor.finish();
    await pumpEventQueue();
    expect(repository.finished, ['hongguo:a:1|done']);
  });

  test('a failed conversion is reported and logged', () async {
    final repository = _ConvertingRepository()
      ..jobs = [downloadJob(show, 1, state: 'converting')];
    final executor = _Executor();
    await start(repository, executor);

    executor.finish(AppFailure('本地媒体处理失败（1），原分集已保留。'));
    await pumpEventQueue();
    executor.finish(AppFailure('本地媒体处理失败（1），原分集已保留。'));
    await pumpEventQueue();
    expect(repository.finished, ['hongguo:a:1|failed']);
    expect(DiaryService.entries.last, contains('剧甲 第 1 集转换失败'));
  });

  test('removing the episode cancels its conversion', () async {
    final repository = _ConvertingRepository()
      ..jobs = [downloadJob(show, 1, state: 'converting')];
    final executor = _Executor();
    final (overview, _) = await start(repository, executor);

    repository.jobs = [];
    await overview.refresh();
    await pumpEventQueue();
    expect(executor.cancels, 1);
    expect(repository.finished, ['hongguo:a:1|cancel']);
  });

  test('an episode that cannot start is not retried in a loop', () async {
    final repository = _ConvertingRepository()
      ..jobs = [downloadJob(show, 2, state: 'converting')]
      ..failingBegins.add('hongguo:a:2');
    final executor = _Executor();
    final (overview, _) = await start(repository, executor);
    await overview.refresh();
    await pumpEventQueue();

    expect(repository.begun, ['hongguo:a:2']);
    expect(repository.finished, isEmpty);
    expect(executor.runs, isEmpty);
  });

  test(
    'caches danmaku after conversion when enabled and ignores failures',
    () async {
      final repository = _ConvertingRepository()
        ..jobs = [downloadJob(show, 1, state: 'converting')]
        ..failDanmakuCache = true;
      final executor = _Executor();
      await start(repository, executor);

      executor.finish();
      await pumpEventQueue();
      expect(repository.finished, ['hongguo:a:1|done']);
      expect(repository.finishedDurations['hongguo:a:1'], 12000);
      expect(repository.cachedDanmaku, [('hongguo:a:1', 12000)]);
      expect(DiaryService.entries.last, contains('剧甲 第 1 集弹幕缓存失败'));
    },
  );

  test(
    'Windows auto export runs on conversion completion and keeps downloads',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final root = await Directory.systemTemp.createTemp('shijie-auto-export-');
      addTearDown(() => root.delete(recursive: true));
      final source = await File(
        path.join(root.path, 'media.mp4'),
      ).writeAsString('MP4');
      final destination = await Directory(
        path.join(root.path, 'exports'),
      ).create();
      final existing = downloadJob(show, 1);
      final finishing = downloadJob(show, 2, state: 'converting');
      final failing = downloadJob(show, 3, state: 'converting', created: 1);
      final repository = _ConvertingRepository()
        ..jobs = [existing, finishing, failing]
        ..localFile = source.path;
      final executor = _Executor();
      final (overview, _) = await start(repository, executor);
      await overview.store.setWindowsAutoExport(
        true,
        directory: destination.path,
      );
      await overview.store.setDeleteAfterAutoExport(true);

      final saved = File(
        path.join(
          destination.path,
          exportFileName(show.title, 2, show.episodes),
        ),
      );
      expect(await destination.list().isEmpty, isTrue);
      executor.finish();
      for (var attempt = 0; attempt < 100 && !await saved.exists(); attempt++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(await saved.readAsString(), 'MP4');
      expect(await source.exists(), isTrue);
      expect(
        repository.jobs!.where((job) => job.completed).map((job) => job.id),
        [existing.id, finishing.id],
      );
      expect(
        await File(
          path.join(
            destination.path,
            exportFileName(show.title, 1, show.episodes),
          ),
        ).exists(),
        isFalse,
      );

      final unavailable = path.join(root.path, 'missing');
      await overview.store.setWindowsAutoExport(true, directory: unavailable);
      executor.finish();
      const failure = '剧甲 第 3 集导出失败';
      for (
        var attempt = 0;
        attempt < 100 &&
            !DiaryService.entries.any((entry) => entry.contains(failure));
        attempt++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(DiaryService.entries.last, contains(failure));
      expect(repository.jobs!.every((job) => job.completed), isTrue);
      expect(repository.controls, isEmpty);
      expect(await source.exists(), isTrue);
      expect(await Directory(unavailable).exists(), isFalse);
    },
    skip: !Platform.isWindows,
  );

  test(
    'exports a link after conversion and reuses an existing cache',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final root = await Directory.systemTemp.createTemp('shijie-link-export-');
      addTearDown(() => root.delete(recursive: true));
      final source = await File(
        path.join(root.path, 'media.mp4'),
      ).writeAsString('MP4');
      final destination = await Directory(
        path.join(root.path, 'exports'),
      ).create();
      final automatic = await Directory(
        path.join(root.path, 'automatic'),
      ).create();
      const media = LinkMediaInfo(url: 'https://example.test/video.mp4');
      final link = drama(
        '5fd11bb4487c67cf8cf38b8e48e4e288',
        source: linkSourceId,
        title: 'Link video',
        episodes: 1,
      );
      final repository = _ConvertingRepository()
        ..jobs = []
        ..linkDownload = downloadJob(link, 1, state: 'queued')
        ..localFile = source.path;
      final executor = _Executor();
      final (overview, converter) = await start(repository, executor);
      await overview.store.setWindowsAutoExport(
        true,
        directory: automatic.path,
      );

      final exporting = converter.cacheAndExportLink(
        media,
        directory: destination.path,
      );
      await pumpEventQueue();
      expect(repository.startedLinks, [media.url]);
      expect(await destination.list().isEmpty, isTrue);

      repository.jobs = [downloadJob(link, 1, state: 'converting')];
      await overview.refresh();
      await pumpEventQueue();
      executor.finish();
      await exporting;

      final name = exportFileName(link.title, 1, 1);
      expect(
        await File(path.join(destination.path, name)).readAsString(),
        'MP4',
      );
      expect(await automatic.list().isEmpty, isTrue);
      expect(repository.controls, isEmpty);
      await converter.cacheAndExportLink(media, directory: destination.path);
      expect(await destination.list().length, 2);
      expect(repository.startedLinks, [media.url]);
    },
    skip: !Platform.isWindows,
  );

  test(
    'a failed link cache ends the export request and can be retried',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const media = LinkMediaInfo(url: 'https://example.test/video.mp4');
      final link = drama(
        '5fd11bb4487c67cf8cf38b8e48e4e288',
        source: linkSourceId,
      );
      final repository = _ConvertingRepository()
        ..jobs = [downloadJob(link, 1, state: 'downloading')];
      final (overview, converter) = await start(repository, _Executor());

      final exporting = converter.cacheAndExportLink(media);
      final failure = expectLater(exporting, throwsA(isA<AppFailure>()));
      await pumpEventQueue();
      repository.jobs = [downloadJob(link, 1, state: 'failed')];
      await overview.refresh();
      await failure;
      expect(repository.startedLinks, isEmpty);

      repository.jobs = [];
      await overview.refresh();
      await expectLater(
        converter.cacheAndExportLink(media),
        throwsA(isA<AppFailure>()),
      );
      expect(repository.startedLinks, [media.url]);
    },
  );

  test('skips danmaku cache when preference is disabled', () async {
    final repository = _ConvertingRepository()
      ..jobs = [downloadJob(show, 1, state: 'converting')];
    final executor = _Executor();
    final (overview, _) = await start(repository, executor);
    await overview.store.setDownloadPreferences(
      const DownloadPreferences(downloadDanmaku: false),
    );

    executor.finish();
    await pumpEventQueue();
    expect(repository.finished, ['hongguo:a:1|done']);
    expect(repository.cachedDanmaku, isEmpty);
  });
}
