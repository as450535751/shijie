import 'app_language.dart';
import 'models.dart';

typedef ExploreCaption = ({String subtitle, String badge});

final _uploader = RegExp(
  r'^UP\s*主[\s:：·-]*([^\s:：·-].*)$',
  caseSensitive: false,
);
final _chapters = RegExp(r'\d\s*[章节回]|听书|有声书');
final _updated = RegExp(r'^(?:已?更新至|更新到|更至|连载至)\s*第?\s*(\d+)\s*[集话]');
final _complete = RegExp(r'^(?:全\s*(\d+)\s*[集话]|(\d+)\s*[集话]\s*(?:全|已?完结))$');
final _count = RegExp(r'^共?\s*(\d+)\s*[集话]$');
final _numberedEpisode = RegExp(r'^第\s*\d+\s*[集话]$');
final _episode = RegExp(r'\d\s*[集话]');
final _ongoing = RegExp(r'^(?:未完结|连载中?|更新中)$');
final _finished = RegExp(r'^(?:已?完结|全集)$');
final _commentary = RegExp(r'解说|影评|资讯|预告|花絮');
final _separator = RegExp(r'[\s,，、/|·]+');
final _genre = RegExp(
  r'^(动作|喜剧|爱情|科幻|恐怖|战争|剧情|悬疑|奇幻|冒险|惊悚|犯罪|历史|传记|'
  r'家庭|动画|纪录|音乐|歌舞|运动|古装|武侠|灾难|青春|励志|推理|玄幻|魔幻|'
  r'都市|校园|真人秀|西部|警匪|伦理|儿童|治愈|乡村|穿越|谍战|黑色幽默)(?:片|电影)?$',
);

int _number(String? value) => int.tryParse(value ?? '') ?? 0;

List<String> exploreGenres(Drama drama) {
  final names = <String>{};
  for (final field in [drama.category, ...drama.tags]) {
    for (final part in field.split(_separator)) {
      final name = _genre.firstMatch(part)?[1];
      if (name != null) names.add(name);
      if (names.length == 2) return names.toList();
    }
  }
  return names.toList();
}

enum SeriesState { unknown, ongoing, finished }

typedef ExploreProgress = ({
  SeriesState state,
  int latest,
  int total,
  bool episodeBadge,
});

ExploreProgress exploreProgress(Drama drama) {
  final original = drama.subtitle.trim();
  final badge = drama.badge.trim();
  var ongoing = drama.releaseStatus == 'ongoing';
  var finished = const {'completed', 'finished'}.contains(drama.releaseStatus);
  var total = 0;
  var latest = 0;
  var episodeBadge = false;
  for (final field in [badge, original]) {
    if (field.isEmpty) continue;
    if (_updated.firstMatch(field) case final update?) {
      latest = _number(update[1]);
    } else if (_complete.firstMatch(field) case final full?) {
      finished = true;
      total = _number(full[1] ?? full[2]);
    } else if (_count.firstMatch(field) case final count?) {
      if (total == 0) total = _number(count[1]);
    } else if (_ongoing.hasMatch(field)) {
      ongoing = true;
    } else if (_finished.hasMatch(field)) {
      finished = true;
    } else if (!_numberedEpisode.hasMatch(field)) {
      continue;
    }
    if (field == badge) episodeBadge = true;
  }
  final state = latest > 0 || ongoing
      ? SeriesState.ongoing
      : finished
      ? SeriesState.finished
      : SeriesState.unknown;
  if (total == 0 &&
      drama.episodes > 0 &&
      state == SeriesState.finished &&
      !_numberedEpisode.hasMatch(badge) &&
      !_numberedEpisode.hasMatch(original)) {
    total = drama.episodes;
  }
  return (
    state: state,
    latest: latest,
    total: total,
    episodeBadge: episodeBadge,
  );
}

ExploreCaption exploreCaption(Drama drama) {
  final original = drama.subtitle.trim();
  final category = drama.category.trim();
  final badge = drama.badge.trim();
  final fallback = original.isNotEmpty ? original : category;

  ExploreCaption caption(String text, {String? overlay}) {
    final extra = overlay ?? badge;
    return (subtitle: text, badge: extra == text ? '' : extra);
  }

  final uploader = _uploader.firstMatch(original);
  if (uploader != null) {
    return caption(
      tr('UP主 · {0}', [uploader[1]]),
      overlay: badge == original ? '' : badge,
    );
  }
  if (badge == 'UP主' ||
      _chapters.hasMatch('$original $badge $category') ||
      _commentary.hasMatch(category)) {
    return caption(fallback);
  }

  final progress = exploreProgress(drama);
  final otherBadge = progress.episodeBadge ? '' : badge;
  if (progress.state == SeriesState.ongoing) {
    final text = progress.latest > 0
        ? tr('更新至 {0} 集', [progress.latest])
        : tr('连载中');
    return caption(
      text,
      overlay: progress.latest == 0 && _numberedEpisode.hasMatch(badge)
          ? badge
          : otherBadge,
    );
  }
  final movie =
      category.endsWith('电影') ||
      drama.tags.contains('电影') ||
      (category.endsWith('片') &&
          (progress.total <= 1 || !_episode.hasMatch('$original $badge')));
  if (!movie && progress.state == SeriesState.finished && progress.total > 1) {
    return caption(tr('全 {0} 集', [progress.total]), overlay: otherBadge);
  }
  if (movie || original.isEmpty || original == category || original == badge) {
    final genres = exploreGenres(drama);
    if (genres.isNotEmpty) return caption(genres.join(' / '));
  }
  if (fallback.isEmpty && progress.state == SeriesState.finished) {
    return caption(tr('已完结'), overlay: otherBadge);
  }
  if (fallback.isEmpty && progress.episodeBadge) return caption(badge);
  if (_count.hasMatch(original) && _count.hasMatch(badge)) {
    return caption(original, overlay: '');
  }
  if (!movie &&
      badge.isEmpty &&
      drama.episodes > 1 &&
      !_episode.hasMatch(original)) {
    final count = tr('共 {0} 集', [drama.episodes]);
    return fallback.isEmpty
        ? caption(count)
        : caption(fallback, overlay: count);
  }
  return caption(fallback);
}
