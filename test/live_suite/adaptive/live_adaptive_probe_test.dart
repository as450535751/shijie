import 'dart:async';

import 'package:duanju_app/ui/live/adaptive/live_adaptive.dart';
import 'package:flutter_test/flutter_test.dart';

LiveAdaptiveCandidate<String> _candidate(String key) =>
    LiveAdaptiveCandidate(key: key, value: key, qualityRank: 1, hasVideo: true);

void main() {
  test('probe is limited to allowed current-channel candidates', () async {
    final controller = LiveAdaptiveProbeController<String>(maxCandidates: 2);
    final events = <LiveAdaptiveProbeEventType>[];
    final report = await controller.run(
      channelKey: 'channel-a',
      candidates: [
        _candidate('one'),
        _candidate('blocked'),
        _candidate('three'),
      ],
      isAllowed: (candidate) => candidate.key != 'blocked',
      onEvent: (event) => events.add(event.type),
      probe: (candidate, token) async => LiveAdaptiveProbeResult(
        candidate: candidate,
        opened: !token.cancelled,
        openDuration: const Duration(milliseconds: 20),
      ),
    );
    expect(report.cancelled, isFalse);
    expect(report.results.map((item) => item.candidate.key), ['one', 'three']);
    expect(report.skipped, 1);
    expect(events, contains(LiveAdaptiveProbeEventType.finished));
  });

  test(
    'cancellation invalidates an in-flight probe and discards its result',
    () async {
      final controller = LiveAdaptiveProbeController<String>();
      final gate = Completer<void>();
      final run = controller.run(
        channelKey: 'channel-a',
        candidates: [_candidate('one')],
        isAllowed: (_) => true,
        probe: (candidate, token) async {
          await gate.future;
          expect(token.cancelled, isTrue);
          return LiveAdaptiveProbeResult(candidate: candidate, opened: true);
        },
      );
      await Future<void>.delayed(Duration.zero);
      expect(controller.running, isTrue);
      controller.cancel();
      gate.complete();
      final report = await run;
      expect(report.cancelled, isTrue);
      expect(report.results, isEmpty);
      expect(controller.running, isFalse);
    },
  );
}
