import 'dart:async';

import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/live/channels/live_channel_organization.dart';
import 'package:duanju_app/ui/live/live_library.dart';
import 'package:flutter_test/flutter_test.dart';

LiveChannel _channel(
  String source,
  String id,
  String name, {
  String url = '',
}) => LiveChannel(
  source,
  source,
  LiveRoom(id: id, name: name),
  url: url,
);

void main() {
  test('organization keeps aliases and groups by LiveChannel.key', () {
    final first = _channel(
      'source-a',
      'same-id',
      '原始频道 A',
      url: 'https://a.example/live',
    );
    final second = _channel(
      'source-b',
      'same-id',
      '原始频道 B',
      url: 'https://b.example/live',
    );
    final organization = LiveChannelOrganization.empty
        .createGroup('news', '新闻')
        .setAlias(first.key, '我的频道')
        .assignGroup(first.key, 'news')
        .withChannels([first, second]);
    final catalog = LiveChannelCatalog(
      channels: [first, second],
      favoriteKeys: {first.key, second.key},
      organization: organization,
    );

    expect(organization.displayName(first), '我的频道');
    expect(organization.displayName(second), '原始频道 B');
    expect(organization.groupIdFor(first.key), 'news');
    expect(organization.groupIdFor(second.key), isNull);
    expect(catalog.query(text: '我的频道').map((item) => item.channel.key), [
      first.key,
    ]);
    expect(catalog.query(text: '原始频道').map((item) => item.channel.key), [
      first.key,
      second.key,
    ]);
  });

  test(
    'organization survives import refresh and round-trips persisted data',
    () {
      final old = _channel(
        importedLiveSource,
        'channel-1',
        '旧名称',
        url: 'https://media.example/one',
      );
      final organization = LiveChannelOrganization.empty
          .createGroup('one', '第一组')
          .setAlias(old.key, '用户别名')
          .assignGroup(old.key, 'one')
          .withChecks([
            LiveChannelCheckResult(
              key: old.key,
              status: LiveChannelCheckStatus.available,
              checkedAt: 100,
              responseMilliseconds: 35,
            ),
          ]);
      final restored = LiveChannelOrganization.fromJson(organization.toJson());
      final refreshed = old.edited(name: '订阅更新后的名称');

      expect(restored.displayName(refreshed), '用户别名');
      expect(restored.groupNameFor(refreshed.key), '第一组');
      expect(restored.checks[refreshed.key]?.responseMilliseconds, 35);
      expect(restored.toJson()['version'], liveChannelOrganizationVersion);
    },
  );

  test(
    'group and channel order can be changed and dissolving keeps favorites',
    () {
      final one = _channel('a', '1', '一');
      final two = _channel('a', '2', '二');
      final organization = LiveChannelOrganization.empty
          .createGroup('first', '第一组')
          .createGroup('second', '第二组')
          .assignGroup(one.key, 'first')
          .assignGroup(two.key, 'second')
          .withChannels([one, two])
          .moveGroup('second', -1)
          .moveChannel(two.key, -1);

      expect(organization.groups.map((group) => group.id), ['second', 'first']);
      expect(organization.channelOrder, [two.key, one.key]);
      final dissolved = organization.dissolveGroup('second');
      expect(dissolved.groupIdFor(two.key), isNull);
      expect(dissolved.channelOrder, [two.key, one.key]);
    },
  );

  test(
    'checker limits concurrency, classifies duplicates and records latency',
    () async {
      var active = 0;
      var maximum = 0;
      var calls = 0;
      final channels = [
        _channel(
          importedLiveSource,
          'available',
          '可用',
          url: 'https://media.example/available',
        ),
        _channel(
          importedLiveSource,
          'slow',
          '慢',
          url: 'https://media.example/slow',
        ),
        _channel(
          importedLiveSource,
          'unauthorized',
          '无权',
          url: 'https://media.example/unauthorized',
        ),
        _channel(
          importedLiveSource,
          'duplicate',
          '重复',
          url: 'https://media.example/available',
        ),
      ];
      final checker = LiveChannelAvailabilityChecker(
        concurrency: 2,
        timeout: const Duration(seconds: 1),
        slowThreshold: const Duration(milliseconds: 2),
        probe:
            (
              channel, {
              required Duration timeout,
              LiveChannelCheckController? controller,
            }) async {
              calls++;
              active++;
              maximum = maximum < active ? active : maximum;
              await Future<void>.delayed(const Duration(milliseconds: 3));
              active--;
              return LiveChannelProbeResponse(
                statusCode: channel.room.id == 'unauthorized' ? 403 : 200,
                elapsed: Duration(
                  milliseconds: channel.room.id == 'slow' ? 9 : 1,
                ),
              );
            },
      );
      final results = await checker.check(channels);

      expect(maximum, lessThanOrEqualTo(2));
      expect(calls, 3);
      expect(results.map((result) => result.status), [
        LiveChannelCheckStatus.available,
        LiveChannelCheckStatus.slow,
        LiveChannelCheckStatus.unauthorized,
        LiveChannelCheckStatus.duplicate,
      ]);
      expect(results.last.duplicateOf, channels.first.key);
    },
  );

  test(
    'checker cancellation stops pending work and rejects oversized selections',
    () async {
      final first = _channel(
        importedLiveSource,
        'first',
        '第一',
        url: 'https://media.example/first',
      );
      final second = _channel(
        importedLiveSource,
        'second',
        '第二',
        url: 'https://media.example/second',
      );
      var calls = 0;
      final controller = LiveChannelCheckController();
      final checker = LiveChannelAvailabilityChecker(
        concurrency: 1,
        probe:
            (
              _, {
              required Duration timeout,
              LiveChannelCheckController? controller,
            }) async {
              calls++;
              await Future<void>.delayed(const Duration(milliseconds: 5));
              return const LiveChannelProbeResponse(
                statusCode: 200,
                elapsed: Duration(milliseconds: 1),
              );
            },
      );
      final pending = checker.check([first, second], controller: controller);
      await Future<void>.delayed(const Duration(milliseconds: 1));
      controller.cancel();
      final results = await pending;

      expect(calls, 1);
      expect(results.last.status, LiveChannelCheckStatus.cancelled);

      final oversized = [
        for (var index = 0; index <= liveChannelCheckMaxSelection; index++)
          _channel(
            importedLiveSource,
            '$index',
            '$index',
            url: 'https://media.example/$index',
          ),
      ];
      await expectLater(checker.check(oversized), throwsStateError);
    },
  );

  test('cleanup preview detects a changed channel before deletion', () {
    final original = _channel(
      importedLiveSource,
      'one',
      '一',
      url: 'https://media.example/old',
    );
    final preview = LiveChannelCleanupPreview(
      channels: [original],
      createdAt: 10,
    );

    expect(preview.keys, {original.key});
    expect(preview.matches([original]), isTrue);
    expect(
      preview.matches([original.edited(url: 'https://media.example/new')]),
      isFalse,
    );
  });

  test('probe failures become temporary or indeterminate states', () async {
    final channel = _channel(
      importedLiveSource,
      'failure',
      '失败',
      url: 'https://media.example/failure',
    );
    final temporary = LiveChannelAvailabilityChecker(
      probe:
          (
            _, {
            required Duration timeout,
            LiveChannelCheckController? controller,
          }) => Future<LiveChannelProbeResponse>.error(
            TimeoutException('timeout'),
          ),
    );
    final indeterminate = LiveChannelAvailabilityChecker(
      probe:
          (
            _, {
            required Duration timeout,
            LiveChannelCheckController? controller,
          }) => Future<LiveChannelProbeResponse>.error(StateError('unknown')),
    );

    expect(
      (await temporary.check([channel])).single.status,
      LiveChannelCheckStatus.temporaryError,
    );
    expect(
      (await indeterminate.check([channel])).single.status,
      LiveChannelCheckStatus.indeterminate,
    );
  });
}
