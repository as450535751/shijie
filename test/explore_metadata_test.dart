import 'package:duanju_app/explore_caption.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';

Drama _item({
  String status = '',
  int episodes = 0,
  String remark = '',
  String badge = '',
  String category = '',
  List<String> tags = const [],
}) => Drama(
  id: 'sample:1',
  source: 'sample',
  title: 'sample',
  releaseStatus: status,
  episodes: episodes,
  subtitle: remark,
  badge: badge,
  category: category,
  tags: tags,
);

void main() {
  test('the catalog count alone proves neither completion nor progress', () {
    for (final remark in ['', '共24集', '第02集', '1080P', '共24章', '12:34']) {
      final info = exploreProgress(_item(episodes: 24, remark: remark));
      expect(info.state, SeriesState.unknown);
      expect(info.latest, 0);
    }
  });

  test('ongoing series keep the available episode separate from the total', () {
    final info = exploreProgress(
      _item(
        status: 'ongoing',
        episodes: 24,
        badge: '更新至第 02 集',
        remark: '共24集',
      ),
    );
    expect(info.state, SeriesState.ongoing);
    expect(info.latest, 2);
    expect(info.total, 24);
    expect(info.episodeBadge, isTrue);
  });

  test(
    'a planned length does not give an ongoing series a current episode',
    () {
      for (final item in [
        _item(status: 'ongoing', episodes: 30, remark: '共30集'),
        _item(episodes: 30, badge: '未完结'),
        _item(status: 'ongoing', badge: '全30集'),
      ]) {
        final info = exploreProgress(item);
        expect(info.state, SeriesState.ongoing);
        expect(info.latest, 0);
      }
    },
  );

  test('explicit counts take priority over generic provider counts', () {
    for (final item in [
      _item(badge: '全 16 集', episodes: 1080),
      _item(remark: '16集全'),
      _item(status: 'completed', episodes: 16),
      _item(status: 'finished', remark: '共16集'),
    ]) {
      final info = exploreProgress(item);
      expect(info.state, SeriesState.finished);
      expect(info.total, 16);
      expect(info.latest, 0);
    }
  });

  test('non-episode metadata is independent from progress', () {
    final info = exploreProgress(_item(remark: '更新至第12话', badge: '4K'));
    expect(info.episodeBadge, isFalse);
    expect(info.latest, 12);
    expect(info.total, 0);
  });

  test('an episode index alone identifies neither total nor latest', () {
    final info = exploreProgress(
      _item(status: 'finished', badge: '第02集', episodes: 2),
    );
    expect(info.total, 0);
    expect(info.latest, 0);
    expect(info.episodeBadge, isTrue);
  });

  test('genres retain their order and exclude region, year and duplicates', () {
    final item = _item(
      category: '悬疑片',
      tags: ['电影', '中国大陆', '2026', '悬疑，剧情 / 科幻', 'HD'],
    );
    expect(exploreGenres(item), ['悬疑', '剧情']);
    expect(exploreGenres(_item(category: '电影', tags: ['美国', '2025'])), isEmpty);
  });
}
