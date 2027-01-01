import 'dart:async';

import 'package:duanju_app/catalog_updates.dart';
import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/download_collections.dart';
import 'package:duanju_app/download_preferences.dart';
import 'package:duanju_app/drama_details.dart';
import 'package:duanju_app/episode_download_selection.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/detail/tv_download_selection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

const _drama = Drama(id: 'demo:a', source: 'demo', title: 'A');
const _other = Drama(id: 'demo:b', source: 'demo', title: 'B');

Episode _episode(int number, {String? route, bool vip = false}) => Episode({
  'id': 'demo:a:${route ?? ''}$number',
  'currentEpisode': number,
  'title': route == null ? '$number' : '$route · $number',
  'vip': vip,
}, number);

DownloadJob _job(int number, String state, {Drama drama = _drama}) =>
    DownloadJob(
      id: 'j$number',
      drama: drama,
      episode: _episode(number),
      state: state,
    );

class _Store extends Fake with ChangeNotifier implements LocalStore {
  @override
  int profileEpoch = 1;
  @override
  bool canDownload = true;
  bool allowed = true;
  @override
  DownloadPreferences downloadPreferences = const DownloadPreferences();
  @override
  bool allowsSource(String source) => allowed && source == _drama.source;
  @override
  WatchEntry? watched(String id) => null;
  @override
  bool isFavorite(String id) => false;
  @override
  Future<void> refreshDrama(Drama drama) async {}

  void change() => notifyListeners();
}

class _Repository extends Fake implements AppRepository {
  @override
  final catalogUpdates = CatalogUpdates();
  @override
  bool supportsDownloads = true;
  List<DownloadJob> jobs = [];
  Future<List<DownloadJob>>? response;

  @override
  Future<List<DownloadJob>> downloads() => response ?? Future.value(jobs);
  @override
  Future<DramaDetail> detail(Drama drama) async =>
      DramaDetail(drama, [_episode(1)]);
  @override
  Future<Drama?> supplementMetadata(Drama drama) async => null;
  @override
  Future<List<DramaSeason>> seasons(Drama drama) async => [];
}

class _Fixture {
  _Fixture(List<Episode> episodes) : detail = DramaDetail(_drama, episodes) {
    details = DramaDetails(repository, store, _drama, initialDetail: detail);
    addTearDown(() {
      details.dispose();
      store.dispose();
      repository.catalogUpdates.dispose();
    });
  }

  final store = _Store();
  final repository = _Repository();
  final DramaDetail detail;
  late final DramaDetails details;

  TvDownloadSelection open({int? initialIndex}) {
    final selection = TvDownloadSelection(
      details,
      detail,
      initialIndex: initialIndex,
    );
    addTearDown(selection.dispose);
    return selection;
  }
}

void main() {
  for (final includeVip in [false, true]) {
    test(
      'default picks match the local picker on each route (VIP: $includeVip)',
      () async {
        final episodes = [
          for (final number in [3, 12, 6, 19, 21])
            for (final route in ['线路A', '线路B'])
              _episode(number, route: route, vip: number == 12),
        ];
        final fixture = _Fixture(episodes);
        fixture.store.downloadPreferences = DownloadPreferences(
          includeVip: includeVip,
        );
        fixture.repository.jobs = [_job(6, 'completed'), _job(19, 'queued')];
        final local = EpisodeDownloadSelection(
          episodes,
          routeName: '线路B',
          includeVip: includeVip,
          locked: (index) => const {6, 19}.contains(episodes[index].number),
        );
        final selection = fixture.open(initialIndex: 1);
        expect(await selection.refresh(), isTrue);
        for (final index in [1, 0, 1]) {
          final route = selection.routes[index];
          local.selectRoute(route.name);
          selection.selectRoute(index);
          expect(selection.count, local.count);
          expect(selection.allSelected, isTrue);
          for (final (position, entry) in route.entries.indexed) {
            final checked =
                selection.markAt(position) == TvDownloadMark.selected;
            expect(checked == local.contains(entry.index), isTrue);
          }
          selection.toggleAll();
          expect(selection.count, 0);
        }
      },
    );
  }

  test(
    'queue refresh keeps manual unchecks, VIP picks and deselect all',
    () async {
      final fixture = _Fixture([
        _episode(2),
        _episode(4, vip: true),
        _episode(6),
        _episode(8),
      ]);
      final selection = fixture.open();
      await selection.refresh();
      expect(selection.count, 3);
      selection.toggle(0);
      selection.toggle(1);
      final wait = Completer<List<DownloadJob>>();
      fixture.repository.response = wait.future;
      final refresh = selection.refresh();
      selection.toggle(2);
      wait.complete([_job(8, 'queued')]);
      expect(await refresh, isTrue);
      expect(selection.count, 1);
      expect(selection.markAt(1) == TvDownloadMark.selected, isTrue);
      fixture.repository.response = null;
      await selection.refresh();
      expect(selection.count, 1);
      selection.toggleAll();
      expect(selection.count, 4);
      selection.toggleAll();
      await selection.refresh();
      expect(selection.count, 0);
      expect(selection.canSubmit, isFalse);
      selection.dispose();
      final reopened = fixture.open();
      await reopened.refresh();
      expect(reopened.count, 3);
    },
  );

  test('only the latest initial read can apply default picks', () async {
    final fixture = _Fixture([_episode(1), _episode(2)]);
    final selection = fixture.open();
    final old = Completer<List<DownloadJob>>();
    fixture.repository.response = old.future;
    final stale = selection.refresh();
    expect(selection.count, 0);
    expect(selection.canSubmit, isFalse);
    fixture.repository.response = null;
    fixture.repository.jobs = [_job(2, 'completed')];
    expect(await selection.refresh(), isTrue);
    expect(selection.count, 1);
    selection.toggle(0);
    old.complete([]);
    expect(await stale, isFalse);
    expect(selection.count, 0);
    expect(selection.markAt(1) == TvDownloadMark.downloaded, isTrue);
  });

  test(
    'submit and retry exclude unchecked and newly queued episodes',
    () async {
      final episodes = [_episode(2), _episode(5), _episode(8), _episode(11)];
      final fixture = _Fixture(episodes);
      final selection = fixture.open();
      await selection.refresh();
      selection.toggle(1);
      expect(
        await selection.submit((_, items) async {
          expect(items.length, 3);
          expect(items.contains(episodes[1]), isFalse);
          return false;
        }),
        isFalse,
      );
      fixture.repository.jobs = [_job(2, 'queued'), _job(11, 'completed')];
      await selection.refresh();
      expect(selection.count, 1);
      expect(selection.allSelected, isFalse);
      expect(
        await selection.submit((_, items) async {
          expect(identical(items.single, episodes[2]), isTrue);
          return true;
        }),
        isTrue,
      );
    },
  );

  test(
    'permission loss during first read cannot restore default picks',
    () async {
      final fixture = _Fixture([_episode(1)]);
      final selection = fixture.open();
      final wait = Completer<List<DownloadJob>>();
      fixture.repository.response = wait.future;
      final reading = selection.refresh();
      fixture.store.canDownload = false;
      fixture.store.change();
      fixture.store.canDownload = true;
      fixture.store.change();
      wait.complete([]);
      expect(await reading, isFalse);
      expect(selection.count, 0);
      expect(selection.canSubmit, isFalse);
      expect(selection.canToggleAll, isFalse);
    },
  );

  test(
    'an initially locked route cannot submit even after select all',
    () async {
      final fixture = _Fixture([_episode(1), _episode(2)]);
      fixture.repository.jobs = [_job(1, 'completed'), _job(2, 'paused')];
      final selection = fixture.open();
      await selection.refresh();
      expect(selection.allSelected, isFalse);
      expect(selection.canToggleAll, isFalse);
      selection.toggleAll();
      expect(selection.count, 0);
      expect(
        await selection.submit((_, _) => fail('locked selection')),
        isFalse,
      );
    },
  );

  test('empty list and missing or mismatched details cannot start', () {
    final empty = _Fixture([]);
    expect(tvEpisodeRangeSize(0), 1);
    expect(TvDownloadSelection.available(empty.details, empty.detail), isFalse);
    final fixture = _Fixture([_episode(1)]);
    final episodes = fixture.detail.episodes;
    for (final detail in [
      null,
      DramaDetail(_other, episodes),
      DramaDetail(_drama, List.of(episodes)),
    ]) {
      expect(TvDownloadSelection.available(fixture.details, detail), isFalse);
    }
  });

  for (final (count, size) in [
    (1, 1),
    (40, 40),
    (41, 20),
    (200, 20),
    (201, 100),
    (1001, 200),
  ]) {
    test('range boundaries and selection across $count episodes', () async {
      final episodes = List.generate(count, (i) => _episode(i + 11));
      final selection = _Fixture(episodes).open();
      expect(tvEpisodeRangeSize(count), size);
      expect(selection.current, isTrue);
      selection.toggle(0);
      selection.toggleAll();
      expect(selection.canSubmit, isFalse);
      expect(selection.count, 0);
      expect(await selection.refresh(), isTrue);
      expect(selection.count, count);
      expect(selection.allSelected, isTrue);
      selection.toggleAll();
      expect(selection.count, 0);
      final indexes = <int>{0, size - 1, if (size < count) size, count - 1};
      for (final index in indexes.toList().reversed) {
        selection.toggle(index);
      }
      selection.toggle(-1);
      selection.toggle(count);
      expect(selection.count, indexes.length);
      expect(
        await selection.submit((_, items) async {
          expect(items.length, indexes.length);
          for (final (i, index) in indexes.indexed) {
            expect(identical(items[i], episodes[index]), isTrue);
          }
          return true;
        }),
        isTrue,
      );
    });
  }

  test(
    'VIP preference affects select all; manual picks are preserved',
    () async {
      final fixture = _Fixture([_episode(5, vip: true), _episode(7)]);
      final selection = fixture.open();
      await selection.refresh();
      expect(selection.allSelected, isTrue);
      expect(selection.count, 1);
      expect(selection.markAt(0) == TvDownloadMark.available, isTrue);
      selection.toggleAll();
      selection.toggle(0);
      selection.toggleAll();
      expect(selection.count, 2);
      selection.toggleAll();
      expect(selection.count, 0);
      fixture.store.downloadPreferences = const DownloadPreferences(
        includeVip: true,
      );
      final includingVip = fixture.open();
      await includingVip.refresh();
      expect(includingVip.allSelected, isTrue);
      expect(includingVip.count, 2);
    },
  );

  test(
    'manual VIP selection is possible when bulk selection is empty',
    () async {
      final selection = _Fixture([_episode(5, vip: true)]).open();
      await selection.refresh();
      expect(selection.availableIndex(0), 0);
      expect(selection.canToggleAll, isFalse);
      expect(selection.count, 0);
      selection.toggle(0);
      expect(selection.canSubmit, isTrue);
      selection.toggleAll();
      expect(selection.count, 0);
    },
  );

  test(
    'route positions map to the original episodes and marks by number',
    () async {
      final episodes = [
        for (final number in [4, 12, 9])
          for (final route in ['线路A', '线路B']) _episode(number, route: route),
      ];
      final fixture = _Fixture(episodes);
      fixture.repository.jobs = [
        _job(4, 'completed'),
        _job(9, 'paused'),
        _job(12, 'queued', drama: _other),
      ];
      final selection = fixture.open(initialIndex: 3);
      await selection.refresh();
      expect(selection.routeIndex, 1);
      expect(selection.episodes.length, 3);
      expect(selection.localIndex(3), 1);
      expect(selection.localIndex(2), -1);
      expect(selection.markAt(0) == TvDownloadMark.downloaded, isTrue);
      expect(selection.markAt(2) == TvDownloadMark.queued, isTrue);
      expect(selection.markAt(1) == TvDownloadMark.selected, isTrue);
      expect(selection.count, 1);
      selection.toggleAll();
      selection.toggle(0);
      selection.toggle(2);
      expect(selection.count, 0);
      selection.toggle(1);
      expect(selection.count, 1);
      expect(
        await selection.submit((_, items) async {
          expect(identical(items.single, episodes[3]), isTrue);
          return false;
        }),
        isFalse,
      );
      selection.selectRoute(0);
      expect(selection.markAt(0) == TvDownloadMark.downloaded, isTrue);
      expect(selection.markAt(1) == TvDownloadMark.selected, isTrue);
      expect(selection.count, 1);
      expect(
        await selection.submit((_, items) async {
          expect(identical(items.single, episodes[2]), isTrue);
          return true;
        }),
        isTrue,
      );
    },
  );

  test('route defaults to playback route without changing playback', () async {
    final fixture = _Fixture([
      _episode(1, route: '线路A'),
      _episode(1, route: '线路B'),
    ]);
    fixture.details.selectRoute('线路B');
    final selection = fixture.open();
    await selection.refresh();
    expect(selection.routeIndex, 1);
    expect(selection.count, 1);
    selection.toggleAll();
    selection.selectRoute(-1);
    selection.selectRoute(1);
    expect(selection.count, 0);
    selection.selectRoute(0);
    expect(selection.count, 1);
    expect(fixture.details.routeName == '线路B', isTrue);
  });

  test(
    'one selection per real episode number, even within one route',
    () async {
      final episodes = [_episode(12), _episode(12), _episode(7)];
      final selection = _Fixture(episodes).open();
      await selection.refresh();
      expect(selection.count, 2);
      expect(selection.markAt(0) == TvDownloadMark.selected, isTrue);
      expect(selection.markAt(1) == TvDownloadMark.available, isTrue);
      selection.toggleAll();
      selection.toggle(0);
      selection.toggle(1);
      expect(selection.count, 1);
      expect(selection.markAt(0) == TvDownloadMark.available, isTrue);
      expect(selection.markAt(1) == TvDownloadMark.selected, isTrue);
      selection.toggleAll();
      expect(selection.count, 2);
      await selection.submit((_, items) async {
        expect(items.length, 2);
        expect(identical(items.first, episodes[1]), isTrue);
        return true;
      });
    },
  );

  test(
    'latest marks win and remove locked picks without reselecting',
    () async {
      final fixture = _Fixture([_episode(3), _episode(6)]);
      final selection = fixture.open();
      await selection.refresh();
      expect(selection.count, 2);
      final old = Completer<List<DownloadJob>>();
      fixture.repository.response = old.future;
      final stale = selection.refresh();
      fixture.repository.response = null;
      fixture.repository.jobs = [_job(3, 'completed'), _job(6, 'queued')];
      expect(await selection.refresh(), isTrue);
      old.complete([]);
      expect(await stale, isFalse);
      expect(selection.availableIndex(0), isNull);
      expect(selection.canToggleAll, isFalse);
      expect(selection.canSubmit, isFalse);
      expect(selection.count, 0);
      fixture.repository.jobs = [_job(6, 'removing')];
      await selection.refresh();
      expect(selection.count, 0);
      selection.toggleAll();
      expect(selection.count, 2);
    },
  );

  test('failed initial read never enables submission', () async {
    final fixture = _Fixture([_episode(1)]);
    final selection = fixture.open();
    fixture.repository.response = Future.error(StateError('read'));
    await expectLater(selection.refresh(), throwsStateError);
    selection.toggle(0);
    expect(selection.count, 0);
    expect(selection.canSubmit, isFalse);
  });

  test('duplicate confirmation is ignored and failure allows retry', () async {
    final selection = _Fixture([_episode(1)]).open();
    await selection.refresh();
    expect(selection.canSubmit, isTrue);
    final result = Completer<bool>();
    var calls = 0;
    Future<bool> enqueue(LocalStore access, List<Episode> items) {
      calls++;
      return result.future;
    }

    final first = selection.submit(enqueue);
    expect(selection.submitting, isTrue);
    selection.toggle(0);
    selection.toggleAll();
    expect(selection.count, 1);
    expect(await selection.submit(enqueue), isFalse);
    expect(calls, 1);
    result.complete(false);
    expect(await first, isFalse);
    expect(selection.canSubmit, isTrue);
    expect(await selection.submit((_, _) async => true), isTrue);
    expect(await selection.submit(enqueue), isFalse);
    expect(calls, 1);
  });

  for (final change in ['profile', 'access', 'download', 'repository']) {
    test('$change revocation invalidates selection permanently', () async {
      final fixture = _Fixture([_episode(1)]);
      final selection = fixture.open();
      await selection.refresh();
      expect(selection.count, 1);
      switch (change) {
        case 'profile':
          fixture.store.profileEpoch++;
        case 'access':
          fixture.store.allowed = false;
        case 'download':
          fixture.store.canDownload = false;
        case 'repository':
          fixture.repository.supportsDownloads = false;
      }
      fixture.store.change();
      expect(
        TvDownloadSelection.available(fixture.details, fixture.detail),
        isFalse,
      );
      fixture.store.allowed = true;
      fixture.store.canDownload = true;
      fixture.repository.supportsDownloads = true;
      fixture.store.change();
      expect(selection.current, isFalse);
      expect(selection.count, 0);
      expect(
        await selection.submit((_, _) => fail('stale selection')),
        isFalse,
      );
    });
  }

  test('identical detail reload invalidates pending submission', () async {
    final fixture = _Fixture([_episode(1)]);
    final selection = fixture.open();
    await selection.refresh();
    expect(selection.canSubmit, isTrue);
    final wait = Completer<void>();
    var count = 0;
    final submitted = selection.submit((access, items) async {
      expect(access.canDownload, isTrue);
      expect(access.allowsSource(_drama.source), isTrue);
      expect(access.allowsSource('none'), isFalse);
      expect(access.profileEpoch == fixture.store.profileEpoch, isTrue);
      expect(
        access.downloadPreferences == fixture.store.downloadPreferences,
        isTrue,
      );
      await wait.future;
      if (access.canDownload) count += items.length;
      return true;
    });
    await fixture.details.load(initialDetail: fixture.detail);
    wait.complete();
    expect(await submitted, isFalse);
    expect(count, 0);
    expect(selection.current, isFalse);
    expect(fixture.open().current, isTrue);
  });

  test('changing seasons discards late marks and stale episodes', () async {
    final fixture = _Fixture([_episode(1)]);
    final selection = fixture.open();
    final wait = Completer<List<DownloadJob>>();
    fixture.repository.response = wait.future;
    final reading = selection.refresh();
    await fixture.details.selectSeason(
      const DramaSeason(number: 2, drama: _other),
    );
    wait.complete([_job(1, 'queued')]);
    expect(await reading, isFalse);
    expect(selection.current, isFalse);
    expect(selection.canSubmit, isFalse);
  });

  test(
    'initial position skips existing jobs and wraps on the active route',
    () async {
      final episodes = [
        for (var number = 10; number < 51; number++)
          for (final route in ['线路A', '线路B']) _episode(number, route: route),
      ];
      final fixture = _Fixture(episodes);
      fixture.repository.jobs = [
        _job(10, 'completed'),
        _job(29, 'failed'),
        _job(50, 'converting'),
      ];
      final selection = fixture.open(initialIndex: 1);
      await selection.refresh();
      expect(selection.availableIndex(0), 1);
      expect(selection.availableIndex(19), 20);
      expect(selection.availableIndex(40), 1);
      expect(selection.count, 38);
      selection.toggleAll();
      selection.toggle(39);
      selection.toggle(20);
      selection.toggle(1);
      fixture.store.change();
      expect(selection.count, 3);
      await selection.submit((_, items) async {
        expect(items.length, 3);
        for (final (i, global) in [3, 41, 79].indexed) {
          expect(identical(items[i], episodes[global]), isTrue);
        }
        return true;
      });
    },
  );

  test(
    'revocation between batches blocks remaining work even after restore',
    () async {
      final fixture = _Fixture(
        List.generate(downloadBatchSize + 1, (index) => _episode(index + 1)),
      );
      final selection = fixture.open();
      await selection.refresh();
      expect(selection.count, downloadBatchSize + 1);
      var batches = 0;
      final submitted = await selection.submit((access, items) async {
        expect(items.length, downloadBatchSize + 1);
        for (var i = 0; i < items.length; i += downloadBatchSize) {
          if (!access.canDownload || !access.allowsSource(_drama.source)) break;
          batches++;
          fixture.store.canDownload = false;
          fixture.store.change();
          fixture.store.canDownload = true;
          fixture.store.change();
        }
        expect(access.canDownload, isFalse);
        expect(access.allowsSource(_drama.source), isFalse);
        return true;
      });
      expect(submitted, isFalse);
      expect(batches, 1);
    },
  );

  test('an earlier confirmation cannot be reused on retry', () async {
    final selection = _Fixture([_episode(1)]).open();
    await selection.refresh();
    expect(selection.count, 1);
    late LocalStore previous;
    await selection.submit((access, _) async {
      previous = access;
      return false;
    });
    expect(previous.canDownload, isFalse);
    await selection.submit((access, _) async {
      expect(previous.canDownload, isFalse);
      expect(access.canDownload, isTrue);
      selection.dispose();
      expect(access.canDownload, isFalse);
      return false;
    });
    expect(selection.canSubmit, isFalse);
  });

  test('disposed selection ignores delayed failures', () async {
    final fixture = _Fixture([_episode(1)]);
    final selection = fixture.open();
    final wait = Completer<List<DownloadJob>>();
    fixture.repository.response = wait.future;
    final reading = selection.refresh();
    selection.dispose();
    wait.completeError(StateError('read'));
    expect(await reading, isFalse);
    expect(selection.current, isFalse);
  });
}
