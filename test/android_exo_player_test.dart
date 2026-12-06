import 'package:duanju_app/android_exo_player.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('duanju/exoplayer');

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
