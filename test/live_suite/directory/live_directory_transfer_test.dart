import 'dart:convert';

import 'package:duanju_app/live_sync_data.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/live/channels/live_channel_organization.dart';
import 'package:duanju_app/ui/live/directory_integration/directory_access.dart';
import 'package:duanju_app/ui/live/live_library.dart';
import 'package:duanju_app/ui/live/schedule/live_schedule.dart';
import 'package:duanju_app/webdav_sync_data.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fakes.dart';

const _local = LiveChannel(
  importedLiveSource,
  'IPTV',
  LiveRoom(
    id: 'a',
    name: 'Local',
    logo: 'https://private.test/logo',
    shareUrl: 'https://private.test/share',
  ),
  headers: {'Referer': 'private-header'},
  url: 'https://private.test/stream',
  guideId: 'guide',
  subscription: 'list',
);
const _remote = LiveChannel(
  'studio',
  'Studio',
  LiveRoom(
    id: 'a',
    name: 'Anchor',
    liveStatus: true,
    watching: 130,
    cover: 'https://private.test/cover',
  ),
);

Map<String, Object?> _library() => {
  'favorites': [_remote.toJson(), _local.toJson()],
  'imports': [_local.toJson()],
  'history': [_local.toJson()],
  'lastChannel': _local.toJson(),
  'lastSource': _local.source,
  'guide': [
    {
      'channel': 'guide',
      'title': 'Morning',
      'start': 1000,
      'stop': 2000,
      'source': 'xml',
      'unknown': 'private-extra',
    },
  ],
  for (final key in ['subscriptions', 'guideSources'])
    key: [
      {
        'id': key == 'subscriptions' ? 'list' : 'xml',
        'name': 'Public label',
        'url': 'https://private.test/list',
        'autoRefresh': true,
        'updatedAt': 1,
        'headers': {'Origin': 'private-header'},
      },
    ],
  liveChannelOrganizationKey: LiveChannelOrganization.empty
      .withChannels([_remote, _local])
      .setAlias(_local.key, 'Local alias')
      .setAlias(_remote.key, 'Remote alias')
      .createGroup('second', 'B')
      .createGroup('first', 'A')
      .createGroup('empty', 'Empty')
      .assignGroup(_local.key, 'first')
      .assignGroup(_remote.key, 'second')
      .withChecks([
        LiveChannelCheckResult(
          key: _local.key,
          status: LiveChannelCheckStatus.available,
          checkedAt: 1,
          detail: 'private-probe',
        ),
      ])
      .toJson(),
  'liveRecordingIndex': 'private-index',
  'liveRecordingPrefs': {'path': 'private-path'},
  'live_schedule': ['private-plan'],
  'anythingElse': {'cache': 'private-cache'},
};

void _safe(Object? raw) {
  final text = jsonEncode(raw);
  for (final forbidden in [
    'private-',
    'private.test',
    '"url"',
    '"headers"',
    '"checks"',
    '"liveRecordingIndex"',
    '"liveRecordingPrefs"',
    '"live_schedule"',
    '"watching"',
    '"liveStatus"',
    '"updatedAt":1',
  ]) {
    expect(
      text.contains(forbidden),
      isFalse,
      reason: 'Live export included a local-only field',
    );
  }
}

LiveChannelOrganization _organization(Map<String, Object?> library) =>
    LiveChannelOrganization.fromJson(library[liveChannelOrganizationKey]);

void main() {
  test('import host defaults and embedded header values stay local', () {
    const marker = 'private-test-only';
    const queryField = 'access_token';
    final nickname = Uri(path: 'test', queryParameters: {queryField: marker});
    final mockHeader = ['Cookie', marker].join(': ');
    final source = <String, Object?>{
      'imports': [
        {
          ..._local.toJson(),
          'name': 'private.test',
          'nick': nickname.toString(),
        },
      ],
      for (final field in ['subscriptions', 'guideSources'])
        field: [
          {'id': 'list', 'url': _local.url, 'name': 'PRIVATE.TEST'},
        ],
      'channelOrganization': {
        'aliases': {_local.key: 'test $mockHeader'},
      },
    };
    for (final value in [
      liveBackupSnapshot(source),
      liveSyncSnapshot(source),
    ]) {
      _safe(value);
      expect(jsonEncode(value).toLowerCase().contains('private.test'), isFalse);
      expect(LiveChannel.read(value['imports']).single.room.name, 'a');
    }
    expect((source['imports'] as List).single['name'], 'private.test');
  });

  test(
    'recovery export filters live data in settings and fallback copies',
    () async {
      final files = MemoryFiles();
      final store = await openStore({}, null, files);
      await store.updateLiveLibrary((_) => _library());
      final settings = files.contents['users/default/settings.json']!;
      files.contents.addAll({
        'users.json': '[]',
        'users/default/settings.json.bak': settings,
        'users/default/settings.json.tmp': '{"liveLibrary":"private-broken',
        'users/default/liveRecordingIndex.json.bak': 'private-index',
        'users/default/live_schedule.json': 'private-plan',
      });
      final broken = await openStore({}, null, files);
      expect(broken.configurationError, isNotNull);
      final recovery = jsonDecode(await broken.exportRecoveryData()) as Map;
      final output = recovery['files'] as Map;
      _safe(output);
      expect(
        output.keys,
        containsAll([
          'users/default/settings.json',
          'users/default/settings.json.bak',
        ]),
      );
      expect(output, isNot(contains('users/default/settings.json.tmp')));
      expect(files.contents['users/default/settings.json'], settings);
      expect(
        files.contents['users/default/live_schedule.json'],
        'private-plan',
      );
    },
  );

  test(
    'backup has one safe library, passive guide and no auto-loaded plans',
    () async {
      final source = await openStore({}, null, temporaryFiles());
      await source.updateLiveLibrary((_) => _library());
      await source.writeLiveRecordingIndex('default', source.profileEpoch, {
        'version': 1,
        'entries': ['private-index'],
      });
      await source.files.write('users/default/live_schedule.json', {
        'plans': ['private-plan'],
      });
      final text = await source.exportBackup();
      final backup = jsonDecode(text) as Map;
      final library = backup['libraries']['default'] as Map;
      expect(library['settings'], isNot(contains('liveLibrary')));
      _safe(library);
      final target = await openStore({}, null, temporaryFiles());
      await target.importBackup(text);
      final access = LiveDirectoryAccess(target);
      expect(access.organization.groups.map((item) => item.id), [
        'second',
        'first',
        'empty',
      ]);
      expect(access.organization.aliases[_local.key], 'Local alias');
      expect(access.organization.channelOrder, [_remote.key, _local.key]);
      expect(access.organization.checks, isEmpty);
      expect(access.playable(access.channels('imports').single), isFalse);
      expect(
        LiveProgramme.read(target.liveLibrary['guide']).single.title,
        'Morning',
      );
      expect(
        readLiveSubscriptions(
          target.liveLibrary['subscriptions'],
        ).single['autoRefresh'],
        isFalse,
      );
      expect(
        await target.readLiveRecordingIndex('default', target.profileEpoch),
        isNull,
      );
      await target.setAcceptedTerms(1);
      final schedule = LiveSchedule(
        store: target,
        repository: FakeRepository(),
        termsVersion: 1,
      );
      addTearDown(schedule.dispose);
      await schedule.setForeground(true);
      expect(schedule.plans, isEmpty);
    },
  );

  test(
    'old nested backup is sanitized and missing sections preserve current library',
    () async {
      final source = await openStore();
      final backup = jsonDecode(await source.exportBackup()) as Map;
      final library = backup['libraries']['default'] as Map;
      library.remove('liveLibrary');
      library['settings']['liveLibrary'] = _library();
      final target = await openStore();
      await target.importBackup(jsonEncode(backup));
      _safe(target.liveLibrary);
      expect(
        LiveChannel.read(target.liveLibrary['imports']).single.room.name,
        'Local',
      );
      final retained = jsonEncode(target.liveLibrary);
      library['settings'].remove('liveLibrary');
      for (final merge in [true, false]) {
        await target.importBackup(jsonEncode(backup), merge: merge);
        expect(jsonEncode(target.liveLibrary), retained);
      }
    },
  );

  test(
    'WebDAV encode, merge, and replace retain annotations without local fields',
    () async {
      final source = await openStore();
      await source.updateLiveLibrary((_) => _library());
      final snapshot = await source.exportSyncSnapshot();
      _safe(snapshot.liveLibrary);
      final decoded = SyncSnapshot.decode(snapshot.encode());
      _safe(decoded.liveLibrary);
      expect(decoded.liveLibrary.keys.toSet(), {
        'favorites',
        'imports',
        'history',
      });
      final target = await openStore();
      final merged = await target.mergeRemoteSyncSnapshot(
        decoded,
        epoch: target.profileEpoch,
        now: DateTime.utc(2026, 1, 1),
      );
      expect(merged!.localChanged, isTrue);
      final org = _organization(target.liveLibrary);
      expect(org.groups.map((group) => group.id), ['second', 'first']);
      expect(org.channelOrder, [_remote.key, _local.key]);
      expect(org.groupNameFor(_local.key), 'A');
      expect(org.displayName(_remote), 'Remote alias');
      expect(org.displayName(_local), 'Local alias');
      expect(org.checks, isEmpty);
      expect(target.liveLibrary['guide'], isNull);
      expect(
        LiveChannel.read(target.liveLibrary['imports']).single.url,
        isEmpty,
      );
      final same = await target.mergeRemoteSyncSnapshot(
        decoded,
        epoch: target.profileEpoch,
        now: DateTime.utc(2026, 1, 1),
      );
      expect(same!.localChanged, isFalse);
      expect(same.remoteChanged, isFalse);
      final second = await openStore();
      await second.applySyncSnapshot(decoded, epoch: second.profileEpoch);
      expect(_organization(second.liveLibrary).aliases, org.aliases);
    },
  );

  test(
    'local private addresses and check results survive cloud replace and merge',
    () async {
      final target = await openStore();
      await target.updateLiveLibrary((_) => _library());
      final legacy = SyncSnapshot(
        history: const [],
        favorites: const [],
        followStates: const {},
        hasLive: true,
        liveLibrary: {
          'imports': [
            _local.edited(url: 'https://private.test/untrusted').toJson(),
          ],
          'favorites': [_local.toJson()],
          'liveRecordingIndex': ['untrusted'],
        },
      );
      await target.applySyncSnapshot(legacy, epoch: target.profileEpoch);
      final existing = LiveChannel.read(target.liveLibrary['imports']).single;
      expect(existing.url, _local.url);
      expect(existing.headers, _local.headers);
      expect(_organization(target.liveLibrary).checks, isNotEmpty);
      expect(
        _organization(target.liveLibrary).aliases[_local.key],
        'Local alias',
      );
      expect(target.liveLibrary['liveRecordingIndex'], 'private-index');
      final remote = await openStore();
      await remote.updateLiveLibrary((_) => _library());
      await target.mergeRemoteSyncSnapshot(
        await remote.exportSyncSnapshot(),
        epoch: target.profileEpoch,
        now: DateTime.utc(2026, 1, 1),
      );
      expect(
        LiveChannel.read(target.liveLibrary['imports']).single.url,
        _local.url,
      );
      expect(_organization(target.liveLibrary).checks, isNotEmpty);
      _safe((await target.exportSyncSnapshot()).liveLibrary);
    },
  );

  test(
    'backup merge prioritizes local aliases and membership, appends new members',
    () async {
      final target = await openStore();
      await target.updateLiveLibrary(
        (_) => {
          'imports': [_local.toJson()],
          liveChannelOrganizationKey: LiveChannelOrganization.empty
              .setAlias(_local.key, 'Existing')
              .createGroup('own', 'Existing group')
              .assignGroup(_local.key, 'own')
              .toJson(),
        },
      );
      await target.writeLiveRecordingIndex('default', target.profileEpoch, {
        'version': 1,
        'entries': [],
      });
      final source = await openStore();
      await source.updateLiveLibrary((_) => _library());
      await target.importBackup(await source.exportBackup(), merge: true);
      final org = _organization(target.liveLibrary);
      expect(org.groupIdFor(_local.key), 'own');
      expect(org.groupIdFor(_remote.key), 'second');
      expect(org.aliases[_local.key], 'Existing');
      expect(org.aliases[_remote.key], 'Remote alias');
      expect(
        org.groups.where((g) => g.channelKeys.contains(_local.key)),
        hasLength(1),
      );
      expect(
        LiveChannel.read(target.liveLibrary['imports']).single.headers,
        _local.headers,
      );
      expect(
        await target.readLiveRecordingIndex('default', target.profileEpoch),
        {'version': 1, 'entries': []},
      );
    },
  );

  test(
    'malformed rows and untrusted nested fields cannot inject private media',
    () {
      final data = <String, Object?>{
        'imports': [
          null,
          {},
          {'source': importedLiveSource, 'id': 'https://private.test/direct'},
          {
            ..._local.toJson(),
            'name': 'https://private.test/name',
            'channelOrganization': {
              'alias': 'https://private.test/alias',
              'order': -1,
              'cache': 'private-cache',
            },
          },
        ],
        'guide': [
          {'channel': 'a', 'title': 'show', 'start': 1, 'stop': -1},
        ],
        'channelOrganization': {
          'aliases': {
            _local.key: 'private.test://alias',
            'other:key': 'private-extra',
          },
          'checks': {'other:key': 'private-check'},
          'groups': [
            'bad',
            {'id': '', 'name': 'private-extra'},
          ],
        },
      };
      for (final result in [liveBackupSnapshot(data), liveSyncSnapshot(data)]) {
        _safe(result);
        final imported = LiveChannel.read(result['imports']).single;
        expect(imported.room.name, 'a');
        expect(imported.url, isEmpty);
        expect(imported.headers, isEmpty);
        expect(LiveProgramme.read(result['guide']), isEmpty);
      }
      _safe(canonicalLiveChannels(data['imports']));
    },
  );

  test(
    'private settings cannot replace the receiving profile channel lists',
    () async {
      final source = await openStore();
      await source.updateLiveLibrary(
        (_) => {
          'liveRecordingPrefs': {'maxBytes': 1},
          'lastSource': 'studio',
          'qualityPreference': 'auto',
          'channelOrganization': {
            'checks': {'key': 'private-probe'},
          },
        },
      );
      final private = await source.exportSyncSnapshot();
      expect(private.hasLive, isFalse);
      final decoded = SyncSnapshot.decode(private.encode());
      expect(decoded.hasLive, isFalse);
      final target = await openStore();
      await target.updateLiveLibrary((_) => _library());
      await target.applySyncSnapshot(decoded, epoch: target.profileEpoch);
      expect(target.liveLibrary['favorites'], hasLength(2));
      await source.updateLiveLibrary((data) => {...data, 'favorites': []});
      final cleared = await source.exportSyncSnapshot();
      expect(cleared.hasLive, isTrue);
      _safe(cleared.liveLibrary);
    },
  );

  test(
    'sync notification follows channel edits and ignores local recording changes',
    () async {
      final store = await openStore();
      final changes = <bool>[];
      store.addSyncListener(changes.add);
      await store.updateLiveLibrary(
        (data) => {
          ...data,
          'liveRecordingPrefs': {'maxBytes': 1},
        },
      );
      await store.writeLiveRecordingIndex('default', store.profileEpoch, {
        'entries': [],
      });
      expect(changes, isEmpty);
      await store.updateLiveLibrary(
        (data) => {
          ...data,
          'favorites': [_local.toJson()],
        },
      );
      expect(changes, [false]);
      final epoch = store.profileEpoch;
      final snapshot = await store.exportSyncSnapshot();
      await store.switchProfile('default');
      expect(await store.applySyncSnapshot(snapshot, epoch: epoch), isFalse);
      expect(
        await store.mergeRemoteSyncSnapshot(
          snapshot,
          epoch: epoch,
          now: DateTime.now(),
        ),
        isNull,
      );
    },
  );
}
