import 'dart:async';

import 'package:duanju_app/core_bridge.dart' show AppFailure;
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/live/channels/live_channel_organization.dart';
import 'package:duanju_app/ui/live/directory_integration/directory_access.dart';
import 'package:duanju_app/ui/live/live_library.dart';
import 'package:duanju_app/ui/live/live_manager.dart';
import 'package:duanju_app/ui/live/search/live_search.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fakes.dart';

const _local = LiveChannel(
  importedLiveSource,
  'IPTV',
  LiveRoom(id: 'room', name: 'Original'),
  url: 'https://local.example.test/stream',
  guideId: 'guide',
  headers: {'Referer': 'sample'},
);
const _site = LiveChannel(
  'studio',
  'Studio',
  LiveRoom(id: 'room', name: 'Original', liveStatus: true),
);

class _Repository extends FakeRepository {
  final searches = <(String, String, int)>[];
  final stale = Completer<LiveDirectoryPage>();
  final playback = Completer<LiveMedia>();
  int plays = 0;

  @override
  Future<LiveDirectoryPage> liveDirectory(
    String source, {
    String category = '',
    String query = '',
    String mode = '',
    int page = 1,
    String cursor = '',
  }) async {
    searches.add((source, query, page));
    if (query == 'stale') return stale.future;
    return LiveDirectoryPage(
      rooms: [
        LiveRoom(
          id: page == 1 ? 'room' : 'more',
          name: query,
          liveStatus: true,
        ),
      ],
      hasMore: page == 1,
      nextCursor: page == 1 ? 'next' : '',
    );
  }

  @override
  Future<LiveMedia> livePlayback(
    String source,
    String room, {
    String quality = '',
    bool recover = false,
  }) {
    plays++;
    return playback.future;
  }
}

void main() {
  late LocalStore store;
  late LiveDirectoryAccess access;
  late _Repository repository;
  late LiveDirectorySearch search;
  late LiveSearchController controller;

  setUp(() async {
    final previous = SourceSite.allValues;
    SourceSite.install(const [
      SourceSite('studio', 'Studio', '', live: true),
      SourceSite('other', 'Other', '', live: true),
      SourceSite('disabled', 'Disabled', '', live: true),
      SourceSite(
        'unavailable',
        'Unavailable',
        '',
        available: false,
        live: true,
      ),
      SourceSite('series', 'Series', ''),
    ]);
    addTearDown(() => SourceSite.install(previous));
    store = await openStore();
    await store.setSourceEnabled('disabled', false);
    await store.updateLiveLibrary(
      (data) => {
        ...data,
        'imports': [_local.toJson()],
        'favorites': [_site.toJson(), _local.toJson()],
        liveChannelOrganizationKey: LiveChannelOrganization.empty
            .setAlias(_local.key, 'Alias')
            .createGroup('first', 'My group')
            .assignGroup(_local.key, 'first')
            .toJson(),
      },
    );
    access = LiveDirectoryAccess(store);
    repository = _Repository();
    search = LiveDirectorySearch(access, repository);
    controller = search.controller;
    addTearDown(controller.dispose);
  });

  test(
    'scope changes invalidate replies and preserve per-site paging and keys',
    () async {
      expect(search.sources().map((item) => item.id), ['studio', 'other']);
      controller
        ..setScope(const LiveSearchScope.source('studio'))
        ..setQuery('stale');
      final stale = controller.searchNow();
      await pumpEventQueue();
      expect(repository.searches, [('studio', 'stale', 1)]);
      controller
        ..setScope(const LiveSearchScope.allSources())
        ..setQuery('Alias');
      await controller.searchNow();
      await controller.loadMore('other');
      repository.stale.complete(
        const LiveDirectoryPage(
          rooms: [LiveRoom(id: 'old', name: 'Old')],
        ),
      );
      await stale;
      final results = controller.state.results.toList();
      expect(results.map((item) => item.key), [
        _local.key,
        _site.key,
        'other:room',
        'other:more',
      ]);
      expect(repository.searches, [
        ('studio', 'stale', 1),
        ('studio', 'Alias', 1),
        ('other', 'Alias', 1),
        ('other', 'Alias', 2),
      ]);
      final selection = search.resolve(controller.select(results.first)!)!;
      expect(selection.channel.room.name, 'Original');
      expect(selection.channel.headers, _local.headers);
      expect(selection.channel.guideId, 'guide');
      expect(selection.switchableChannels, hasLength(4));
      await access.remember(selection.channel);
      expect(access.channels('history').single.room.name, 'Original');
      expect(access.organization.displayName(selection.channel), 'Alias');
      controller.setLiveOnly(true);
      await controller.searchNow();
      expect(controller.state.localResults, isEmpty);
      expect(controller.state.results, hasLength(2));
    },
  );

  test(
    'local scope does not send a query and rejects changed imports',
    () async {
      controller
        ..setScope(const LiveSearchScope.source(importedLiveSource))
        ..setQuery('Original');
      await controller.searchNow();
      final selection = controller.select(controller.state.results.single)!;
      expect(search.resolve(selection)?.channel.room.name, 'Original');
      await store.updateLiveLibrary(
        (data) => {
          ...data,
          'imports': [_local.edited(url: 'https://example.test/new').toJson()],
        },
      );
      expect(search.resolve(selection), isNull);
      expect(access.stillImported(_local), isFalse);
      expect(access.playable(_local), isFalse);
      await expectLater(
        access.multiviewMedia(repository, _local),
        throwsA(isA<AppFailure>()),
      );
      await access.remember(_local);
      expect(access.channels('history'), isEmpty);
      expect(repository.searches, isEmpty);
    },
  );

  test(
    'revoked site cannot play, be selected, or append late history',
    () async {
      controller.setQuery('Original');
      await controller.searchNow();
      final result = controller.state.sources['studio']!.results.single;
      final selection = controller.select(result)!;
      final playback = access.multiviewMedia(repository, _site);
      await store.setSourceEnabled('studio', false);
      repository.playback.complete(
        const LiveMedia(url: 'https://example.test/one'),
      );
      await expectLater(playback, throwsA(anything));
      expect(controller.select(result), isNull);
      expect(search.resolve(selection), isNull);
      await access.remember(_site);
      expect(access.channels('history'), isEmpty);
      expect(access.channels('favorites').single.key, _local.key);
      expect(
        (await access.multiviewMedia(repository, _local)).headers,
        _local.headers,
      );
      expect(repository.plays, 1);
    },
  );

  test('profile change stops a refresh batch before the next source', () async {
    await store.updateLiveLibrary(
      (data) => {
        ...data,
        'guideSources': [
          for (final id in ['one', 'two']) {'id': id},
        ],
        'subscriptions': [
          {'id': 'three'},
        ],
      },
    );
    final calls = <String>[];
    await access.refreshStale(
      active: () => true,
      guides: (scoped) async {
        final row = readLiveGuideSources(
          scoped.liveLibrary['guideSources'],
        ).single;
        calls.add(row['id'] as String);
        await store.switchProfile('default');
        expect(scoped.liveLibrary, isEmpty);
        await expectLater(
          scoped.updateLiveLibrary((_) => {}),
          throwsStateError,
        );
      },
      subscriptions: (_) async => fail('stale profile'),
    );
    expect(calls, ['one']);
  });

  test(
    'refresh checks for edits, removals and page disposal between sources',
    () async {
      await store.updateLiveLibrary(
        (data) => {
          ...data,
          'guideSources': [
            {'id': 'first'},
          ],
          'subscriptions': [
            for (final id in ['one', 'two', 'three']) {'id': id},
          ],
        },
      );
      final calls = <String>[];
      var active = true;
      await access.refreshStale(
        active: () => active,
        guides: (scoped) async {
          await scoped.updateLiveLibrary(
            (data) => {
              ...data,
              'guide': ['updated'],
            },
          );
        },
        subscriptions: (scoped) async {
          final row = readLiveSubscriptions(
            scoped.liveLibrary['subscriptions'],
          ).single;
          calls.add(row['id'] as String);
          if (calls.length == 1) {
            await store.updateLiveLibrary(
              (data) => {
                ...data,
                'subscriptions': [
                  {'id': 'one', 'autoRefresh': false},
                  {'id': 'three'},
                ],
              },
            );
          } else {
            active = false;
          }
          await expectLater(
            scoped.updateLiveLibrary((_) => {}),
            throwsStateError,
          );
        },
      );
      expect(calls, ['one', 'three']);
      expect(store.liveLibrary['guide'], ['updated']);
      expect(store.liveLibrary['subscriptions'], hasLength(2));
    },
  );

  test('invalid direct media never falls back to a source request', () async {
    for (final channel in [
      _local.edited(url: ''),
      _local.edited(url: 'file:///example.mkv'),
      _site.edited(url: 'https://example.test/override'),
    ]) {
      expect(access.playable(channel), isFalse);
      await expectLater(
        access.multiviewMedia(repository, channel),
        throwsA(anything),
      );
    }
    expect(repository.plays, 0);
  });

  test(
    'old directory and manager callbacks cannot mutate another epoch',
    () async {
      final manager = access.manager;
      await updateLiveChannelOrganization(
        manager,
        access.organization.setAlias(_site.key, 'Remote'),
      );
      expect(access.organization.displayName(_site), 'Remote');
      controller.setQuery('stale');
      final pending = controller.searchNow();
      await pumpEventQueue();
      await store.switchProfile('default');
      repository.stale.complete(
        const LiveDirectoryPage(
          rooms: [LiveRoom(id: 'late', name: 'Late')],
        ),
      );
      await pending;
      expect(controller.state.results, isEmpty);
      expect(manager.locked, isTrue);
      expect(manager.liveLibrary, isEmpty);
      await expectLater(
        manager.updateLiveLibrary((data) => {}),
        throwsStateError,
      );
      await access.remember(_site);
      expect(store.liveLibrary['history'], isNull);
      final next = LiveDirectoryAccess(store);
      expect(next.organization.displayName(_site), 'Remote');
      expect(next.channels('favorites'), hasLength(2));
    },
  );
}
