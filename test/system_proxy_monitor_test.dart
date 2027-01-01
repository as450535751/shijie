import 'dart:async';
import 'dart:ui' show AppLifecycleState;

import 'package:duanju_app/resource_settings.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  const device = MethodChannel('duanju/device');
  const network = MethodChannel('duanju/network');
  const codec = StandardMethodCodec();

  Future<void> notify([String channel = 'duanju/network']) =>
      messenger.handlePlatformMessage(
        channel,
        codec.encodeMethodCall(const MethodCall('changed')),
        null,
      );

  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.android);
  tearDown(() {
    SystemProxyMonitor.stop();
    messenger.setMockMethodCallHandler(device, null);
    messenger.setMockMethodCallHandler(network, null);
    debugDefaultTargetPlatformOverride = null;
  });

  for (final platform in [TargetPlatform.iOS, TargetPlatform.macOS]) {
    test('$platform startup waits for the first proxy update', () async {
      debugDefaultTargetPlatformOverride = platform;
      final update = Completer<bool>();
      final calls = <String>[];
      messenger.setMockMethodCallHandler(device, (call) async {
        calls.add(call.method);
        return {'pac': true};
      });
      final started = SystemProxyMonitor.start((proxy) async {
        calls.add('update:${proxy['pac']}');
        return update.future;
      }, resetNetwork: (reason) async => calls.add(reason));
      unawaited(started.then((_) => calls.add('ready')));
      await pumpEventQueue();
      expect(calls, ['systemProxy', 'update:true']);
      update.complete(false);
      await started;
      expect(calls, ['systemProxy', 'update:true', 'ready']);
    });
  }

  test('startup is bounded and a superseded read is ignored', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final first = Completer<Map<String, dynamic>>();
    var reads = 0;
    messenger.setMockMethodCallHandler(
      device,
      (_) async => ++reads == 1 ? first.future : {'seq': reads},
    );
    final reset = Completer<String>();
    final updates = <int>[];
    await SystemProxyMonitor.start(
      (proxy) async {
        updates.add(proxy['seq'] as int);
        return false;
      },
      resetNetwork: (reason) async => reset.complete(reason),
    ).timeout(const Duration(seconds: 2));
    expect(reads, 1);
    await notify();
    first.complete({'seq': 1});
    expect(
      await reset.future.timeout(const Duration(seconds: 2)),
      'network_changed',
    );
    expect(updates, [2]);
  });

  test('Android coalesces network and proxy changes into one reset', () async {
    var reads = 0;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(network, (call) async {
      calls.add(call.method);
      return null;
    });
    messenger.setMockMethodCallHandler(device, (_) async => {'seq': ++reads});
    await SystemProxyMonitor.start(
      (proxy) async {
        calls.add('update:${proxy['seq']}');
        return proxy['seq'] == 2;
      },
      resetNetwork: (reason) async => calls.add(reason),
      networkChanged: ({required background}) async =>
          calls.add('background:$background'),
    );
    expect(calls, ['start', 'update:1']);
    calls.clear();
    await notify('duanju/system_proxy');
    await notify();
    await Future<void>.delayed(const Duration(milliseconds: 350));
    expect(calls, ['update:2', 'background:false']);
    calls.clear();
    await notify();
    await Future<void>.delayed(const Duration(milliseconds: 350));
    expect(calls, ['update:3', 'network_changed', 'background:false']);
  });

  for (final platform in [
    TargetPlatform.windows,
    TargetPlatform.linux,
    TargetPlatform.macOS,
  ]) {
    test('$platform keeps listening while visible but unfocused', () async {
      debugDefaultTargetPlatformOverride = platform;
      final calls = <String>[];
      messenger.setMockMethodCallHandler(device, (call) async {
        calls.add(call.method);
        return {};
      });
      await SystemProxyMonitor.start(
        (_) async => false,
        resetNetwork: (reason) async => calls.add(reason),
      );
      final proxyRead = [if (platform == TargetPlatform.macOS) 'systemProxy'];
      expect(calls, proxyRead);
      calls.clear();
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(calls, proxyRead);
      calls.clear();
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await notify();
      await notify();
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(calls, [...proxyRead, 'network_changed']);
      calls.clear();
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(calls, [...proxyRead, 'resumed']);
    });
  }

  test('a change during update or reset needs a fresh pass', () async {
    var reads = 0;
    final calls = <String>[];
    final updating = Completer<bool>();
    final resetting = Completer<void>();
    SystemProxyMonitor.startForTesting(
      (proxy) async {
        calls.add('update:${proxy['seq']}');
        if (proxy['seq'] == 2) return updating.future;
        return false;
      },
      readProxy: () async => {'seq': ++reads},
      resetNetwork: (reason) async {
        calls.add(reason);
        await resetting.future;
      },
    );
    await pumpEventQueue();
    await notify();
    await pumpEventQueue();
    await notify();
    await pumpEventQueue();
    expect(calls, ['update:1', 'update:2']);
    updating.complete(true);
    await pumpEventQueue();
    expect(calls, ['update:1', 'update:2', 'update:3', 'network_changed']);
    await notify();
    await pumpEventQueue();
    expect(reads, 3);
    resetting.complete();
    await pumpEventQueue();
    expect(calls.skip(4), ['update:4', 'network_changed']);
  });

  test('background keeps download checks and defers network reset', () async {
    final pending = Completer<Map<String, dynamic>>();
    var reads = 0;
    final calls = <String>[];
    final monitor = SystemProxyMonitor.startForTesting(
      (proxy) async => calls.add('update:${proxy['seq']}'),
      readProxy: () async => ++reads == 1 ? pending.future : {'seq': reads},
      resetNetwork: (reason) async => calls.add(reason),
      networkChanged: ({required background}) async =>
          calls.add('background:$background'),
    );
    await notify();
    monitor.didChangeAppLifecycleState(AppLifecycleState.paused);
    await notify();
    await monitor.refresh();
    pending.complete({'seq': 1});
    await pumpEventQueue();
    expect(reads, 1);
    expect(calls, ['background:true']);
    monitor.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await pumpEventQueue();
    expect(calls.skip(1), ['update:2', 'network_changed', 'background:false']);
    monitor.didChangeAppLifecycleState(AppLifecycleState.hidden);
    monitor.didChangeAppLifecycleState(AppLifecycleState.resumed);
    monitor.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await pumpEventQueue();
    expect(calls.skip(4), ['update:3', 'resumed']);
  });

  test('failed proxy reads and updates still allow network reset', () async {
    var reads = 0;
    final calls = <String>[];
    SystemProxyMonitor.startForTesting(
      (proxy) async {
        calls.add('update');
        throw StateError('update');
      },
      readProxy: () async {
        if (++reads == 1) return null;
        if (reads == 2) throw StateError('read');
        return {};
      },
      resetNetwork: (reason) async => calls.add(reason),
    );
    await pumpEventQueue();
    await notify();
    await pumpEventQueue();
    await notify();
    await pumpEventQueue();
    expect(calls, ['network_changed', 'update', 'network_changed']);
  });
}
