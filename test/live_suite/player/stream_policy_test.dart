import 'dart:async';

import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/live/adaptive/live_adaptive.dart';
import 'package:duanju_app/ui/live/insights/live_insights.dart';
import 'package:duanju_app/ui/live/live_playback_watchdog.dart';
import 'package:duanju_app/ui/live/player_integration/line_probe.dart';
import 'package:duanju_app/ui/live/player_integration/network_binding.dart';
import 'package:duanju_app/ui/live/player_integration/stream_policy.dart';
import 'package:flutter_test/flutter_test.dart';

const levels = [
  (id: 'high', label: 'Full HD', rank: 1080),
  (id: 'mid', label: 'HD', rank: 720),
  (id: 'low', label: 'SD', rank: 480),
];
const audio = LiveMedia(url: 'https://media.invalid/a', audioOnly: true);
const alternate = LiveMedia(url: 'https://second.invalid/b', quality: 720);
const low = LiveMedia(url: 'https://media.invalid/c', quality: 480);
const unknown = LiveMedia(url: 'https://media.invalid/d');
const root = LiveMedia(
  url: 'https://media.invalid/main',
  quality: 1080,
  variants: [audio, alternate, low, unknown, alternate],
);
const mobile = LiveNetworkStatus(
  type: LiveNetworkType.cellular,
  connected: true,
);

LiveStreamPolicy policy({
  String saved = '',
  String line = '',
  String room = 'room',
}) => LiveStreamPolicy(
  channelKey: room,
  settings: const LiveAdaptiveSettings(),
  saver: const LiveDataSaverSettings(
    mobileQualityLimitEnabled: true,
    mobileQualityRank: 720,
  ),
  preference: null,
  savedQuality: saved,
  savedLine: line,
)..qualities = levels;

class _Network extends Fake implements LiveNetworkInfo {
  int starts = 0;
  int stops = 0;
  final stopping = Completer<void>();
  Completer<LiveNetworkStatus>? reading;
  final listeners = <void Function(LiveNetworkStatus)>[];

  @override
  Future<LiveNetworkStatus> start(
    void Function(LiveNetworkStatus) onChanged,
  ) async {
    starts++;
    listeners.add(onChanged);
    onChanged(mobile);
    return mobile;
  }

  @override
  Future<LiveNetworkStatus> current() =>
      reading?.future ?? Future.value(mobile);

  @override
  Future<void> stop() {
    stops++;
    return stopping.future;
  }
}

void main() {
  test('unknown network preserves source default and video before audio', () {
    final p = policy()..configure();
    expect(p.quality, isEmpty);
    expect(p.resolve(root).length, 5);
    expect(p.order().first, same(root));
    expect(p.order().last, same(audio));
    expect(p.order(audio: true).first, same(audio));
  });

  test(
    'verified mobile ceiling excludes unknown ranks, manual choice takes priority',
    () {
      final p = policy()..network = mobile;
      p.configure();
      p.resolve(root);
      expect(p.quality, 'mid');
      expect(p.order(), [alternate, low, audio]);
      p.configure(selected: 'high');
      expect(p.order().first, same(root));
      expect(p.order(), isNot(contains(unknown)));
      p.configure(selected: '');
      expect(p.quality, 'mid');
      p.network = const LiveNetworkStatus(
        type: LiveNetworkType.vpn,
        connected: true,
      );
      p.configure();
      expect(p.quality, isEmpty);
    },
  );

  test(
    'unknown quality never silently bypasses a manual cap or selects audio',
    () {
      final p = policy(saved: 'low')..configure();
      p.resolve(
        const LiveMedia(url: 'https://media.invalid/live', variants: [audio]),
      );
      expect(p.order(), isEmpty);
      expect(p.order(audio: true), [audio]);
    },
  );

  test(
    'pin survives renewal, respects room identity and keeps secrets out of keys',
    () {
      final p = policy()..configure();
      p.resolve(root);
      p.pin(alternate);
      expect(p.order().first, same(alternate));
      final pin = p.selector.pinnedLineKey!;
      expect(pin, matches(RegExp(r'^line-[0-9a-f]{24}$')));
      final fresh = policy(line: pin)..configure();
      const refreshed = LiveMedia(
        url: 'https://second.invalid/b?version=2',
        quality: 720,
      );
      fresh.resolve(
        const LiveMedia(
          url: 'https://media.invalid/main',
          quality: 1080,
          variants: [refreshed],
        ),
      );
      expect(fresh.order().first, same(refreshed));
      fresh.pin(null);
      expect(fresh.order().first.quality, 1080);
      final other = policy(room: 'other', line: pin)..configure();
      other.resolve(root);
      expect(other.order().first, same(root));
      expect(safeQualityId('https://media.invalid/link'), isFalse);
      expect(safeQualityId('key=value'), isFalse);
      expect(safeQualityId('HD_720'), isTrue);
    },
  );

  test(
    'two stalls survive reconnect and stable recovery obeys the selected ceiling',
    () {
      final p = policy(saved: 'mid')..configure();
      p.resolve(root);
      p.playing(alternate);
      LiveAdaptiveQualityAction observe(
        int second,
        LivePlaybackHealth health, {
        bool allowed = true,
      }) => p.observe(
        health,
        LivePlaybackStallReason.buffering,
        allowChange: allowed,
        now: DateTime.utc(2026, 1, 1, 0, 0, second),
      );
      expect(
        observe(0, LivePlaybackHealth.stalled),
        LiveAdaptiveQualityAction.none,
      );
      p.playing(alternate);
      expect(
        observe(10, LivePlaybackHealth.stalled),
        LiveAdaptiveQualityAction.downgrade,
      );
      expect(p.order().first, same(low));
      p.playing(low);
      expect(
        observe(40, LivePlaybackHealth.stable),
        LiveAdaptiveQualityAction.none,
      );
      observe(99, LivePlaybackHealth.stable, allowed: false);
      expect(
        observe(100, LivePlaybackHealth.stable),
        LiveAdaptiveQualityAction.none,
      );
      expect(
        observe(161, LivePlaybackHealth.stable),
        LiveAdaptiveQualityAction.upgrade,
      );
      expect(p.quality, 'mid');
      expect(
        observe(250, LivePlaybackHealth.stable),
        LiveAdaptiveQualityAction.none,
      );
    },
  );

  test(
    'pin prevents automatic quality switches and failed line cools down',
    () {
      final p = policy()..configure();
      p.resolve(root);
      p.pin(root);
      p.playing(root);
      for (var i = 0; i < 3; i++) {
        expect(
          p.observe(
            LivePlaybackHealth.stalled,
            LivePlaybackStallReason.position,
            allowChange: true,
          ),
          LiveAdaptiveQualityAction.none,
        );
      }
      final watch = LiveLineObservation(p.keyOf(root)!)
        ..opened()
        ..ready();
      p.selector.record(watch.finish(failure: true));
      expect(p.selector.snapshots().single.coolingDown, isTrue);
      p.pin(null);
      expect(p.order().first, isNot(same(root)));
    },
  );

  test(
    'probe limits to four HTTP candidates and affects next selection only',
    () async {
      final p = policy()..configure();
      p.resolve(root);
      final probe = LiveLineProbe();
      final report = await probe.run(
        p,
        current: () => true,
        measure: (item, token) async => LiveAdaptiveProbeResult(
          candidate: item,
          opened: true,
          openDuration: Duration(
            milliseconds: item.value == alternate ? 30 : 1000,
          ),
        ),
      );
      expect(report.results.length, 4);
      expect(report.skipped, 1);
      expect(p.order().first, same(alternate));
      expect(p.candidates.first.value, same(root));
      expect(
        LiveLineProbe.supports(
          const LiveMedia(url: 'rtmp://media.invalid/feed'),
        ),
        isFalse,
      );
      expect(
        LiveLineProbe.supports(const LiveMedia(url: 'file:///clip')),
        isFalse,
      );
    },
  );

  test(
    'cancellation and revoked permission discard in-flight measurements',
    () async {
      for (final loseAccess in [false, true]) {
        final p = policy()..configure();
        p.resolve(root);
        final probe = LiveLineProbe();
        var current = true;
        final pending = Completer<void>();
        var calls = 0;
        final result = probe.run(
          p,
          current: () => current,
          measure: (item, token) async {
            calls++;
            await pending.future;
            return LiveAdaptiveProbeResult(candidate: item, opened: true);
          },
        );
        if (loseAccess) {
          current = false;
        } else {
          probe.cancel();
        }
        pending.complete();
        await result;
        expect(calls, 1);
        expect(p.selector.snapshots(), isEmpty);
        expect(probe.running, isFalse);
      }
    },
  );

  test(
    'overlapping routes share one listener and late stop cannot detach the new owner',
    () async {
      final network = _Network();
      final binding = LiveNetworkBinding(info: network);
      final first = <LiveNetworkStatus>[];
      final second = <LiveNetworkStatus>[];
      await binding.listen(first.add);
      await binding.listen(second.add);
      expect(network.starts, 1);
      await binding.remove(first.add);
      expect(network.stops, 0);
      final stop = binding.remove(second.add);
      final next = <LiveNetworkStatus>[];
      final pending = binding.listen(next.add);
      network.listeners.first(const LiveNetworkStatus.unknown());
      expect(next, isEmpty);
      network.stopping.complete();
      await stop;
      await pending;
      expect(network.starts, 2);
      expect(next, [mobile]);
      network.listeners.first(const LiveNetworkStatus.unknown());
      expect(next, [mobile]);
      await binding.remove(next.add);
      expect(network.stops, 2);
    },
  );

  test(
    'network callbacks and newer reads supersede stale foreground reads',
    () async {
      final network = _Network();
      final binding = LiveNetworkBinding(info: network);
      final values = <LiveNetworkStatus>[];
      const wifi = LiveNetworkStatus(
        type: LiveNetworkType.wifi,
        connected: true,
      );
      await binding.listen(values.add);
      final first = network.reading = Completer<LiveNetworkStatus>();
      final pending = binding.refresh();
      network.listeners.single(wifi);
      first.complete(mobile);
      await pending;
      expect(values, [mobile, wifi]);
      final second = network.reading = Completer<LiveNetworkStatus>();
      final old = binding.refresh();
      network.reading = null;
      await binding.refresh();
      second.complete(wifi);
      await old;
      expect(values, [mobile, wifi, mobile]);
      network.stopping.complete();
      await binding.remove(values.add);
    },
  );
}
