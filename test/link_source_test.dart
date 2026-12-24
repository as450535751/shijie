import 'package:duanju_app/app_language.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  tearDown(() => applyLanguage('zh'));

  test('link source is available but never listed as a catalog source', () {
    expect(SourceSite.isAvailable(linkSourceId), isTrue);
    expect(SourceSite.values.any((site) => site.id == linkSourceId), isFalse);
    expect(SourceSite.byId(linkSourceId).name, '链接');
    applyLanguage('en');
    expect(SourceSite.byId(linkSourceId).name, 'Link');
  });

  test('source site matches module hosts and base url', () {
    const site = SourceSite(
      'demo',
      '示例',
      '',
      hosts: ['example.com', '*.cdn.example.net'],
      baseUrl: 'https://www.demo-site.com/',
    );
    expect(site.matchesHost('example.com'), isTrue);
    expect(site.matchesHost('www.example.com'), isFalse);
    expect(site.matchesHost('a.cdn.example.net'), isTrue);
    expect(site.matchesHost('cdn.example.net'), isTrue);
    expect(site.matchesHost('www.demo-site.com'), isTrue);
    expect(site.matchesHost('other.com'), isFalse);
    final parsed = SourceSite.fromJson({
      'id': 'demo',
      'name': '示例',
      'available': true,
      'hosts': ['example.com'],
      'baseUrl': 'https://www.demo-site.com/',
    });
    expect(parsed.hosts, ['example.com']);
    expect(parsed.baseUrl, 'https://www.demo-site.com/');
    expect(parsed.matchesHost('example.com'), isTrue);
  });

  test('link source is usable for playback and skips favorites/history',
      () async {
    final admin = await openStore();
    expect(admin.allowsSource(linkSourceId), isTrue);
    final link = drama('clip', source: linkSourceId, title: '链接视频');
    await admin.toggleFavorite(link);
    expect(admin.isFavorite(link.id), isFalse);
    await admin.saveWatch(watching(link));
    expect(admin.history, isEmpty);

    final viewer = await openStore(viewerPreferences);
    expect(viewer.allowsSource(linkSourceId), isTrue);
  });
}
