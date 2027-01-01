import 'dart:ui' show AppLifecycleState;

import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_session.dart';
import 'package:duanju_app/playback_visibility.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_player.dart';
import 'support/fakes.dart';

const _shown = (visible: true, minimized: false);
const _minimized = (visible: true, minimized: true);
const _hidden = (visible: false, minimized: false);
const _local = PlaybackPlan(
  url: 'file:///test/episode.mp4',
  session: 'local',
  local: true,
);
const _online = PlaybackPlan(
  url: 'https://media.test/episode.m3u8',
  session: 'online',
);

Future<PlaybackSession> _session(PlaybackPlan plan) async {
  final session = PlaybackSession(
    repository: FakeRepository(),
    store: await openStore(),
    detail: dramaDetail(drama('visibility'), count: 1),
    player: FakePlayer(),
    index: 0,
    initialPlan: plan,
  );
  addTearDown(session.dispose);
  return session;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('without a native window the Flutter visibility rules still apply', () {
    const visibility = PlaybackVisibility();
    expect(visibility.isVisible(null), isFalse);
    expect(visibility.isVisible(AppLifecycleState.detached), isFalse);
    expect(visibility.isVisible(AppLifecycleState.hidden), isFalse);
    expect(visibility.isVisible(AppLifecycleState.paused), isFalse);
    expect(visibility.isVisible(AppLifecycleState.inactive), isTrue);
    expect(visibility.isVisible(AppLifecycleState.resumed), isTrue);
  });

  for (final plan in [_local, _online]) {
    test('visible window preserves ${plan.session} playback', () async {
      var window = _shown;
      final visibility = PlaybackVisibility(readWindow: () => window);
      final session = await _session(plan);
      session.start(0);
      session.setForeground(visibility.isVisible(null));
      session.setForeground(visibility.isVisible(AppLifecycleState.detached));
      session.setForeground(visibility.isVisible(AppLifecycleState.hidden));
      await pumpEventQueue();

      expect(session.ready, isTrue);
      expect(session.local, plan.local);
      expect(session.paused, isFalse);
      expect(session.player.state.playing, isTrue);

      session.setPlaying(false);
      window = _minimized;
      session.setForeground(visibility.isVisible(AppLifecycleState.hidden));
      window = _shown;
      session.setForeground(visibility.isVisible(AppLifecycleState.resumed));
      expect(session.paused, isTrue);
      expect(session.player.state.playing, isFalse);
      session.setPlaying(true);
      await pumpEventQueue();
      expect(session.player.state.playing, isTrue);
    });
  }

  for (final background in [false, true]) {
    test('hide and minimize respect background playback=$background', () async {
      var window = _shown;
      final visibility = PlaybackVisibility(readWindow: () => window);
      final session = await _session(_local);
      await pumpEventQueue();
      await session.setBackgroundPlayback(background);

      for (final away in [_minimized, _hidden]) {
        window = away;
        session.setForeground(visibility.isVisible(AppLifecycleState.inactive));
        expect(session.player.state.playing, background);
        window = _shown;
        session.setForeground(visibility.isVisible(AppLifecycleState.hidden));
        expect(session.player.state.playing, background);
        session.setPlaying(true);
        await pumpEventQueue();
        expect(session.player.state.playing, isTrue);
      }
    });
  }
}
