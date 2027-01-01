import 'package:duanju_app/ui/live/adaptive/live_adaptive.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the three modes expose different buffering policies', () {
    final fastest = LiveAdaptiveBufferPolicy.forMode(LiveAdaptiveMode.fastest);
    final balanced = LiveAdaptiveBufferPolicy.forMode(
      LiveAdaptiveMode.balanced,
    );
    final stable = LiveAdaptiveBufferPolicy.forMode(LiveAdaptiveMode.stable);

    expect(fastest.cacheDuration, lessThan(balanced.cacheDuration));
    expect(balanced.cacheDuration, lessThan(stable.cacheDuration));
    expect(fastest.demuxerMaxBytes, lessThan(stable.demuxerMaxBytes));
    expect(
      fastest.playerProperties['cache-secs'],
      isNot(stable.playerProperties['cache-secs']),
    );
  });

  test('settings only persist safe adaptive preferences', () {
    const settings = LiveAdaptiveSettings(
      mode: LiveAdaptiveMode.stable,
      pinnedLineKey: 'line:2',
      qualityCapId: '720p',
      autoQuality: false,
    );
    final encoded = settings.toJson();
    expect(encoded, {
      'mode': 'stable',
      'autoQuality': false,
      'pinnedLineKey': 'line:2',
      'qualityCapId': '720p',
    });
    expect(
      encoded.values.whereType<String>(),
      isNot(contains(contains('://'))),
    );
    expect(
      LiveAdaptiveSettings.fromJson(encoded).mode,
      LiveAdaptiveMode.stable,
    );
    expect(
      LiveAdaptiveSettings.fromJson({
        'mode': 'fastest',
        'pinnedLineKey': 'https://secret.example/stream',
      }).pinnedLineKey,
      isNull,
    );
  });

  test('menu marks automatic restore unavailable without a pinned line', () {
    final menu = LiveAdaptivePolicy(const LiveAdaptiveSettings()).menu;
    final restore = menu.firstWhere(
      (item) => item.action == LiveAdaptiveMenuAction.restoreAutomaticLine,
    );
    expect(restore.enabled, isFalse);
    expect(restore.selected, isTrue);
  });
}
