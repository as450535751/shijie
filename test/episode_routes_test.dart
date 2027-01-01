import 'package:duanju_app/episode_routes.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';

Episode _ep(String title, int number) => Episode({
  'id': 'x:$number',
  'title': title,
  'currentEpisode': number,
}, number);

void main() {
  group('选集标题', () {
    test('纯集号在网格折叠为数字，列表显示标准集名', () {
      for (final (title, number) in [
        ('第一集', 1),
        ('①', 1),
        ('第 ① 集', 1),
        ('1集', 1),
        ('一集', 1),
        (' 第 ０１ 集 ', 1),
        ('第兩百零三話', 203),
        ('二〇二', 202),
        ('一千零一十', 1010),
        ('㊿', 50),
        ('Ep. 12', 12),
      ]) {
        expect(
          episodePanelLabel(title, number, singleColumn: false),
          '$number',
        );
        expect(
          episodePanelLabel(title, number, singleColumn: true),
          '第 $number 集',
        );
      }
    });

    test('带明确集号的标题只在紧凑网格折叠', () {
      for (final (title, number) in [
        ('第一集 这里是标题', 1),
        ('① 这里是标题', 1),
        ('1集 这里是标题', 1),
        ('第二集 这里是当前集标题', 2),
        ('第1集 · 序幕', 1),
        ('①：序幕', 1),
        ('1 - 序幕', 1),
        ('EP. 02 — 归来', 2),
      ]) {
        expect(episodeNeedsWideCell(title, number), isFalse);
        expect(
          episodePanelLabel(title, number, singleColumn: false),
          '$number',
        );
        expect(episodePanelLabel(title, number, singleColumn: true), title);
      }
    });

    test('保留季号、区间、错误集号和普通标题', () {
      for (final title in [
        '第一季 · 第1集',
        '第1-2集',
        '1上',
        '十分',
        '1999',
        '第2集',
        '十十',
        '暗夜 · 1集',
        '线路一 · 第二集：序幕',
      ]) {
        final raw = episodeLabelWithoutRoute(title, 1);
        for (final singleColumn in [false, true]) {
          expect(episodePanelLabel(raw, 1, singleColumn: singleColumn), title);
        }
      }
    });

    test('单线路能识别明确线路前缀下的带标题集号', () {
      final label = episodeLabelWithoutRoute('线路一 · 第一集：序幕', 1);
      expect(episodePanelLabel(label, 1, singleColumn: false), '1');
      expect(episodePanelLabel(label, 1, singleColumn: true), '第一集：序幕');
    });

    test('单线路仅折叠明确的线路前缀和纯集号', () {
      for (final title in ['线路一 · 第一集', '线路1 · ①', '播放源 A · 1集', '精品 · ①']) {
        final label = episodeLabelWithoutRoute(title, 1);
        expect(episodePanelLabel(label, 1, singleColumn: false), '1');
        expect(episodePanelLabel(label, 1, singleColumn: true), '第 1 集');
      }
    });
  });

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
      final episodes = [_ep('线路一 · 第01集', 1), _ep('线路一 · 第02集', 2)];
      expect(extractDetailRoutes(episodes), isEmpty);
    });

    test('标题没有分隔符时返回空', () {
      final episodes = [_ep('第01集', 1), _ep('第02集', 2)];
      expect(extractDetailRoutes(episodes), isEmpty);
    });

    test('集号或季号位于分隔符前时保留完整标题', () {
      final episodes = [_ep('第一集 · 序幕', 1), _ep('第2集 · 后话', 2)];
      expect(extractDetailRoutes(episodes), isEmpty);
      expect(
        extractDetailRoutes([_ep('第一季 · 第1集', 1), _ep('第二季 · 第1集', 1)]),
        isEmpty,
      );
    });

    test('普通带分隔符标题保留，真实多线路只拆第一处分隔符', () {
      expect(
        extractDetailRoutes([_ep('序幕 · 回忆', 1), _ep('归来 · 重逢', 2)]),
        isEmpty,
      );
      final routes = extractDetailRoutes([
        _ep('蓝光 · 第一集 · 序幕', 1),
        _ep('备用 · 第一集 · 序幕', 1),
      ]);
      expect(routes.map((route) => route.name), ['蓝光', '备用']);
      expect(routes.first.entries.single.label, '第一集 · 序幕');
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
