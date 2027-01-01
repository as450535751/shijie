import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/live/insights/live_data_saver.dart';
import 'package:duanju_app/ui/live/insights/live_insights_models.dart';
import 'package:duanju_app/ui/live/insights/live_insights_sampler.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fakes.dart';

LivePlaybackReading reading({
  required DateTime at,
  String line = '线路 A',
  bool dedicatedAudioSource = false,
  bool hasVideoTrack = true,
  bool hasAudioTrack = true,
}) => LivePlaybackReading(
  sampledAt: at,
  position: const Duration(seconds: 10),
  bufferedPosition: const Duration(seconds: 14),
  playing: true,
  width: 1920,
  height: 1080,
  fps: 30,
  fpsSource: LiveMetricSource.declared,
  videoCodec: hasVideoTrack ? 'h264' : null,
  audioCodec: hasAudioTrack ? 'aac' : null,
  hasVideoTrack: hasVideoTrack,
  hasAudioTrack: hasAudioTrack,
  dedicatedAudioSource: dedicatedAudioSource,
  lineLabel: line,
);

LiveMedia media(String url, {bool audioOnly = false, String label = ''}) =>
    LiveMedia(url: url, audioOnly: audioOnly, qualityLabel: label);

void main() {
  test('formats bytes, speed, buffer and unavailable values', () {
    expect(formatLiveBytes(0), '0 B');
    expect(formatLiveBytes(1024), '1 KB');
    expect(formatLiveBytes(1024 * 1024), '1 MB');
    expect(formatLiveBytes(null), '不可用');
    expect(formatLiveSpeed(1536), '1.5 KB/s');
    expect(formatLiveSpeed(null), '不可用');
    expect(formatLiveBuffer(const Duration(milliseconds: 500)), '<1 秒');
    expect(formatLiveBuffer(const Duration(milliseconds: 1500)), '1.5 秒');
  });

  test('sampler calculates session traffic and resets its counter', () async {
    var now = DateTime(2026, 1, 1);
    var bytes = 100;
    final sampler = LiveInsightsSampler(
      playbackReader: () async => reading(at: now),
      trafficReader: () async => LiveTrafficReading(totalBytes: bytes),
      clock: () => now,
    );
    addTearDown(sampler.dispose);

    await sampler.sample(force: true);
    expect(sampler.state.sessionBytes, 0);
    expect(sampler.state.speedBytesPerSecond, isNull);

    now = now.add(const Duration(seconds: 2));
    bytes = 3100;
    await sampler.sample(force: true);
    expect(sampler.state.sessionBytes, 3000);
    expect(sampler.state.speedBytesPerSecond, 1500);
    expect(sampler.state.trafficSource, LiveMetricSource.exact);
    expect(sampler.state.playback?.bufferAhead, const Duration(seconds: 4));

    sampler.reset(sessionKey: 'next');
    bytes = 5000;
    now = now.add(const Duration(seconds: 1));
    await sampler.sample(force: true);
    expect(sampler.sessionKey, 'next');
    expect(sampler.state.sessionBytes, 0);
    expect(sampler.state.speedBytesPerSecond, isNull);
  });

  test('counter rollback resets without reporting negative traffic', () async {
    var now = DateTime(2026, 1, 1);
    var bytes = 2000;
    final sampler = LiveInsightsSampler(
      playbackReader: () async => reading(at: now),
      trafficReader: () async => LiveTrafficReading(totalBytes: bytes),
      clock: () => now,
    );
    addTearDown(sampler.dispose);

    await sampler.sample(force: true);
    now = now.add(const Duration(seconds: 1));
    bytes = 2500;
    await sampler.sample(force: true);
    expect(sampler.state.sessionBytes, 500);

    now = now.add(const Duration(seconds: 1));
    bytes = 40;
    await sampler.sample(force: true);
    expect(sampler.state.sessionBytes, 0);
    expect(sampler.state.speedBytesPerSecond, isNull);
  });

  test(
    'unavailable traffic remains unavailable and playback line has no URL',
    () async {
      var now = DateTime(2026, 1, 1);
      final sampler = LiveInsightsSampler(
        playbackReader: () async =>
            reading(at: now, line: 'https://media.test/stream?token=secret'),
        trafficReader: () async => const LiveTrafficReading.unavailable(),
        clock: () => now,
      );
      addTearDown(sampler.dispose);

      await sampler.sample(force: true);
      expect(sampler.state.sessionBytes, isNull);
      expect(sampler.state.trafficSource, LiveMetricSource.unavailable);
      expect(sampler.state.playback?.lineLabel, isNot(contains('https://')));
      expect(sampler.state.playback?.lineLabel, isNot(contains('secret')));
    },
  );

  test(
    'network changes are observable without inferring cellular from wifi=false',
    () {
      final sampler = LiveInsightsSampler(
        playbackReader: () async => reading(at: DateTime(2026, 1, 1)),
      );
      addTearDown(sampler.dispose);

      expect(sampler.state.network.type, LiveNetworkType.unknown);
      sampler.updateNetwork(
        const LiveNetworkStatus(
          type: LiveNetworkType.cellular,
          connected: true,
          metered: true,
        ),
      );
      expect(sampler.state.network.isCellular, isTrue);
    },
  );

  test(
    'mobile quality limit yields automatic cap but manual selection wins',
    () {
      const qualities = <LiveQuality>[
        (id: '360', label: '360p', rank: 1),
        (id: '720', label: '720p', rank: 2),
        (id: '1080', label: '1080p', rank: 3),
      ];
      const settings = LiveDataSaverSettings(
        mobileQualityLimitEnabled: true,
        mobileQualityRank: 2,
      );
      const cellular = LiveNetworkStatus(
        type: LiveNetworkType.cellular,
        connected: true,
        metered: true,
      );

      expect(
        chooseLiveQuality(
          qualities: qualities,
          network: cellular,
          settings: settings,
          requested: qualities[2],
        ).quality,
        qualities[1],
      );
      expect(
        chooseLiveQuality(
          qualities: qualities,
          network: cellular,
          settings: settings,
          requested: qualities[2],
          manuallySelected: true,
        ).quality,
        qualities[2],
      );
      expect(
        chooseLiveQuality(
          qualities: qualities,
          network: const LiveNetworkStatus.unknown(),
          settings: settings,
          requested: qualities[2],
        ).limited,
        isFalse,
      );
    },
  );

  test(
    'audio controller prefers dedicated source and distinguishes audio track',
    () async {
      final selected = <String>[];
      var restores = 0;
      var trackSelections = 0;
      final controller = LiveAudioController(
        selectSource: (source) async {
          selected.add(source.url);
          return true;
        },
        restoreVideoAction: () async {
          restores++;
          return true;
        },
        selectAudioTrack: () async {
          trackSelections++;
          return true;
        },
      );
      addTearDown(controller.dispose);
      final video = media('https://media.test/video.m3u8');
      final dedicated = media(
        'https://media.test/audio.m3u8?token=hidden',
        audioOnly: true,
      );

      final manual = await controller.selectAudio([video, dedicated]);
      expect(manual.action, LiveAudioAction.dedicatedSource);
      expect(manual.savesNetwork, isTrue);
      expect(selected, [dedicated.url]);

      final blocked = await controller.syncScreenState(
        screenOff: true,
        userPaused: false,
        backgroundPlaybackAllowed: false,
        settings: const LiveDataSaverSettings(audioOnlyOnScreenOff: true),
        streams: [video, dedicated],
      );
      expect(blocked.action, LiveAudioAction.blocked);
      expect(blocked.reason, 'background-playback-disabled');

      final restored = await controller.restoreVideo();
      expect(restored.action, LiveAudioAction.restoredVideo);
      expect(restores, 1);

      final trackOnly = await controller.syncScreenState(
        screenOff: true,
        userPaused: false,
        backgroundPlaybackAllowed: true,
        settings: const LiveDataSaverSettings(audioOnlyOnScreenOff: true),
        streams: [video],
      );
      expect(trackOnly.action, LiveAudioAction.audioTrack);
      expect(trackOnly.savesNetwork, isFalse);
      expect(trackSelections, 1);

      final resumed = await controller.syncScreenState(
        screenOff: false,
        userPaused: false,
        backgroundPlaybackAllowed: true,
        settings: const LiveDataSaverSettings(audioOnlyOnScreenOff: true),
        streams: [video],
      );
      expect(resumed.action, LiveAudioAction.restoredVideo);
      expect(restores, 2);
    },
  );

  test(
    'user pause prevents automatic audio and dispose stops sampling',
    () async {
      var reads = 0;
      final sampler = LiveInsightsSampler(
        playbackReader: () async {
          reads++;
          return reading(at: DateTime(2026, 1, 1));
        },
      );
      sampler.start(sessionKey: 'session');
      await sampler.sample(force: true);
      expect(reads, greaterThanOrEqualTo(1));
      sampler.dispose();
      expect(sampler.running, isFalse);
      expect(await sampler.sample(force: true), same(sampler.state));

      var selected = false;
      final controller = LiveAudioController(
        selectSource: (_) async {
          selected = true;
          return true;
        },
        restoreVideoAction: () async => true,
      );
      addTearDown(controller.dispose);
      final result = await controller.syncScreenState(
        screenOff: true,
        userPaused: true,
        backgroundPlaybackAllowed: true,
        settings: const LiveDataSaverSettings(audioOnlyOnScreenOff: true),
        streams: [media('https://media.test/audio.m3u8', audioOnly: true)],
      );
      expect(result.action, LiveAudioAction.unchanged);
      expect(selected, isFalse);
    },
  );

  test(
    'data saver preference is kept in the local profile live library',
    () async {
      final store = await openStore();
      const settings = LiveDataSaverSettings(
        mobileQualityLimitEnabled: true,
        mobileQualityRank: 2,
        audioOnlyOnScreenOff: true,
      );

      await saveLiveDataSaver(store, settings);

      expect(readLiveDataSaver(store.liveLibrary).toJson(), settings.toJson());
      expect(store.liveLibrary['liveDataSaver'], isNot(contains('traffic')));
    },
  );
}
