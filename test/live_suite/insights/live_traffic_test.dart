import 'dart:async';

import 'package:duanju_app/ui/live/insights/live_insights_models.dart';
import 'package:duanju_app/ui/live/insights/live_insights_sampler.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _wifi = LiveNetworkStatus(
  type: LiveNetworkType.wifi,
  connected: true,
  metered: true,
);
const _mobile = LiveNetworkStatus(
  type: LiveNetworkType.cellular,
  connected: true,
  metered: false,
);

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const network = MethodChannel('duanju/live_network');
  const device = MethodChannel('duanju/device');
  late DateTime now;
  late LiveTrafficReading reading;

  setUp(() {
    now = DateTime.utc(2026);
    reading = const LiveTrafficReading.rate(100);
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(network, null);
    messenger.setMockMethodCallHandler(device, null);
    debugDefaultTargetPlatformOverride = null;
  });

  LiveInsightsSampler sampler({LiveNetworkReader? networkReader}) {
    final result = LiveInsightsSampler(
      playbackReader: () async => LivePlaybackReading(sampledAt: now),
      trafficReader: () async => reading,
      networkReader: networkReader,
      networkRefreshInterval: const Duration(seconds: 1),
      clock: () => now,
    );
    addTearDown(result.dispose);
    return result;
  }

  Future<LiveInsightsState> tick(
    LiveInsightsSampler subject, {
    int seconds = 1,
  }) {
    now = now.add(Duration(seconds: seconds));
    return subject.sample(force: true);
  }

  test('session counts only stable Wi-Fi and mobile counter deltas', () async {
    final subject = sampler()..updateNetwork(_wifi);
    reading = const LiveTrafficReading(totalBytes: 5000);
    final first = await tick(subject);
    expect(first.sessionBytes, 0);
    expect(first.mobileBytes, 0);
    expect(first.wifiBytes, 0);
    reading = const LiveTrafficReading(totalBytes: 5400);
    final wifi = await tick(subject);
    expect(wifi.wifiBytes, 400);
    expect(wifi.mobileBytes, 0);
    subject.updateNetwork(_mobile);
    expect(subject.state.wifiBytes, 400);
    reading = const LiveTrafficReading(totalBytes: 5470);
    final switched = await tick(subject);
    expect(switched.sessionBytes, 470);
    expect(switched.mobileBytes, 0);
    expect(switched.unclassifiedBytes, 70);
    reading = const LiveTrafficReading(totalBytes: 5600);
    final result = (await tick(subject)).withNetwork(_wifi);
    expect(result.trafficSource, LiveMetricSource.exact);
    expect(result.sessionBytes, 600);
    expect(result.mobileBytes, 130);
    expect(result.wifiBytes, 400);
    expect(result.unclassifiedBytes, 70);
    expect(result.speedBytesPerSecond, 130);
  });

  test(
    'rate integration splits by transport, independent of metering',
    () async {
      var status = _mobile;
      final subject = sampler(networkReader: () async => status);
      final first = await tick(subject);
      expect(first.sessionBytes, isNull);
      expect(first.mobileBytes, isNull);
      reading = const LiveTrafficReading.rate(300);
      final mobile = await tick(subject, seconds: 2);
      expect(mobile.sessionBytes, 400);
      expect(mobile.mobileBytes, 400);
      expect(mobile.wifiBytes, 0);
      status = _wifi;
      final changed = await tick(subject);
      expect(changed.sessionBytes, 700);
      expect(changed.unclassifiedBytes, 300);
      reading = const LiveTrafficReading.rate(50);
      final result = await tick(subject);
      expect(result.trafficSource, LiveMetricSource.estimated);
      expect(result.sessionBytes, 875);
      expect(result.mobileBytes, 400);
      expect(result.wifiBytes, 175);
      expect(result.unclassifiedBytes, 300);
    },
  );

  test(
    'a quick return to Wi-Fi still leaves the interval unassigned',
    () async {
      final subject = sampler()..updateNetwork(_wifi);
      await tick(subject);
      await tick(subject);
      subject.updateNetwork(_mobile);
      subject.updateNetwork(_wifi);
      final result = await tick(subject);
      expect(result.sessionBytes, 200);
      expect(result.wifiBytes, 100);
      expect(result.mobileBytes, 0);
      subject.updateNetwork(
        const LiveNetworkStatus(
          type: LiveNetworkType.wifi,
          connected: true,
          screenOff: true,
        ),
      );
      expect((await tick(subject)).wifiBytes, 200);
    },
  );

  test(
    'unknown, VPN, other networks and disconnection count only once',
    () async {
      final subject = sampler();
      await tick(subject);
      for (final status in [
        const LiveNetworkStatus.unknown(),
        const LiveNetworkStatus(type: LiveNetworkType.vpn, connected: true),
        const LiveNetworkStatus(
          type: LiveNetworkType.ethernet,
          connected: true,
        ),
        const LiveNetworkStatus(type: LiveNetworkType.other, connected: true),
        const LiveNetworkStatus(
          type: LiveNetworkType.offline,
          connected: false,
        ),
        const LiveNetworkStatus(
          type: LiveNetworkType.cellular,
          connected: false,
        ),
        const LiveNetworkStatus(type: LiveNetworkType.wifi, connected: false),
      ]) {
        subject.updateNetwork(status);
        await tick(subject);
        final result = await tick(subject);
        expect(result.mobileBytes, isNull);
        expect(result.wifiBytes, isNull);
        expect(result.unclassifiedBytes, result.sessionBytes);
      }
      expect(subject.state.sessionBytes, 1400);
      subject.updateNetwork(_wifi);
      await tick(subject);
      final known = await tick(subject);
      expect(known.sessionBytes, 1600);
      expect(known.wifiBytes, 100);
      expect(known.unclassifiedBytes, 1500);
    },
  );

  test(
    'a stale poll cannot overwrite a network switch during a read',
    () async {
      final pending = Completer<LiveNetworkStatus>();
      var status = Future.value(_wifi);
      final subject = sampler(networkReader: () => status);
      await tick(subject);
      await tick(subject);
      status = pending.future;
      final inFlight = tick(subject);
      subject.updateNetwork(_mobile);
      pending.complete(_wifi);
      final changed = await inFlight;
      expect(changed.network, _mobile);
      expect(changed.unclassifiedBytes, 100);
      status = Future.value(_mobile);
      final firstMobile = await tick(subject);
      expect(firstMobile.mobileBytes, 0);
      expect(firstMobile.unclassifiedBytes, 200);
      final stable = await tick(subject);
      expect(stable.mobileBytes, 100);
      expect(stable.wifiBytes, 100);
      expect(stable.sessionBytes, 400);
    },
  );

  test('a late result cannot credit a different channel', () async {
    final pending = Completer<LiveNetworkStatus>();
    var status = Future.value(_mobile);
    final subject = sampler(networkReader: () => status);
    await tick(subject);
    await tick(subject);
    status = pending.future;
    final old = tick(subject);
    subject.reset(sessionKey: 'new');
    status = Future.value(_wifi);
    await tick(subject);
    await tick(subject);
    pending.complete(_mobile);
    await old;
    expect(subject.state.network, _wifi);
    expect(subject.state.sessionBytes, 100);
    expect(subject.state.wifiBytes, 100);
    expect(subject.state.mobileBytes, 0);
  });

  test('exact counters after a gap preserve the unattributed delta', () async {
    final subject = sampler()..updateNetwork(_wifi);
    reading = const LiveTrafficReading(totalBytes: 25);
    await tick(subject);
    reading = const LiveTrafficReading(totalBytes: 125);
    await tick(subject);
    reading = const LiveTrafficReading.unavailable();
    await tick(subject);
    reading = const LiveTrafficReading(totalBytes: 225);
    final resumed = await tick(subject);
    expect(resumed.speedBytesPerSecond, isNull);
    expect(resumed.wifiBytes, 100);
    expect(resumed.unclassifiedBytes, 100);
    reading = const LiveTrafficReading(totalBytes: 325);
    final current = await tick(subject);
    expect(current.sessionBytes, 300);
    expect(current.mobileBytes, 0);
    expect(current.wifiBytes, 200);
  });

  test('a missing rate or long sampling gap never extrapolates', () async {
    final subject = sampler()..updateNetwork(_mobile);
    await tick(subject);
    await tick(subject);
    for (final invalid in [
      const LiveTrafficReading.unavailable(),
      const LiveTrafficReading.rate(double.nan),
      const LiveTrafficReading.rate(-1),
    ]) {
      reading = invalid;
      final result = await tick(subject);
      expect(result.sessionBytes, isNull);
      expect(result.mobileBytes, isNull);
      expect(result.wifiBytes, isNull);
    }
    reading = const LiveTrafficReading.rate(100);
    expect((await tick(subject)).mobileBytes, 100);
    expect((await tick(subject, seconds: 20)).mobileBytes, 100);
    final resumed = await tick(subject);
    expect(resumed.mobileBytes, 200);
    expect(resumed.sessionBytes, 200);
  });

  test(
    'rollback, measurement change and new sessions clear all buckets',
    () async {
      final subject = sampler()..updateNetwork(_mobile);
      reading = const LiveTrafficReading(totalBytes: 500);
      await tick(subject);
      reading = const LiveTrafficReading(totalBytes: 700);
      expect((await tick(subject)).mobileBytes, 200);
      reading = const LiveTrafficReading(totalBytes: 40);
      final rolledBack = await tick(subject);
      expect(rolledBack.sessionBytes, 0);
      expect(rolledBack.mobileBytes, 0);
      expect(rolledBack.wifiBytes, 0);
      reading = const LiveTrafficReading(totalBytes: 140);
      await tick(subject);
      reading = const LiveTrafficReading.rate(10);
      expect((await tick(subject)).mobileBytes, isNull);
      expect((await tick(subject)).mobileBytes, 10);
      reading = const LiveTrafficReading(totalBytes: 1234);
      expect((await tick(subject)).mobileBytes, 0);
      reading = const LiveTrafficReading(totalBytes: 1244);
      await tick(subject);
      subject.reset(sessionKey: 'next');
      expect(subject.state.sessionBytes, isNull);
      expect(subject.state.mobileBytes, isNull);
      expect((await tick(subject)).mobileBytes, 0);
    },
  );

  test(
    'rounding fractional samples keeps the split within the total',
    () async {
      final subject = sampler()..updateNetwork(_wifi);
      reading = const LiveTrafficReading.rate(0.65);
      await tick(subject);
      for (var i = 0; i < 100; i++) {
        if (i % 10 == 0) subject.updateNetwork(i % 20 == 0 ? _wifi : _mobile);
        final result = await tick(subject);
        expect(result.unclassifiedBytes, greaterThanOrEqualTo(0));
        expect(
          result.wifiBytes! + result.mobileBytes!,
          lessThanOrEqualTo(result.sessionBytes!),
        );
      }
      expect(subject.state.sessionBytes, 65);
    },
  );

  test(
    'Android reads the initial and reconnected network without a push',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      var kind = 'wifi';
      final calls = <String>[];
      messenger.setMockMethodCallHandler(network, (call) async {
        calls.add(call.method);
        return {'kind': kind, 'connected': true, 'monitorsNetwork': true};
      });
      final subject = sampler()..start(sessionKey: 'first');
      await subject.sample(force: true);
      expect(calls, ['current']);
      expect((await tick(subject)).wifiBytes, 100);
      subject.stop();
      kind = 'cellular';
      now = now.add(const Duration(minutes: 1));
      subject.start(sessionKey: 'first');
      await subject.sample(force: true);
      expect(subject.state.network.isCellular, isTrue);
      final resumed = await tick(subject);
      expect(resumed.sessionBytes, 200);
      expect(resumed.mobileBytes, 100);
      expect(resumed.wifiBytes, 100);
      subject.start(sessionKey: 'second');
      expect(subject.state.mobileBytes, isNull);
      await tick(subject);
      final next = await tick(subject);
      expect(next.mobileBytes, 100);
      expect(next.wifiBytes, 0);
      expect(calls.toSet(), {'current'});
    },
  );

  test('a negative iOS Wi-Fi flag never identifies mobile data', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    var wifi = false;
    messenger.setMockMethodCallHandler(device, (call) async {
      expect(call.method, 'usingWifi');
      return wifi;
    });
    final subject = sampler()..start(sessionKey: 'first');
    await subject.sample(force: true);
    final unknown = await tick(subject);
    expect(unknown.sessionBytes, 100);
    expect(unknown.mobileBytes, isNull);
    expect(unknown.wifiBytes, isNull);
    wifi = true;
    await tick(subject);
    final known = await tick(subject);
    expect(known.wifiBytes, 100);
    expect(known.mobileBytes, isNull);
    expect(known.unclassifiedBytes, 200);
    final panelState = known.withNetwork(const LiveNetworkStatus.unknown());
    expect(panelState.displayNetwork.isWifi, isTrue);
    expect(panelState.displayNetwork.canIdentifyCellular, isFalse);
    wifi = false;
    await tick(subject);
    final disconnected = await tick(subject);
    expect(disconnected.mobileBytes, isNull);
    expect(disconnected.wifiBytes, 100);
    expect(disconnected.unclassifiedBytes, 400);
  });

  test('no platform network reader leaves both splits unavailable', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final subject = sampler()..start(sessionKey: 'first');
    await subject.sample(force: true);
    final result = await tick(subject);
    expect(result.sessionBytes, 100);
    expect(result.wifiBytes, isNull);
    expect(result.mobileBytes, isNull);
    expect(result.unclassifiedBytes, 100);
  });
}
