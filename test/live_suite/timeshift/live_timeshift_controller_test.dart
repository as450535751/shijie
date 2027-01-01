import 'dart:async';
import 'dart:convert';

import 'package:duanju_app/live_sync_data.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/live/live_library.dart';
import 'package:duanju_app/ui/live/live_playback_watchdog.dart';
import 'package:duanju_app/ui/live/timeshift/live_timeshift_controller.dart';
import 'package:duanju_app/ui/live/timeshift/mpv_timeshift.dart';
import 'package:duanju_app/ui/live/timeshift/timeshift_memory.dart';
import 'package:duanju_app/ui/live/timeshift/timeshift_window.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fakes.dart';

const _channel = LiveChannel(
  'synthetic',
  'Example',
  LiveRoom(id: 'room', name: 'Room'),
);
const _media = LiveMedia(
  url: 'https://example.invalid/clear.flv',
  headers: {'User-Agent': 'test'},
  quality: 720,
);
const _back = 'demuxer-max-back-bytes';
const _defaultBack = '33554432';
const _prefs = 'liveTimeshiftPrefs';
Duration _s(int seconds) => Duration(seconds: seconds);

class _Repository extends FakeRepository {
  int requests = 0;
  Future<LiveMedia?> Function() grant = () async => _media;

  @override
  Future<LiveMedia?> liveRecordingMedia(
    String source,
    String room, {
    String quality = '',
  }) {
    expect((source, room, quality), ('synthetic', 'room', 'high'));
    requests++;
    return grant();
  }
}

class _Session {
  _Session(
    this.store, {
    LiveChannel channel = _channel,
    LiveMedia media = _media,
    Future<bool> Function()? authorizeCache,
  }) {
    engine = MpvTimeshift(
      read: (key) async {
        if (key == 'demuxer-cache-state') {
          if (readFailure) throw StateError('sample');
          return state ??
              jsonEncode({
                'seekable-ranges': [
                  {'start': start, 'end': end},
                ],
                'total-bytes': total,
                'fw-bytes': 1048576,
                'eof': false,
              });
        }
        return options[key] ?? '';
      },
      write: (key, value) async {
        writes.add((key, value));
        await beforeWrite?.call(key, value);
        if (!ignored.contains(key)) options[key] = value;
      },
      position: () => position,
      seek: (time) async {
        seeks.add(time);
        if (throwSeek) throw StateError('seek');
        if (!ignoreSeek) position = time;
      },
      setPaused: (paused) async {
        if (throwPause) throw StateError('pause');
        pauses.add(paused);
      },
    );
    controller = LiveTimeshiftController(
      store: store,
      profileEpoch: store.profileEpoch,
      channel: channel,
      media: media,
      quality: 'high',
      repository: repository,
      authorizeCache: authorizeCache,
      current: () => current,
      mode: () => mode,
      reopenLive: () async {
        opens++;
        if (canOpen) position = _s(end);
        return canOpen;
      },
      onUserPaused: pauseEvents.add,
      onReleaseRequired: () => releases++,
      availableBytes: () => available,
      clock: () => elapsed,
      delay: (duration) async {
        elapsed += duration;
        await onWait?.call();
      },
      engine: engine,
    );
    addTearDown(() async {
      await controller.close();
      controller.dispose();
    });
  }

  final LocalStore store;
  final repository = _Repository();
  late final LiveTimeshiftController controller;
  late final MpvTimeshift engine;
  final options = {
    'idle-active': 'yes',
    'demuxer-via-network': 'yes',
    'file-format': 'flv',
    'seekable': 'yes',
    'partially-seekable': 'no',
    'seeking': 'no',
    'cache-on-disk': 'yes',
    'cache-secs': '4.000000',
    'demuxer-max-bytes': '16777216',
    _back: _defaultBack,
  };
  final writes = <(String, String)>[];
  final seeks = <Duration>[];
  final pauses = <bool>[];
  final pauseEvents = <bool>[];
  final ignored = <String>{};
  Duration elapsed = Duration.zero;
  Duration position = _s(90);
  int start = 10;
  int end = 100;
  int total = 16 * 1024 * 1024;
  int available = 256 * 1024 * 1024;
  int releases = 0;
  int opens = 0;
  bool current = true;
  bool readFailure = false;
  bool throwPause = false;
  bool throwSeek = false;
  bool ignoreSeek = false;
  bool canOpen = true;
  String? state;
  TimeshiftMode mode = TimeshiftMode.normal;
  Future<void> Function()? onWait;
  Future<void> Function(String key, String value)? beforeWrite;

  Future<LiveTimeshiftController> open() async {
    await controller.prepareForOpen();
    await controller.refresh();
    return controller;
  }
}

void main() {
  setUp(() {
    final old = SourceSite.allValues;
    SourceSite.install(const [
      SourceSite('synthetic', 'Example', '', live: true),
    ]);
    addTearDown(() => SourceSite.install(old));
  });

  test(
    'reads actual ranges, confirms both rewinds and reopens to go live',
    () async {
      final session = _Session(await openStore());
      final controller = await session.open();
      expect(controller.channelKey, _channel.key);
      expect(controller.window!.behind, _s(10));
      expect(controller.canReturn, isTrue);
      expect(controller.buffer, TimeshiftBuffer.off);
      expect(session.repository.requests, 0);
      expect(session.writes, [('cache-on-disk', 'no')]);
      expect(await controller.rewind(TimeshiftStep.ten), isTrue);
      expect(await controller.rewind(TimeshiftStep.thirty), isTrue);
      expect(session.seeks, [_s(80), _s(50)]);
      expect(controller.window!.behind, _s(50));
      expect(controller.canReturn, isTrue);
      expect(await controller.goLive(), isTrue);
      expect(session.opens, 1);
      expect(session.seeks, hasLength(2));
      expect(controller.canReturn, isFalse);
      expect(controller.window, isNull);
    },
  );

  test('a rolling window is read again just before each seek', () async {
    final session = _Session(await openStore());
    final controller = await session.open();
    expect(controller.canRewind(TimeshiftStep.thirty), isTrue);
    session.start = 61;
    expect(await controller.rewind(TimeshiftStep.thirty), isFalse);
    expect(controller.canRewind(TimeshiftStep.thirty), isFalse);
    expect(controller.notice, TimeshiftNotice.expired);
    expect(session.seeks, isEmpty);
    session.options['seekable'] = 'no';
    session.options['partially-seekable'] = 'yes';
    expect(await controller.rewind(TimeshiftStep.ten), isTrue);
    session.options['partially-seekable'] = 'no';
    await controller.refresh();
    expect(controller.window, isNull);
  });

  test(
    'pause holds the watchdog; the same point is restored on resume',
    () async {
      final session = _Session(await openStore());
      final controller = await session.open();
      final watchdog = LivePlaybackWatchdog();
      LivePlaybackHealth sample(int time) => watchdog.sample(
        _s(time),
        session.position,
        active: !controller.suspendWatchdog,
      );
      expect(await controller.setPaused(true), isTrue);
      expect(controller.userPaused, isTrue);
      expect(sample(0), LivePlaybackHealth.monitoring);
      expect(sample(60), LivePlaybackHealth.monitoring);
      session.end += 20;
      await controller.refresh();
      expect(controller.window!.behind, _s(30));
      expect(await controller.rewind(TimeshiftStep.ten), isTrue);
      expect(controller.userPaused, isTrue);
      session.position = _s(90);
      expect(await controller.setPaused(false), isTrue);
      expect(session.seeks, [_s(80), _s(80)]);
      expect(session.pauses, [true, false]);
      expect(session.pauseEvents, [true, false]);
      expect(controller.suspendWatchdog, isFalse);
      expect(sample(61), LivePlaybackHealth.monitoring);
      expect(sample(81), LivePlaybackHealth.stalled);
      expect(controller.disconnected(), isFalse);
      expect(session.opens, 0);
    },
  );

  test(
    'expired pause and paused disconnect wait for an explicit resume',
    () async {
      final session = _Session(await openStore());
      final controller = await session.open();
      await controller.setPaused(true);
      session.start = 92;
      await controller.refresh();
      expect(controller.window, isNull);
      expect(session.opens, 0);
      expect(await controller.setPaused(false), isTrue);
      expect(session.opens, 1);
      await controller.refresh();
      await controller.setPaused(true);
      expect(controller.disconnected(), isTrue);
      await controller.refresh();
      expect(controller.window, isNull);
      expect(session.opens, 1);
      session.canOpen = false;
      expect(await controller.setPaused(false), isFalse);
      expect(controller.userPaused, isTrue);
      expect(controller.canReturn, isTrue);
      expect(controller.notice, TimeshiftNotice.playbackFailed);
      session.canOpen = true;
      expect(await controller.goLive(), isTrue);
      expect(controller.suspendWatchdog, isFalse);
      expect(session.opens, 3);
    },
  );

  test(
    'an ignored seek, exception or failed pause never claims success',
    () async {
      final session = _Session(await openStore());
      final controller = await session.open();
      session.ignoreSeek = true;
      expect(await controller.rewind(TimeshiftStep.ten), isFalse);
      expect(controller.notice, TimeshiftNotice.seekFailed);
      expect(controller.window, isNull);
      expect(controller.canReturn, isTrue);
      expect(session.elapsed, _s(1));
      session.throwSeek = true;
      expect(await controller.rewind(TimeshiftStep.thirty), isFalse);
      expect(controller.notice, TimeshiftNotice.seekFailed);
      session.throwPause = true;
      expect(await controller.setPaused(true), isFalse);
      expect(controller.userPaused, isFalse);
      expect(session.pauseEvents, isEmpty);
      expect(session.opens, 0);
    },
  );

  test(
    'restricted, unknown, local and unverified media keep basic pause only',
    () async {
      final store = await openStore();
      for (final session in [
        _Session(store)..mode = TimeshiftMode.restricted,
        _Session(store, media: const LiveMedia(url: 'file:///local')),
        _Session(
          store,
          media: const LiveMedia(url: 'https://example.invalid/drm/a.flv'),
        ),
        _Session(
          store,
          media: const LiveMedia(url: 'https://example.invalid/play.m3u8'),
        ),
        _Session(store)..options['file-format'] = 'hls',
        _Session(store)..options['demuxer-via-network'] = 'no',
        _Session(store)..options['seeking'] = 'yes',
        _Session(store)..state = '{"duration":9999,"eof":false}',
        _Session(store)..readFailure = true,
      ]) {
        final controller = await session.open();
        expect(controller.window, isNull);
        expect(await controller.rewind(TimeshiftStep.ten), isFalse);
        expect(await controller.chooseBuffer(TimeshiftBuffer.five), isFalse);
        expect(await controller.setPaused(true), isTrue);
        expect(await controller.setPaused(false), isTrue);
        expect(session.pauses, [true, false]);
        expect(session.seeks, isEmpty);
        expect(session.opens, 0);
        expect(session.repository.requests, 0);
        expect(session.options[_back], _defaultBack);
      }
    },
  );

  test(
    'restored choices never opt in; preferences merge without media or rights',
    () async {
      final store = await openStore();
      await store.updateLiveLibrary(
        (data) => {
          ...data,
          _prefs: {'lastMinutes': 30, 'enabled': true},
          'sibling': 1,
        },
      );
      final session = _Session(store);
      final controller = await session.open();
      expect(controller.lastChoice, TimeshiftBuffer.thirty);
      expect(controller.buffer, TimeshiftBuffer.off);
      expect(session.repository.requests, 0);
      session.repository.grant = () async {
        await store.updateLiveLibrary((data) => {...data, 'sibling': 2});
        return const LiveMedia(url: '', variants: [_media]);
      };
      for (final choice in TimeshiftBuffer.values.skip(1)) {
        expect(await controller.chooseBuffer(choice), isTrue);
        expect(controller.buffer, choice);
        expect(session.options[_back], '${choice.backBytes}');
        expect(session.options['cache-secs'], '${choice.duration.inSeconds}');
        expect(store.liveLibrary, {
          'sibling': 2,
          _prefs: {'lastMinutes': choice.minutes},
        });
      }
      expect(session.repository.requests, 3);
      expect(liveSyncSnapshot(store.liveLibrary).containsKey(_prefs), isFalse);
      await controller.close();
      expect(session.options[_back], _defaultBack);
      expect(session.options['cache-secs'], '4.000000');
      final restored = _Session(store);
      expect((await restored.open()).buffer, TimeshiftBuffer.off);
      expect(restored.repository.requests, 0);
    },
  );

  test(
    'a recording grant must match the exact line, quality, headers and audio type',
    () async {
      final store = await openStore();
      for (final other in [
        null,
        const LiveMedia(url: 'https://example.invalid/else.flv'),
        LiveMedia(url: _media.url, quality: 720),
        LiveMedia(url: _media.url, headers: _media.headers, quality: 480),
        LiveMedia(
          url: _media.url,
          headers: _media.headers,
          quality: 720,
          audioOnly: true,
        ),
      ]) {
        final session = _Session(store)..repository.grant = () async => other;
        final controller = await session.open();
        expect(await controller.chooseBuffer(TimeshiftBuffer.five), isFalse);
        expect(controller.notice, TimeshiftNotice.cacheDenied);
        expect(session.options[_back], _defaultBack);
        expect(store.liveLibrary, isEmpty);
      }
    },
  );

  test('imported playback alone never authorizes extra cache', () async {
    final store = await openStore();
    final channel = LiveChannel(
      importedLiveSource,
      'IPTV',
      _channel.room,
      url: _media.url,
    );
    final session = _Session(store, channel: channel);
    final controller = await session.open();
    expect(controller.window, isNotNull);
    expect(controller.canRequestBuffer, isFalse);
    expect(await controller.chooseBuffer(TimeshiftBuffer.thirty), isFalse);
    expect(session.writes, isEmpty);
    expect(session.repository.requests, 0);
    final viewer = await openStore(viewerPreferences);
    final restricted = _Session(
      viewer,
      channel: channel,
      authorizeCache: () async => true,
    );
    expect((await restricted.open()).canRequestBuffer, isFalse);
    expect(restricted.writes, isEmpty);
  });

  test(
    'no cache without committed memory mode, valid limits and observed byte counts',
    () async {
      final store = await openStore();
      for (final session in [
        _Session(store)..options['idle-active'] = 'no',
        _Session(store)..ignored.add('cache-on-disk'),
        _Session(store)..ignored.add('cache-secs'),
        _Session(store)..ignored.add(_back),
        _Session(store)..options['demuxer-max-bytes'] = '99999999',
        _Session(store)..options[_back] = 'unknown',
        _Session(store)..total = 0,
        _Session(store)..total = 90 * 1024 * 1024,
        _Session(store)..available = 100 * 1024 * 1024,
      ]) {
        final before = session.options[_back];
        final controller = await session.open();
        expect(await controller.chooseBuffer(TimeshiftBuffer.five), isFalse);
        expect(controller.buffer, TimeshiftBuffer.off);
        expect(session.options[_back], before);
        expect(session.opens, 0);
        expect(store.liveLibrary, isEmpty);
      }
      final late = _Session(store);
      await late.controller.refresh();
      expect(late.controller.canRequestBuffer, isFalse);
    },
  );

  test(
    'time cap and low memory shrink back buffer and leave live playback alone',
    () async {
      final session = _Session(await openStore());
      final controller = await session.open();
      expect(await controller.chooseBuffer(TimeshiftBuffer.five), isTrue);
      session.end = 401;
      session.position = _s(371);
      session.elapsed = _s(301);
      await controller.refresh();
      expect(controller.window!.range.start, _s(101));
      expect(
        int.parse(session.options[_back]!),
        lessThan(TimeshiftBuffer.five.backBytes),
      );
      session.available = 1;
      await controller.refresh();
      expect(controller.notice, TimeshiftNotice.lowMemory);
      expect(controller.canRequestBuffer, isFalse);
      expect(controller.buffer, TimeshiftBuffer.off);
      expect(session.options[_back], '0');
      expect(session.options['cache-secs'], '4.000000');
      expect(session.opens, 0);
      expect(session.pauses, isEmpty);
    },
  );

  test(
    'recording, low latency and access restrictions revoke an active cache',
    () async {
      final store = await openStore();
      for (final mode in TimeshiftMode.values.skip(1)) {
        final session = _Session(store);
        final controller = await session.open();
        await controller.chooseBuffer(TimeshiftBuffer.fifteen);
        session.mode = mode;
        expect(controller.canRewind(TimeshiftStep.ten), isFalse);
        await controller.refresh();
        expect(controller.buffer, TimeshiftBuffer.off);
        expect(session.options[_back], _defaultBack);
        expect(controller.window, isNull);
        expect(session.opens, 0);
      }
    },
  );

  test('missing metrics and reset refusal fail closed', () async {
    final session = _Session(await openStore());
    final controller = await session.open();
    await controller.chooseBuffer(TimeshiftBuffer.fifteen);
    session.readFailure = true;
    session.ignored.add(_back);
    await controller.refresh();
    expect(controller.buffer, TimeshiftBuffer.off);
    expect(controller.window, isNull);
    expect(controller.active, isFalse);
    expect(session.releases, 1);
  });

  test(
    'policy changes keep newer forward settings and restore the back limit',
    () async {
      final session = _Session(await openStore());
      final controller = await session.open();
      expect(await controller.chooseBuffer(TimeshiftBuffer.five), isTrue);
      session.options['cache-secs'] = '7';
      await controller.refresh();
      expect(controller.buffer, TimeshiftBuffer.off);
      expect(session.options['cache-secs'], '7');
      expect(session.options[_back], _defaultBack);
      expect(session.releases, 0);
      expect(controller.notice, TimeshiftNotice.cacheFailed);
    },
  );

  test('a partially applied resize rolls back both original limits', () async {
    final session = _Session(await openStore());
    final controller = await session.open();
    expect(await controller.chooseBuffer(TimeshiftBuffer.five), isTrue);
    session.beforeWrite = (key, value) async {
      if (key == 'cache-secs' && value == '900') throw StateError('refused');
    };
    expect(await controller.chooseBuffer(TimeshiftBuffer.fifteen), isFalse);
    expect(controller.buffer, TimeshiftBuffer.off);
    expect(session.options[_back], _defaultBack);
    expect(session.options['cache-secs'], '4.000000');
    expect(controller.lastChoice, TimeshiftBuffer.five);
    expect(session.releases, 0);
  });

  test('a slow live edge does not extend the selected pause timeout', () async {
    final session = _Session(await openStore());
    final controller = await session.open();
    expect(await controller.chooseBuffer(TimeshiftBuffer.five), isTrue);
    expect(await controller.setPaused(true), isTrue);
    for (var i = 0; i < 10; i++) {
      session.elapsed += _s(30);
      session.end++;
      await controller.refresh();
    }
    expect(controller.window, isNull);
    expect(await controller.rewind(TimeshiftStep.ten), isFalse);
    expect(session.seeks, isEmpty);
    expect(session.opens, 0);
    expect(await controller.setPaused(false), isTrue);
    expect(session.opens, 1);
    expect(session.options[_back], _defaultBack);
    expect(session.options['cache-secs'], '4.000000');
  });

  test('pause remains usable before a verified interval arrives', () async {
    final session = _Session(await openStore())..state = '{}';
    final controller = await session.open();
    expect(await controller.goLive(), isFalse);
    expect(await controller.setPaused(true), isTrue);
    expect(controller.canReturn, isFalse);
    session.state = null;
    await controller.refresh();
    expect(controller.canReturn, isTrue);
    expect(await controller.setPaused(false), isTrue);
    expect(session.pauses, [true, false]);
    expect(session.opens, 0);
  });

  test(
    'leaving the foreground discards an old grant even after returning',
    () async {
      final store = await openStore();
      final grant = Completer<LiveMedia?>();
      final requested = Completer<void>();
      final session = _Session(store)
        ..repository.grant = () {
          requested.complete();
          return grant.future;
        };
      final controller = await session.open();
      final pending = controller.chooseBuffer(TimeshiftBuffer.fifteen);
      await requested.future;
      controller.cancelAuthorization();
      expect(controller.busy, isFalse);
      session.repository.grant = () async => _media;
      expect(await controller.chooseBuffer(TimeshiftBuffer.five), isTrue);
      grant.complete(_media);
      expect(await pending, isFalse);
      expect(controller.buffer, TimeshiftBuffer.five);
      expect(controller.lastChoice, TimeshiftBuffer.five);
    },
  );

  test(
    'a changed user epoch rejects a pending grant and unregisters callbacks',
    () async {
      final store = await openStore();
      final grant = Completer<LiveMedia?>();
      final requested = Completer<void>();
      final session = _Session(store)
        ..repository.grant = () {
          requested.complete();
          return grant.future;
        };
      final controller = await session.open();
      final pending = controller.chooseBuffer(TimeshiftBuffer.fifteen);
      expect(controller.suspendWatchdog, isFalse);
      await requested.future;
      expect(session.repository.requests, 1);
      await store.switchProfile(store.profile.id);
      grant.complete(_media);
      expect(await pending, isFalse);
      expect(controller.active, isFalse);
      expect(session.releases, 1);
      expect(controller.window, isNull);
      expect(store.liveLibrary, isEmpty);
      expect(session.options[_back], _defaultBack);
      expect(await controller.goLive(), isFalse);
      expect(session.opens, 0);
    },
  );

  test(
    'locking or removing a source revokes access even if callbacks arrive later',
    () async {
      final store = await openStore({}, (pin, salt) async => '0' * 64);
      await store.saveProfile(
        id: store.profile.id,
        name: 'Example',
        sources: const [],
        download: true,
        pin: 'sample',
      );
      final session = _Session(store);
      final controller = await session.open();
      expect(await controller.chooseBuffer(TimeshiftBuffer.five), isTrue);
      SourceSite.install(const []);
      await controller.refresh();
      expect(controller.active, isFalse);
      expect(session.releases, 1);
      expect(session.options[_back], _defaultBack);
      final local = _Session(
        store,
        channel: LiveChannel(importedLiveSource, 'Local', _channel.room),
      );
      final localController = await local.open();
      store.lock();
      expect(localController.active, isFalse);
      expect(local.releases, 1);
      expect(await localController.setPaused(false), isFalse);
      expect(local.pauses, isEmpty);
    },
  );

  test(
    'channel or quality changes invalidate a seek and concurrent taps',
    () async {
      final session = _Session(await openStore());
      final controller = await session.open();
      final wait = Completer<void>();
      final started = Completer<void>();
      session.onWait = () {
        started.complete();
        return wait.future;
      };
      final pending = controller.rewind(TimeshiftStep.ten);
      await started.future;
      expect(controller.suspendWatchdog, isTrue);
      expect(await controller.goLive(), isFalse);
      expect(await controller.rewind(TimeshiftStep.ten), isFalse);
      session.current = false;
      wait.complete();
      expect(await pending, isFalse);
      expect(session.seeks, hasLength(1));
      expect(controller.window, isNull);
      expect(session.pauseEvents, isEmpty);
      expect(session.opens, 0);
    },
  );

  test('close serializes a pending memory write and drains once', () async {
    final session = _Session(await openStore());
    final controller = await session.open();
    final started = Completer<void>();
    final write = Completer<void>();
    session.beforeWrite = (key, value) async {
      if (key == _back && value != _defaultBack) {
        started.complete();
        await write.future;
      }
    };
    final pending = controller.chooseBuffer(TimeshiftBuffer.thirty);
    await started.future;
    final draining = controller.close();
    expect(controller.active, isFalse);
    expect(controller.close(), same(draining));
    write.complete();
    expect(await pending, isFalse);
    await draining;
    expect(session.options[_back], _defaultBack);
    expect(session.writes.last, (_back, _defaultBack));
    expect(session.store.liveLibrary, isEmpty);
  });

  test('start publishes a sample and closing prevents reactivation', () async {
    final session = _Session(await openStore());
    final controller = session.controller;
    await controller.prepareForOpen();
    final first = Completer<void>();
    var changes = 0;
    controller.addListener(() {
      changes++;
      if (!first.isCompleted) first.complete();
    });
    controller.start();
    controller.start();
    await first.future;
    expect(controller.window, isNotNull);
    await controller.close();
    controller.start();
    await controller.refresh();
    expect(changes, 1);
    expect(controller.window, isNull);
    expect(session.releases, 0);
  });

  test(
    'memory pressure without an extension keeps native playback intact',
    () async {
      final session = _Session(await openStore());
      final controller = await session.open();
      await controller.memoryPressure();
      expect(controller.canRequestBuffer, isFalse);
      expect(controller.notice, isNull);
      expect(controller.canRewind(TimeshiftStep.thirty), isTrue);
      expect(session.options[_back], _defaultBack);
      expect(session.opens, 0);
    },
  );

  test('a paused point never becomes valid again after the time cap', () async {
    final session = _Session(await openStore());
    final controller = await session.open();
    await controller.chooseBuffer(TimeshiftBuffer.five);
    await controller.setPaused(true);
    session.elapsed += _s(300);
    await controller.refresh();
    expect(controller.buffer, TimeshiftBuffer.off);
    expect(session.options[_back], _defaultBack);
    await controller.refresh();
    expect(controller.window, isNull);
    expect(controller.canReturn, isTrue);
    expect(session.opens, 0);
    expect(await controller.setPaused(false), isTrue);
    expect(session.opens, 1);
    expect(session.seeks, isEmpty);
    expect(session.pauses, [true]);
  });

  test('a user pause interrupts an unanswered source check', () async {
    final requested = Completer<void>();
    final grant = Completer<bool>();
    final session = _Session(
      await openStore(),
      authorizeCache: () {
        requested.complete();
        return grant.future;
      },
    );
    final controller = await session.open();
    final pending = controller.chooseBuffer(TimeshiftBuffer.fifteen);
    await requested.future;
    expect(await controller.setPaused(true), isTrue);
    grant.complete(true);
    expect(await pending, isFalse);
    expect(controller.userPaused, isTrue);
    expect(controller.suspendWatchdog, isTrue);
    expect(controller.buffer, TimeshiftBuffer.off);
    expect(session.store.liveLibrary, isEmpty);
  });

  test(
    'an explicit stop hides retained bytes as the demuxer trims history',
    () async {
      final session = _Session(await openStore());
      final controller = await session.open();
      expect(await controller.chooseBuffer(TimeshiftBuffer.thirty), isTrue);
      expect(await controller.chooseBuffer(TimeshiftBuffer.off), isTrue);
      expect(session.options[_back], _defaultBack);
      expect(session.store.liveLibrary[_prefs], {'lastMinutes': 0});
      await controller.refresh();
      expect(controller.canRewind(TimeshiftStep.ten), isFalse);
      session.end = 120;
      session.position = _s(106);
      await controller.refresh();
      expect(controller.canRewind(TimeshiftStep.ten), isTrue);
      expect(controller.canRewind(TimeshiftStep.thirty), isFalse);
    },
  );

  test(
    'a drop in headroom during source confirmation cancels activation',
    () async {
      final session = _Session(await openStore());
      session.repository.grant = () async {
        session.available = 0;
        return _media;
      };
      final controller = await session.open();
      expect(await controller.chooseBuffer(TimeshiftBuffer.five), isFalse);
      expect(controller.notice, TimeshiftNotice.lowMemory);
      expect(session.options[_back], _defaultBack);
      expect(session.store.liveLibrary, isEmpty);
    },
  );

  test(
    'missing app memory info and observed disk bytes never enable caching',
    () async {
      expect(
        timeshiftMemAvailable('MemTotal: 1200 kB\nMemAvailable:  800 kB\n'),
        819200,
      );
      for (final info in [
        '',
        'MemFree: 1024 kB',
        'MemAvailable: 100 MB',
        'MemAvailable: -1 kB',
      ]) {
        expect(timeshiftMemAvailable(info), 0);
      }
      final session = _Session(await openStore())
        ..state = jsonEncode({
          'seekable-ranges': [
            {'start': 0, 'end': 100},
          ],
          'eof': false,
          'total-bytes': 4000,
          'fw-bytes': 1200,
          'file-cache-bytes': 4096,
        });
      final controller = await session.open();
      expect(controller.window, isNotNull);
      expect(controller.canRequestBuffer, isFalse);
      expect(await controller.chooseBuffer(TimeshiftBuffer.thirty), isFalse);
      expect(session.repository.requests, 0);
    },
  );
}
