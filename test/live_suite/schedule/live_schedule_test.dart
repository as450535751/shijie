import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/live/live_library.dart';
import 'package:duanju_app/ui/live/schedule/live_schedule.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

import '../../support/fakes.dart';

const anchor = LiveChannel(
  'studio',
  'Studio',
  LiveRoom(id: 'host', name: 'Presenter', liveStatus: false),
  guideId: 'one',
);
const imported = LiveChannel(
  importedLiveSource,
  'IPTV',
  LiveRoom(id: 'station', name: 'Local'),
  guideId: 'one',
  url: 'https://example.test/temporary',
  headers: {'Referer': 'sample-header'},
);
final start = DateTime.utc(2026, 12, 29, 12);
final show = LiveProgramme(
  'one',
  'Noon',
  start,
  start.add(const Duration(minutes: 30)),
  source: 'guide',
);
final second = LiveProgramme(
  'one',
  'Next',
  show.stop,
  show.stop.add(const Duration(hours: 1)),
);

class _Repository extends FakeRepository {
  int polls = 0;
  int resolutions = 0;
  Future<bool?> Function() query = () async => false;
  Future<LiveMedia?> Function() resolveRecording = () async => null;

  @override
  Future<bool?> liveStatus(String source, String room) {
    polls++;
    return query();
  }

  @override
  Future<LiveMedia?> liveRecordingMedia(
    String source,
    String room, {
    String quality = '',
  }) {
    resolutions++;
    return resolveRecording();
  }
}

void main() {
  late DateTime time;
  late LocalStore store;
  late _Repository repository;
  late LiveSchedule schedule;
  late bool allowReminder;
  late bool allowRecord;
  late int stops;
  late List<LiveScheduleRequest> requests;
  late Future<LiveScheduleStart> Function(LiveScheduleRequest) launch;
  late Completer<void> finished;

  LiveScheduleLease lease() => LiveScheduleLease(
    stop: () async {
      stops++;
    },
    finished: finished.future,
  );

  Future<void> library({
    List<LiveChannel> favorites = const [anchor],
    List<LiveChannel> imports = const [imported],
    List<LiveProgramme>? guide,
  }) => store.updateLiveLibrary(
    (data) => {
      ...data,
      'imports': imports.map((item) => item.toJson()).toList(),
      'favorites': favorites.map((item) => item.toJson()).toList(),
      'guide': (guide ?? [show, second]).map((item) => item.toJson()).toList(),
    },
  );

  Future<void> open({
    bool recording = true,
    bool Function(LiveChannel)? supports,
  }) async {
    schedule = LiveSchedule(
      store: store,
      repository: repository,
      termsVersion: 2,
      now: () => time,
      allowsReminder: (_) => allowReminder,
      supportsStatus: supports,
      recorder: recording
          ? LiveScheduleRecorder(
              allows: (_) => allowRecord,
              start: (request) {
                requests.add(request);
                return launch(request);
              },
            )
          : null,
    );
    await schedule.setForeground(true);
  }

  Future<void> settle() async {
    await schedule.refresh();
    await pumpEventQueue();
    await schedule.refresh();
  }

  LivePlan reminder([LiveProgramme? programme]) =>
      LivePlan.programme(imported, programme ?? show, LivePlanKind.reminder);
  LivePlan recording([
    LiveProgramme? programme,
    LiveChannel channel = imported,
  ]) => LivePlan.programme(channel, programme ?? show, LivePlanKind.recording);
  Future<void> reserve(LivePlan plan) async {
    expect(await schedule.reserve(plan, confirmed: true), isNull);
  }

  File file() => File(
    path.join(
      store.files.root.path,
      'users',
      store.profile.id,
      'live_schedule.json',
    ),
  );

  setUp(() async {
    final previousSites = SourceSite.allValues;
    SourceSite.install(const [SourceSite('studio', 'Studio', '', live: true)]);
    addTearDown(() => SourceSite.install(previousSites));
    store = await openStore({}, (_, _) async => '1' * 64, temporaryFiles());
    await store.setAcceptedTerms(2);
    await library();
    repository = _Repository();
    time = start.subtract(const Duration(minutes: 10));
    allowReminder = true;
    allowRecord = true;
    stops = 0;
    requests = [];
    finished = Completer<void>();
    launch = (_) async => lease();
    await open();
    addTearDown(() => schedule.dispose());
  });

  test(
    'initialization, rejection and unconfirmed actions create no plans or requests',
    () async {
      expect(
        await schedule.reserve(LivePlan.watch(anchor), confirmed: false),
        LivePlanIssue.cancelled,
      );
      expect(
        schedule.check(LivePlan.watch(imported)),
        LivePlanIssue.statusUnavailable,
      );
      allowReminder = false;
      expect(
        await schedule.reserve(reminder(), confirmed: true),
        LivePlanIssue.denied,
      );
      expect(
        await schedule.reserve(LivePlan.watch(anchor), confirmed: true),
        LivePlanIssue.denied,
      );
      allowRecord = false;
      expect(schedule.check(recording()), LivePlanIssue.recordingUnavailable);
      expect(schedule.plans, isEmpty);
      expect(repository.polls, 0);
      expect(await file().exists(), isFalse);
    },
  );

  test(
    'XMLTV offsets, exact five-minute boundary, restart and time reversal deduplicate',
    () async {
      final parsed = parseLiveGuide(
        '<tv><programme channel="one" start="20261229200000 +0800" stop="20261229073000 -0500"><title>Noon</title></programme></tv>',
        now: time,
        source: 'guide',
      ).single;
      expect(parsed.start.toUtc(), start);
      expect(parsed.stop.toUtc(), show.stop);
      await reserve(reminder(parsed));
      expect(
        await schedule.reserve(reminder(), confirmed: true),
        LivePlanIssue.duplicate,
      );
      time = start.subtract(const Duration(minutes: 5, milliseconds: 1));
      await schedule.refresh();
      expect(schedule.notice, isNull);
      time = time.add(const Duration(milliseconds: 1));
      await Future.wait([schedule.refresh(), schedule.refresh()]);
      final notice = schedule.notice!;
      expect(schedule.programmeOf(notice)!.title, show.title);
      schedule.dismiss(notice);
      expect(schedule.notice, isNull);
      schedule.dispose();
      await open();
      time = start.subtract(const Duration(minutes: 8));
      await schedule.refresh();
      time = start.subtract(const Duration(seconds: 1));
      await schedule.refresh();
      expect(schedule.notice, isNull);
      expect(schedule.plans.single.state, LivePlanState.issued);
    },
  );

  test(
    'independent channel, kind and time; simultaneous reminders queue and can be dismissed',
    () async {
      await reserve(reminder());
      await reserve(LivePlan.programme(anchor, show, LivePlanKind.reminder));
      await reserve(recording());
      await reserve(reminder(second));
      expect(schedule.plans, hasLength(4));
      time = start.subtract(const Duration(minutes: 1));
      await schedule.refresh();
      final first = schedule.notice!;
      schedule.dismiss(first);
      expect(schedule.notice!.channelId, isNot(first.channelId));
      schedule.dismiss(schedule.notice!);
      expect(schedule.notice, isNull);
      expect(requests, isEmpty);
    },
  );

  test(
    'resume before the start catches a reminder, at the start it expires',
    () async {
      await reserve(reminder());
      await reserve(reminder(second));
      await schedule.setForeground(false);
      time = start.subtract(const Duration(seconds: 1));
      await schedule.refresh();
      expect(schedule.notice, isNull);
      await schedule.setForeground(true);
      expect(schedule.notice, isNotNull);
      await schedule.setForeground(false);
      time = second.start;
      await schedule.setForeground(true);
      expect(schedule.notice, isNull);
      expect(schedule.plans.last.state, LivePlanState.expired);
      expect(schedule.check(reminder(second)), LivePlanIssue.tooLate);
      time = second.stop.add(const Duration(days: 1));
      await schedule.refresh();
      expect(schedule.plans, isEmpty);
    },
  );

  test(
    'guide revisions suspend execution and require explicit replacement',
    () async {
      final previous = recording();
      await reserve(previous);
      final revised = LiveProgramme(
        show.channel,
        show.title,
        start.add(const Duration(minutes: 5)),
        show.stop,
        source: show.source,
      );
      await library(guide: [revised]);
      await schedule.refresh();
      final stale = schedule.plans.single;
      expect(stale.state, LivePlanState.review);
      expect(schedule.check(previous), LivePlanIssue.changed);
      expect(schedule.upcoming(stale).single.title, revised.title);
      expect(
        await schedule.reserve(
          recording(revised),
          replace: stale,
          confirmed: false,
        ),
        LivePlanIssue.cancelled,
      );
      time = start;
      await schedule.refresh();
      expect(requests, isEmpty);
      expect(
        await schedule.reserve(
          recording(revised),
          replace: stale,
          confirmed: true,
        ),
        isNull,
      );
      expect(schedule.plans.single.start, revised.start);
      expect(await schedule.cancel(stale), LivePlanIssue.changed);
      time = revised.start;
      await settle();
      expect(requests.single.programme.start.toUtc(), revised.start);
    },
  );

  test(
    'title, end, guide source and edited import changes cannot silently retarget',
    () async {
      for (final revised in [
        LiveProgramme('one', 'Another', start, show.stop, source: show.source),
        LiveProgramme(
          'one',
          show.title,
          start,
          second.stop,
          source: show.source,
        ),
        LiveProgramme('one', show.title, start, show.stop, source: 'other'),
      ]) {
        await reserve(recording());
        await library(guide: [revised]);
        await schedule.refresh();
        expect(schedule.plans.single.state, LivePlanState.review);
        expect(await schedule.cancel(schedule.plans.single), isNull);
        await library();
      }
      await reserve(recording());
      await library(
        imports: [imported.edited(url: 'https://example.test/other')],
      );
      time = start;
      await schedule.refresh();
      expect(requests, isEmpty);
      expect(schedule.plans.single.state, LivePlanState.review);
    },
  );

  test(
    'device file contains references only; full backup does not export or revive it',
    () async {
      await reserve(recording());
      await reserve(LivePlan.watch(anchor));
      await settle();
      final raw = await file().readAsString();
      for (final privateValue in [
        imported.url,
        'Referer',
        'sample-header',
        anchor.key,
        anchor.room.name,
        show.title,
      ]) {
        expect(raw, isNot(contains(privateValue)));
      }
      final backup = await store.exportBackup();
      expect(backup, isNot(contains(schedule.plans.first.channelId)));
      await store.importBackup(backup, merge: true);
      expect(schedule.current, isFalse);
      expect(await file().exists(), isFalse);
      schedule.dispose();
      time = start;
      await open();
      expect(schedule.plans, isEmpty);
      expect(requests, isEmpty);
    },
  );

  test(
    'saved plans cannot be replayed when malformed or assigned to another profile',
    () async {
      await reserve(recording());
      schedule.dispose();
      final data = jsonDecode(await file().readAsString()) as Map;
      await file().writeAsString(jsonEncode({...data, 'owner': 'other'}));
      time = start;
      await open();
      expect(schedule.storageFailed, isTrue);
      expect(schedule.plans, isEmpty);
      await file().writeAsString('{');
      await schedule.refresh(retryStorage: true);
      expect(schedule.storageFailed, isTrue);
      expect(requests, isEmpty);
      expect(await file().readAsString(), '{');
    },
  );

  test(
    'a removed local journal cannot be recreated by a stale due task',
    () async {
      await reserve(recording());
      await file().delete();
      time = start;
      await schedule.refresh();
      expect(requests, isEmpty);
      expect(schedule.storageFailed, isTrue);
      await schedule.refresh(retryStorage: true);
      expect(schedule.plans, isEmpty);
    },
  );

  test(
    'only explicitly subscribed favorites with status capability are queried',
    () async {
      await library(favorites: []);
      expect(
        schedule.check(LivePlan.watch(anchor)),
        LivePlanIssue.channelMissing,
      );
      await library();
      schedule.dispose();
      await open(supports: (_) => false);
      expect(
        schedule.check(LivePlan.watch(anchor)),
        LivePlanIssue.statusUnavailable,
      );
      expect(repository.polls, 0);
      schedule.dispose();
      await open();
      await reserve(LivePlan.watch(anchor));
      await settle();
      expect(repository.polls, 1);
      expect(schedule.watchFor(anchor)!.online, isFalse);
      await library(favorites: []);
      await settle();
      expect(schedule.watchFor(anchor), isNull);
      time = time.add(const Duration(hours: 1));
      await library();
      await settle();
      expect(repository.polls, 1);
    },
  );

  test(
    'unknown and errors back off, preserve the offline edge and do not re-notify online',
    () async {
      await reserve(LivePlan.watch(anchor));
      await settle();
      repository.query = () async => null;
      time = time.add(const Duration(minutes: 2));
      await settle();
      expect(schedule.watchFor(anchor)!.online, isNull);
      expect(schedule.watchFor(anchor)!.lastOnline, isFalse);
      time = time.add(const Duration(minutes: 3));
      await settle();
      expect(repository.polls, 2);
      repository.query = () async => throw StateError('unavailable');
      time = time.add(const Duration(minutes: 1));
      await settle();
      expect(schedule.watchFor(anchor)!.failures, 2);
      expect(schedule.notice, isNull);
      repository.query = () async => true;
      time = time.add(const Duration(minutes: 8));
      await settle();
      expect(schedule.notice!.online, isTrue);
      schedule.dismiss(schedule.notice!);
      schedule.dispose();
      await open();
      await settle();
      expect(repository.polls, 4);
      time = time.add(const Duration(minutes: 2));
      await settle();
      expect(repository.polls, 5);
      expect(schedule.notice, isNull);
      expect(await schedule.cancel(schedule.plans.single), isNull);
      time = time.add(const Duration(hours: 1));
      await settle();
      expect(repository.polls, 5);
    },
  );

  test(
    'initial online state is a baseline and simultaneous subscriptions are throttled',
    () async {
      const other = LiveChannel(
        'studio',
        'Studio',
        LiveRoom(id: 'guest', name: 'Guest', liveStatus: true),
      );
      await library(favorites: [anchor, other]);
      repository.query = () async => true;
      await reserve(LivePlan.watch(anchor));
      await reserve(LivePlan.watch(other));
      await settle();
      expect(repository.polls, 1);
      time = time.add(const Duration(seconds: 10));
      await settle();
      expect(repository.polls, 2);
      expect(schedule.notice, isNull);
    },
  );

  test(
    'status I/O does not block recording, and late results after unsubscribe are discarded',
    () async {
      await reserve(LivePlan.watch(anchor));
      await settle();
      await reserve(recording());
      final response = Completer<bool?>();
      repository.query = () => response.future;
      time = time.add(const Duration(minutes: 2));
      await schedule.refresh();
      time = start;
      await schedule.refresh();
      expect(requests, hasLength(1));
      expect(repository.polls, 2);
      expect(await schedule.cancel(schedule.watchFor(anchor)!), isNull);
      response.complete(true);
      await settle();
      expect(schedule.notice, isNull);
      expect(schedule.watchFor(anchor), isNull);
    },
  );

  test(
    'profile epoch invalidates an in-flight status response and a pending reservation',
    () async {
      await reserve(LivePlan.watch(anchor));
      await settle();
      final response = Completer<bool?>();
      repository.query = () => response.future;
      time = time.add(const Duration(minutes: 2));
      await schedule.refresh();
      await store.switchProfile('default');
      response.complete(true);
      await settle();
      expect(schedule.current, isFalse);
      expect(schedule.notice, isNull);
      expect(schedule.plans, isEmpty);
      expect(
        await schedule.reserve(recording(), confirmed: true),
        LivePlanIssue.inactive,
      );
    },
  );

  test(
    'locked accounts hide plans and a second user cannot act on the first journal',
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
        sources: const [],
        download: false,
      );
      final other = store.profiles.firstWhere((user) => !user.admin);
      await reserve(recording());
      await reserve(reminder());
      final previous = file();
      store.lock();
      expect(store.locked, isTrue);
      expect(schedule.current, isFalse);
      expect(schedule.plans, isEmpty);
      expect(schedule.notice, isNull);
      await store.switchProfile(other.id);
      schedule.dispose();
      await library();
      await open();
      expect(schedule.plans, isEmpty);
      expect(store.canDownload, isFalse);
      expect(schedule.check(recording()), LivePlanIssue.denied);
      expect(schedule.check(LivePlan.watch(anchor)), LivePlanIssue.denied);
      await reserve(reminder());
      expect(await previous.exists(), isTrue);
      expect(previous.path, isNot(file().path));
      time = start;
      await settle();
      expect(requests, isEmpty);
      expect(schedule.plans.single.state, LivePlanState.expired);
    },
  );

  test(
    'permission loss clears visible notices and ignores an outstanding live edge',
    () async {
      await reserve(LivePlan.watch(anchor));
      await settle();
      final response = Completer<bool?>();
      repository.query = () => response.future;
      time = start.subtract(const Duration(minutes: 3));
      await reserve(reminder());
      expect(schedule.notice, isNotNull);
      allowReminder = false;
      await schedule.refresh();
      response.complete(true);
      await settle();
      expect(schedule.notice, isNull);
      expect(schedule.watchFor(anchor)!.state, LivePlanState.denied);
      allowReminder = true;
      time = time.add(const Duration(minutes: 1));
      await settle();
      expect(schedule.notice, isNull);
      expect(repository.polls, 2);
    },
  );

  test(
    'a full polling interval of favorites cannot starve a new subscription',
    () async {
      final favorites = [
        for (var i = 0; i < 15; i++)
          LiveChannel(
            'studio',
            'Studio',
            LiveRoom(id: '$i', name: 'Host', liveStatus: true),
          ),
      ];
      await library(favorites: favorites);
      for (final channel in favorites) {
        await reserve(LivePlan.watch(channel));
      }
      for (var i = 1; i < favorites.length; i++) {
        time = time.add(const Duration(seconds: 10));
        await settle();
      }
      expect(repository.polls, favorites.length);
      expect(schedule.plans.every((p) => p.checkedAt != null), isTrue);
    },
  );

  test(
    'rapid duplicate requests serialize and a repeated cancel is stale',
    () async {
      final results = await Future.wait([
        schedule.reserve(recording(), confirmed: true),
        schedule.reserve(recording(), confirmed: true),
      ]);
      expect(results, [null, LivePlanIssue.duplicate]);
      final plan = schedule.plans.single;
      expect(await schedule.cancel(plan), isNull);
      expect(await schedule.cancel(plan), LivePlanIssue.changed);
      schedule.dispose();
      time = start;
      await open();
      expect(requests, isEmpty);
    },
  );

  test(
    'terms, notification and source permissions are rechecked before dispatch',
    () async {
      await reserve(reminder());
      await reserve(recording(show, anchor));
      await reserve(LivePlan.watch(anchor));
      await settle();
      allowReminder = false;
      await store.setSourceEnabled('studio', false);
      time = start;
      await settle();
      expect(schedule.notice, isNull);
      expect(repository.polls, 1);
      expect(requests, isEmpty);
      expect(schedule.watchFor(anchor)!.state, LivePlanState.denied);
      await store.setAcceptedTerms(1);
      expect(schedule.current, isFalse);
      expect(schedule.plans, isEmpty);
    },
  );

  test(
    'overlaps are rejected, adjacent recordings and cancellation are allowed',
    () async {
      await reserve(recording());
      expect(schedule.check(recording(show, anchor)), LivePlanIssue.overlap);
      await reserve(recording(second));
      final before = schedule.plans;
      expect(await schedule.cancel(before.first), isNull);
      time = start;
      await schedule.refresh();
      expect(requests, isEmpty);
      time = second.start;
      await schedule.refresh();
      expect(requests.single.stopAt, second.stop);
    },
  );

  test(
    'manual recording conflict and denial are terminal and never call a global stop',
    () async {
      await reserve(recording());
      await reserve(recording(second));
      launch = (_) async => LiveScheduleRefusal.busy;
      time = start;
      await schedule.refresh();
      await settle();
      expect(schedule.plans.first.state, LivePlanState.conflict);
      launch = (_) async => LiveScheduleRefusal.denied;
      time = second.start;
      await schedule.refresh();
      await settle();
      expect(schedule.plans.last.state, LivePlanState.denied);
      expect(requests, hasLength(2));
      expect(stops, 0);
    },
  );

  test(
    'adjacent slots wait for the previous lease to release and ignore a late completion',
    () async {
      final ending = Completer<void>();
      final firstDone = Completer<void>();
      launch = (_) async => LiveScheduleLease(
        stop: () {
          stops++;
          return ending.future;
        },
        finished: firstDone.future,
      );
      await reserve(recording());
      await reserve(recording(second));
      time = start;
      await settle();
      launch = (_) async => lease();
      time = show.stop;
      await settle();
      expect(stops, 1);
      expect(requests, hasLength(1));
      expect(schedule.plans.last.pending, isTrue);
      ending.complete();
      await settle();
      expect(requests, hasLength(2));
      firstDone.complete();
      await settle();
      expect(requests.last.isCurrent(), isTrue);
      expect(stops, 1);
      time = second.stop;
      await settle();
      expect(stops, 2);
    },
  );

  test(
    'failure to stop an owned job remains visible after user cancellation',
    () async {
      launch = (_) async => LiveScheduleLease(
        stop: () async => throw StateError('not stopped'),
        finished: finished.future,
      );
      await reserve(recording());
      time = start;
      await settle();
      final active = schedule.plans.single;
      expect(schedule.isRunning(active), isTrue);
      expect(await schedule.cancel(active), isNull);
      await settle();
      expect(schedule.plans.single.state, LivePlanState.stopFailed);
      expect(requests.single.isCurrent(), isFalse);
      finished.complete();
      await settle();
      expect(schedule.plans.single.state, LivePlanState.stopFailed);
    },
  );

  test(
    'revoking access during a remote recording blocks retry, clears ownership and stops once',
    () async {
      await reserve(recording(show, anchor));
      time = start;
      await settle();
      final request = requests.single;
      expect(await request.resolveMedia(), isNull);
      expect(repository.resolutions, 1);
      await store.setSourceEnabled('studio', false);
      await settle();
      expect(stops, 1);
      expect(await request.resolveMedia(), isNull);
      expect(repository.resolutions, 1);
      expect(schedule.channelOf(schedule.plans.single), isNull);
    },
  );

  test(
    'an import header change or guide removal invalidates a running recording',
    () async {
      await reserve(recording());
      await reserve(recording(second));
      time = start;
      await settle();
      const refreshed = LiveChannel(
        importedLiveSource,
        'IPTV',
        LiveRoom(id: 'station', name: 'Local'),
        guideId: 'one',
        url: 'https://example.test/temporary',
        headers: {'Referer': 'other'},
      );
      await library(imports: [refreshed]);
      await settle();
      expect(stops, 1);
      expect(await requests.single.resolveMedia(), isNull);
      time = second.start;
      await settle();
      expect((await requests.last.resolveMedia())!.headers, refreshed.headers);
      await library(guide: []);
      await settle();
      expect(stops, 2);
    },
  );

  test(
    'recovery starts once with remaining time and stops only the owned lease at the end',
    () async {
      await reserve(recording());
      await schedule.setForeground(false);
      time = start.add(const Duration(minutes: 4, seconds: 59));
      await schedule.refresh();
      expect(requests, isEmpty);
      await schedule.setForeground(true);
      await settle();
      final request = requests.single;
      expect(request.isCurrent(), isTrue);
      expect(request.stopAt, show.stop);
      expect((await request.resolveMedia())!.url, imported.url);
      expect(repository.resolutions, 0);
      time = show.stop.subtract(const Duration(milliseconds: 1));
      await schedule.refresh();
      expect(stops, 0);
      time = show.stop;
      await schedule.refresh();
      await settle();
      expect(request.isCurrent(), isFalse);
      expect(await request.resolveMedia(), isNull);
      expect(schedule.plans.single.state, LivePlanState.stopped);
      expect(stops, 1);
      finished.complete();
      await settle();
      expect(stops, 1);
      schedule.dispose();
      time = start;
      await open();
      expect(requests, hasLength(1));
    },
  );

  test('resume at late limit or after a short show never starts', () async {
    final short = LiveProgramme(
      'one',
      'Short',
      start,
      start.add(const Duration(minutes: 1)),
    );
    await library(guide: [short, second]);
    await reserve(recording(short));
    await reserve(recording(second));
    time = short.stop;
    await schedule.refresh();
    time = second.start.add(LivePlan.lateStart);
    await schedule.refresh();
    expect(
      schedule.plans.every((p) => p.state == LivePlanState.expired),
      isTrue,
    );
    expect(requests, isEmpty);
  });

  test(
    'a user change blocks late authorized media and stops a late lease exactly once',
    () async {
      final response = Completer<LiveMedia?>();
      final accepted = Completer<LiveScheduleStart>();
      repository.resolveRecording = () => response.future;
      launch = (_) => accepted.future;
      await reserve(recording(show, anchor));
      time = start;
      await schedule.refresh();
      final request = requests.single;
      final media = request.resolveMedia();
      expect(repository.resolutions, 1);
      await store.switchProfile('default');
      await request.cancelled;
      expect(request.isCurrent(), isFalse);
      response.complete(
        const LiveMedia(url: 'https://example.test/restricted'),
      );
      expect(await media, isNull);
      accepted.complete(lease());
      await settle();
      expect(stops, 1);
      expect(await request.resolveMedia(), isNull);
      expect(repository.resolutions, 1);
    },
  );

  test(
    'leaving the foreground ends an active lease and resuming cannot duplicate it',
    () async {
      await reserve(recording());
      time = start;
      await schedule.refresh();
      await settle();
      await schedule.setForeground(false);
      expect(stops, 1);
      await schedule.setForeground(true);
      await settle();
      expect(requests, hasLength(1));
      expect(schedule.isRunning(schedule.plans.single), isFalse);
    },
  );

  test(
    'permission loss and later deadline cannot stop a different recording',
    () async {
      await reserve(recording());
      time = start;
      await schedule.refresh();
      await settle();
      allowRecord = false;
      await schedule.refresh();
      expect(stops, 1);
      time = show.stop;
      await settle();
      expect(stops, 1);
    },
  );

  test(
    'early completion, failed start and unsupported recorder never report a saved file',
    () async {
      await reserve(recording());
      await reserve(recording(second));
      time = start;
      await schedule.refresh();
      finished.complete();
      await settle();
      expect(schedule.plans.first.state, LivePlanState.stopped);
      launch = (_) async => throw StateError('not available');
      time = second.start;
      await schedule.refresh();
      await settle();
      expect(schedule.plans.last.state, LivePlanState.failed);
      expect(stops, 0);
      schedule.dispose();
      await open(recording: false);
      expect(schedule.check(recording()), LivePlanIssue.recordingUnavailable);
    },
  );
}
