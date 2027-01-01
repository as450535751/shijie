import 'package:duanju_app/models.dart';
import 'package:duanju_app/resource_settings.dart';
import 'package:duanju_app/source_proxy_filter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final groups = SourceGroup.fromSources(const [
    SourceSite('alpha', '甲站', '', group: 'shared', groupLabel: '联合站'),
    SourceSite(
      'beta',
      '乙站',
      '剧场',
      group: 'shared',
      groupLabel: '联合站',
      entryLabel: '第二入口',
      hosts: ['*.beta.example'],
      baseUrl: 'https://play.example/catalog',
    ),
    SourceSite('gamma', '丙站', ''),
    SourceSite('delta', '丁站', ''),
  ]);
  const settings = ResourceSettings(
    proxyMode: 'direct',
    sourceProxies: {
      'shared': SourceProxy('manual', 'http://proxy.example:8080'),
      'delta': SourceProxy('direct'),
    },
  );

  List<SourceProxyMatch> find({
    String query = '',
    String? mode,
    bool? enabled,
    String? group,
  }) => SourceProxyFilter(mode: mode, enabled: enabled, group: group).apply(
    groups,
    settings: settings,
    query: query,
    sourceEnabled: (id) => id != 'beta',
    sourceGroupOf: (id) => id == 'beta' ? '收藏' : '',
  );

  test('keeps proxy group order and returns only one result per group', () {
    expect(find(query: '  ').map((m) => m.group.id), [
      'shared',
      'gamma',
      'delta',
    ]);
    expect(find(query: '站').length, 3);
    expect(find(query: '联合').single.group.id, 'shared');
    expect(find(query: 'SHARED').single.group.id, 'shared');
  });

  test('search finds individual members without searching proxy addresses', () {
    for (final query in [
      '乙站',
      ' BEta ',
      '第二入口',
      '收藏',
      '剧场',
      'beta.example',
      'PLAY.EXAMPLE',
    ]) {
      final result = find(query: query).single;
      expect(result.site.id, 'beta', reason: query);
      expect(result.group.id, 'shared');
      expect(result.group.sources, hasLength(2));
    }
    expect(find(query: 'proxy.example'), isEmpty);
  });

  test(
    'follow and explicit modes are distinct even if the global mode matches',
    () {
      expect(find(mode: 'follow').single.group.id, 'gamma');
      expect(find(mode: 'direct').single.group.id, 'delta');
      expect(find(mode: 'auto'), isEmpty);
      expect(find(mode: 'manual').single.group.id, 'shared');
    },
  );

  test('all module filters must match the same member of a shared group', () {
    expect(find(query: '甲站', enabled: false), isEmpty);
    expect(find(group: '收藏', enabled: true), isEmpty);
    expect(find(query: '乙站', group: ''), isEmpty);
    expect(find(query: '乙站', mode: 'direct'), isEmpty);
    final match = find(
      query: '乙站',
      enabled: false,
      group: '收藏',
      mode: 'manual',
    ).single;
    final saved = settings.withSourceProxies([match.group.id], mode: 'auto');
    expect(saved.sourceProxies['shared']?.mode, 'auto');
    expect(saved.sourceProxies.containsKey('beta'), isFalse);
    expect(saved.sourceProxies['delta']?.mode, 'direct');
  });
}
