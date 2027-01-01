import 'dart:async';
import 'dart:convert';

import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/live/live_library.dart';
import 'package:duanju_app/ui/live/live_messages.dart';
import 'package:duanju_app/ui/live/player_integration/player_flow.dart';
import 'package:flutter_test/flutter_test.dart';

const a = LiveChannel('one', 'One', LiveRoom(id: '1', name: 'A'));
const b = LiveChannel('two', 'Two', LiveRoom(id: '1', name: 'B'));
const c = LiveChannel('two', 'Two', LiveRoom(id: '2', name: 'C'));
const local = LiveChannel(
  importedLiveSource,
  'Local',
  LiveRoom(id: '3', name: 'Local channel'),
  url: 'https://media.invalid/live',
  headers: {'Accept': 'video/*'},
  guideId: 'guide',
);

class _Deadline extends Fake implements Timer {
  _Deadline(this.wait, this.fire);
  final Duration wait;
  final void Function() fire;
  bool cancelled = false;

  @override
  void cancel() => cancelled = true;
}

void main() {
  late int epoch;
  late bool granted;
  late List<_Deadline> deadlines;
  late LiveChannelRecall recall;
  late LivePlayerFlow flow;
  LivePlayerFlow createFlow() => LivePlayerFlow(
    recall: recall,
    epoch: () => epoch,
    permitted: () => granted,
    schedule: (wait, callback) {
      final deadline = _Deadline(wait, callback);
      deadlines.add(deadline);
      return deadline;
    },
  );

  setUp(() {
    epoch = 9;
    granted = true;
    deadlines = [];
    recall = LiveChannelRecall(epoch);
    flow = createFlow();
  });

  test('route replacement keeps just two successful, distinct source keys', () {
    expect(recall.previous(a.key), isNull);
    expect(flow.started(flow.begin(), a), isTrue);
    expect(recall.previous(a.key), isNull);
    flow.close();
    flow = createFlow();
    expect(flow.started(flow.begin(), b), isTrue);
    expect(recall.previous(b.key), same(a));
    flow.started(flow.begin(), b);
    expect(recall.previous(b.key), same(a));
    flow.started(flow.begin(), a);
    expect(recall.previous(a.key), same(b));
    flow.started(flow.begin(), b);
    flow.started(flow.begin(), c);
    expect(recall.previous(c.key), same(b));
    recall.retain((channel) => channel.key != b.key);
    expect(recall.previous(c.key), isNull);
  });

  test('source and player errors never echo locations or header values', () {
    const marker = 'test-only';
    const field = 'access_token';
    for (final message in [
      'failed: https://media.invalid/channel',
      ['request failed:', 'Bearer', marker].join(' '),
      'response ${jsonEncode({field: marker})}',
      'route: /private/folder',
      'codec error\nsecond line',
    ]) {
      expect(
        safeLiveMessage(message, 'fallback') == 'fallback',
        isTrue,
        reason: 'Unsafe player message was displayed',
      );
    }
    expect(safeLiveMessage('bad stream', 'fallback'), 'bad stream');
    expect(
      classifyLiveFailure('Live stream connection failed'),
      LiveStreamFailure.network,
    );
  });

  test('reopening restores only successful keys with current channel data', () {
    final owner = Object();
    final renamed = a.edited(name: 'Updated');
    recall = LiveChannelRecall.forOwner(owner, epoch, [a, b, c]);
    expect(recall.previous(c.key), isNull);
    flow = createFlow();
    flow.started(flow.begin(), a);
    flow.started(flow.begin(), b);
    flow.started(flow.begin(), b);
    final failed = flow.begin();
    flow.close();
    final reopened = LiveChannelRecall.forOwner(owner, epoch, [c, renamed, b]);
    expect(reopened.previous(c.key), same(b));
    expect(reopened.previous(b.key), same(renamed));
    expect(flow.started(failed, c), isFalse);
    expect(
      LiveChannelRecall.forOwner(Object(), epoch, [a, b]).previous(c.key),
      isNull,
    );
  });

  test('revoked keys stay filtered after a later same-profile reopening', () {
    final owner = Object();
    final old = LiveChannelRecall.forOwner(owner, epoch, [a, b])
      ..started(a)
      ..started(b);
    final filtered = LiveChannelRecall.forOwner(owner, epoch, [a, c]);
    expect(filtered.previous(a.key), isNull);
    expect(filtered.previous(c.key), same(a));
    old.retain((_) => true);
    final reopened = LiveChannelRecall.forOwner(owner, epoch, [b, a, c]);
    expect(reopened.previous(a.key), isNull);
    reopened.started(c);
    old.clear();
    final latest = LiveChannelRecall.forOwner(owner, epoch, [b, a, c]);
    expect(latest.previous(a.key), same(c));
    expect(latest.previous(c.key), same(a));
  });

  test('an old epoch cannot restore, replace or clear a new session', () {
    final owner = Object();
    recall = LiveChannelRecall.forOwner(owner, epoch, [a, b])..started(a);
    flow = createFlow();
    final old = flow.begin();
    final active = LiveChannelRecall.forOwner(owner, ++epoch, [a, b, c]);
    expect(active.previous(c.key), isNull);
    active.started(b);
    expect(flow.started(old, a), isFalse);
    flow.close(revoked: true);
    LiveChannelRecall.forOwner(owner, epoch - 1, [a, b, c]).started(c);
    final restored = LiveChannelRecall.forOwner(owner, epoch, [a, b, c]);
    expect(restored.previous(a.key), same(b));
    expect(restored.previous(b.key), isNull);
  });

  test(
    'audio confirmation needs progress even when the first timestamp is high',
    () {
      final audio = LiveAudioProgress(const Duration(milliseconds: 300));
      bool ready(int ms, {bool playing = true}) =>
          audio.ready(Duration(milliseconds: ms), playingAudio: playing);
      expect(ready(60000), isFalse);
      expect(ready(60000), isFalse);
      expect(ready(60300, playing: false), isFalse);
      expect(ready(60700), isFalse);
      expect(ready(20), isFalse);
      expect(ready(319), isFalse);
      expect(ready(320), isTrue);
    },
  );

  test(
    'failed switch and late open never displace previously playing channels',
    () {
      flow.started(flow.begin(), a);
      flow.started(flow.begin(), b);
      final failed = flow.begin();
      expect(recall.previous(c.key), same(b));
      flow.begin();
      expect(flow.started(failed, c), isFalse);
      expect(recall.previous(b.key), same(a));
      final prior = flow.generation;
      flow.close();
      expect(flow.started(prior, c), isFalse);
      expect(recall.previous(b.key), same(a));
    },
  );

  test(
    'profile epoch, lock and revoked access invalidate callbacks and history',
    () {
      final attempt = flow.begin();
      flow.started(attempt, a);
      granted = false;
      expect(flow.started(attempt, b), isFalse);
      expect(flow.canMonitor, isFalse);
      flow.close(revoked: true);
      granted = true;
      expect(recall.previous(b.key), isNull);
      epoch++;
      final oldRoute = createFlow();
      expect(oldRoute.started(oldRoute.begin(), a), isFalse);
      recall = LiveChannelRecall(epoch);
      flow = createFlow();
      flow.started(flow.begin(), b);
      expect(recall.previous(b.key), isNull);
    },
  );

  test(
    'locked or stale imports cannot enter channel groups or switch targets',
    () {
      final replaced = local.edited(url: 'https://media.invalid/replaced');
      final channels = LivePlayerChannels(
        library: {
          'imports': [local.toJson()],
          'history': [
            replaced.toJson(),
            a.toJson(),
            b.toJson(),
            {'id': 'bad'},
          ],
          'favorites': [c.toJson(), a.toJson(), b.toJson(), local.toJson()],
          'channelOrganization': {
            'groups': [
              {
                'id': 'my',
                'name': '频道',
                'channelKeys': [b.key, c.key],
              },
            ],
            'aliases': {b.key: 'Music'},
            'channelOrder': [b.key, c.key],
          },
        },
        allowsSource: (source) => source == 'two',
        playlist: [a, b, b, c, replaced],
        current: b,
      );
      expect(channels.channels, [b, c]);
      expect(channels.groups['group:my']!.map((m) => m.key), [b.key, c.key]);
      expect(channels.organization.displayName(b), 'Music');
      expect(b.room.name, 'B');
      expect(channels.history.single.key, b.key);
      expect(channels.groups['导入']!.single.guideId, 'guide');
      expect(channels.allows(local), isTrue);
      expect(channels.allows(replaced), isFalse);
      expect(
        channels.allows(
          LiveChannel(local.source, 'Local', local.room, url: local.url),
        ),
        isFalse,
      );
      expect(channels.allows(a), isFalse);
    },
  );

  test('one retry at a time with five bounded exponential delays', () {
    var count = 0;
    for (final seconds in [1, 2, 4, 8, 16]) {
      final generation = flow.begin();
      expect(
        flow.retry(generation, LiveStreamFailure.network, () => count++),
        isTrue,
      );
      flow.retry(generation, LiveStreamFailure.line, () => count++);
      expect(deadlines.last.wait.inSeconds, seconds);
      deadlines.last.fire();
    }
    expect(count, 5);
    expect(deadlines.length, 5);
    expect(
      flow.retry(flow.begin(), LiveStreamFailure.network, () => count++),
      isFalse,
    );
    flow.begin(manual: true);
    expect(flow.recoveries, 0);
  });

  test(
    'pause, offline and background defer callbacks without spending attempts',
    () {
      var count = 0;
      final generation = flow.begin();
      flow.userPaused = true;
      expect(flow.canMonitor, isFalse);
      expect(
        flow.retry(generation, LiveStreamFailure.line, () => count++),
        isFalse,
      );
      flow.userPaused = false;
      flow.retry(generation, LiveStreamFailure.network, () => count++);
      flow.visible = false;
      deadlines.single.fire();
      flow.offline = true;
      flow.visible = true;
      flow.resume();
      flow.offline = false;
      flow.userPaused = true;
      flow.resume();
      expect(count, 0);
      flow.userPaused = false;
      flow.resume();
      flow.resume();
      expect(count, 1);
      expect(flow.recoveries, 1);
    },
  );

  test(
    'covering twice pauses once and a manual pause cancels auto-resume',
    () async {
      final calls = <bool>[];
      Future<void> cover(bool value) => flow.cover(
        value,
        setPaused: (paused) async => calls.add(paused),
        onFailure: () => fail('unexpected failure'),
      );
      await cover(true);
      await cover(true);
      expect(flow.canMonitor, isFalse);
      await cover(false);
      await cover(false);
      expect(flow.canMonitor, isTrue);
      await cover(true);
      flow.userPaused = true;
      await cover(false);
      await cover(true);
      flow.userPaused = false;
      await cover(false);
      expect(calls, [true, false, true]);
    },
  );

  test(
    'late cover failures cannot stop a replacement or a resumed player',
    () async {
      var failures = 0;
      final pending = Completer<void>();
      final holding = flow.cover(
        true,
        setPaused: (_) => pending.future,
        onFailure: () => failures++,
      );
      final resuming = flow.cover(
        false,
        setPaused: (_) async {},
        onFailure: () => failures++,
      );
      pending.completeError(StateError('superseded'));
      await Future.wait([holding, resuming]);
      final replaced = flow.cover(
        true,
        setPaused: (_) async => throw StateError('old player'),
        onFailure: () => failures++,
      );
      flow.begin();
      await replaced;
      expect(failures, 0);
      expect(flow.held, isFalse);
      await flow.cover(
        true,
        setPaused: (_) async => throw StateError('still current'),
        onFailure: () => failures++,
      );
      expect(failures, 1);
      expect(flow.held, isFalse);
    },
  );

  test(
    'rapid foreground changes wait for the active transport operation',
    () async {
      final pending = Completer<void>();
      final calls = <bool>[];
      Future<void> cover(bool value) => flow.cover(
        value,
        setPaused: (paused) async {
          calls.add(paused);
          if (paused) await pending.future;
        },
        onFailure: () => fail('unexpected failure'),
      );
      final pause = cover(true);
      final play = cover(false);
      final same = cover(false);
      expect(flow.canMonitor, isFalse);
      expect(calls, [true]);
      pending.complete();
      await Future.wait([pause, play, same]);
      expect(calls, [true, false]);
      expect(flow.canMonitor, isTrue);
    },
  );

  test(
    'a queued resume never starts after manual pause, replacement or revocation',
    () async {
      for (final cancel in <void Function()>[
        () => flow.userPaused = true,
        () => flow.begin(),
        () => epoch++,
      ]) {
        flow.userPaused = false;
        final gate = Completer<void>();
        final pause = flow.cover(
          true,
          setPaused: (_) => gate.future,
          onFailure: () => fail('pause'),
        );
        final play = flow.cover(
          false,
          setPaused: (_) => fail('stale resume'),
          onFailure: () => fail('resume'),
        );
        cancel();
        gate.complete();
        await Future.wait([pause, play]);
        expect(flow.covering, isFalse);
      }
    },
  );

  test(
    'a covered stream failure waits for return and never plays the old stream',
    () async {
      var reconnects = 0;
      final generation = flow.begin();
      flow.visible = false;
      await flow.cover(
        true,
        setPaused: (_) async {},
        onFailure: () => fail('pause'),
      );
      flow.retry(generation, LiveStreamFailure.network, () => reconnects++);
      deadlines.single.fire();
      expect(reconnects, 0);
      flow.visible = true;
      await flow.cover(
        false,
        setPaused: (_) => fail('old player'),
        onFailure: () => fail('resume'),
      );
      flow.resume();
      flow.resume();
      expect(reconnects, 1);
    },
  );

  test(
    'new user, explicit switch or close cancels backoff and old callbacks',
    () {
      var count = 0;
      flow.retry(flow.begin(), LiveStreamFailure.network, () => count++);
      flow.begin(manual: true);
      expect(deadlines.first.cancelled, isTrue);
      deadlines.first.fire();
      flow.retry(flow.generation, LiveStreamFailure.network, () => count++);
      epoch++;
      deadlines.last.fire();
      flow.close();
      flow.resume();
      expect(count, 0);
      expect(deadlines.last.cancelled, isTrue);
    },
  );

  test('terminal content errors win over network terms and never retry', () {
    for (final text in ['DRM timeout', '无法解码', '下播', '直播已结束', 'stream ended']) {
      final reason = classifyLiveFailure(text);
      expect(reason.terminal, isTrue);
      expect(
        flow.retry(flow.begin(), reason, () => fail('unexpected retry')),
        isFalse,
      );
    }
    expect(deadlines, isEmpty);
    expect(classifyLiveFailure('connection reset'), LiveStreamFailure.network);
    expect(classifyLiveFailure('404 not found'), LiveStreamFailure.line);
  });
}
