import 'app_language.dart';
import 'catalog_sort.dart';
import 'models.dart';

enum WatchPeriod {
  today('今天'),
  yesterday('昨天'),
  earlier('更早');

  const WatchPeriod(this._label);
  final String _label;
  String get label => tr(_label);

  static WatchPeriod of(DateTime watched, DateTime now) {
    final local = watched.toLocal();
    if (!local.isBefore(DateTime(now.year, now.month, now.day))) return today;
    if (!local.isBefore(DateTime(now.year, now.month, now.day - 1))) {
      return yesterday;
    }
    return earlier;
  }
}

List<SourceSite> watchedSources(List<WatchEntry> history) => [
  for (final site in SourceSite.values)
    if (history.any((entry) => entry.drama.source == site.id)) site,
];

bool matchesWatchTitle(WatchEntry entry, String query) =>
    matchesTitle(entry.drama.title, query);

({double progress, String? caption}) watchPosterProgress(
  WatchEntry entry,
  int total,
) {
  if (entry.singleEpisode ?? (total == 1)) {
    if (entry.finished) return (progress: 1, caption: tr('已看完'));
    if (entry.duration <= 0) return (progress: 0, caption: null);
    final progress = (entry.position / entry.duration).clamp(0.0, 1.0);
    final percent = (progress * 100).floor().clamp(0, 99);
    return (progress: progress, caption: tr('已观看 {0}%', [percent]));
  }
  return (
    progress: total > 0 ? entry.episode / total : 0,
    caption: total > 0 && entry.episode >= total && entry.finished
        ? tr('已看完')
        : null,
  );
}
