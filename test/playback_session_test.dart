import 'dart:async';
import 'dart:ui';

import 'package:duanju_app/app_device.dart';
import 'package:duanju_app/boss_key.dart';
import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_preferences.dart';
import 'package:duanju_app/playback_preloader.dart';
import 'package:duanju_app/playback_recovery.dart';
import 'package:duanju_app/playback_session.dart';
import 'package:flutter/services.dart' show MethodCall, StandardMethodCodec;
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

import 'support/fake_player.dart';
import 'support/fakes.dart';

class _PlaybackRepository extends FakeRepository {
  _PlaybackRepository({this.planBuilder});

  final PlaybackPlan Function(int episode, int session, int route)? planBuilder;
  final resolved = <({int episode, int quality})>[];
  final released = <String>[];
  final preloaded = <int>[];
  final warmed = <({String session, int seconds})>[];
  var fallbacks = 0;
  var resolveFailure = '';
  AppFailure? preloadFailure;
  var _sessions = 0;

  PlaybackPlan _plan({int episode = 0, int route = 0}) {
    _sessions++;
    if (planBuilder case final build?) {
      return build(episode, _sessions, route);
    }
    return PlaybackPlan(
      url: 'https://media.test/$_sessions.m3u8',
      decryptedUrl: 'https://media.test/$_sessions.m3u8?decrypt=1',
      session: 'session-$_sessions',
      routeIndex: route,
      routeCount: 2,
      quality: 1080,
      qualities: const [1080, 720],
    );
  }

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) async {
    resolved.add((episode: episode.number, quality: quality));
    if (resolveFailure.isNotEmpty) throw AppFailure(resolveFailure);
    return _plan(episode: episode.number);
  }

  @override
  Future<PlaybackPlan> fallback(PlaybackPlan current) async {
    fallbacks++;
    return _plan(route: current.routeIndex + 1);
  }

  @override
  Future<PlaybackPlan?> preload(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
  }) async {
    preloaded.add(episode.number);
    if (preloadFailure case final failure?) throw failure;
    return _plan(episode: episode.number);
  }

  @override
  Future<({int bytes, double seconds})> warmPlayback(
    PlaybackPlan plan, {
    required int targetSeconds,
    required String scope,
    required Future<void> cancelled,
  }) async {
    warmed.add((session: plan.session, seconds: targetSeconds));
    return (bytes: 2048, seconds: 8.0);
  }

  @override
  Future<void> release(String session) async => released.add(session);
}

class _EpisodePlaybackCacheRepository extends _PlaybackRepository {
  final cacheCalls = <(String, int)>[];
  final attachments = <(String, String)>[];

  @override
  Future<bool> startPlaybackCache(
    Drama drama,
    Episode episode,
    PlaybackPlan plan,
    String owner,
  ) async {
    cacheCalls.add(('start', episode.number));
    attachments.add((plan.session, owner));
    return true;
  }

  @override
  Future<String> controlPlaybackCache(
    Drama drama,
    Episode episode,
    String owner,
    String command,
  ) async {
    cacheCalls.add((command, episode.number));
    return '';
  }
}

class _PendingPlaybackCacheRepository extends _PlaybackRepository {
  final started = Completer<String>();
  final finish = Completer<bool>();

  @override
  Future<bool> startPlaybackCache(
    Drama drama,
    Episode episode,
    PlaybackPlan plan,
    String owner,
  ) {
    started.complete(plan.session);
    return finish.future;
  }
}

class _PendingPreparationRepository extends _PlaybackRepository {
  final started = Completer<void>();
  final finish = Completer<void>();
  final cancelledPreparation = Completer<void>();

  @override
  Future<PlaybackPlan?> preparePlayback(
    Drama drama,
    Episode episode, {
    required String scope,
    required Future<void> cancelled,
    int quality = 0,
    bool online = false,
  }) async {
    final plan = await preload(
      drama,
      episode,
      quality: quality,
      online: online,
    );
    unawaited(cancelled.then((_) => cancelledPreparation.complete()));
    started.complete();
    await finish.future;
    return plan;
  }
}

class _PendingQueueRepository extends _PlaybackRepository {
  final pinStarted = Completer<void>();
  final finishPin = Completer<void>();

  @override
  Future<void> pinPlayback(PlaybackPlan plan) async {
    if (plan.session != 'session-2') return;
    pinStarted.complete();
    await finishPin.future;
  }
}

class _SilentStandby extends FakePlayer {
  @override
  Future<void> play() async {}
}

class _PendingOpenPlayer extends FakePlayer {
  final opening = Completer<void>();
  final finishOpen = Completer<void>();

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    opening.complete();
    await finishOpen.future;
    await super.open(playable, play: play);
  }
}

final _show = drama('show', title: '测试剧');

class _BufferPlayer extends FakePlayer {
  final _buffer = StreamController<Duration>.broadcast(sync: true);
  final _playing = StreamController<bool>.broadcast(sync: true);
  final _completed = StreamController<bool>.broadcast(sync: true);
  final _position = StreamController<Duration>.broadcast(sync: true);
  final _duration = StreamController<Duration>.broadcast(sync: true);
  final _error = StreamController<String>.broadcast(sync: true);
  final _buffering = StreamController<bool>.broadcast(sync: true);

  late final PlayerStream _stream = PlayerStream(
    const Stream.empty(),
    _playing.stream,
    _completed.stream,
    _position.stream,
    _duration.stream,
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    _buffering.stream,
    const Stream.empty(),
    _buffer.stream,
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    _error.stream,
  );

  @override
  PlayerStream get stream => _stream;

  void emitBuffer(Duration buffer) {
    state = state.copyWith(buffer: buffer);
    _buffer.add(buffer);
  }

  @override
  void progress(Duration position, {Duration? duration}) {
    state = state.copyWith(
      position: position,
      duration: duration ?? state.duration,
    );
    if (duration != null) _duration.add(duration);
    _position.add(position);
  }

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    await super.open(playable, play: play);
    _playing.add(play);
  }
}

Future<(PlaybackSession, FakePlayer)> _open(
  _PlaybackRepository repository,
  LocalStore store, {
  int index = 0,
  double position = 0,
  DramaDetail? detail,
  FakePlayer? standby,
  Player Function()? createStandby,
  bool autoplay = true,
  bool exploration = false,
  FakeSeamlessPlatform? platform,
  PlaybackPlan? initialPlan,
  void Function()? onEpisodeCompleted,
}) async {
  final player = FakePlayer()..platform = platform;
  final session = PlaybackSession(
    repository: repository,
    store: store,
    detail: detail ?? dramaDetail(_show, count: 3),
    player: player,
    standby: standby,
    createStandby: createStandby,
    index: index,
    position: position,
    autoplay: autoplay,
    exploration: exploration,
    initialPlan: initialPlan,
    onEpisodeCompleted: onEpisodeCompleted,
  );
  addTearDown(() {
    if (_closed.add(session)) session.dispose();
  });
  await pumpEventQueue();
  return (session, player);
}

final _closed = <PlaybackSession>{};

void _close(PlaybackSession session) {
  _closed.add(session);
  session.dispose();
}

Duration _seconds(num value) => Duration(milliseconds: (value * 1000).round());

Future<void> _settle(FakePlayer player) async {
  player.state = player.state.copyWith(buffer: _seconds(80));
  player.progress(_seconds(60), duration: _seconds(100));
  await Future<void>.delayed(const Duration(milliseconds: 700));
  await pumpEventQueue();
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> sendBossKeyEvent(String name) =>
      binding.defaultBinaryMessenger.handlePlatformMessage(
        AppDevice.channel.name,
        const StandardMethodCodec().encodeMethodCall(MethodCall(name)),
        null,
      );

  for (final (name, startPaused, restoreEvent, resumes) in [
    (
      'boss key restores playback after the window returns to the foreground',
      false,
      'bossKeyRestored',
      true,
    ),
    (
      'boss key does not restart manually paused playback',
      true,
      'bossKeyRestored',
      false,
    ),
    (
      'showing the window without the boss key does not resume playback',
      false,
      'bossKeyShown',
      false,
    ),
  ]) {
    test(name, () async {
      final store = await openStore();
      final (session, player) = await _open(_PlaybackRepository(), store);
      await restoreBossKey();
      addTearDown(() async {
        await sendBossKeyEvent('bossKeyShown');
        AppDevice.channel.setMethodCallHandler(null);
      });
      expect(session.backgroundPlayback, isFalse);
      expect(player.state.playing, isTrue);
      player.progress(_seconds(15), duration: _seconds(100));
      if (startPaused) session.pause();

      await sendBossKeyEvent('bossKeyHidden');
      expect(player.state.playing, isFalse);
      session.setForeground(false);
      await sendBossKeyEvent(restoreEvent);
      expect(player.state.playing, isFalse);

      session.setForeground(true);
      await pumpEventQueue();
      expect(player.state.playing, resumes);
      expect(player.state.position, _seconds(15));
      expect(player.opened, hasLength(1));
    });
  }

  test('playback cache attaches before the first player read', () async {
    final store = await openStore();
    await store.setPlaybackPreferences(
      store.playbackPreferences.copyWith(downloadWhilePlaying: true),
    );
    final repository = _PendingPlaybackCacheRepository();
    final player = FakePlayer();
    final session = PlaybackSession(
      repository: repository,
      store: store,
      detail: dramaDetail(_show, count: 3),
      player: player,
      index: 0,
    );
    addTearDown(session.dispose);
    expect(await repository.started.future, 'session-1');
    expect(player.opened, isEmpty);
    repository.finish.complete(true);
    await pumpEventQueue();
    expect(player.opened, hasLength(1));
  });

  test(
    'enabling download in the player only starts the current episode',
    () async {
      final store = await openStore();
      final repository = _EpisodePlaybackCacheRepository();
      final (session, _) = await _open(repository, store);
      expect(session.downloadWhilePlaying, isFalse);
      expect(repository.cacheCalls, isEmpty);

      await session.setDownloadWhilePlaying(true);
      expect(session.downloadWhilePlaying, isTrue);
      expect(store.playbackPreferences.downloadWhilePlaying, isFalse);
      expect(repository.cacheCalls, [('start', 1)]);

      await session.play(1);
      await pumpEventQueue();
      expect(session.downloadWhilePlaying, isFalse);
      expect(repository.cacheCalls, [('start', 1), ('discard', 1)]);
    },
  );

  test(
    'disabling download in the player restores the global default on switch',
    () async {
      final store = await openStore();
      await store.setPlaybackPreferences(
        store.playbackPreferences.copyWith(downloadWhilePlaying: true),
      );
      final repository = _EpisodePlaybackCacheRepository();
      final (session, _) = await _open(repository, store);
      expect(session.downloadWhilePlaying, isTrue);

      await session.setDownloadWhilePlaying(false);
      expect(session.downloadWhilePlaying, isFalse);
      expect(store.playbackPreferences.downloadWhilePlaying, isTrue);

      await session.play(1);
      expect(session.downloadWhilePlaying, isTrue);
      expect(repository.cacheCalls, [
        ('start', 1),
        ('discard', 1),
        ('start', 2),
      ]);
    },
  );

  test('reopening the current episode keeps the download owner', () async {
    final store = await openStore();
    final repository = _EpisodePlaybackCacheRepository();
    final (session, _) = await _open(repository, store);
    await session.setDownloadWhilePlaying(true);

    await session.retry();
    expect(session.downloadWhilePlaying, isTrue);
    expect(repository.attachments.map((entry) => entry.$1), [
      'session-1',
      'session-2',
    ]);
    expect(
      repository.attachments.map((entry) => entry.$2).toSet(),
      hasLength(1),
    );
    expect(repository.cacheCalls, [('start', 1), ('start', 1)]);
  });

  test('a preloaded episode is specific to its playback route', () async {
    final repository = _PlaybackRepository();
    final preloader = PlaybackPreloader(repository);
    addTearDown(preloader.dispose);
    final first = Episode({'id': 'line-a', 'currentEpisode': 1}, 1);
    final alternate = Episode({'id': 'line-b', 'currentEpisode': 1}, 1);
    preloader.prepare(_show, first);
    await Future<void>.delayed(const Duration(milliseconds: 700));
    expect(preloader.ready, isTrue);
    expect(preloader.take(_show, alternate), isNull);
    expect(repository.released, ['session-1']);
  });

  test('blocked words saved elsewhere reach the playing session', () async {
    final store = await openStore();
    final (session, _) = await _open(_PlaybackRepository(), store);

    await store.setPlaybackPreferences(
      store.playbackPreferences.copyWith(danmakuWords: const ['剧透']),
    );
    expect(session.danmaku.blockedWords, ['剧透']);
  });

  test(
    'history threshold ignores a resume and seek until enough playback',
    () async {
      final store = await openStore();
      await store.saveWatch(watching(_show, episode: 1, position: 12));
      await store.setPlaybackPreferences(
        store.playbackPreferences.copyWith(minimumWatchHistorySeconds: 3),
      );
      final (session, player) = await _open(
        _PlaybackRepository(),
        store,
        index: 1,
        position: 30,
      );

      player.progress(_seconds(31), duration: _seconds(100));
      await session.seekTo(_seconds(60));
      player.progress(_seconds(61));
      await session.saveProgress();
      expect(store.watched(_show.id)?.episode, 1);
      expect(store.watched(_show.id)?.position, 12);

      player.progress(_seconds(62));
      await session.saveProgress();
      expect(store.watched(_show.id)?.episode, 2);
      expect(store.watched(_show.id)?.position, 62);
    },
  );

  test(
    'watch seconds auto-follow even when history is below threshold',
    () async {
      final store = await openStore();
      await store.setPlaybackPreferences(
        store.playbackPreferences.copyWith(
          autoFollow: true,
          autoFollowEpisodes: 0,
          autoFollowSeconds: 2,
          limitWatchHistory: true,
          minimumWatchHistorySeconds: 10,
        ),
      );
      final (session, player) = await _open(_PlaybackRepository(), store);
      player.progress(_seconds(1), duration: _seconds(100));
      await session.seekTo(_seconds(40));
      await pumpEventQueue();
      expect(store.isFavorite(_show.id), isFalse);

      player.progress(_seconds(41));
      await pumpEventQueue();
      await session.saveProgress();
      expect(store.isFavorite(_show.id), isTrue);
      expect(store.watched(_show.id), isNull);
    },
  );

  test(
    'distinct completions cross playback sessions and store restarts',
    () async {
      final store = await openStore();
      await store.setPlaybackPreferences(
        store.playbackPreferences.copyWith(
          autoAdvance: false,
          autoFollow: true,
          autoFollowEpisodes: 2,
          autoFollowSeconds: 0,
        ),
      );
      final (first, firstPlayer) = await _open(_PlaybackRepository(), store);
      firstPlayer.progress(_seconds(9), duration: _seconds(10));
      firstPlayer.finish();
      await first.saveProgress();
      expect(store.isFavorite(_show.id), isFalse);
      _close(first);

      final restored = await restartStore(store);
      final (replay, replayPlayer) = await _open(
        _PlaybackRepository(),
        restored,
      );
      replayPlayer.progress(_seconds(9), duration: _seconds(10));
      replayPlayer.finish();
      await replay.saveProgress();
      expect(restored.isFavorite(_show.id), isFalse);
      await replay.play(1);
      replayPlayer.progress(_seconds(9), duration: _seconds(10));
      replayPlayer.finish();
      await replay.saveProgress();
      await pumpEventQueue();
      expect(restored.isFavorite(_show.id), isTrue);
    },
  );

  test(
    'exit saves the latest position for a work with one episode per route',
    () async {
      final store = await openStore();
      await store.setPlaybackPreferences(
        store.playbackPreferences.copyWith(limitWatchHistory: false),
      );
      final movie = drama('movie', episodes: 2);
      await store.toggleFavorite(movie);
      final (session, player) = await _open(
        _PlaybackRepository(),
        store,
        index: 1,
        detail: DramaDetail(movie, [
          Episode({'title': '线路 A · 正片', 'currentEpisode': 1}, 1),
          Episode({'title': '线路 B · 正片', 'currentEpisode': 1}, 2),
        ]),
      );
      player.progress(_seconds(40), duration: _seconds(100));
      await session.saveProgress();

      player.progress(_seconds(45));
      final periodic = session.saveProgress(quiet: true);
      player.progress(_seconds(40));
      final exit = session.flushProgressOnExit();
      player.progress(_seconds(43));
      await session.saveProgress(quiet: true);
      await exit;
      await periodic;
      _close(session);

      final restored = await restartStore(store);
      final watch = restored.watched(movie.id)!;
      expect(restored.isFavorite(movie.id), isTrue);
      expect(watch.drama.episodes, 2);
      expect(watch.singleEpisode, isTrue);
      expect(watch.position, 40);
      expect(watch.duration, 100);
    },
  );

  test('opens the episode at the resume position and saves progress', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    await store.setPlaybackPreferences(
      store.playbackPreferences.copyWith(limitWatchHistory: false),
    );
    final (session, player) = await _open(
      repository,
      store,
      index: 1,
      position: 30,
    );

    expect(session.ready, isTrue);
    expect(session.episode.number, 2);
    expect(repository.resolved.single, (episode: 2, quality: 0));
    expect(player.opened.single.uri, 'https://media.test/1.m3u8');
    expect(player.opened.single.start, _seconds(30));
    expect(player.rates, [1.0]);
    expect(session.qualityLabel, '自动（1080P）');

    player.progress(_seconds(40), duration: _seconds(100));
    await session.saveProgress();
    final watch = store.watched(_show.id)!;
    expect(watch.episode, 2);
    expect(watch.position, 40);
    expect(watch.duration, 100);
  });

  test('a finished episode moves on to the next one', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    await store.setPlaybackPreferences(
      store.playbackPreferences.copyWith(limitWatchHistory: false),
    );
    final (session, player) = await _open(repository, store);

    player.progress(_seconds(99.5), duration: _seconds(100));
    player.finish();
    await pumpEventQueue();

    expect(session.index, 1);
    expect(session.completedWork, isNull);
    expect(session.ready, isTrue);
    expect(player.opened, hasLength(2));
    expect(player.opened.last.start, isNull);
    expect(repository.released, contains('session-1'));
    expect(store.watched(_show.id)!.episode, 1);
  });

  test('the last episode stops at its end instead of looping', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    await store.setPlaybackPreferences(
      store.playbackPreferences.copyWith(limitWatchHistory: false),
    );
    final (session, player) = await _open(repository, store, index: 2);

    player.progress(_seconds(99.5), duration: _seconds(100));
    player.finish();
    await pumpEventQueue();

    expect(session.index, 2);
    expect(player.opened, hasLength(1));
    expect(store.watched(_show.id)!.episode, 3);
  });

  test('a player error switches to the other route at the same spot', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    player.progress(_seconds(20), duration: _seconds(100));
    player.fail('connection reset by https://media.test/1.m3u8?token=x');
    await Future<void>.delayed(const Duration(milliseconds: 1000));
    await pumpEventQueue();

    expect(repository.fallbacks, 1);
    expect(repository.resolved, hasLength(1));
    expect(player.opened, hasLength(2));
    expect(player.opened.last.start, _seconds(20));
    expect(session.ready, isTrue);
    expect(repository.released, contains('session-1'));
  });

  test('a quality change is saved and reloads where it was', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    player.progress(_seconds(15), duration: _seconds(100));
    await session.setQuality(720);

    expect(store.playbackPreferences.quality, 720);
    expect(repository.resolved.last, (episode: 1, quality: 720));
    expect(player.opened.last.start, _seconds(15));
    expect(session.qualityLabel, '720P');
  });

  test('speed changes are saved and applied unless boosting', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    await session.setSpeed(1.5);
    expect(store.playbackPreferences.speed, 1.5);
    expect(player.rates.last, 1.5);

    session.beginBoost();
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(session.boosting, isTrue);
    expect(player.rates.last, 2);
    expect(session.endBoost(), isTrue);
    await pumpEventQueue();
    expect(player.rates.last, 1.5);
    expect(session.endBoost(), isFalse);
  });

  test('a volume change while paused flushes audio before resuming', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    player.progress(_seconds(12), duration: _seconds(100));
    session.togglePlayback();
    await pumpEventQueue();
    expect(player.state.playing, isFalse);

    await session.toggleMute();
    await pumpEventQueue();
    session.togglePlayback();
    await pumpEventQueue();
    expect(player.seeks, [_seconds(12)]);
    expect(player.state.playing, isTrue);

    session.togglePlayback();
    session.togglePlayback();
    await pumpEventQueue();
    expect(player.seeks, hasLength(1));
  });

  test(
    'resuming refreshes expiring credentials at the same position',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final plan = PlaybackPlan(
        url: 'https://media.test/expiring.m3u8',
        session: 'expiring',
        expiresAt: DateTime.now()
            .add(const Duration(seconds: 4))
            .millisecondsSinceEpoch,
      );
      final (session, player) = await _open(
        repository,
        store,
        exploration: true,
        initialPlan: plan,
      );
      player.progress(_seconds(37.25), duration: _seconds(120));
      session.pause();
      await pumpEventQueue();
      expect(session.paused, isTrue);
      expect(player.state.playing, isFalse);
      expect(player.opened.map((entry) => entry.uri), [plan.url]);
      expect(repository.resolved, isEmpty);

      session.togglePlayback();
      await pumpEventQueue();
      expect(session.index, 0);
      expect(player.opened.last.start, _seconds(37.25));
      expect(player.opened.last.uri, isNot(plan.url));
      expect(player.state.playing, isTrue);
      expect(repository.released, [plan.session]);
      expect(repository.resolved.map((entry) => entry.episode), [1]);
    },
  );

  test(
    'a disconnected paused stream refreshes on resume and keeps progress',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final (session, player) = await _open(
        repository,
        store,
        exploration: true,
      );
      player.progress(_seconds(7.25), duration: _seconds(120));
      session.suspendExploration();
      player.fail('HTTP request timed out: connection reset');
      player.progress(_seconds(2));
      session.setForeground(true);
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(repository.resolved, hasLength(1));
      expect(session.paused, isTrue);
      expect(player.state.playing, isFalse);

      session.togglePlayback();
      await Future<void>.delayed(const Duration(milliseconds: 5100));
      expect(repository.resolved.map((entry) => entry.episode), [1, 1]);
      expect(repository.fallbacks, 0);
      expect(session.index, 0);
      expect(player.opened.last.start, _seconds(7.25));
      expect(player.state.playing, isTrue);
    },
  );

  test('resuming a local episode continues the same open file', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(
      repository,
      store,
      exploration: true,
      initialPlan: const PlaybackPlan(
        url: 'file:///test/episode.mp4',
        session: 'local',
        local: true,
      ),
    );
    player.progress(_seconds(40), duration: _seconds(100));
    session.pause();
    expect(player.state.playing, isFalse);
    session.togglePlayback();
    await pumpEventQueue();
    expect(session.local, isTrue);
    expect(player.state.playing, isTrue);
    expect(player.state.position, _seconds(40));
    expect(player.opened.single.uri, '/test/episode.mp4');
    expect(repository.resolved, isEmpty);
  });

  test('playWork can transfer the outgoing plan after stopping it', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store, exploration: true);
    final stops = player.stops;
    final retained = <PlaybackPlan>[];
    await session.playWork(
      dramaDetail(drama('other'), count: 1),
      0,
      retainPreviousPlan: (plan) {
        expect(player.stops, stops + 1);
        retained.add(plan);
      },
    );
    expect(retained.single.session, 'session-1');
    expect(repository.released, isEmpty);
    _close(session);
    await pumpEventQueue();
    expect(repository.released, ['session-2']);
    await repository.release(retained.single.session);
  });

  test('a failed resolve shows the reason and retry loads again', () async {
    final repository = _PlaybackRepository()..resolveFailure = '站源暂时不可用';
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    expect(session.ready, isFalse);
    expect(session.error, '站源暂时不可用');
    expect(player.opened, isEmpty);

    repository.resolveFailure = '';
    await session.retry();
    expect(session.error, isNull);
    expect(session.ready, isTrue);
    expect(player.opened, hasLength(1));
  });

  test('restarting after a failure opens the same episode from zero', () async {
    final repository = _PlaybackRepository()..resolveFailure = '播放地址暂不可用';
    final store = await openStore();
    final (session, player) = await _open(
      repository,
      store,
      index: 1,
      position: 35,
    );
    expect(session.currentPosition, 35);
    expect(session.error, isNotNull);

    repository.resolveFailure = '';
    await session.retryFromStart();
    expect(repository.resolved.last.episode, 2);
    expect(player.opened.single.start, isNull);
    expect(session.currentPosition, 0);
  });

  test('switching users pauses and stops recording progress', () async {
    final repository = _PlaybackRepository();
    final store = await openStore(viewerPreferences);
    final (session, player) = await _open(repository, store);

    player.progress(_seconds(30), duration: _seconds(100));
    await store.switchProfile('viewer');
    await pumpEventQueue();

    expect(player.state.playing, isFalse);
    await session.saveProgress();
    expect(store.watched(_show.id), isNull);
    expect(() => session.setSpeed(2), throwsStateError);
  });

  test('closing saves progress and releases the session and player', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    await store.setPlaybackPreferences(
      store.playbackPreferences.copyWith(limitWatchHistory: false),
    );
    final (session, player) = await _open(repository, store);

    player.progress(_seconds(50), duration: _seconds(100));
    _close(session);
    await pumpEventQueue();

    expect(store.watched(_show.id)!.position, 50);
    expect(repository.released, contains('session-1'));
    expect(player.disposed, isTrue);
  });

  test('video size sets the aspect ratio', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    player.resize(1920, 1080);
    expect(session.aspectRatio, closeTo(16 / 9, .001));
    expect(
      videoDisplaySize(const VideoParams(w: 1920, h: 1080, rotate: 90)),
      const Size(1080, 1920),
    );
  });

  test('a paused preopen records nothing until it starts', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    await store.setPlaybackPreferences(
      store.playbackPreferences.copyWith(limitWatchHistory: false),
    );
    final (session, player) = await _open(
      repository,
      store,
      position: 30,
      autoplay: false,
    );

    expect(player.opened.single.start, _seconds(30));
    expect(player.state.playing, isFalse);
    player.progress(_seconds(31), duration: _seconds(100));
    await session.saveProgress();
    expect(store.watched(_show.id), isNull);

    session.start(0, position: 30);
    await pumpEventQueue();
    expect(player.state.playing, isTrue);
    expect(player.opened, hasLength(1));
    await session.saveProgress();
    expect(store.watched(_show.id)!.position, 31);
  });

  for (final autoplay in [false, true]) {
    test(
      autoplay
          ? 'a pause requested during open is applied when open finishes'
          : 'starting during a paused preopen plays when open finishes',
      () async {
        final store = await openStore();
        final player = _PendingOpenPlayer();
        final session = PlaybackSession(
          repository: _PlaybackRepository(),
          store: store,
          detail: dramaDetail(_show, count: 3),
          player: player,
          index: 0,
          autoplay: autoplay,
        );
        addTearDown(() => _close(session));
        await player.opening.future;

        if (autoplay) {
          session.setPlaying(false);
        } else {
          session.start(0);
        }
        player.finishOpen.complete();
        await pumpEventQueue();

        expect(session.ready, isTrue);
        expect(session.paused, autoplay);
        expect(player.state.playing, !autoplay);
        expect(player.opened, hasLength(1));
      },
    );
  }

  test('an explicit play retries when the player unexpectedly stays idle', () async {
    final store = await openStore();
    final (session, player) = await _open(_PlaybackRepository(), store);
    await player.pause();
    expect(session.paused, isFalse);

    session.setPlaying(true);
    await pumpEventQueue();

    expect(player.state.playing, isTrue);
    expect(player.opened, hasLength(1));
  });

  test(
    'starting a different episode than the preopened one loads it',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final (session, player) = await _open(
        repository,
        store,
        position: 30,
        autoplay: false,
      );

      session.start(2);
      await pumpEventQueue();

      expect(session.index, 2);
      expect(repository.resolved.last.episode, 3);
      expect(player.opened.last.start, isNull);
      expect(player.state.playing, isTrue);
    },
  );

  testWidgets('next episode preload respects the native retry deadline', (
    tester,
  ) async {
    final repository = _PlaybackRepository();
    var now = DateTime.utc(2026, 12, 1);
    final retryAt = now.add(const Duration(minutes: 2));
    repository.preloadFailure = AppFailure('站源限流', retryAt: retryAt);
    final preloader = PlaybackPreloader(repository, now: () => now);
    addTearDown(preloader.dispose);
    final episode = dramaDetail(_show, count: 2).episodes.last;

    Future<void> prepare() async {
      preloader.prepare(_show, episode);
      await tester.pump(const Duration(seconds: 1));
    }

    await prepare();
    now = retryAt.subtract(const Duration(seconds: 1));
    await prepare();
    expect(repository.preloaded, [2]);

    repository.preloadFailure = null;
    now = retryAt;
    await prepare();
    expect(repository.preloaded, [2, 2]);
    expect(preloader.ready, isTrue);
  });

  test('recovery reserves one refresh even when alternatives remain', () {
    final recovery = PlaybackRecovery();
    const plan = PlaybackPlan(url: 'test', session: 'test-session', routeCount: 10);
    expect(
      [for (var i = 0; i < 4; i++) recovery.next(plan)],
      [
        PlaybackRecoveryAction.alternative,
        PlaybackRecoveryAction.alternative,
        PlaybackRecoveryAction.refresh,
        PlaybackRecoveryAction.stop,
      ],
    );
  });

  test('queued startup allows eight seconds from the last buffer growth', () {
    final start = DateTime.utc(2026);
    final startup = QueueStartup(start, Duration.zero);
    bool timedOut(int elapsed, int buffered) => startup.timedOut(
      now: start.add(_seconds(elapsed)),
      buffer: _seconds(buffered),
      playing: false,
      buffering: true,
    );

    expect(timedOut(7, 0), isFalse);
    expect(timedOut(8, 1), isFalse);
    expect(timedOut(15, 1), isFalse);
    expect(timedOut(16, 1), isTrue);
  });

  test('a standby stream error leaves the current episode playing', () async {
    final repository = _PlaybackRepository();
    final standby = _PendingOpenPlayer();
    final (session, player) = await _open(
      repository,
      await openStore(),
      standby: standby,
    );
    await _settle(player);
    expect(standby.opening.isCompleted, isTrue);

    standby.fail('HTTP 403');
    standby.finishOpen.complete();
    await pumpEventQueue();
    expect(session.standbyIndex, -1);
    expect(session.player, same(player));
    expect(player.state.playing, isTrue);
    expect(repository.released, ['session-2']);
    await _settle(player);
    expect(repository.preloaded, [2]);

    player.finish();
    await pumpEventQueue();
    expect(session.index, 1);
    expect(session.player, same(player));
    expect(repository.resolved.map((r) => r.episode), [1, 2]);
    expect(repository.fallbacks, 0);
  });

  test('a completed standby is discarded at switch', () async {
    final repository = _PlaybackRepository();
    final standby = FakePlayer();
    final (session, player) = await _open(
      repository,
      await openStore(),
      standby: standby,
    );
    await _settle(player);
    expect(session.standby, same(standby));
    standby.finish();

    await session.next();
    expect(session.player, same(player));
    expect(repository.resolved.map((r) => r.episode), [1, 2]);
    expect(repository.released, contains('session-2'));
  });

  test('only a silent promoted standby refreshes the playback URL', () async {
    final cases = <
      String,
      (_PlaybackRepository, PlaybackSession, FakePlayer, _SilentStandby)
    >{};
    for (final mode in ['idle', 'paused', 'progress', 'buffering', 'hidden']) {
      final repository = _PlaybackRepository();
      final standby = _SilentStandby();
      final (session, player) = await _open(
        repository,
        await openStore(),
        standby: standby,
      );
      cases[mode] = (repository, session, player, standby);
    }
    await Future.wait([
      for (final (_, _, player, _) in cases.values) _settle(player),
    ]);
    for (final entry in cases.entries) {
      final (_, session, _, standby) = entry.value;
      await session.next();
      expect(session.player, same(standby));
      switch (entry.key) {
        case 'paused':
          session.pause();
        case 'progress':
          standby.progress(_seconds(1));
        case 'buffering':
          standby.buffer(true);
        case 'hidden':
          session.setForeground(false);
      }
    }

    await Future<void>.delayed(_seconds(6.5));
    for (final entry in cases.entries) {
      final (repository, session, _, _) = entry.value;
      expect(repository.fallbacks, 0, reason: entry.key);
      expect(
        repository.resolved.map((r) => r.episode),
        entry.key == 'idle' ? [1, 2] : [1],
        reason: entry.key,
      );
      expect(session.ready, isTrue, reason: entry.key);
    }
  });

  test('the next episode waits paused in the standby player', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final standby = FakePlayer();
    final (session, player) = await _open(repository, store, standby: standby);

    await _settle(player);

    expect(repository.preloaded, [2]);
    expect(session.standbyIndex, 1);
    expect(identical(session.standby, standby), isTrue);
    expect(standby.opened.single.uri, 'https://media.test/2.m3u8');
    expect(standby.state.playing, isFalse);

    player.finish();
    await pumpEventQueue();

    expect(session.index, 1);
    expect(identical(session.player, standby), isTrue);
    expect(standby.state.playing, isTrue);
    expect(standby.opened, hasLength(1));
    expect(repository.resolved, hasLength(1));
    expect(player.stops, greaterThan(0));
    expect(repository.released, contains('session-1'));
    expect(session.standbyIndex, -1);
  });

  test('exploration creates one paused standby only while following', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final created = <FakePlayer>[];
    final (session, player) = await _open(
      repository,
      store,
      exploration: true,
      createStandby: () {
        final standby = FakePlayer();
        created.add(standby);
        return standby;
      },
    );
    await _settle(player);
    expect(created, isEmpty);
    expect(repository.preloaded, [2]);

    session.setExploration(false, forceNext: true);
    await pumpEventQueue();
    final next = created.single;
    expect(session.standby, same(next));
    expect(next.state.playing, isFalse);
    expect(next.opened.single.uri, 'https://media.test/2.m3u8');

    await session.next();
    expect(session.player, same(next));
    expect(next.state.playing, isTrue);
    expect(repository.resolved, hasLength(1));
    await _settle(next);
    expect(created, hasLength(1));
    expect(session.standby, same(player));

    session.setExploration(true);
    await pumpEventQueue();
    expect(session.standby, isNull);
    expect(player.disposed, isTrue);
    expect(next.disposed, isFalse);
    expect(repository.released.where((id) => id == 'session-3'), hasLength(1));
  });

  test(
    'leaving follow during pin releases the late plan without opening it',
    () async {
      final repository = _PendingQueueRepository();
      final store = await openStore();
      var created = 0;
      final (session, player) = await _open(
        repository,
        store,
        exploration: true,
        createStandby: () {
          created++;
          return FakePlayer();
        },
      );
      await _settle(player);
      session.setExploration(false, forceNext: true);
      await repository.pinStarted.future;
      session.setExploration(true);
      repository.finishPin.complete();
      await pumpEventQueue();
      expect(created, 0);
      expect(session.standby, isNull);
      expect(
        repository.released.where((id) => id == 'session-2'),
        hasLength(1),
      );
    },
  );

  test(
    'locking or leaving the foreground disposes the follow standby',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final created = <FakePlayer>[];
      final (session, player) = await _open(
        repository,
        store,
        exploration: true,
        createStandby: () {
          final standby = FakePlayer();
          created.add(standby);
          return standby;
        },
      );
      session.setExploration(false, forceNext: true);
      await _settle(player);
      expect(session.standby, same(created.single));

      session.setLocked(true);
      expect(session.standby, isNull);
      await pumpEventQueue();
      expect(created.single.disposed, isTrue);
      expect(player.disposed, isFalse);

      session.setLocked(false);
      await _settle(player);
      expect(created, hasLength(2));
      expect(session.standby, same(created.last));
      session.setFollowingPreopenForeground(false);
      expect(session.standby, isNull);
      await pumpEventQueue();
      expect(created.last.disposed, isTrue);
      expect(player.state.playing, isTrue);
    },
  );

  test(
    'a decoder change replaces an interrupted standby after it retires',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final interrupted = _PendingOpenPlayer();
      final replacement = FakePlayer();
      var created = 0;
      final (session, player) = await _open(
        repository,
        store,
        exploration: true,
        createStandby: () {
          if (++created == 1) return interrupted;
          expect(interrupted.disposed, isTrue);
          return replacement;
        },
      );
      session.setExploration(false, forceNext: true);
      await _settle(player);
      await interrupted.opening.future;
      await store.setPlaybackPreferences(
        store.playbackPreferences.copyWith(
          televisionDecoder: TelevisionDecoder.software,
        ),
      );
      expect(session.standby, isNull);
      await _settle(player);
      expect(created, 1);

      interrupted.finishOpen.complete();
      await pumpEventQueue();
      expect(interrupted.disposed, isTrue);
      expect(created, 2);
      expect(session.standby, same(replacement));
      expect(
        repository.released.where((id) => id == 'session-2'),
        hasLength(1),
      );
      expect(player.state.playing, isTrue);
    },
  );

  test('jumping elsewhere drops the waiting next episode', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final standby = FakePlayer();
    final (session, player) = await _open(repository, store, standby: standby);
    await _settle(player);

    await session.play(2);

    expect(identical(session.player, player), isTrue);
    expect(session.standbyIndex, -1);
    expect(standby.stops, greaterThan(0));
    expect(repository.released, contains('session-2'));
    expect(repository.resolved.last.episode, 3);
  });

  test('a locked boost survives pausing and switching episodes', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    session.setBoostLocked(true);
    await pumpEventQueue();
    expect(player.rates.last, 2);

    session.togglePlayback();
    await pumpEventQueue();
    expect(session.boosting, isTrue);

    await session.play(1);
    expect(player.rates.last, 2);
    expect(session.boostLocked, isTrue);

    session.setBoostLocked(false);
    await pumpEventQueue();
    expect(player.rates.last, 1);
    expect(session.boosting, isFalse);
  });

  test('holding boosts at once and letting go restores the speed', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    session.holdBoost();
    await pumpEventQueue();
    expect(player.rates.last, 2);

    session.endBoost();
    await pumpEventQueue();
    expect(player.rates.last, 1);

    await store.setPlaybackPreferences(
      store.playbackPreferences.copyWith(boostSpeed: 3),
    );
    session.holdBoost();
    await pumpEventQueue();
    expect(player.rates.last, 3);
  });

  test(
    'the next episode opens near the end and keeps loading while paused',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final standby = FakePlayer();
      final (session, player) = await _open(
        repository,
        store,
        standby: standby,
      );

      session.togglePlayback();
      player.state = player.state.copyWith(buffer: _seconds(24));
      player.progress(_seconds(20), duration: _seconds(100));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      await pumpEventQueue();
      expect(repository.preloaded, isEmpty);
      expect(session.standbyIndex, -1);

      player.state = player.state.copyWith(buffer: _seconds(64));
      player.progress(_seconds(60), duration: _seconds(100));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      await pumpEventQueue();

      expect(player.state.playing, isFalse);
      expect(session.standbyIndex, 1);
    },
  );

  test(
    'next episode warmup waits for the current buffer and reuses the plan',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      await store.setPlaybackPreferences(
        store.playbackPreferences.copyWith(
          preopen: true,
          preloadNextEpisode: true,
          cacheSeconds: 60,
        ),
      );
      final (session, player) = await _open(repository, store);
      await _settle(player);

      expect(repository.preloaded, [2]);
      expect(repository.warmed, isEmpty);

      player.state = player.state.copyWith(buffer: _seconds(100));
      player.progress(_seconds(61));
      await pumpEventQueue();
      expect(repository.warmed, [(session: 'session-2', seconds: 60)]);

      player.progress(_seconds(62));
      await pumpEventQueue();
      expect(repository.warmed, hasLength(1));
      await session.next();
      expect(player.opened.last.uri, 'https://media.test/2.m3u8');
      expect(repository.resolved, [(episode: 1, quality: 0)]);
    },
  );

  test('turning preopen off drops a queued plan and disables warmup', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    await store.setPlaybackPreferences(
      store.playbackPreferences.copyWith(
        preopen: true,
        preloadNextEpisode: true,
      ),
    );
    final platform = FakeSeamlessPlatform();
    final player = FakePlayer()..platform = platform;
    final session = PlaybackSession(
      repository: repository,
      store: store,
      detail: dramaDetail(_show, count: 3),
      player: player,
      index: 0,
    );
    addTearDown(session.dispose);
    await pumpEventQueue();
    await _settle(player);
    expect(platform.queued, hasLength(1));

    await store.setPlaybackPreferences(
      store.playbackPreferences.copyWith(preopen: false),
    );
    await pumpEventQueue();
    expect(platform.queued, isEmpty);
    expect(store.playbackPreferences.preloadNextEpisode, isFalse);
    expect(repository.released, contains('session-2'));
  });

  test(
    'switching exploration works reuses one player and saves the outgoing progress',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      await store.setPlaybackPreferences(
        store.playbackPreferences.copyWith(limitWatchHistory: false),
      );
      final player = FakePlayer();
      final next = drama('next-show', title: '下一个作品');
      const prepared = PlaybackPlan(
        url: 'http://localhost/prepared.m3u8',
        session: 'prepared',
      );
      var completed = 0;
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 3),
        player: player,
        index: 0,
        exploration: true,
        onEpisodeCompleted: () => completed++,
      );
      addTearDown(session.dispose);
      await pumpEventQueue();
      player.progress(_seconds(25), duration: _seconds(100));
      await session.playWork(dramaDetail(next, count: 3), 0, plan: prepared);

      expect(session.player, same(player));
      expect(session.detail.drama.id, next.id);
      expect(player.opened.last.uri, prepared.url);
      expect(store.watched(_show.id)?.position, 25);
      player.progress(_seconds(100), duration: _seconds(100));
      player.finish();
      expect(completed, 1);
      expect(session.index, 0);
      expect(session.completedWork, isNull);
    },
  );

  test(
    'exploration follows the next episode using the in-flight plan',
    () async {
      final repository = _PendingPreparationRepository();
      final store = await openStore();
      await store.setPlaybackPreferences(
        store.playbackPreferences.copyWith(preopen: false, autoAdvance: false),
      );
      final standby = FakePlayer();
      final (session, player) = await _open(
        repository,
        store,
        exploration: true,
        standby: standby,
      );
      player.state = player.state.copyWith(buffer: _seconds(6));
      player.progress(_seconds(1), duration: _seconds(120));
      await repository.started.future.timeout(const Duration(seconds: 2));
      expect(repository.preloaded, [2]);
      expect(repository.warmed, isEmpty);
      expect(standby.opened, isEmpty);

      session.setExploration(false, forceNext: true);
      player.state = player.state.copyWith(buffer: _seconds(120));
      player.progress(_seconds(120));
      player.finish();
      await pumpEventQueue();
      expect(repository.cancelledPreparation.isCompleted, isFalse);

      repository.finish.complete();
      await pumpEventQueue();
      expect(session.index, 1);
      expect(player.opened.last.uri, 'https://media.test/2.m3u8');
      expect(repository.resolved, [(episode: 1, quality: 0)]);
      expect(repository.released, isNot(contains('session-2')));
      expect(standby.opened, isEmpty);
    },
  );

  test(
    'a slow next-episode preparation falls back and releases late plans',
    () async {
      final repository = _PendingPreparationRepository();
      final store = await openStore();
      final (session, player) = await _open(repository, store);
      player.state = player.state.copyWith(buffer: _seconds(6));
      player.progress(_seconds(1), duration: _seconds(120));
      await repository.started.future.timeout(const Duration(seconds: 2));

      await session.next().timeout(const Duration(seconds: 2));
      expect(repository.cancelledPreparation.isCompleted, isTrue);
      expect(repository.resolved, [
        (episode: 1, quality: 0),
        (episode: 2, quality: 0),
      ]);
      expect(player.opened.last.uri, 'https://media.test/3.m3u8');

      repository.finish.complete();
      await pumpEventQueue();
      expect(repository.released.where((id) => id == 'session-2'), [
        'session-2',
      ]);
      expect(player.opened.last.uri, 'https://media.test/3.m3u8');
    },
  );

  test(
    'exploration preload count zero prevents next-episode preparation',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      await store.setExplorationPreferences(
        store.explorationPreferences.copyWith(preloadCount: 0),
      );
      final (session, player) = await _open(
        repository,
        store,
        exploration: true,
      );
      session.setExploration(false, forceNext: true);
      await _settle(player);
      expect(repository.preloaded, isEmpty);
      expect(repository.warmed, isEmpty);
    },
  );

  test('a paused preopen does not open the next episode', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final standby = FakePlayer();
    final (session, player) = await _open(
      repository,
      store,
      standby: standby,
      autoplay: false,
    );

    await _settle(player);

    expect(repository.preloaded, isEmpty);
    expect(session.standbyIndex, -1);
  });

  test('switching to the waiting episode swaps players at once', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    await store.setPlaybackPreferences(
      store.playbackPreferences.copyWith(limitWatchHistory: false),
    );
    final standby = FakePlayer();
    final (session, player) = await _open(repository, store, standby: standby);
    await _settle(player);

    final switching = session.play(1);

    expect(identical(session.player, standby), isTrue);
    expect(session.ready, isTrue);
    expect(session.paused, isFalse);
    await switching;
    expect(standby.state.playing, isTrue);
    expect(store.watched(_show.id)!.episode, 1);
  });

  test('only buffering that lasts counts as stalled', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    player.buffer(true);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    player.buffer(false);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(session.stalled, isFalse);

    player.buffer(true);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(session.stalled, isTrue);
    player.buffer(false);
    expect(session.stalled, isFalse);
  });

  test(
    'paused changes notify listeners on toggle, end, and background',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final (session, player) = await _open(repository, store, index: 2);
      final states = <bool>[];
      session.addListener(() => states.add(session.paused));

      session.togglePlayback();
      expect(session.paused, isTrue);
      expect(states, [true]);

      session.togglePlayback();
      expect(session.paused, isFalse);
      expect(states, [true, false]);

      player.progress(_seconds(100), duration: _seconds(100));
      player.finish();
      expect(session.paused, isTrue);
      expect(states, [true, false, true]);
      expect(session.completedWork?.drama.id, _show.id);

      session.start(2);
      expect(session.paused, isFalse);
      expect(session.completedWork, isNull);
      expect(states, [true, false, true, false]);

      session.setForeground(false);
      expect(session.paused, isTrue);
      expect(states, [true, false, true, false, true]);
    },
  );

  test('exploration queues the next episode only while following', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final platform = FakeSeamlessPlatform();
    var completions = 0;
    final (session, player) = await _open(
      repository,
      store,
      exploration: true,
      platform: platform,
      onEpisodeCompleted: () => completions++,
    );
    final stops = player.stops;
    await _settle(player);
    expect(repository.preloaded, [2]);
    expect(platform.queued, isEmpty);

    session.setExploration(false, forceNext: true);
    await pumpEventQueue();
    expect(platform.queued.single.url, 'https://media.test/2.m3u8?decrypt=1');
    platform.emitTransition(platform.queued.removeLast().tag);
    await pumpEventQueue();

    expect(session.index, 1);
    expect(session.ready, isTrue);
    expect(session.player, same(player));
    expect(player.opened, hasLength(1));
    expect(player.stops, stops);
    expect(repository.resolved, [(episode: 1, quality: 0)]);
    expect(repository.released, ['session-1']);
    expect(completions, 0);

    await _settle(player);
    final tag = platform.queued.single.tag;
    session.setExploration(true);
    expect(platform.queued, isEmpty);
    platform.emitTransition(tag);
    player.finish();
    await pumpEventQueue();
    expect(session.index, 1);
    expect(completions, 1);
    expect(player.opened, hasLength(1));
  });

  test(
    'manual continuation waits for the matching queue installation',
    () async {
      final repository = _PendingQueueRepository();
      final store = await openStore();
      await store.setPlaybackPreferences(
        store.playbackPreferences.copyWith(autoAdvance: false),
      );
      final platform = FakeSeamlessPlatform();
      final (session, player) = await _open(
        repository,
        store,
        exploration: true,
        platform: platform,
      );
      final stops = player.stops;
      await _settle(player);
      session.setExploration(false, forceNext: true);
      await repository.pinStarted.future;
      final switching = session.next();
      player.progress(_seconds(61));
      await pumpEventQueue();
      expect(platform.advanceCalls, 0);

      repository.finishPin.complete();
      await switching;
      expect(session.index, 1);
      expect(platform.advanceCalls, 1);
      expect(player.opened, hasLength(1));
      expect(player.stops, stops);
    },
  );

  test(
    'queue installation timeout switches without waiting for a slow pin',
    () async {
      final repository = _PendingQueueRepository();
      final store = await openStore();
      final platform = FakeSeamlessPlatform();
      final (session, player) = await _open(
        repository,
        store,
        exploration: true,
        platform: platform,
      );
      await _settle(player);
      session.setExploration(false, forceNext: true);
      await repository.pinStarted.future;
      await session.next().timeout(const Duration(seconds: 1));
      expect(session.index, 1);
      expect(player.opened, hasLength(2));
      expect(platform.advanceCalls, 0);
      expect(repository.released, contains('session-2'));

      repository.finishPin.complete();
      await pumpEventQueue();
      expect(platform.queued, isEmpty);
    },
  );

  for (final suspend in [false, true]) {
    test(
      'cancels queue installation when ${suspend ? 'settings open' : 'returning to exploration'}',
      () async {
        final repository = _PendingQueueRepository();
        final store = await openStore();
        await store.setPlaybackPreferences(
          store.playbackPreferences.copyWith(backgroundPlayback: true),
        );
        final platform = FakeSeamlessPlatform();
        final (session, player) = await _open(
          repository,
          store,
          exploration: true,
          platform: platform,
        );
        await _settle(player);
        session.setExploration(false, forceNext: true);
        await repository.pinStarted.future;
        final switching = session.next();

        if (suspend) {
          session.suspendExploration();
          expect(session.paused, isTrue);
          expect(player.state.playing, isFalse);
          session.setForeground(true);
        } else {
          session.setExploration(true);
          session.setExploration(false);
        }
        await switching.timeout(const Duration(milliseconds: 150));
        repository.finishPin.complete();
        await pumpEventQueue();

        expect(platform.queued, isEmpty);
        expect(platform.clearCalls, 1);
        expect(platform.advanceCalls, 0);
        expect(session.index, 0);
        expect(player.opened, hasLength(1));
        expect(repository.released, ['session-2']);
      },
    );
  }

  test(
    'seamless queue player uses decrypted url and auto-transitions without reopen',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      await store.setPlaybackPreferences(
        store.playbackPreferences.copyWith(limitWatchHistory: false),
      );
      final platform = FakeSeamlessPlatform();
      final player = FakePlayer()..platform = platform;
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 3),
        player: player,
        index: 0,
      );
      addTearDown(() async {
        session.dispose();
        await pumpEventQueue();
      });
      await pumpEventQueue();

      expect(player.opened.single.uri, 'https://media.test/1.m3u8?decrypt=1');

      await _settle(player);
      expect(platform.queued, hasLength(1));
      expect(platform.queued.single.url, 'https://media.test/2.m3u8?decrypt=1');
      final tag = platform.queued.single.tag;

      platform.emitTransition(tag, auto: true);
      await pumpEventQueue();

      expect(session.index, 1);
      expect(session.ready, isTrue);
      expect(player.opened, hasLength(1));
      expect(repository.released, contains('session-1'));
      expect(store.watched(_show.id)!.episode, 1);
    },
  );

  test(
    'seamless auto transition counts the finished episode for automatic follow',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      await store.setPlaybackPreferences(
        store.playbackPreferences.copyWith(
          autoFollow: true,
          autoFollowEpisodes: 1,
          autoFollowSeconds: 0,
        ),
      );
      final platform = FakeSeamlessPlatform();
      final player = FakePlayer()..platform = platform;
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 3),
        player: player,
        index: 0,
      );
      addTearDown(() async {
        session.dispose();
        await pumpEventQueue();
      });
      await pumpEventQueue();

      await _settle(player);
      player.progress(_seconds(99), duration: _seconds(100));
      await pumpEventQueue();
      expect(store.isFavorite(_show.id), isFalse);

      platform.emitTransition(platform.queued.single.tag, auto: true);
      await pumpEventQueue();
      expect(store.isFavorite(_show.id), isTrue);
    },
  );

  group('ExoPlayer queue recovery', () {
    late PlaybackSession session;
    late _BufferPlayer player;
    late FakeSeamlessPlatform platform;

    Future<void> start(_PlaybackRepository repository, LocalStore store) async {
      platform = FakeSeamlessPlatform();
      player = _BufferPlayer()..platform = platform;
      final opened = session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 2),
        player: player,
        index: 0,
        nativeFallback: FakePlayer.new,
      );
      addTearDown(() async {
        opened.dispose();
        await pumpEventQueue();
      });
      await pumpEventQueue();
      player.progress(_seconds(1.5), duration: _seconds(3));
      player.emitBuffer(_seconds(3));
      await Future<void>.delayed(_seconds(.3));
      await pumpEventQueue();
      expect(platform.queued, hasLength(1));
    }

    void resetProgress() {
      player.state = player.state.copyWith(
        position: Duration.zero,
        duration: Duration.zero,
        buffer: Duration.zero,
        playing: false,
      );
      player.progress(Duration.zero, duration: Duration.zero);
    }

    for (final auto in [false, true]) {
      test('refreshes an expiring queued address (auto=$auto)', () async {
        final repository = _PlaybackRepository(
          planBuilder: (episode, id, route) => PlaybackPlan(
            url: 'https://media.test/$id.m3u8',
            session: 'session-$id',
            expiresAt: id == 2
                ? DateTime.now().add(_seconds(5.6)).millisecondsSinceEpoch
                : 0,
          ),
        );
        await start(repository, await openStore());
        final tag = platform.queued.single.tag;
        await Future<void>.delayed(_seconds(.65));

        if (auto) {
          resetProgress();
          expect(platform.queued.single.tag, tag);
          platform.emitTransition(tag);
        } else {
          await session.play(1, playWhenReady: false);
        }
        await pumpEventQueue();

        expect(session.index, 1);
        expect(player.opened.last.uri, 'https://media.test/3.m3u8');
        expect(repository.resolved.map((request) => request.episode), [1, 2]);
        expect(
          repository.released.where((id) => id == 'session-2'),
          hasLength(1),
        );
        expect(platform.advanceCalls, 0);
        expect(player.state.playing, auto);
      });
    }

    test('refreshes a silent transition without changing engines', () async {
      final repository = _PlaybackRepository();
      await start(repository, await openStore());
      resetProgress();
      platform.emitTransition(platform.queued.single.tag);
      expect(player.opened, hasLength(1));

      await Future<void>.delayed(_seconds(6.3));

      expect(session.index, 1);
      expect(session.ready, isTrue);
      expect(session.player, same(player));
      expect(repository.resolved.map((request) => request.episode), [1, 2]);
      expect(repository.fallbacks, 0);
    });

    for (final (label, incognito, limit) in [
      ('normal history', false, false),
      ('incognito', true, false),
      ('minimum watch time', false, true),
    ]) {
      test('saves completed short episodes according to $label', () async {
        final store = await openStore();
        await store.setPlaybackPreferences(
          store.playbackPreferences.copyWith(
            incognito: incognito,
            limitWatchHistory: limit,
            minimumWatchHistorySeconds: 5,
          ),
        );
        await start(_PlaybackRepository(), store);
        resetProgress();
        platform.emitTransition(platform.queued.single.tag);
        await pumpEventQueue();

        final watch = store.watched(_show.id);
        if (incognito || limit) {
          expect(watch, isNull);
        } else {
          expect(watch?.episode, 1);
          expect(watch?.position, 3);
          expect(watch?.duration, 3);
          expect(watch?.finished, isTrue);
        }
      });
    }
  });

  test(
    'seamless queue player falls back to the native player on failure',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final platform = FakeSeamlessPlatform();
      final player = FakePlayer()..platform = platform;
      final fallback = FakePlayer();
      var created = 0;
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 3),
        player: player,
        nativeFallback: () {
          created++;
          return fallback;
        },
        index: 0,
      );
      addTearDown(() async {
        session.dispose();
        await pumpEventQueue();
      });
      await pumpEventQueue();
      await _settle(player);

      player.fail('decoder init failed');
      await pumpEventQueue();

      expect(created, 1);
      expect(session.player, same(fallback));
      expect(player.disposed, isTrue);
      expect(fallback.opened, hasLength(1));
      expect(fallback.opened.single.uri, 'https://media.test/1.m3u8');
      expect(fallback.state.volume, store.playerVolume.clamp(1.0, 100.0));

      fallback.fail('another error');
      await pumpEventQueue();
      expect(created, 1);
    },
  );

  test(
    'seamless queue player advances queued next episode on manual next',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final platform = FakeSeamlessPlatform();
      final player = FakePlayer()..platform = platform;
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 3),
        player: player,
        index: 0,
      );
      addTearDown(() async {
        session.dispose();
        await pumpEventQueue();
      });
      await pumpEventQueue();
      await _settle(player);

      expect(platform.queued, hasLength(1));
      await session.next();
      await pumpEventQueue();

      expect(platform.advanceCalls, 1);
      expect(session.index, 1);
      expect(player.opened, hasLength(1));
      expect(repository.released, contains('session-1'));
    },
  );

  test(
    'sleep at episode end clears queued next episode on seamless player',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final platform = FakeSeamlessPlatform();
      final player = FakePlayer()..platform = platform;
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 3),
        player: player,
        index: 0,
      );
      addTearDown(() async {
        session.dispose();
        await pumpEventQueue();
      });
      await pumpEventQueue();
      await _settle(player);

      expect(platform.queued, hasLength(1));
      session.setSleepTimer(episodeEnd: true);
      await pumpEventQueue();

      expect(platform.clearCalls, greaterThanOrEqualTo(1));
      expect(platform.queued, isEmpty);
      expect(repository.released, contains('session-2'));
    },
  );

  test(
    'toggling background playback saves preference and keeps playing in background',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final player = FakePlayer();
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 2),
        player: player,
        index: 0,
      );
      addTearDown(() async {
        session.dispose();
        await pumpEventQueue();
      });
      await pumpEventQueue();
      await _settle(player);

      var notifications = 0;
      session.addListener(() => notifications++);

      expect(session.backgroundPlayback, isFalse);
      await session.setBackgroundPlayback(true);
      expect(session.backgroundPlayback, isTrue);
      expect(store.playbackPreferences.backgroundPlayback, isTrue);
      expect(notifications, greaterThan(0));

      session.setForeground(false);
      expect(session.paused, isFalse);
      expect(player.state.playing, isTrue);

      session.setForeground(true);
      await session.setBackgroundPlayback(false);
      expect(session.backgroundPlayback, isFalse);
      expect(store.playbackPreferences.backgroundPlayback, isFalse);

      session.setForeground(false);
      expect(session.paused, isTrue);
      expect(player.state.playing, isFalse);
    },
  );

  test(
    'audio detection clears when a video track, video params, episode switch, or engine fallback arrives',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final platform = FakeSeamlessPlatform();
      final player = FakePlayer()..platform = platform;
      final fallback = FakePlayer();
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 3),
        player: player,
        nativeFallback: () => fallback,
        index: 0,
      );
      addTearDown(() async {
        session.dispose();
        await pumpEventQueue();
      });
      await pumpEventQueue();

      player.setTracks(hasAudio: true);
      expect(session.audio, isTrue);

      player.setTracks(hasVideo: true, hasAudio: true);
      expect(session.audio, isFalse);

      player.setTracks(hasAudio: true);
      expect(session.audio, isTrue);

      player.resize(1080, 1920);
      expect(session.audio, isFalse);

      player.setTracks(hasAudio: true);
      expect(session.audio, isTrue);

      await session.play(1);
      expect(session.audio, isFalse);

      player.setTracks(hasAudio: true);
      expect(session.audio, isTrue);

      player.fail('UNSUPPORTED_VIDEO_TRACK: video/hevc');
      await pumpEventQueue();
      expect(session.player, same(fallback));
      expect(session.audio, isFalse);
    },
  );

  test(
    'open exception on seamless queue player falls back and clears loading',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final platform = FakeSeamlessPlatform();
      final player = FakePlayer()
        ..platform = platform
        ..openError = StateError('ExoPlayer unavailable');
      final fallback = FakePlayer();
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 2),
        player: player,
        nativeFallback: () => fallback,
        index: 0,
      );
      addTearDown(() async {
        session.dispose();
        await pumpEventQueue();
      });
      await pumpEventQueue();

      expect(session.player, same(fallback));
      expect(session.loading, isFalse);
      expect(session.ready, isTrue);
      expect(session.error, isNull);
      expect(fallback.opened, hasLength(1));
      expect(fallback.opened.single.uri, 'https://media.test/1.m3u8');
      expect(player.disposed, isTrue);
    },
  );

  test(
    'fallback opens the current episode even when autoplay is disabled',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final platform = FakeSeamlessPlatform();
      final player = FakePlayer()
        ..platform = platform
        ..openError = StateError('ExoPlayer unavailable');
      final fallback = FakePlayer();
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 2),
        player: player,
        nativeFallback: () => fallback,
        index: 0,
        autoplay: false,
      );
      addTearDown(() async {
        session.dispose();
        await pumpEventQueue();
      });
      await pumpEventQueue();

      expect(session.player, same(fallback));
      expect(session.ready, isTrue);
      expect(fallback.opened, hasLength(1));
      expect(fallback.state.playing, isFalse);
    },
  );

  test(
    'unexpected position drop to near zero preserves resume position, saved progress, and relative seeks',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      await store.setPlaybackPreferences(
        store.playbackPreferences.copyWith(limitWatchHistory: false),
      );
      final (session, player) = await _open(repository, store);

      player.progress(_seconds(120), duration: _seconds(600));
      await session.saveProgress();
      expect(session.currentPosition, 120);
      expect(store.watched(_show.id)!.position, 120);

      player.progress(_seconds(0.5), duration: _seconds(600));
      await session.saveProgress();
      expect(session.currentPosition, 120);
      expect(store.watched(_show.id)!.position, 120);

      final target = session.seekBy(10);
      await pumpEventQueue();
      expect(target, _seconds(130));
      expect(player.seeks.last, _seconds(130));

      player.progress(_seconds(130), duration: _seconds(600));
      expect(await session.seekTo(_seconds(5)), isTrue);
      player.progress(_seconds(5), duration: _seconds(600));
      await session.saveProgress();
      expect(session.currentPosition, 5);
      expect(store.watched(_show.id)!.position, 5);
    },
  );




  test(
    'health timer runs only during active foreground playback',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final (session, player) = await _open(repository, store, index: 2);

      expect(session.healthTimerActive, isTrue);

      session.togglePlayback();
      expect(session.healthTimerActive, isFalse);

      session.togglePlayback();
      expect(session.healthTimerActive, isTrue);

      session.setForeground(false);
      expect(session.healthTimerActive, isFalse);

      session.setForeground(true);
      expect(session.healthTimerActive, isFalse);

      session.start(2);
      expect(session.healthTimerActive, isTrue);

      player.progress(_seconds(100), duration: _seconds(100));
      player.finish();
      expect(session.healthTimerActive, isFalse);

      repository.resolveFailure = '播放失败';
      await session.retryFromStart();
      expect(session.healthTimerActive, isFalse);

      _close(session);
      await pumpEventQueue();
      expect(session.healthTimerActive, isFalse);
    },
  );

  test(
    'buffer updates trigger preload without re-syncing danmaku',
    () async {
      final repository = _PlaybackRepository(
        planBuilder: (episode, session, _) => PlaybackPlan(
          url: 'https://media.test/$session.m3u8',
          session: 'session-$session',
          danmakuId: 'dm-$episode',
        ),
      );
      final store = await openStore();
      final player = _BufferPlayer();
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 3),
        player: player,
        index: 0,
      );
      addTearDown(() {
        if (_closed.add(session)) session.dispose();
      });
      await pumpEventQueue();

      player.progress(_seconds(60), duration: _seconds(100));
      await pumpEventQueue();
      expect(repository.preloaded, isEmpty);

      var danmakuNotifications = 0;
      session.danmaku.addListener(() => danmakuNotifications++);

      player.emitBuffer(_seconds(75));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      await pumpEventQueue();

      expect(repository.preloaded, [2]);
      expect(danmakuNotifications, 0);
    },
  );
}
