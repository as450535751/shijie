import 'models.dart';

/// 从分集标题里拆出线路：`<线路名> · <集名>`。
/// 分隔符是空格 + U+00B7 + 空格，和模块侧约定一致。

typedef RouteEntry = ({Episode episode, int index, String label});
typedef EpisodeRoute = ({String name, List<RouteEntry> entries});
typedef EpisodeScope = ({
  List<EpisodeRoute> routes,
  String routeName,
  List<RouteEntry> entries,
  int groupCount,
  int group,
});

final _numericTitlePattern = RegExp(r'^第?\s*\d{1,4}\s*集?$');

bool isDescriptiveEpisodeLabel(String rawLabel, int number) {
  final trimmed = rawLabel.trim();
  if (trimmed.isEmpty ||
      trimmed == '$number' ||
      trimmed == '第$number集' ||
      _numericTitlePattern.hasMatch(trimmed)) {
    return false;
  }
  return true;
}

String compactEpisodeLabel(String rawLabel, int number) =>
    isDescriptiveEpisodeLabel(rawLabel, number) ? rawLabel.trim() : '$number';

List<EpisodeRoute> extractDetailRoutes(List<Episode> episodes) {
  if (episodes.isEmpty) return const [];
  final grouped = <String, List<RouteEntry>>{};
  for (var i = 0; i < episodes.length; i++) {
    final episode = episodes[i];
    final sep = episode.title.indexOf(' · ');
    if (sep <= 0) return const [];
    final route = episode.title.substring(0, sep).trim();
    final label = episode.title.substring(sep + 3).trim();
    if (route.isEmpty) return const [];
    (grouped[route] ??= []).add((episode: episode, index: i, label: label));
  }
  if (grouped.length < 2) return const [];
  return [
    for (final entry in grouped.entries)
      (name: entry.key, entries: entry.value),
  ];
}
