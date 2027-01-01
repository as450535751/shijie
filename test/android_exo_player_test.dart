import 'dart:async';

import 'package:duanju_app/android_exo_player.dart';
import 'package:duanju_app/playback_preferences.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('duanju/exoplayer');

  test('截图等到当前集首帧，切集后丢弃迟到的截图', () async {
    final messenger = binding.defaultBinaryMessenger;
    final requests = <Map<Object?, Object?>>[];
    final pending = Completer<Uint8List>();
    final frame = Uint8List.fromList([137, 80, 78, 71]);
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'create') return {'id': 78, 'textureId': 47};
      if (call.method == 'screenshot') {
        requests.add(call.arguments as Map<Object?, Object?>);
        if (requests.length == 2) return pending.future;
        return frame;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final player = AndroidExoPlayer(configuration: const PlayerConfiguration());
    addTearDown(player.dispose);
    Future<void> send(String type, String tag) async {
      await messenger.handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('event', {'id': 78, 'type': type, 'tag': tag}),
        ),
        (_) {},
      );
    }

    await player.open(Media('https://media.test/1', extras: {'tag': 'one'}));
    expect(await player.screenshot(), isNull);
    expect(requests, isEmpty);
    await send('firstFrame', 'one');
    expect(await player.screenshot(format: 'image/png'), frame);
    expect(requests.single, {
      'id': 78,
      'tag': 'one',
      'format': 'image/png',
      'preview': false,
    });
    final lateFrame = player.screenshot(format: 'image/png');
    await send('transition', 'two');
    pending.complete(frame);
    expect(await lateFrame, isNull);
    expect(await player.screenshot(), isNull);
    await send('firstFrame', 'two');
    expect(await player.screenshot(preview: true), frame);
    expect(requests.last['tag'], 'two');
    expect(requests.last['preview'], isTrue);
  });

  test('画质增强使用显示尺寸，忽略上一集的降级事件并跳过 HDR', () async {
    final messenger = binding.defaultBinaryMessenger;
    final requests = <Map<Object?, Object?>>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'create') return {'id': 77, 'textureId': 46};
      if (call.method == 'enhancement') {
        requests.add(call.arguments as Map<Object?, Object?>);
        return requests.last['mode'];
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final player = AndroidExoPlayer(configuration: const PlayerConfiguration());
    addTearDown(player.dispose);
    Future<void> send(Map<String, Object> event) async {
      await messenger.handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('event', {'id': 77, ...event}),
        ),
        (_) {},
      );
    }

    await player.open(Media('https://media.test/1', extras: {'tag': 'one'}));
    expect(player.canEnhance, isFalse);
    const source = {'type': 'videoSize', 'width': 1280, 'height': 720};
    await send({...source, 'canEnhance': true});
    expect(player.canEnhance, isTrue);
    await player.setEnhancement(VideoEnhancement.anime, const Size(1920, 1080));
    expect(requests.single, {
      'id': 77,
      'tag': 'one',
      'mode': 'anime',
      'width': 1920,
      'height': 1080,
    });
    expect(player.state.videoParams.dw, 1280);
    await send({'type': 'enhancement', 'mode': 'light', 'tag': 'one'});
    expect(player.enhancement.value, VideoEnhancement.light);
    await send({'type': 'transition', 'tag': 'two', 'auto': true});
    await send({'type': 'enhancement', 'mode': 'light', 'tag': 'one'});
    expect(player.enhancement.value, VideoEnhancement.off);
    await send({...source, 'hdr': true, 'canEnhance': false});
    expect(player.canEnhance, isFalse);
    expect(player.state.videoParams.gamma, 'pq');
    expect(requests, hasLength(1));
  });

  test(
    'sends the buffer target and receives the actual buffered position',
    () async {
      final messenger = binding.defaultBinaryMessenger;
      Map<Object?, Object?>? options;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'create') {
          options = call.arguments as Map<Object?, Object?>;
          return {'id': 73, 'textureId': 42};
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final player = AndroidExoPlayer(
        configuration: const PlayerConfiguration(),
        cacheSeconds: 600,
        lowMemory: true,
      );
      addTearDown(player.dispose);
      await player.completer.future;
      expect(options?['cacheSeconds'], 600);
      expect(options?['lowMemory'], isTrue);

      final nextBuffer = player.stream.buffer.first;
      await messenger.handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('event', {
            'id': 73,
            'type': 'progress',
            'positionMs': 30000,
            'bufferedMs': 94000,
            'durationMs': 1200000,
          }),
        ),
        (_) {},
      );
      expect(await nextBuffer, const Duration(seconds: 94));
      expect(player.state.position, const Duration(seconds: 30));
      expect(player.state.buffer, const Duration(seconds: 94));
    },
  );

  test(
    'progress can confirm the current frame even if its event was missed',
    () async {
      final messenger = binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        return call.method == 'create' ? {'id': 75, 'textureId': 44} : null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final player = AndroidExoPlayer(
        configuration: const PlayerConfiguration(),
      );
      addTearDown(player.dispose);

      Future<void> send(Map<String, Object> event) async {
        await messenger.handlePlatformMessage(
          channel.name,
          const StandardMethodCodec().encodeMethodCall(
            MethodCall('event', {'id': 75, ...event}),
          ),
          (_) {},
        );
      }

      await player.open(
        Media('https://media.test/first', extras: {'tag': 'first'}),
      );
      await send({'type': 'firstFrame', 'tag': 'first'});
      expect(player.hasCurrentVideoFrame, isTrue);
      await player.open(
        Media('https://media.test/next', extras: {'tag': 'next'}),
      );
      await send({
        'type': 'progress',
        'positionMs': 500,
        'firstFrameTag': 'first',
      });
      expect(player.hasCurrentVideoFrame, isFalse);
      await send({
        'type': 'progress',
        'positionMs': 750,
        'firstFrameTag': 'next',
      });
      expect(player.hasCurrentVideoFrame, isTrue);
      await send({'type': 'firstFrame', 'tag': 'first'});
      expect(player.hasCurrentVideoFrame, isTrue);
    },
  );

  test('a queue transition is reported before the reset progress', () async {
    final messenger = binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      return call.method == 'create' ? {'id': 76, 'textureId': 45} : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final player = AndroidExoPlayer(configuration: const PlayerConfiguration());
    addTearDown(player.dispose);
    await player.completer.future;

    final events = <String>[];
    final transition = player.onQueueTransition.listen((event) {
      expect(player.state.duration, Duration.zero);
      events.add(event.tag);
    });
    final progress = player.stream.position.listen(
      (_) => events.add('position'),
    );
    addTearDown(transition.cancel);
    addTearDown(progress.cancel);
    await messenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('event', {
          'id': 76,
          'type': 'transition',
          'tag': 'next',
          'auto': true,
        }),
      ),
      (_) {},
    );
    await pumpEventQueue();

    expect(events, ['next', 'position']);
  });

  test('a seek outside the buffered range clears the old endpoint', () async {
    final messenger = binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      return call.method == 'create' ? {'id': 74, 'textureId': 43} : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final player = AndroidExoPlayer(configuration: const PlayerConfiguration());
    addTearDown(player.dispose);
    await player.completer.future;

    Future<void> progress(int position, int buffered) async {
      await messenger.handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('event', {
            'id': 74,
            'type': 'progress',
            'positionMs': position,
            'bufferedMs': buffered,
            'durationMs': 3600000,
          }),
        ),
        (_) {},
      );
    }

    await progress(1200000, 1320000);
    await player.seek(const Duration(minutes: 21));
    expect(player.state.buffer, const Duration(minutes: 22));

    final nextBuffer = player.stream.buffer.first;
    await player.seek(const Duration(minutes: 2));
    expect(await nextBuffer, const Duration(minutes: 2));
    expect(player.state.buffer, const Duration(minutes: 2));

    await progress(120000, 135000);
    expect(player.state.buffer, const Duration(minutes: 2, seconds: 15));
    await player.seek(const Duration(minutes: 30));
    expect(player.state.buffer, const Duration(minutes: 30));
  });
}
