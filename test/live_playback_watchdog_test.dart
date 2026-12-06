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
