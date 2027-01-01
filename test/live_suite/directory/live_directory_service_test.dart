import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/media_pipeline.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/live/directory_integration/live_directory_service.dart';
import 'package:duanju_app/ui/live/live_library.dart';
import 'package:duanju_app/ui/live/live_recorder.dart';
import 'package:duanju_app/ui/live/player_integration/manual_recording.dart';
import 'package:duanju_app/ui/live/schedule/live_schedule.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

import '../../support/fakes.dart';

const _site = LiveChannel(
  'studio',
  'Studio',
  LiveRoom(id: 'room', name: 'Original', liveStatus: true),
  guideId: 'guide',
);
const _local = LiveChannel(
  importedLiveSource,
  'IPTV',
  LiveRoom(id: 'local', name: 'Local'),
  guideId: 'guide',
  url: 'https://example.test/import',
  headers: {'Referer': 'local-header'},
);
const _media = LiveMedia(url: 'https://example.test/record-only');

class _Repository extends FakeRepository {
  Future<LiveMedia?> Function() resolveRecording = () async => _media;
  final qualities = <String>[];
  int playback = 0;

  @override
  Future<LiveMedia?> liveRecordingMedia(
    String source,
    String room, {
    String quality = '',
  }) {
    qualities.add(quality);
    return resolveRecording();
  }

  @override
  Future<LiveMedia> livePlayback(
    String source,
    String room, {
    String quality = '',
    bool recover = false,
  }) async {
    playback++;
    throw StateError('unexpected playback');
  }
}

class _Executor implements MediaExecutor {
  final entered = Completer<void>();
  final finish = Completer<void>();
  int cancellations = 0;
  int runs = 0;
  List<String> arguments = [];

  @override
  Future<void> run(
    List<String> arguments, {
    double duration = 0,
    void Function(double)? progress,
  }) async {
    this.arguments = arguments;
    runs++;
    progress?.call(.2);
    if (!entered.isCompleted) entered.complete();
    await finish.future;
    await File(arguments.last).writeAsBytes([1, 2, 3]);
  }

  @override
  Future<void> cancel() async {
    cancellations++;
    if (!finish.isCompleted) finish.complete();
  }

  @override
  Future<MediaProbe> probe(String file) async => MediaProbe({
    'streams': [
      {'codec_type': 'video', 'codec_name': 'h264'},
    ],
    'format': {'duration': '3'},
  });
}

void main() {
  late LocalStore store;
  late _Repository repository;
  late LiveDirectoryService service;
  late _Executor executor;
  late LiveSchedule schedule;
  late LiveProgramme programme;
  late DateTime now;
  late String? conflict;
  late List<_Executor> executors;
  void Function()? beforeSession;

  LiveDirectoryService bind({bool supported = true}) {
    final service = LiveDirectoryService(
      store: store,
      repository: repository,
      termsVersion: 2,
      conflictReason: () => conflict,
      recordingSupported: supported,
      executorFactory: () {
        beforeSession?.call();
        executors.add(executor);
        return executor;
      },
      paths: LiveRecordingPaths(
        directoryForUser: (id) async => Directory(
          path.join(store.files.root.parent.path, 'recordings', id),
        ),
      ),
    );
    addTearDown(service.close);
    return service;
  }

  Future<void> reserve([LiveChannel channel = _site]) async {
    final plan = LivePlan.programme(channel, programme, LivePlanKind.recording);
    expect(await schedule.reserve(plan, confirmed: true), isNull);
  }

  Future<void> due() async {
    now = programme.start;
    await schedule.refresh();
    await pumpEventQueue();
    await schedule.refresh();
  }

  Future<void> settle() async {
    await pumpEventQueue();
    await schedule.refresh();
    await pumpEventQueue();
    await schedule.refresh();
  }

  Future<LiveScheduleLease> manual([LiveChannel channel = _site]) async {
    final result = await service.startManual(channel, quality: 'main');
    expect(result, isA<LiveScheduleLease>());
    await executor.entered.future.timeout(const Duration(seconds: 3));
    return result as LiveScheduleLease;
  }

  setUp(() async {
    final previous = SourceSite.allValues;
    SourceSite.install(const [SourceSite('studio', 'Studio', '', live: true)]);
    addTearDown(() => SourceSite.install(previous));
    store = await openStore({}, (_, _) async => '1' * 64, temporaryFiles());
    await store.setAcceptedTerms(2);
    repository = _Repository();
    conflict = null;
    beforeSession = null;
    executor = _Executor();
    executors = [];
    now = DateTime.fromMillisecondsSinceEpoch(
      DateTime.now().millisecondsSinceEpoch,
      isUtc: true,
    );
    programme = LiveProgramme(
      'guide',
      'Show',
      now.add(const Duration(minutes: 10)),
      now.add(const Duration(minutes: 40)),
    );
    await store.updateLiveLibrary(
      (data) => {
        ...data,
        'favorites': [_site.toJson()],
        'imports': [_local.toJson()],
        'guide': [programme.toJson()],
        'liveRecordingPrefs': const LiveRecordingPreferences(
          maxRetryAttempts: 1,
          retryInitialDelay: Duration.zero,
        ).toJson(),
      },
    );
    service = bind();
    schedule = LiveSchedule(
      store: store,
      repository: repository,
      termsVersion: 2,
      now: () => now,
      recorder: service.recorder,
      allowsReminder: service.access.allows,
    );
    addTearDown(schedule.dispose);
    await schedule.setForeground(true);
  });

  test(
    'due timer uses authorized recording API and foreground stop releases only its task',
    () async {
      await reserve();
      expect(service.busy, isFalse);
      expect(repository.qualities, isEmpty);
      await due();
      await executor.entered.future.timeout(const Duration(seconds: 3));
      expect(service.active!.origin, LiveRecordingOrigin.scheduled);
      expect(service.active!.stopAt, programme.stop);
      expect(service.progressFraction, closeTo(.2, .001));
      expect(executor.arguments, contains(_media.url));
      expect(repository.playback, 0);
      expect(await service.startManual(_local), LiveScheduleRefusal.busy);
      await schedule.setForeground(false);
      await service.stop();
      expect(executor.cancellations, 1);
      expect(service.busy, isFalse);
      expect(service.entries.single.hasPlayableSegment, isTrue);
      executor = _Executor();
      final manualJob = await manual(_local);
      await schedule.setForeground(true);
      await settle();
      expect(executor.cancellations, 0);
      expect(service.active!.origin, LiveRecordingOrigin.manual);
      await manualJob.stop();
      await manualJob.finished;
      expect(service.entries, hasLength(2));
      expect(repository.qualities, ['']);
    },
  );

  test(
    'manual start owns recorder during resolution and a due plan reports conflict',
    () async {
      await reserve();
      final media = Completer<LiveMedia?>();
      repository.resolveRecording = () => media.future;
      final request = service.startManual(_site, quality: 'main');
      expect(service.busy, isTrue);
      await due();
      await settle();
      expect(schedule.plans.single.state, LivePlanState.conflict);
      expect(repository.qualities, ['main']);
      expect(await service.startManual(_local), LiveScheduleRefusal.busy);
      expect(service.multiviewConflict, isNotNull);
      media.complete(_media);
      final first = await request as LiveScheduleLease;
      await executor.entered.future;
      await first.stop();
      await first.finished;
      executor = _Executor();
      final second = await manual(_local);
      await first.stop();
      expect(executor.cancellations, 0);
      await second.stop();
      await second.finished;
    },
  );

  test('late plan expires without resolving media', () async {
    await reserve();
    now = programme.start.add(const Duration(minutes: 5));
    await settle();
    expect(schedule.plans.single.state, LivePlanState.expired);
    expect(repository.qualities, isEmpty);
    expect(executors, isEmpty);
  });

  for (final close in [false, true]) {
    test(
      'player ${close ? "exit" : "stop"} frees an unresolved request for a due plan',
      () async {
        await reserve(_local);
        final pending = Completer<LiveMedia?>();
        repository.resolveRecording = () => pending.future;
        final events = <ManualRecordingEvent>[];
        final player = LiveManualRecording(
          allowed: () => service.allowsRecording(_site),
          changed: () {},
          report: events.add,
        );
        late LiveManualRecordingRequest old;
        final opening = player.start((request) {
          old = request;
          return service.startManual(_site, request: request);
        });
        expect(service.busy, isTrue);
        if (close) {
          player.close();
        } else {
          await player.stop();
        }
        expect(service.busy, isFalse);
        await opening.timeout(const Duration(seconds: 2));
        expect(executors, isEmpty);
        expect(events, isEmpty);
        expect(service.entries, isEmpty);
        await due();
        await executor.entered.future.timeout(const Duration(seconds: 3));
        pending.complete(_media);
        await old.cancel();
        await pumpEventQueue();
        expect(service.active!.origin, LiveRecordingOrigin.scheduled);
        expect(executors, hasLength(1));
        expect(executor.arguments, contains(_local.url));
        expect(executor.cancellations, 0);
        await schedule.setForeground(false);
        await service.stop();
      },
    );
  }

  test(
    'a cancelled or reused request has no control over later work',
    () async {
      final withdrawn = LiveManualRecordingRequest();
      await withdrawn.cancel();
      expect(
        await service.startManual(_site, request: withdrawn),
        LiveScheduleRefusal.denied,
      );
      expect(repository.qualities, isEmpty);
      final request = LiveManualRecordingRequest();
      final first =
          await service.startManual(_local, request: request)
              as LiveScheduleLease;
      await executor.entered.future;
      await first.stop();
      await first.finished;
      expect(
        await service.startManual(_local, request: request),
        LiveScheduleRefusal.denied,
      );
      executor = _Executor();
      final next = await manual(_local);
      await request.cancel();
      expect(executor.cancellations, 0);
      await next.stop();
      await next.finished;
    },
  );

  test(
    'cancellation after resolution but before the lease prevents execution',
    () async {
      final request = LiveManualRecordingRequest();
      late Future<void> stopped;
      beforeSession = () {
        expect(service.entries.single.state, LiveRecordingState.queued);
        stopped = request.cancel();
      };
      final result = await service
          .startManual(_site, request: request)
          .timeout(const Duration(seconds: 3));
      await stopped;
      expect(result, isA<LiveScheduleRefusal>());
      expect(executor.runs, 0);
      expect(service.busy, isFalse);
    },
  );

  test(
    'a replay blocks recording until the owning player releases its guard',
    () async {
      await reserve();
      bool replay() => true;
      service.addReplayGuard(replay);
      expect(await service.startManual(_site), LiveScheduleRefusal.busy);
      await due();
      await settle();
      expect(schedule.plans.single.state, LivePlanState.conflict);
      expect(executors, isEmpty);
      expect(repository.qualities, isEmpty);
      service.removeReplayGuard(replay);
      final job = await manual();
      await job.stop();
      await job.finished;
    },
  );

  test(
    'missing recording response and invalid media never use the playback URL',
    () async {
      repository.resolveRecording = () async => null;
      expect(await service.startManual(_site), LiveScheduleRefusal.unavailable);
      repository.resolveRecording = () async =>
          const LiveMedia(url: 'file:///invalid');
      await reserve();
      await due();
      await settle();
      expect(schedule.plans.single.state, LivePlanState.failed);
      expect(repository.playback, 0);
      expect(executors, isEmpty);
      expect(service.busy, isFalse);
    },
  );

  test(
    'cancel while resolving cannot reserve a late process or stop a later lease',
    () async {
      final media = Completer<LiveMedia?>();
      repository.resolveRecording = () => media.future;
      await reserve();
      await due();
      expect(service.busy, isTrue);
      await schedule.setForeground(false);
      await service.stop();
      final second = await manual(_local);
      media.complete(_media);
      await pumpEventQueue();
      expect(executors, hasLength(1));
      expect(executor.cancellations, 0);
      expect(executor.arguments, contains(_local.url));
      await second.stop();
      await second.finished;
    },
  );

  test(
    'retry requests new authorized media and saves segmented local history',
    () async {
      final lease = await manual();
      executor.finish.complete();
      await lease.finished;
      expect(repository.qualities, ['main', 'main']);
      expect(repository.playback, 0);
      expect(executor.runs, 2);
      expect(service.entries.single.segments, hasLength(2));
      expect(service.entries.single.duration, const Duration(seconds: 6));
      final serialized = jsonEncode(
        await store.readLiveRecordingIndex(
          store.profile.id,
          store.profileEpoch,
        ),
      );
      expect(serialized, isNot(contains(_media.url)));
      expect(await store.exportBackup(), isNot(contains('recording-')));
      expect(
        (await store.exportSyncSnapshot()).encode(),
        isNot(contains('recording-')),
      );
    },
  );

  test(
    'import headers are private, changing channel stops future acquisition',
    () async {
      await reserve(_local);
      await due();
      await executor.entered.future.timeout(const Duration(seconds: 3));
      expect(executor.arguments.join(' '), contains('local-header'));
      expect(repository.qualities, isEmpty);
      await store.updateLiveLibrary((data) => {...data, 'imports': []});
      await service.stop();
      expect(executor.cancellations, 1);
      expect(await service.startManual(_local), LiveScheduleRefusal.denied);
      expect(await store.exportBackup(), isNot(contains('local-header')));
    },
  );

  test(
    'revocation hides active and stored content and cancels the command',
    () async {
      final lease = await manual();
      expect(service.progress, isNotNull);
      var observed = false;
      var exposed = false;
      void inspect() {
        if (!service.busy || store.allowsSource(_site.source)) return;
        observed = true;
        exposed |=
            service.active != null ||
            service.progress != null ||
            service.progressFraction != null ||
            service.entries.isNotEmpty;
      }

      service.addListener(inspect);
      await store.setSourceEnabled('studio', false);
      await lease.finished;
      service.removeListener(inspect);
      expect(observed, isTrue);
      expect(exposed, isFalse);
      expect(executor.cancellations, 1);
      expect(service.entries, isEmpty);
      expect(service.active, isNull);
      expect(service.busy, isFalse);
      expect(await service.startManual(_site), LiveScheduleRefusal.denied);
    },
  );

  test(
    'multiview blocks both kinds of recording and releases on errors',
    () async {
      conflict = 'pip';
      expect(await service.withMultiview(() async => fail('blocked')), isFalse);
      conflict = null;
      await reserve();
      await expectLater(
        service.withMultiview(() async {
          expect(await service.startManual(_local), LiveScheduleRefusal.busy);
          await due();
          await settle();
          expect(schedule.plans.single.state, LivePlanState.conflict);
          expect(executors, isEmpty);
          throw StateError('exit');
        }),
        throwsStateError,
      );
      expect(service.multiview, isFalse);
      final lease = await manual();
      expect(await service.withMultiview(() async => fail('busy')), isFalse);
      await lease.stop();
      await lease.finished;
    },
  );

  test(
    'switching user during media resolution invalidates the request and file scope',
    () async {
      await store.saveProfile(
        id: 'default',
        name: 'Owner',
        sources: const [],
        download: true,
        pin: 'test-only',
      );
      await store.saveProfile(
        name: 'Guest',
        sources: const ['studio'],
        download: false,
      );
      final media = Completer<LiveMedia?>();
      repository.resolveRecording = () => media.future;
      final request = service.startManual(_site);
      final guest = store.profiles.firstWhere((profile) => !profile.admin);
      await store.switchProfile(guest.id);
      media.complete(_media);
      expect(await request, LiveScheduleRefusal.denied);
      expect(executors, isEmpty);
      expect(service.entries, isEmpty);
      expect(await bind().startManual(_site), LiveScheduleRefusal.denied);
      await expectLater(
        store.readLiveRecordingIndex('default', 0),
        throwsStateError,
      );
      await expectLater(
        store.writeLiveRecordingIndex('default', store.profileEpoch, {}),
        throwsStateError,
      );
    },
  );

  test(
    'same owner can reopen after a new epoch, export once, and confirm delete',
    () async {
      final first = await manual();
      await first.stop();
      await first.finished;
      final stale = service.entries.single;
      await store.switchProfile('default');
      expect(service.entries, isEmpty);
      await expectLater(
        service.delete(stale, confirmed: true),
        throwsA(isA<LiveRecordingAccessLost>()),
      );
      final next = bind();
      expect((await next.load()).supported, isFalse);
      final entry = next.entries.single;
      expect(entry.profileEpoch, store.profileEpoch);
      expect(entry.id, stale.id);
      String? opened;
      await next.openSegment(
        entry,
        entry.segments.first,
        (file) async => opened = file,
      );
      expect(opened, entry.segments.first.path);
      var exports = 0;
      Future<String> export(File file, String name) async {
        exports++;
        return name;
      }

      expect(await next.export(entry, export), isTrue);
      expect(await next.export(next.entries.single, export), isTrue);
      expect(exports, 1);
      await expectLater(
        next.delete(next.entries.single, confirmed: false),
        throwsA(isA<LiveRecordingConflict>()),
      );
      expect(await File(opened!).exists(), isTrue);
      expect(await next.delete(next.entries.single, confirmed: true), isTrue);
      expect(await File(opened!).exists(), isFalse);
      expect(next.entries, isEmpty);
    },
  );

  test('bad index paths cannot be opened, exported, or deleted', () async {
    final lease = await manual();
    await lease.stop();
    await lease.finished;
    final entry = service.entries.single;
    final external = File(
      path.join(store.files.root.parent.path, 'outside.mkv'),
    );
    await external.writeAsString('other');
    await store.writeLiveRecordingIndex(store.profile.id, store.profileEpoch, {
      'version': 1,
      'entries': [
        entry
            .copyWith(
              segments: [entry.segments.single.copyWith(path: external.path)],
            )
            .toJson(),
      ],
    });
    final restored = bind();
    await restored.load();
    final invalid = restored.entries.single;
    for (final operation in [
      () => restored.openSegment(
        invalid,
        invalid.segments.single,
        (_) async => fail('external'),
      ),
      () => restored.export(invalid, (_, _) async => fail('external')),
      () => restored.delete(invalid, confirmed: true),
    ]) {
      await expectLater(operation(), throwsA(isA<LiveRecordingAccessLost>()));
    }
    expect(await external.readAsString(), 'other');
  });

  test(
    'unsupported platform and expired manual deadline never acquire media',
    () async {
      expect(
        await bind(supported: false).startManual(_site),
        LiveScheduleRefusal.denied,
      );
      expect(
        await service.startManual(_site, stopAt: DateTime(2000)),
        LiveScheduleRefusal.denied,
      );
      expect(repository.qualities, isEmpty);
    },
  );
}
