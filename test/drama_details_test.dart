import 'package:duanju_app/drama_details.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/local_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/source_fixture.dart';

DramaDetails _open(FakeRepository repository, LocalStore store, Drama drama) {
  final details = DramaDetails(repository, store, drama);
  addTearDown(details.dispose);
  return details;
}

void main() {
  setUpAll(installSourceFixture);
  final first = drama('a', title: '剧甲');

  test(
    'detail metadata preserves the poster already shown in discovery',
    () async {
      const poster = 'https://images.example.invalid/catalog.jpg';
      final listed = Drama(
        id: first.id,
        source: first.source,
        title: first.title,
        cover: poster,
      );
      final repository = FakeRepository();
      final store = await openStore();
      for (final detailCover in [
        '',
        'https://images.example.invalid/cover-placeholder.png',
        'https://images.example.invalid/unverified.jpg',
      ]) {
        repository.details[first.id] = dramaDetail(
          Drama(
            id: first.id,
            source: first.source,
            cover: detailCover,
            title: '详情标题',
          ),
          count: 2,
        );
        final details = _open(repository, store, listed);
        await details.load();
        expect(details.drama.cover, poster);
        expect(details.drama.title, '详情标题');
        expect(details.episodes, hasLength(2));
        expect(repository.catalogUpdates.current(listed).cover, poster);
      }
    },
  );

  test('detail can add and refresh headers for the existing poster', () async {
    const poster = 'https://images.example.invalid/catalog.jpg';
    const detailPoster = '$poster@Referer=https://site.example.invalid/catalog';
    final listed = Drama(
      id: first.id,
      source: first.source,
      title: first.title,
      cover: poster,
    );
    final repository = FakeRepository()
      ..details[first.id] = dramaDetail(
        Drama(
          id: first.id,
          source: first.source,
          title: first.title,
          cover: detailPoster,
        ),
      );
    final store = await openStore();
    final details = _open(repository, store, listed);
    await details.load();

    expect(details.drama.cover, detailPoster);
    expect(repository.catalogUpdates.current(listed).cover, detailPoster);
    final renewed = Drama(
      id: first.id,
      source: first.source,
      title: first.title,
      cover: '$poster?sig=new@User-Agent=CoverAgent',
    );
    expect(details.drama.merge(renewed).cover, renewed.cover);
    expect(details.drama.merge(listed).cover, detailPoster);
  });

  test('loads episodes and opens the group of the resume episode', () async {
    final repository = FakeRepository()
      ..details[first.id] = dramaDetail(
        Drama(id: first.id, source: first.source, title: '剧甲', tags: ['甜宠']),
      );
    final store = await openStore();
    await store.saveWatch(watching(first, episode: 35));
    final details = _open(repository, store, first);
    await pumpEventQueue();

    expect(details.loading, isFalse);
    expect(details.drama.tags, ['甜宠']);
    expect(details.episodes, hasLength(80));
    expect(details.groupCount, 3);
    expect(details.group, 1);
    expect(details.groupLabel(2), '61-80');
    expect(details.groupEpisodes.first.number, 31);
    expect(details.currentIndex, 34);
    expect(details.resumeIndex, 34);

    details.selectGroup(2);
    expect(details.groupEpisodes.map((episode) => episode.number).last, 80);
  });

  test(
    'an alternate source uses the requested episode, then the existing history',
    () async {
      final repository = FakeRepository();
      final store = await openStore();
      await store.saveWatch(watching(first, episode: 2));

      final alternate = DramaDetails(
        repository,
        store,
        first,
        initialEpisode: 35,
        initialDetail: dramaDetail(first),
      );
      addTearDown(alternate.dispose);
      await pumpEventQueue();
      expect(repository.detailRequests, 0);
      expect(alternate.episodes[alternate.resumeIndex].number, 35);
      expect(alternate.group, 1);
      alternate.consumeInitialEpisode();
      expect(alternate.episodes[alternate.resumeIndex].number, 2);

      final shorter = DramaDetails(
        repository,
        store,
        first,
        initialEpisode: 35,
        initialDetail: dramaDetail(first, count: 4),
      );
      addTearDown(shorter.dispose);
      await pumpEventQueue();
      expect(shorter.episodes[shorter.resumeIndex].number, 1);
    },
  );

  test(
    'a source transfer carries position only to the matching episode',
    () async {
      final repository = FakeRepository();
      final store = await openStore();
      await store.saveWatch(watching(first, episode: 2));
      final details = DramaDetails(
        repository,
        store,
        first,
        initialDetail: dramaDetail(first),
        initialResume: (
          episode: 35,
          position: 42,
          finished: false,
          label: null,
        ),
      );
      addTearDown(details.dispose);

      expect(details.loading, isFalse);
      expect(details.resumeIndex, 34);
      expect(details.group, 1);
      expect(details.resumePositionAt(34, useHistory: false), 42);
      expect(details.resumePositionAt(0), 0);
      expect(details.searchResume?.position, 42);
      expect(store.watched(first.id)?.episode, 2);

      await store.saveWatch(watching(first, episode: 36, position: 23));
      expect(details.resumeIndex, 35);
      expect(details.resumePositionAt(35), 23);
    },
  );

  test(
    'a source transfer with no matching episode leaves local progress intact',
    () async {
      final repository = FakeRepository();
      final store = await openStore();
      await store.saveWatch(watching(first, episode: 2));
      final details = DramaDetails(
        repository,
        store,
        first,
        initialDetail: dramaDetail(first, count: 4),
        initialResume: (
          episode: 35,
          position: 42,
          finished: false,
          label: null,
        ),
      );
      addTearDown(details.dispose);

      expect(details.canAutoplay, isFalse);
      expect(details.resumeIndex, 1);
      expect(details.resumePositionAt(1), store.watched(first.id)?.position);
    },
  );

  test('a finished episode resumes from the next one', () async {
    final repository = FakeRepository()
      ..details[first.id] = dramaDetail(first, count: 10);
    final store = await openStore();
    await store.saveWatch(watching(first, episode: 4, position: 100));
    final details = _open(repository, store, first);
    await pumpEventQueue();

    expect(details.currentIndex, 3);
    expect(details.resumeIndex, 4);
    expect(details.groupCount, 1);
  });

  test(
    'reopening reuses episodes and explicit refresh replaces them',
    () async {
      final repository = FakeRepository()
        ..details[first.id] = dramaDetail(first, count: 2);
      final store = await openStore();
      final opened = _open(repository, store, first);
      await pumpEventQueue();
      expect(opened.episodes, hasLength(2));

      repository.details[first.id] = dramaDetail(first, count: 3);
      final reopened = _open(repository, store, first);
      await pumpEventQueue();
      expect(reopened.episodes, hasLength(2));
      expect(repository.detailRequests, 1);

      await reopened.load();
      expect(reopened.episodes, hasLength(3));
      final afterRefresh = _open(repository, store, first);
      await pumpEventQueue();
      expect(afterRefresh.episodes, hasLength(3));
      expect(repository.detailRequests, 2);

      repository.details[first.id] = dramaDetail(first, count: 4);
      repository.catalogUpdates.invalidateDetails();
      final invalidated = _open(repository, store, first);
      await pumpEventQueue();
      expect(invalidated.episodes, hasLength(4));
      expect(repository.detailRequests, 3);
    },
  );

  test('the detail cache does not cross stores', () async {
    final repository = FakeRepository()
      ..details[first.id] = dramaDetail(first, count: 2);
    _open(repository, await openStore(), first);
    await pumpEventQueue();

    repository.details[first.id] = dramaDetail(first, count: 3);
    final other = _open(repository, await openStore(), first);
    await pumpEventQueue();
    expect(other.episodes, hasLength(3));
    expect(repository.detailRequests, 2);
  });

  test('failures keep the drama and can be retried', () async {
    final repository = FakeRepository()..detailFailure = '站源超时';
    final details = _open(repository, await openStore(), first);
    await pumpEventQueue();

    expect(details.error, contains('站源超时'));
    expect(details.drama.title, '剧甲');
    expect(details.episodes, isEmpty);

    repository
      ..detailFailure = ''
      ..details[first.id] = dramaDetail(first, count: 3);
    await details.load();
    expect(details.error, isNull);
    expect(details.episodes, hasLength(3));
  });

  test('sources outside the profile are never requested', () async {
    final repository = FakeRepository();
    final store = await openStore(viewerPreferences);
    final details = _open(repository, store, drama('x', source: 'dsd'));
    await pumpEventQueue();

    expect(details.allowed, isFalse);
    expect(repository.detailRequests, 0);
  });
}
