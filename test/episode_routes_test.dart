import 'package:duanju_app/episode_routes.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';

Episode _ep(String title, int number) => Episode({
  'id': 'x:$number',
  'title': title,
  'currentEpisode': number,
}, number);

void main() {
  group('线路解析', () {
    test('按「 · 」把分集拆成线路', () {
      final episodes = [
        _ep('线路一 · 第01集', 1),
        _ep('线路一 · 第02集', 2),
        _ep('线路二 · 第01集', 1),
        _ep('线路二 · 第02集', 2),
      ];
      final routes = extractDetailRoutes(episodes);
      expect(routes.length, 2);
      expect(routes[0].name, '线路一');
      expect(routes[0].entries.length, 2);
      expect(routes[1].name, '线路二');
      // 全局下标应指向各自的分集
      expect(routes[0].entries[0].index, 0);
      expect(routes[1].entries[0].index, 2);
    });

    test('单线路不算多线路', () {
      final episodes = [
        _ep('线路一 · 第01集', 1),
        _ep('线路一 · 第02集', 2),
      ];
      expect(extractDetailRoutes(episodes), isEmpty);
    });

    test('标题没有分隔符时返回空', () {
      final episodes = [_ep('第01集', 1), _ep('第02集', 2)];
      expect(extractDetailRoutes(episodes), isEmpty);
    });

    test('同一集号在各线路里各有一份', () {
      final episodes = [
        _ep('甲 · 第05集', 5),
        _ep('乙 · 第05集', 5),
        _ep('丙 · 第05集', 5),
      ];
      final routes = extractDetailRoutes(episodes);
      expect(routes.length, 3);
      // 找同集号时应该能定位到不同线路上的对应分集
      for (final route in routes) {
        final hit = route.entries.where((e) => e.episode.number == 5);
        expect(hit.length, 1);
      }
      expect(routes[0].entries.first.index, 0);
      expect(routes[1].entries.first.index, 1);
      expect(routes[2].entries.first.index, 2);
    });
  });
}
