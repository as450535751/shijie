import 'package:duanju_app/ui/live/live_playback_watchdog.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a live stall triggers recovery but a deliberate pause does not', () {
    final watchdog = LivePlaybackWatchdog();
    LivePlaybackHealth sample(int time, int position, {bool active = true}) =>
        watchdog.sample(
          Duration(seconds: time),
          Duration(seconds: position),
          active: active,
        );
    expect(sample(0, 8), LivePlaybackHealth.monitoring);
    expect(sample(19, 8), LivePlaybackHealth.monitoring);
    expect(sample(20, 8), LivePlaybackHealth.stalled);
    expect(sample(60, 8, active: false), LivePlaybackHealth.monitoring);
    expect(sample(62, 8), LivePlaybackHealth.monitoring);
  });

  test('continuous buffering has its own timeout and recovers cleanly', () {
    final watchdog = LivePlaybackWatchdog(
      stallLimit: const Duration(seconds: 10),
      bufferingLimit: const Duration(seconds: 8),
    );
    expect(
      watchdog.sample(
        Duration.zero,
        Duration.zero,
        active: true,
        buffering: true,
      ),
      LivePlaybackHealth.monitoring,
    );
    expect(
      watchdog.sample(
        const Duration(seconds: 7),
        Duration.zero,
        active: true,
        buffering: true,
      ),
      LivePlaybackHealth.monitoring,
    );
    expect(
      watchdog.sample(
        const Duration(seconds: 8),
        Duration.zero,
        active: true,
        buffering: true,
      ),
      LivePlaybackHealth.stalled,
    );
    expect(watchdog.lastStallReason, LivePlaybackStallReason.buffering);
    expect(
      watchdog.sample(const Duration(seconds: 9), Duration.zero, active: true),
      LivePlaybackHealth.monitoring,
    );
    expect(
      watchdog.sample(const Duration(seconds: 17), Duration.zero, active: true),
      LivePlaybackHealth.monitoring,
    );
    expect(
      watchdog.sample(const Duration(seconds: 19), Duration.zero, active: true),
      LivePlaybackHealth.stalled,
    );
    expect(watchdog.lastStallReason, LivePlaybackStallReason.position);
  });

  test('inactive samples reset both buffering and position timers', () {
    final watchdog = LivePlaybackWatchdog(
      stallLimit: const Duration(seconds: 5),
      bufferingLimit: const Duration(seconds: 5),
    );
    watchdog.sample(
      Duration.zero,
      const Duration(seconds: 10),
      active: true,
      buffering: true,
    );
    expect(
      watchdog.sample(
        const Duration(seconds: 20),
        const Duration(seconds: 10),
        active: false,
        buffering: true,
      ),
      LivePlaybackHealth.monitoring,
    );
    expect(
      watchdog.sample(
        const Duration(seconds: 24),
        const Duration(seconds: 10),
        active: true,
      ),
      LivePlaybackHealth.monitoring,
    );
    expect(
      watchdog.sample(
        const Duration(seconds: 25),
        const Duration(seconds: 10),
        active: true,
      ),
      LivePlaybackHealth.stalled,
    );
  });

  test('sustained progress clears the retry budget', () {
    final watchdog = LivePlaybackWatchdog();
    var health = LivePlaybackHealth.monitoring;
    for (var i = 0; i <= 62; i += 2) {
      health = watchdog.sample(
        Duration(seconds: i),
        Duration(seconds: i),
        active: true,
      );
    }
    expect(health, LivePlaybackHealth.stable);
  });
}
