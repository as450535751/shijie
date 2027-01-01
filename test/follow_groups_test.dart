import 'dart:convert';

import 'package:duanju_app/follow_groups.dart';
import 'package:duanju_app/follow_list.dart';
import 'package:duanju_app/follow_updater.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/webdav_sync_data.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

Future<String> _add(LocalStore store, String name) async {
  await store.updateFollowGroups(
    (groups) => groups.saveName(name),
    epoch: store.profileEpoch,
  );
  return store.followGroups.names.keys.last;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final a = drama('a', title: '春天');
  final b = drama('b', title: '冬天');
  final c = drama('c', title: '春天', source: 'other');

  test(
    'group names are trimmed, unique and distinct from built-in filters',
    () {
      final groups = const FollowGroups.empty().saveName(' Drama ');
      final id = groups.names.keys.single;
      expect(groups.names[id], 'Drama');
      for (final name in [
        ' ',
        '未分组',
        '全部',
        'ALL',
        'Ungrouped',
        'drama',
        '剧' * 25,
      ]) {
        expect(() => groups.saveName(name), throwsStateError);
      }
      expect(groups.saveName('DRAMA', id: id).names[id], 'DRAMA');
      expect(() => groups.reorder([id, id]), throwsStateError);
      expect(
        () => FollowGroups.fromJson({
          id: ['a', -1, 1],
        }),
        throwsFormatException,
      );
      expect(
        () => FollowGroups.fromJson({
          'bad': ['a', 0, 1],
        }),
        throwsFormatException,
      );
    },
  );

  test(
    'groups combine with source and title while preserving follow order',
    () {
      FilteredFollows filter(
        String? group, {
        String source = '',
        String query = '',
      }) => filterFollows(
        [a, b, c],
        source: source,
        groupId: group,
        groupOf: (id) => id == b.id ? '' : 'weekend',
        matches: (title) => title.contains(query),
      );
      expect(filter(null).shown, [a, b, c]);
      expect(filter('').shown, [b]);
      expect(filter('weekend').shown, [a, c]);
      final view = filter('weekend', source: a.source, query: '春');
      expect(view.shown, [a]);
      expect(view.counts, {null: 1, 'weekend': 1});
      expect(filter('', query: '春').hasTargets, isTrue);
      expect(filter('', source: c.source).hasTargets, isFalse);
    },
  );

  test(
    'concurrent group changes keep independent groups and respect deletion',
    () {
      final original = const FollowGroups.empty().saveName('周末');
      final id = original.names.keys.single;
      final other = const FollowGroups.empty().saveName('周末');
      final both = original.merge(other);
      expect(both.names.values, ['周末', '周末 (2)']);
      expect(both.names.keys, other.merge(original).names.keys);
      final removed = original.remove(id);
      final remote = original.saveName('假期', id: id).saveName('假日', id: id);
      expect(removed.merge(remote).names, isEmpty);
      expect(remote.merge(removed).names, isEmpty);
      expect(removed.merge(both).names, other.names);
    },
  );

  test(
    'moves survive updates, rename, ordering and restart; delete keeps the library',
    () async {
      final store = await openStore();
      final epoch = store.profileEpoch;
      await store.toggleFavorite(a);
      await store.toggleFavorite(b);
      await store.saveWatch(watching(a, episode: 3));
      final one = await _add(store, '待看');
      final two = await _add(store, '已看');
      await store.assignFollowGroups({a.id: one, b.id: one}, epoch: epoch);
      await store.refreshDramas([drama('a', episodes: 83)]);
      expect(store.following(a.id)?.newEpisodes, 3);
      await store.assignFollowGroups({a.id: two, b.id: ''}, epoch: epoch);
      expect(store.following(a.id)?.newEpisodes, 3);
      await store.markUpdatesRead(a.id);
      await store.updateFollowGroups(
        (groups) => groups.saveName('在看', id: two).reorder([two, one]),
        epoch: epoch,
      );
      final reopened = await restartStore(store);
      expect(reopened.followGroups.names.values, ['在看', '待看']);
      expect(reopened.followGroupOf(a.id), two);
      expect(reopened.followGroupOf(b.id), '');
      expect(reopened.following(a.id)?.hasUpdates, isFalse);
      await reopened.updateFollowGroups(
        (groups) => groups.remove(two),
        epoch: reopened.profileEpoch,
      );
      await _add(reopened, '在看');
      final finalStore = await restartStore(reopened);
      expect(finalStore.followGroupOf(a.id), '');
      expect(finalStore.favorites.map((d) => d.id), [b.id, a.id]);
      expect(finalStore.watched(a.id)?.episode, 3);
    },
  );

  test(
    'unfollow drops membership; undo can restore a still active group',
    () async {
      final store = await openStore();
      final group = await _add(store, '喜剧');
      await store.toggleFavorite(a, groupId: group);
      await store.removeFavorites({a.id});
      await store.toggleFavorite(a);
      expect(store.followGroupOf(a.id), '');
      await store.toggleFavorite(a);
      await store.toggleFavorite(a, groupId: group);
      expect(store.followGroupOf(a.id), group);
    },
  );

  test(
    'invalid or stale batch changes never partially move a selection',
    () async {
      final store = await openStore();
      await store.toggleFavorite(a);
      await store.toggleFavorite(b);
      final group = await _add(store, '悬疑');
      final epoch = store.profileEpoch;
      for (final changes in [
        {a.id: group, b.id: 'unknown'},
        {a.id: group, c.id: group},
      ]) {
        await expectLater(
          store.assignFollowGroups(changes, epoch: epoch),
          throwsStateError,
        );
        expect(store.followGroupOf(a.id), '');
      }
      await store.assignFollowGroups({b.id: group}, epoch: epoch);
      await expectLater(
        store.assignFollowGroups(
          {a.id: group, b.id: ''},
          previous: {a.id: '', b.id: ''},
          epoch: epoch,
        ),
        throwsStateError,
      );
      await store.setSourceEnabled(a.source, false);
      expect(store.followGroupOf(b.id), '');
      await expectLater(
        store.assignFollowGroups({b.id: ''}, epoch: epoch),
        throwsStateError,
      );
      await store.setSourceEnabled(a.source, true);
      expect(store.followGroupOf(a.id), '');
      expect(store.followGroupOf(b.id), group);
    },
  );

  test(
    'profiles are independent, and old dialogs cannot write after switching',
    () async {
      final store = await openStore();
      await store.saveProfile(
        id: 'default',
        name: '管理员',
        sources: [],
        download: true,
        pin: 'abcdef12',
      );
      await store.saveProfile(
        name: '访客',
        sources: [a.source],
        download: false,
        browse: false,
      );
      final visitor = store.profiles.firstWhere((profile) => !profile.admin);
      final group = await _add(store, '管理员分组');
      final epoch = store.profileEpoch;
      await store.toggleFavorite(a, groupId: group);
      await store.setFavoriteForProfile(visitor.id, a, following: true);
      await store.switchProfile(visitor.id);
      expect(store.followGroups.names, isEmpty);
      expect(store.followGroupOf(a.id), '');
      final other = await _add(store, '访客分组');
      await store.assignFollowGroups({a.id: other}, epoch: store.profileEpoch);
      await store.switchProfile('default', pin: 'abcdef12');
      expect(store.followGroupOf(a.id), group);
      await expectLater(
        store.assignFollowGroups({a.id: ''}, epoch: epoch),
        throwsStateError,
      );
      await expectLater(
        store.updateFollowGroups(
          (groups) => groups.remove(group),
          epoch: epoch,
        ),
        throwsStateError,
      );
      store.lock();
      expect(store.followGroups.names, isEmpty);
      expect(store.followGroupOf(a.id), '');
      await expectLater(
        store.assignFollowGroups({a.id: ''}, epoch: store.profileEpoch),
        throwsStateError,
      );
    },
  );

  test(
    'manual check targets just one group and excludes other seasons in other groups',
    () async {
      final store = await openStore();
      final group = await _add(store, '在追');
      await store.toggleFavorite(a, groupId: group);
      await store.toggleFavorite(b);
      final repository = FakeRepository();
      repository.details[a.id] = dramaDetail(drama('a', episodes: 81));
      repository.seasonLists[a.id] = [
        DramaSeason(number: 1, drama: a),
        DramaSeason(number: 2, drama: b),
      ];
      final updater = FollowUpdater(repository, store);
      addTearDown(updater.dispose);
      expect(
        (await updater.refresh(groupId: group, source: c.source)).checked,
        0,
      );
      final result = await updater.refresh(groupId: group, source: a.source);
      expect(result.checked, 1);
      expect(result.updated, 1);
      expect(store.followChecks.keys, [a.id]);
      expect(store.following(b.id)?.seasonsSeeded, isFalse);
      expect(store.followGroupOf(a.id), group);
      expect((await updater.refresh(groupId: '')).checked, 1);
      expect(repository.forcedDetailRequests, 2);
    },
  );

  test(
    'backup round trip, merge with local groups, and legacy restore',
    () async {
      final source = await openStore();
      await source.toggleFavorite(a);
      final legacy = await source.exportBackup();
      final group = await _add(source, '周末');
      await source.assignFollowGroups({
        a.id: group,
      }, epoch: source.profileEpoch);
      final content = await source.exportBackup();
      final store = await openStore();
      final local = await _add(store, '本地');
      await store.toggleFavorite(b, groupId: local);
      await store.importBackup(content, merge: true);
      expect(store.followGroupOf(a.id), group);
      expect(store.followGroupOf(b.id), local);
      await store.importBackup(legacy, merge: true);
      expect(store.followGroupOf(a.id), group);
      await store.importBackup(content);
      expect(store.followGroupOf(a.id), group);
      expect(store.followGroups.names, {group: '周末'});
      await store.importBackup(legacy);
      expect(store.followGroups.names, isEmpty);
      expect(store.followGroupOf(a.id), '');
      final bad = jsonDecode(content);
      bad['libraries']['default']['settings']['followGroups'][group] = ['坏数据'];
      await expectLater(
        store.importBackup(jsonEncode(bad)),
        throwsFormatException,
      );
    },
  );

  test(
    'WebDAV preserves moves, removals and empty groups across stale devices',
    () async {
      final store = await openStore();
      final epoch = store.profileEpoch;
      final one = await _add(store, '第一组');
      final two = await _add(store, '第二组');
      await store.toggleFavorite(a, groupId: one);
      await store.toggleFavorite(b, groupId: two);
      final first = SyncSnapshot.decode(
        (await store.exportSyncSnapshot()).encode(),
      );
      final remote = await openStore();
      await remote.applySyncSnapshot(first, epoch: remote.profileEpoch);
      expect(remote.followGroupOf(a.id), one);
      expect(remote.followGroupOf(b.id), two);
      await store.assignFollowGroups({a.id: two, b.id: ''}, epoch: epoch);
      await store.updateFollowGroups(
        (groups) => groups.remove(one),
        epoch: epoch,
      );
      await _add(store, '空分组');
      final latest = SyncSnapshot.decode(
        (await store.exportSyncSnapshot()).encode(),
      );
      expect(latest.fingerprint, isNot(first.fingerprint));
      await remote.mergeRemoteSyncSnapshot(
        latest,
        epoch: remote.profileEpoch,
        now: DateTime.now(),
      );
      await remote.mergeRemoteSyncSnapshot(
        first,
        epoch: remote.profileEpoch,
        now: DateTime.now(),
      );
      final reopened = await restartStore(remote);
      expect(reopened.followGroupOf(a.id), two);
      expect(reopened.followGroupOf(b.id), '');
      expect(reopened.followGroups.names.values, ['第二组', '空分组']);
      final merged = mergeSyncSnapshots(first, latest).merged;
      expect(
        merged.fingerprint,
        mergeSyncSnapshots(latest, first).merged.fingerprint,
      );
      expect(mergeSyncSnapshots(merged, latest).localChanged, isFalse);
    },
  );

  test(
    'an older sync format preserves local membership and accepts further edits',
    () async {
      final store = await openStore();
      await store.toggleFavorite(a);
      final old = SyncSnapshot.decode(
        (await store.exportSyncSnapshot()).encode(),
      );
      final group = await _add(store, '最近');
      final epoch = store.profileEpoch;
      await store.assignFollowGroups({a.id: group}, epoch: epoch);
      await store.applySyncSnapshot(old, epoch: epoch);
      expect(store.followGroupOf(a.id), group);
      await store.assignFollowGroups({a.id: ''}, epoch: epoch);
      await store.mergeRemoteSyncSnapshot(
        old,
        epoch: epoch,
        now: DateTime.now(),
      );
      expect(store.followGroupOf(a.id), '');
      expect(store.followGroups.names, {group: '最近'});
    },
  );
}
