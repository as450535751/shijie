import 'package:duanju_app/ui/live/adaptive/live_adaptive.dart';
import 'package:duanju_app/ui/live/live_playback_watchdog.dart';
import 'package:flutter_test/flutter_test.dart';

final _levels = [
  const LiveAdaptiveQualityLevel(id: '360p', label: '360p', rank: 1),
  const LiveAdaptiveQualityLevel(id: '720p', label: '720p', rank: 2),
  const LiveAdaptiveQualityLevel(id: '1080p', label: '1080p', rank: 3),
];

void main() {
  final start = DateTime.utc(2026, 12, 29);

  test(
    'repeated stalls downgrade once and a stable window upgrades to the cap',
    () {
      final controller = LiveAdaptiveQualityController(
        levels: _levels,
        qualityCapId: '1080p',
        stableWindow: const Duration(seconds: 10),
        switchCooldown: const Duration(seconds: 5),
      );
      controller.setCurrent('1080p');
      expect(
        controller
            .observe(
              LivePlaybackHealth.stalled,
              at: start,
              reason: LivePlaybackStallReason.position,
            )
            .action,
        LiveAdaptiveQualityAction.none,
      );
      final downgrade = controller.observe(
        LivePlaybackHealth.stalled,
        at: start.add(const Duration(seconds: 2)),
        reason: LivePlaybackStallReason.buffering,
      );
      expect(downgrade.action, LiveAdaptiveQualityAction.downgrade);
      expect(downgrade.target?.id, '720p');
      expect(
        controller
            .observe(
              LivePlaybackHealth.stalled,
              at: start.add(const Duration(seconds: 3)),
            )
            .action,
        LiveAdaptiveQualityAction.none,
      );
      expect(
        controller
            .observe(
              LivePlaybackHealth.stable,
              at: start.add(const Duration(seconds: 8)),
            )
            .action,
        LiveAdaptiveQualityAction.none,
      );
      final upgrade = controller.observe(
        LivePlaybackHealth.stable,
        at: start.add(const Duration(seconds: 20)),
      );
      expect(upgrade.action, LiveAdaptiveQualityAction.upgrade);
      expect(upgrade.target?.id, '1080p');
    },
  );

  test('manual quality cap prevents automatic upgrade above the cap', () {
    final controller = LiveAdaptiveQualityController(
      levels: _levels,
      qualityCapId: '720p',
      stableWindow: const Duration(seconds: 1),
      switchCooldown: Duration.zero,
    );
    controller.setCurrent('360p');
    controller.observe(LivePlaybackHealth.stable, at: start);
    final decision = controller.observe(
      LivePlaybackHealth.stable,
      at: start.add(const Duration(seconds: 2)),
    );
    expect(decision.action, LiveAdaptiveQualityAction.upgrade);
    expect(decision.target?.id, '720p');
    final held = controller.observe(
      LivePlaybackHealth.stable,
      at: start.add(const Duration(seconds: 4)),
    );
    expect(held.action, LiveAdaptiveQualityAction.none);
  });
}
