import 'package:duanju_app/playback_preferences.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'swipe seek defaults to ten minutes and retains saved legacy levels',
    () {
      expect(const PlaybackPreferences().swipeSeekSpan, 600000);
      expect(PlaybackPreferences.fromJson(const {}).swipeSeekSpan, 600000);
      expect(
        PlaybackPreferences.fromJson(const {
          'swipeSeekSpan': 240000,
        }).swipeSeekSpan,
        240000,
      );
    },
  );

  test('the one-hour swipe seek level survives preferences round trip', () {
    final settings = const PlaybackPreferences().copyWith(
      swipeSeekSpan: 3600000,
    );
    expect(swipeSeekSpans.last, settings.swipeSeekSpan);
    expect(
      PlaybackPreferences.fromJson(settings.toJson()).swipeSeekSpan,
      settings.swipeSeekSpan,
    );
  });
}
