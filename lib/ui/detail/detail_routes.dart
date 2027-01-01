import '../../drama_details.dart';
import '../../episode_routes.dart';

export '../../episode_routes.dart'
    show
        RouteEntry,
        EpisodeRoute,
        extractDetailRoutes,
        compactEpisodeLabel,
        isDescriptiveEpisodeLabel;

EpisodeScope resolveDetailEpisodeScope(
  DramaDetails details, {
  required String routeDramaId,
  required String selectedRoute,
  required int routeGroup,
}) {
  final routes = extractDetailRoutes(details.episodes);
  if (routes.length < 2) {
    return (
      routes: const [],
      routeName: '',
      entries: [
        for (final (offset, episode) in details.groupEpisodes.indexed)
          (
            episode: episode,
            index: details.group * episodeGroupSize + offset,
            label: compactEpisodeLabel(
              episodeLabelWithoutRoute(episode.title, episode.number),
              episode.number,
            ),
          ),
      ],
      groupCount: details.groupCount,
      group: details.group,
    );
  }
  var routeName = selectedRoute;
  var activeGroup = routeGroup;
  if (routeDramaId != details.drama.id ||
      !routes.any((route) => route.name == routeName)) {
    final current = details.currentIndex;
    final matched = current == null
        ? null
        : routes
              .where(
                (route) => route.entries.any((item) => item.index == current),
              )
              .firstOrNull;
    final chosen = matched ?? routes.first;
    routeName = chosen.name;
    if (current != null) {
      final pos = chosen.entries.indexWhere((item) => item.index == current);
      activeGroup = pos >= 0 ? pos ~/ episodeGroupSize : 0;
    } else {
      activeGroup = 0;
    }
  }
  final active = routes.firstWhere((route) => route.name == routeName);
  final groupCount = (active.entries.length / episodeGroupSize).ceil();
  final group = groupCount == 0 ? 0 : activeGroup.clamp(0, groupCount - 1);
  final slice = active.entries
      .skip(group * episodeGroupSize)
      .take(episodeGroupSize);
  return (
    routes: routes,
    routeName: active.name,
    entries: [
      for (final item in slice)
        (
          episode: item.episode,
          index: item.index,
          label: compactEpisodeLabel(item.label, item.episode.number),
        ),
    ],
    groupCount: groupCount,
    group: group,
  );
}
