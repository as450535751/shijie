import 'catalog_sort.dart';
import 'models.dart';

List<SourceSite> followedSources(List<Drama> dramas) => [
  for (final site in SourceSite.values)
    if (dramas.any((drama) => drama.source == site.id)) site,
];

bool matchesFollowTitle(Drama drama, String query) =>
    matchesTitle(drama.title, query);

typedef FilteredFollows = ({
  List<Drama> shown,
  Map<String?, int> counts,
  bool hasTargets,
});

FilteredFollows filterFollows(
  List<Drama> follows, {
  required String source,
  required String? groupId,
  required String Function(String) groupOf,
  required bool Function(String) matches,
}) {
  final shown = <Drama>[];
  final counts = <String?, int>{};
  var hasTargets = false;
  for (final drama in follows) {
    if (source.isNotEmpty && drama.source != source) continue;
    final group = groupOf(drama.id);
    final inGroup = groupId == null || groupId == group;
    if (inGroup) hasTargets = true;
    if (!matches(drama.title)) continue;
    counts[null] = (counts[null] ?? 0) + 1;
    counts[group] = (counts[group] ?? 0) + 1;
    if (inGroup) shown.add(drama);
  }
  return (shown: shown, counts: counts, hasTargets: hasTargets);
}
