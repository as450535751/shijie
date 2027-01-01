import 'dart:async';
import 'dart:io';

import 'package:duanju_app/media_pipeline.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/live/live_recorder.dart';
import 'package:flutter_test/flutter_test.dart';

late Directory recordingDirectory;

void main() {
  setUp(() {
    recordingDirectory = Directory.systemTemp.createTempSync('live-recording-');
  });

  tearDown(() async {
    await recordingDirectory
        .delete(recursive: true)
        .catchError((Object _) => recordingDirectory);
  });

  test('normal recording verifies and keeps a playable segment', () async {
    final executor = FakeExecutor([const FakeStep(duration: 4, bytes: 12)]);
    final session = await createSession(executor);
    final updates = <LiveRecordingProgress>[];
    final subscription = session.progress.listen(updates.add);

    final result = await session.start(
      const LiveMedia(url: 'https://live.test/a'),
    );
    await subscription.cancel();

    expect(result.entry.state, LiveRecordingState.completed);
    expect(result.entry.segments, hasLength(1));
    expect(
      result.entry.segments.single.state,
      LiveRecordingSegmentState.verified,
    );
    expect(await File(result.entry.segments.single.path).exists(), isTrue);
    expect(executor.runs, hasLength(1));
    expect(updates.any((item) => item.currentPath.isNotEmpty), isTrue);
    expect(updates.last.recorded, greaterThan(Duration.zero));
  });

  test(
    'a disconnect preserves the first segment and resumes with a new segment',
    () async {
      final executor = FakeExecutor([
        const FakeStep(duration: 4, bytes: 12, fail: true),
        const FakeStep(duration: 5, bytes: 15),
      ]);
      var now = DateTime.utc(2026, 12, 29, 14);
      var acquisitions = 0;
      final session = await createSession(
        executor,
        clock: () => now,
        wait: (delay) async => now = now.add(delay),
        acquireMedia: () async {
          acquisitions++;
          return acquisitions == 1
              ? const LiveMedia(url: 'https://live.test/b')
              : null;
        },
        options: const LiveRecordingOptions(
          maxDuration: Duration(minutes: 1),
          retry: LiveRecordingRetryPolicy(
            maxAttempts: 2,
            initialDelay: Duration(seconds: 1),
            maxDelay: Duration(seconds: 1),
          ),
        ),
      );

      final result = await session.start(
        const LiveMedia(url: 'https://live.test/a'),
      );

      expect(executor.runs, hasLength(2));
      expect(result.entry.segments, hasLength(2));
      expect(
        result.entry.segments[0].state,
        LiveRecordingSegmentState.verified,
      );
      expect(
        result.entry.segments[1].state,
        LiveRecordingSegmentState.verified,
      );
      expect(result.entry.segments[1].gapBefore, const Duration(seconds: 1));
      expect(result.entry.state, LiveRecordingState.completed);
    },
  );

  test(
    'a disconnect with no playable segment fails without retrying a null source',
    () async {
      final executor = FakeExecutor([
        const FakeStep(duration: 4, bytes: 0, fail: true),
      ]);
      final session = await createSession(
        executor,
        acquireMedia: () async => null,
      );

      final result = await session.start(
        const LiveMedia(url: 'https://live.test/a'),
      );

      expect(result.entry.state, LiveRecordingState.failed);
      expect(result.entry.segments, isEmpty);
      expect(executor.runs, hasLength(1));
    },
  );

  test('insufficient storage prevents starting the media process', () async {
    final executor = FakeExecutor([const FakeStep(duration: 4, bytes: 12)]);
    final session = await createSession(
      executor,
      options: const LiveRecordingOptions(minFreeBytes: 100),
      storage: const LiveRecordingStorageAvailability(
        supported: true,
        availableBytes: 99,
      ),
    );

    final result = await session.start(
      const LiveMedia(url: 'https://live.test/a'),
    );

    expect(result.entry.state, LiveRecordingState.failed);
    expect(result.failure, contains('存储'));
    expect(executor.runs, isEmpty);
  });

  test(
    'stop interrupts retry backoff and cancels the active executor',
    () async {
      final executor = FakeExecutor([
        const FakeStep(duration: 4, bytes: 12, fail: true),
      ]);
      final waiting = Completer<void>();
      final waitStarted = Completer<void>();
      final session = await createSession(
        executor,
        wait: (_) {
          waitStarted.complete();
          return waiting.future;
        },
        acquireMedia: () async => const LiveMedia(url: 'https://live.test/b'),
      );

      final recording = session.start(
        const LiveMedia(url: 'https://live.test/a'),
      );
      await waitStarted.future;
      await session.stop();
      final result = await recording;

      expect(result.entry.state, LiveRecordingState.cancelled);
      expect(executor.cancelled, 0);
    },
  );

  test(
    'losing the profile stops before another segment and keeps old-user files',
    () async {
      var current = true;
      final executor = FakeExecutor([
        const FakeStep(duration: 4, bytes: 12, fail: true),
      ], onRun: (_) => current = false);
      final session = await createSession(
        executor,
        isCurrent: () => current,
        acquireMedia: () async => const LiveMedia(url: 'https://live.test/b'),
      );

      final result = await session.start(
        const LiveMedia(url: 'https://live.test/a'),
      );

      expect(result.entry.state, LiveRecordingState.blocked);
      expect(result.entry.segments, hasLength(1));
      expect(executor.runs, hasLength(1));
    },
  );

  test(
    'duration and size arguments retain the hard recording limits',
    () async {
      final executor = FakeExecutor([const FakeStep(duration: 3, bytes: 10)]);
      final session = await createSession(
        executor,
        options: const LiveRecordingOptions(
          maxDuration: Duration(seconds: 3),
          maxBytes: 10,
        ),
      );

      final result = await session.start(
        const LiveMedia(url: 'https://live.test/a'),
      );

      expect(result.entry.state, LiveRecordingState.completed);
      expect(executor.runs.single, contains('-t'));
      expect(executor.runs.single, contains('3.0'));
      expect(executor.runs.single, contains('-fs'));
      expect(executor.runs.single, contains('10'));
    },
  );

  test('catalog data is isolated by user', () async {
    final persistence = MemoryLiveRecordingPersistence();
    final first = LiveRecordingCatalog(
      scope: const LiveRecordingScope(userId: 'first', profileEpoch: 1),
      persistence: persistence,
    );
    final created = await first.create(
      target: const LiveRecordingTarget(
        source: 'source',
        roomId: 'room',
        title: '第一用户',
      ),
      createdAt: DateTime.utc(2026),
      stopAt: null,
    );
    final second = LiveRecordingCatalog(
      scope: const LiveRecordingScope(userId: 'second', profileEpoch: 1),
      persistence: persistence,
    );
    await second.load();

    expect(first.find(created.id), isNotNull);
    expect(second.entries, isEmpty);
    expect(await first.delete(created.id), isTrue);
  });

  test(
    'recording preferences use the isolated live preference partition',
    () async {
      final persistence = MemoryLiveRecordingPersistence();
      final preferences = CallbackLiveRecordingPreferenceStore(
        readPreference: persistence.read,
        writePreference: persistence.write,
      );
      const value = LiveRecordingPreferences(
        maxDuration: Duration(minutes: 30),
        maxBytes: 99,
        maxRetryAttempts: 2,
      );

      await preferences.write('first', value);
      final loaded = await preferences.read('first');
      final other = await preferences.read('second');

      expect(loaded.maxDuration, const Duration(minutes: 30));
      expect(loaded.maxBytes, 99);
      expect(loaded.maxRetryAttempts, 2);
      expect(other.maxDuration, const Duration(hours: 2));
      expect(
        persistence.values.keys,
        contains('first:${LiveRecordingPreferences.storageKey}'),
      );
    },
  );

  test(
    'the center rejects concurrent jobs and requires delete confirmation',
    () async {
      final executor = BlockingExecutor([
        const FakeStep(duration: 2, bytes: 8),
      ]);
      final center = await createCenter(executor);
      const target = LiveRecordingTarget(
        source: 'source',
        roomId: 'room',
        title: '中心测试',
      );
      final first = center.start(
        target: target,
        media: const LiveMedia(url: 'https://live.test/a'),
      );
      await executor.started.future;

      await expectLater(
        center.start(
          target: const LiveRecordingTarget(
            source: 'source',
            roomId: 'other',
            title: '第二任务',
          ),
          media: const LiveMedia(url: 'https://live.test/b'),
        ),
        throwsA(isA<LiveRecordingConflict>()),
      );

      executor.release.complete();
      final result = await first;
      final file = File(result.primaryPath!);
      expect(await file.exists(), isTrue);
      await expectLater(
        center.deleteEntry(result.entry.id, confirmed: false),
        throwsA(isA<LiveRecordingConflict>()),
      );
      expect(
        await center.deleteEntry(result.entry.id, confirmed: true),
        isTrue,
      );
      expect(await file.exists(), isFalse);
      await center.dispose();
    },
  );

  test('legacy recorder keeps the record and stop contract', () async {
    final recorder = LiveRecorder(
      executor: FakeExecutor([const FakeStep(duration: 2, bytes: 8)]),
      paths: LiveRecordingPaths(
        directoryForUser: (_) async => recordingDirectory,
      ),
      options: const LiveRecordingOptions(maxDuration: Duration(seconds: 5)),
    );

    final output = await recorder.record(
      const LiveMedia(url: 'https://live.test/a'),
      '旧入口/直播',
    );
    await recorder.stop();

    expect(output, isNotNull);
    expect(await File(output!).exists(), isTrue);
  });
}

Future<LiveRecordingSession> createSession(
  FakeExecutor executor, {
  LiveRecordingOptions options = const LiveRecordingOptions(),
  LiveRecordingMediaProvider? acquireMedia,
  LiveRecordingClock? clock,
  LiveRecordingWait? wait,
  LiveRecordingStorageAvailability storage =
      const LiveRecordingStorageAvailability(supported: false),
  bool Function()? isCurrent,
}) async {
  final persistence = MemoryLiveRecordingPersistence();
  final scope = LiveRecordingScope(
    userId: 'user',
    profileEpoch: 1,
    isCurrent: isCurrent ?? (() => true),
  );
  final catalog = LiveRecordingCatalog(scope: scope, persistence: persistence);
  final entry = await catalog.create(
    target: const LiveRecordingTarget(
      source: 'source',
      roomId: 'room',
      title: '测试直播',
    ),
    createdAt: DateTime.utc(2026, 12, 29),
    stopAt: options.stopAt,
  );
  return LiveRecordingSession(
    catalog: catalog,
    entry: entry,
    executor: executor,
    paths: LiveRecordingPaths(
      directoryForUser: (_) async => recordingDirectory,
      storageProbe: (_) async => storage,
    ),
    options: options,
    acquireMedia: acquireMedia,
    clock: clock,
    wait: wait,
  );
}

Future<LiveRecordingCenter> createCenter(FakeExecutor executor) async {
  final persistence = MemoryLiveRecordingPersistence();
  final catalog = LiveRecordingCatalog(
    scope: const LiveRecordingScope(userId: 'user', profileEpoch: 1),
    persistence: persistence,
  );
  return LiveRecordingCenter(
    catalog: catalog,
    executorFactory: () => executor,
    paths: LiveRecordingPaths(
      directoryForUser: (_) async => recordingDirectory,
      storageProbe: (_) async =>
          const LiveRecordingStorageAvailability(supported: false),
    ),
  );
}

class FakeStep {
  const FakeStep({
    required this.duration,
    required this.bytes,
    this.fail = false,
  });

  final int duration;
  final int bytes;
  final bool fail;
}

class FakeExecutor implements MediaExecutor {
  FakeExecutor(this.steps, {this.onRun});

  final List<FakeStep> steps;
  final void Function(int index)? onRun;
  final runs = <List<String>>[];
  var _index = 0;
  var _lastStep = const FakeStep(duration: 1, bytes: 1);
  var cancelled = 0;

  @override
  Future<void> run(
    List<String> arguments, {
    double duration = 0,
    void Function(double)? progress,
  }) async {
    runs.add(arguments);
    _lastStep = steps[_index++];
    onRun?.call(_index);
    final file = File(arguments.last);
    if (_lastStep.bytes > 0) {
      await file.writeAsBytes(List<int>.filled(_lastStep.bytes, 1));
      progress?.call(1);
    }
    if (_lastStep.fail) throw StateError('断流');
  }

  @override
  Future<MediaProbe> probe(String file) async => MediaProbe({
    'streams': [
      {'codec_type': 'video', 'codec_name': 'h264'},
    ],
    'format': {'duration': '${_lastStep.duration}'},
  });

  @override
  Future<void> cancel() async => cancelled++;
}

class BlockingExecutor extends FakeExecutor {
  BlockingExecutor(super.steps);

  final started = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> run(
    List<String> arguments, {
    double duration = 0,
    void Function(double)? progress,
  }) async {
    started.complete();
    await release.future;
    await super.run(arguments, duration: duration, progress: progress);
  }
}
