import 'dart:async';

import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_loader.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _Repository extends FakeRepository {
  final requests = <Completer<PlaybackPlan>>[];
  final released = <String>[];
  var cancellations = 0;
  Future<void>? cancelBarrier;

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) {
    final pending = Completer<PlaybackPlan>();
    requests.add(pending);
    return pending.future;
  }

  @override
  Future<void> cancelPlayback() async {
    cancellations++;
    await cancelBarrier;
  }

  @override
  Future<void> release(String session) async => released.add(session);
}

PlaybackPlan _plan(String session) =>
    PlaybackPlan(url: 'https://media.test/$session.mp4', session: session);

void main() {
  final show = drama('load');
  final episodes = dramaDetail(show, count: 2).episodes;

  test('closing an idle loader leaves the current request alone', () async {
    final repository = _Repository();
    final old = PlaybackLoader(repository);
    final current = PlaybackLoader(repository);
    final opening = current.load(show, episodes[0]);
    await pumpEventQueue();
    final cancellations = repository.cancellations;

    await old.close();
    expect(repository.cancellations, cancellations);
    repository.requests.single.complete(_plan('current'));
    expect((await opening)?.session, 'current');
    await current.close();
    expect(repository.cancellations, 0);
  });

  test(
    'superseded loaders release late results without cancelling again',
    () async {
      final repository = _Repository();
      final old = PlaybackLoader(repository);
      final current = PlaybackLoader(repository);
      final first = old.load(show, episodes[0]);
      await pumpEventQueue();
      final second = current.load(show, episodes[1]);
      await pumpEventQueue();

      await old.close();
      expect(repository.cancellations, 1);
      repository.requests.first.complete(_plan('stale'));
      expect(await first, isNull);
      expect(repository.released, ['stale']);
      repository.requests.last.complete(_plan('current'));
      expect((await second)?.session, 'current');
    },
  );

  test(
    'closing the active loader cancels once and releases a late plan',
    () async {
      final repository = _Repository();
      final loader = PlaybackLoader(repository);
      final opening = loader.load(show, episodes[0]);
      await pumpEventQueue();

      await loader.close();
      await loader.close();
      expect(repository.cancellations, 1);
      repository.requests.single.complete(_plan('stale'));
      expect(await opening, isNull);
      expect(repository.released, ['stale']);
    },
  );

  test('only the latest load starts after pending cancellations', () async {
    final repository = _Repository();
    final loader = PlaybackLoader(repository);
    final first = loader.load(show, episodes[0]);
    await pumpEventQueue();
    final barrier = Completer<void>();
    repository.cancelBarrier = barrier.future;

    final skipped = loader.load(show, episodes[1]);
    final latest = loader.load(show, episodes[0]);
    barrier.complete();
    await pumpEventQueue();

    expect(await skipped, isNull);
    expect(repository.requests, hasLength(2));
    repository.requests.first.complete(_plan('stale'));
    expect(await first, isNull);
    repository.requests.last.complete(_plan('latest'));
    expect((await latest)?.session, 'latest');
    expect(repository.released, ['stale']);
  });

  test('a prepared plan takes over without waiting for cancellation', () async {
    final repository = _Repository();
    final loader = PlaybackLoader(repository);
    final opening = loader.load(show, episodes[0]);
    await pumpEventQueue();
    final barrier = Completer<void>();
    repository.cancelBarrier = barrier.future;
    addTearDown(barrier.complete);

    final prepared = _plan('prepared');
    PlaybackPlan? accepted;
    final takeover = loader.use(prepared).then((plan) => accepted = plan);
    await pumpEventQueue();

    expect(accepted, same(prepared));
    expect(repository.cancellations, 1);
    repository.requests.single.complete(_plan('stale'));
    expect(await opening, isNull);
    expect(await takeover, same(prepared));
    expect(repository.released, ['stale']);
    await loader.close();
    expect(repository.cancellations, 1);
  });
}
