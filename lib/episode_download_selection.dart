import 'episode_routes.dart';
import 'models.dart';

class EpisodeDownloadSelection {
  EpisodeDownloadSelection(
    this.episodes, {
    String? routeName,
    required this.includeVip,
    required this.locked,
  }) : routes = extractDetailRoutes(episodes) {
    _route =
        routes.where((route) => route.name == routeName).firstOrNull ??
        routes.firstOrNull;
    _selected.addAll(_selectable);
  }

  final List<Episode> episodes;
  final List<EpisodeRoute> routes;
  final bool includeVip;
  final bool Function(int) locked;
  final _selected = <int>{};
  EpisodeRoute? _route;

  String? get routeName => _route?.name;
  int get count => _selected.length;
  bool contains(int index) => _selected.contains(index);

  Iterable<int> get _indexes =>
      _route?.entries.map((entry) => entry.index) ??
      Iterable<int>.generate(episodes.length);

  Iterable<int> get _selectable => _indexes.where(
    (index) => !locked(index) && (includeVip || !episodes[index].vip),
  );

  List<int> get selectedIndexes =>
      _indexes.where((index) => contains(index) && !locked(index)).toList();

  bool get allSelected {
    final selectable = _selectable;
    return selectable.isNotEmpty && selectable.every(contains);
  }

  void selectRoute(String name) {
    if (name == routeName) return;
    final route = routes.where((route) => route.name == name).firstOrNull;
    if (route == null) return;
    _route = route;
    _selected
      ..clear()
      ..addAll(_selectable);
  }

  void toggleAll() {
    if (allSelected) {
      _selected.clear();
    } else {
      _selected.addAll(_selectable);
    }
  }

  void toggle(int index) {
    if (locked(index) || !_indexes.contains(index)) return;
    if (!_selected.remove(index)) _selected.add(index);
  }

  void selectRange(int first, int last, Set<int> base, {required bool add}) {
    _selected.clear();
    for (final index in _indexes) {
      if (locked(index)) continue;
      final selected = index >= first && index <= last
          ? add
          : base.contains(index);
      if (selected) _selected.add(index);
    }
  }

  void removeLocked() => _selected.removeWhere(locked);
}
