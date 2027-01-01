import 'models.dart';

final _categoryWhitespace = RegExp(r'\s+');

String? _legacyAlias(String name) =>
    switch (name.replaceAll(_categoryWhitespace, '')) {
      'AI成人短剧' || 'AI短剧' => 'AI 短剧',
      'AI成人漫剧' || 'AI漫剧' => 'AI 漫剧',
      'AI换脸' => 'AI 换脸',
      'AI魔改' => 'AI 魔改',
      'AI剧' => 'AI 剧',
      _ => null,
    };

String categoryName(String name) {
  final trimmed = name.trim();
  return _legacyAlias(trimmed) ?? (trimmed.isEmpty ? '未分类' : trimmed);
}

class CategoryTree {
  factory CategoryTree(List<CatalogCategory> items) {
    final byId = <String, CatalogCategory>{};
    for (final item in items) {
      if (item.id.trim().isEmpty) continue;
      byId.putIfAbsent(item.id, () => item);
    }

    final parents = <String, String>{};
    for (final item in byId.values) {
      if (item.parent != item.id && byId.containsKey(item.parent)) {
        parents[item.id] = item.parent;
      }
    }
    final checked = <String>{};
    for (final id in byId.keys) {
      final path = <String>{};
      String? cursor = id;
      while (cursor != null && !checked.contains(cursor)) {
        if (!path.add(cursor)) {
          final cycleStart = cursor;
          do {
            cursor = parents.remove(cursor);
          } while (cursor != cycleStart);
          break;
        }
        cursor = parents[cursor];
      }
      checked.addAll(path);
    }

    final children = <String, List<CatalogCategory>>{};
    final categories = <String, CatalogCategory>{};
    final roots = <CatalogCategory>[];
    final legacyAliases = <String>{};
    for (final item in byId.values) {
      final alias = _legacyAlias(item.name);
      if (parents.isEmpty &&
          item.group.isEmpty &&
          alias != null &&
          !legacyAliases.add(alias)) {
        continue;
      }
      final parent = parents[item.id] ?? '';
      final category = CatalogCategory(
        item.id,
        categoryName(item.name),
        group: item.group,
        parent: parent,
        numberedPagination: item.numberedPagination,
      );
      categories[item.id] = category;
      if (parent.isEmpty) {
        roots.add(category);
      } else {
        (children[parent] ??= []).add(category);
      }
    }
    return CategoryTree._(categories, children, List.unmodifiable(roots));
  }

  CategoryTree._(this._byId, this._children, this.roots);

  final Map<String, CatalogCategory> _byId;
  final Map<String, List<CatalogCategory>> _children;
  late final List<CatalogCategory> categories = List.unmodifiable(_byId.values);
  final List<CatalogCategory> roots;

  bool get hasBranches => _children.isNotEmpty;

  CatalogCategory? byId(String id) => _byId[id];

  List<CatalogCategory> childrenOf(String id) => _children[id] ?? const [];

  List<CatalogCategory> leafDescendantsOf(String? id) {
    final result = <CatalogCategory>[];
    final seen = <String>{};
    void visit(String nodeId) {
      for (final child in _children[nodeId] ?? const <CatalogCategory>[]) {
        if (_children.containsKey(child.id)) {
          visit(child.id);
        } else if (seen.add(child.id)) {
          result.add(child);
        }
      }
    }

    if (id == null) {
      for (final root in roots) {
        visit(root.id);
      }
    } else {
      visit(id);
    }
    return result;
  }

  String rootIdOf(String id) {
    var root = id;
    for (var item = _byId[id]; item != null; item = _byId[item.parent]) {
      root = item.id;
    }
    return root;
  }

  List<CatalogCategory> pathTo(String id) {
    final path = <CatalogCategory>[];
    for (var item = _byId[id]; item != null; item = _byId[item.parent]) {
      path.add(item);
    }
    return path.reversed.toList();
  }
}
