import 'dart:async';

import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/live/live_library.dart';
import 'package:duanju_app/ui/live/multiview/live_multiview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';

class _Access {
  int epoch = 1;
  bool locked = false;
  final allowed = <String>{'a', 'b', 'c', 'd'};

  LiveMultiviewAccess get value => LiveMultiviewAccess(
    profileEpoch: () => epoch,
    locked: () => locked,
    allowsSource: allowed.contains,
  );
}

class _Player implements LiveMultiviewPlayer {
  _Player(this.index);

  final int index;
  final errorsController = StreamController<Object>.broadcast();
  final actions = <String>[];
  bool disposed = false;
  bool rejectMute = false;
  Future<void> Function(bool muted)? onMute;

  @override
  Stream<Object> get errors => errorsController.stream;

  @override
  Widget buildView() => const SizedBox();

  @override
  Future<void> open(LiveMedia media) async {
    actions.add('open:${media.url}');
  }

  @override
  Future<void> setMuted(bool muted) async {
    if (muted && rejectMute) throw StateError('mute refused');
    await onMute?.call(muted);
    actions.add(muted ? 'mute' : 'unmute');
  }

  @override
  Future<void> play() async => actions.add('play');

  @override
  Future<void> pause() async => actions.add('pause');

  @override
  Future<void> dispose() async {
    disposed = true;
    await errorsController.close();
  }
}

LiveChannel _channel(String source, String id) =>
    LiveChannel(source, source, LiveRoom(id: id, name: id));

void main() {
  test('opens only selected slots and keeps one audible player', () async {
    final access = _Access();
    final players = <int, _Player>{};
    final controller = LiveMultiviewController(
      access: access.value,
      loadMedia: (channel) async =>
          LiveMedia(url: 'https://example.test/${channel.key}'),
      playerFactory: (index) => players[index] = _Player(index),
    );
    final first = _channel('a', 'one');
    final second = _channel('b', 'two');

    expect(await controller.replaceSlot(0, first), isTrue);
    expect(controller.slots[0].status, LiveMultiviewSlotStatus.playing);
    expect(players[0]!.actions, contains('unmute'));
    expect(controller.slots.skip(1).every((slot) => !slot.occupied), isTrue);

    expect(await controller.changeMode(LiveMultiviewMode.dual), isTrue);
    expect(await controller.replaceSlot(1, second), isTrue);
    expect(controller.slots[1].muted, isTrue);
    await controller.setAudioSlot(1);
    expect(controller.slots[0].muted, isTrue);
    expect(controller.slots[1].muted, isFalse);
    expect(players[0]!.actions.last, 'mute');
    expect(players[1]!.actions.last, 'unmute');
    controller.dispose();
  });

  test(
    'rejects duplicate channels and limits retries without affecting other slots',
    () async {
      final access = _Access();
      var loads = 0;
      final controller = LiveMultiviewController(
        access: access.value,
        loadMedia: (channel) async {
          loads++;
          if (channel.room.id == 'bad') throw StateError('synthetic failure');
          return LiveMedia(url: 'https://example.test/${channel.key}');
        },
        playerFactory: (index) => _Player(index),
      );
      final good = _channel('a', 'good');
      final bad = _channel('b', 'bad');
      await controller.changeMode(LiveMultiviewMode.dual);
      expect(await controller.replaceSlot(0, good), isTrue);
      expect(await controller.replaceSlot(1, good), isFalse);
      expect(controller.slots[0].status, LiveMultiviewSlotStatus.playing);
      expect(await controller.replaceSlot(1, bad), isFalse);
      expect(controller.slots[1].status, LiveMultiviewSlotStatus.error);
      expect(await controller.retrySlot(1), isFalse);
      expect(await controller.retrySlot(1), isFalse);
      expect(await controller.retrySlot(1), isFalse);
      expect(loads, 4);
      expect(controller.slots[0].status, LiveMultiviewSlotStatus.playing);
      controller.dispose();
    },
  );

  test('old load cannot replace a newer slot request', () async {
    final access = _Access();
    final firstLoad = Completer<LiveMedia>();
    final players = <int, _Player>{};
    final controller = LiveMultiviewController(
      access: access.value,
      loadMedia: (channel) => channel.room.id == 'first'
          ? firstLoad.future
          : Future.value(LiveMedia(url: 'https://example.test/${channel.key}')),
      playerFactory: (index) => players[index] = _Player(index),
    );
    final first = _channel('a', 'first');
    final second = _channel('b', 'second');
    final pending = controller.replaceSlot(0, first);
    await Future<void>.delayed(Duration.zero);
    final opened = await controller.replaceSlot(0, second);
    firstLoad.complete(LiveMedia(url: 'https://example.test/a:first'));
    expect(await pending, isFalse);
    expect(opened, isTrue);
    expect(controller.slots[0].channel?.key, second.key);
    expect(controller.slots[0].media?.url, 'https://example.test/b:second');
    expect(controller.playerAt(0), same(players[0]));
    expect(players[0]!.disposed, isFalse);
    controller.dispose();
  });

  test(
    'concurrent switches never unmute until the previous audio is silent',
    () async {
      final players = <int, _Player>{};
      final controller = LiveMultiviewController(
        access: _Access().value,
        loadMedia: (_) async =>
            const LiveMedia(url: 'https://example.test/media'),
        playerFactory: (i) => players[i] = _Player(i),
      );
      addTearDown(controller.dispose);
      await controller.changeMode(LiveMultiviewMode.dual);
      await controller.replaceSlot(0, _channel('a', 'one'));
      await controller.replaceSlot(1, _channel('b', 'two'));
      final audible = {0};
      var maxAudible = 0;
      for (final item in players.entries) {
        item.value.onMute = (muted) async {
          await Future<void>.delayed(Duration.zero);
          if (muted) {
            audible.remove(item.key);
          } else {
            audible.add(item.key);
          }
          if (audible.length > maxAudible) maxAudible = audible.length;
        };
      }
      players[0]!.rejectMute = true;
      expect(await controller.setAudioSlot(1), isFalse);
      expect(audible, {0});
      players[0]!.rejectMute = false;
      expect(
        await Future.wait([
          controller.setAudioSlot(1),
          controller.setAudioSlot(0),
        ]),
        [true, true],
      );
      expect(maxAudible, 1);
      expect(audible, {0});
      expect(controller.audioSlot, 0);
    },
  );

  test(
    'source revocation releases that slot and leaves the other usable',
    () async {
      final access = _Access();
      final players = <int, _Player>{};
      final controller = LiveMultiviewController(
        access: access.value,
        loadMedia: (_) async =>
            const LiveMedia(url: 'https://example.test/media'),
        playerFactory: (i) => players[i] = _Player(i),
      );
      addTearDown(controller.dispose);
      await controller.changeMode(LiveMultiviewMode.dual);
      await controller.replaceSlot(0, _channel('a', 'one'));
      await controller.replaceSlot(1, _channel('b', 'two'));
      access.allowed.remove('a');
      await controller.synchronizeAccess();
      expect(controller.slots[0].occupied, isFalse);
      expect(players[0]!.disposed, isTrue);
      expect(controller.audioSlot, 1);
      expect(players[1]!.disposed, isFalse);
      await controller.setForeground(false);
      expect(players[1]!.actions.last, 'pause');
      expect(await controller.replaceSlot(0, _channel('c', 'three')), isFalse);
      await controller.setForeground(true);
      expect(players[1]!.actions.last, 'play');
    },
  );

  test(
    'same turn selections cannot load a duplicate channel or expose credentials',
    () async {
      var loads = 0;
      final controller = LiveMultiviewController(
        access: _Access().value,
        loadMedia: (_) async {
          loads++;
          throw StateError('unavailable token=synthetic-value');
        },
        playerFactory: _Player.new,
      );
      addTearDown(controller.dispose);
      await controller.changeMode(LiveMultiviewMode.dual);
      final channel = _channel('a', 'one');
      await Future.wait([
        controller.replaceSlot(0, channel),
        controller.replaceSlot(1, channel),
      ]);
      expect(loads, 1);
      expect(controller.slots.where((slot) => slot.occupied), hasLength(1));
      expect(controller.slots.first.error, isNot(contains('synthetic-value')));
    },
  );

  test(
    'profile change releases every player and blocks stale completion',
    () async {
      final access = _Access();
      final players = <int, _Player>{};
      final controller = LiveMultiviewController(
        access: access.value,
        loadMedia: (channel) async =>
            LiveMedia(url: 'https://example.test/${channel.key}'),
        playerFactory: (index) => players[index] = _Player(index),
      );
      expect(await controller.replaceSlot(0, _channel('a', 'one')), isTrue);
      access.epoch++;
      expect(await controller.synchronizeAccess(), isFalse);
      expect(controller.slots.every((slot) => !slot.occupied), isTrue);
      expect(players[0]!.disposed, isTrue);
      expect(await controller.replaceSlot(0, _channel('a', 'two')), isFalse);
      controller.dispose();
    },
  );

  test('capability and conflict guards prevent unsafe quad startup', () async {
    final access = _Access();
    var created = 0;
    final controller = LiveMultiviewController(
      access: access.value,
      capabilities: const LiveMultiviewCapabilities(maxStreams: 2),
      conflictReason: () => 'recording',
      loadMedia: (channel) async =>
          LiveMedia(url: 'https://example.test/${channel.key}'),
      playerFactory: (_) {
        created++;
        return _Player(created);
      },
    );
    expect(await controller.changeMode(LiveMultiviewMode.quad), isFalse);
    expect(await controller.replaceSlot(0, _channel('a', 'one')), isFalse);
    expect(created, 0);
    controller.dispose();
  });

  test('clearing the audible slot promotes the remaining player', () async {
    final access = _Access();
    final players = <int, _Player>{};
    final controller = LiveMultiviewController(
      access: access.value,
      loadMedia: (channel) async =>
          LiveMedia(url: 'https://example.test/${channel.key}'),
      playerFactory: (index) => players[index] = _Player(index),
    );
    await controller.changeMode(LiveMultiviewMode.dual);
    await controller.replaceSlot(0, _channel('a', 'one'));
    await controller.replaceSlot(1, _channel('b', 'two'));
    await controller.clearSlot(0);
    expect(controller.audioSlot, 1);
    expect(controller.slots[1].muted, isFalse);
    expect(players[1]!.actions.last, 'unmute');
    controller.dispose();
  });

  test('rejects unsupported media without exposing its address', () async {
    final access = _Access();
    final controller = LiveMultiviewController(
      access: access.value,
      loadMedia: (_) async =>
          LiveMedia(url: 'file:///private/token=secret-media'),
      playerFactory: (index) => _Player(index),
    );
    expect(await controller.replaceSlot(0, _channel('a', 'local')), isFalse);
    expect(controller.slots[0].status, LiveMultiviewSlotStatus.error);
    expect(controller.slots[0].error, isNot(contains('secret-media')));
    controller.dispose();
  });

  test(
    'player errors invalidate the open request and leave a cell isolated',
    () async {
      final access = _Access();
      final players = <int, _Player>{};
      final controller = LiveMultiviewController(
        access: access.value,
        loadMedia: (channel) async =>
            LiveMedia(url: 'https://example.test/${channel.key}'),
        playerFactory: (index) => players[index] = _Player(index),
      );
      expect(await controller.replaceSlot(0, _channel('a', 'one')), isTrue);
      players[0]!.errorsController.add(StateError('bad stream'));
      await Future<void>.delayed(Duration.zero);
      expect(controller.slots[0].status, LiveMultiviewSlotStatus.error);
      expect(controller.slots[0].error, contains('bad stream'));
      expect(players[0]!.disposed, isTrue);
      controller.dispose();
    },
  );

  test('single view remains available when multiple video is unsupported', () {
    const capabilities = LiveMultiviewCapabilities(
      maxStreams: 1,
      supportsMultipleVideo: false,
    );
    expect(capabilities.supports(LiveMultiviewMode.single), isTrue);
    expect(capabilities.supports(LiveMultiviewMode.dual), isFalse);
  });
}
