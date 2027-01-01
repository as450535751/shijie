import 'dart:math';

import 'package:flutter/widgets.dart' show StringCharacters;

import 'app_language.dart';
import 'local_profiles.dart';

typedef _Group = ({String id, String name, int position, int changedAt});

final _validId = RegExp(r'^[a-f0-9]{32}$');

bool validFollowGroupId(String id) => _validId.hasMatch(id);

class FollowGroups {
  const FollowGroups.empty() : _entries = const {}, names = const {};

  FollowGroups._(this._entries, this.names);

  final Map<String, _Group> _entries;
  final Map<String, String> names;
  bool get hasChanges => _entries.isNotEmpty;

  static const maxNameLength = 24;
  static const _maxEntries = 10000;

  static bool _validName(String name) =>
      name.isNotEmpty &&
      name == name.trim() &&
      name.characters.length <= maxNameLength &&
      !name.contains(RegExp(r'[\x00-\x1f\x7f]')) &&
      !const {'全部', '未分组', 'all', 'ungrouped'}.contains(name.toLowerCase());

  String? nameError(String value, {String? except}) {
    final name = value.trim();
    if (!_validName(name)) return tr('请输入有效的分组名称');
    if (names.entries.any(
      (entry) =>
          entry.key != except &&
          entry.value.toLowerCase() == name.toLowerCase(),
    )) {
      return tr('分组名称已存在');
    }
    return null;
  }

  factory FollowGroups.fromJson(Object? data) {
    if (data == null) return const FollowGroups.empty();
    if (data is! Map || data.length > _maxEntries) {
      throw FormatException(tr('追剧分组无效'));
    }
    final entries = <String, _Group>{};
    for (final entry in data.entries) {
      if ((entry.key, entry.value)
          case (
            final String id,
            [final String name, final int position, final int changedAt],
          )
          when validFollowGroupId(id) &&
              (name.isEmpty || _validName(name)) &&
              position >= 0 &&
              changedAt > 0 &&
              changedAt < 8640000000000000) {
        entries[id] = (
          id: id,
          name: name,
          position: position,
          changedAt: changedAt,
        );
      } else {
        throw FormatException(tr('追剧分组无效'));
      }
    }
    return FollowGroups._sorted(entries);
  }

  factory FollowGroups._sorted(Map<String, _Group> entries) {
    final ordered =
        entries.values.where((group) => group.name.isNotEmpty).toList()
          ..sort((a, b) {
            final rank = a.position.compareTo(b.position);
            return rank != 0 ? rank : a.id.compareTo(b.id);
          });
    final labels = <String, String>{};
    final used = <String>{};
    final suffixes = <String, int>{};
    for (final group in ordered) {
      var label = group.name;
      final key = label.toLowerCase();
      while (!used.add(label.toLowerCase())) {
        final suffix = suffixes.update(key, (n) => n + 1, ifAbsent: () => 2);
        final tail = ' ($suffix)';
        label =
            '${group.name.characters.take(maxNameLength - tail.length)}$tail';
      }
      labels[group.id] = label;
    }
    return FollowGroups._(entries, Map.unmodifiable(labels));
  }

  Map<String, Object> toJson() => {
    for (final id in _entries.keys.toList()..sort())
      id: [_entries[id]!.name, _entries[id]!.position, _entries[id]!.changedAt],
  };

  FollowGroups _replace(Map<String, String> next) {
    if (_entries.length >= _maxEntries &&
        next.keys.any((id) => !_entries.containsKey(id))) {
      throw StateError(tr('分组数量已达上限'));
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final entries = Map.of(_entries);
    void put(String id, String name, int position) {
      final old = entries[id];
      if (old?.name == name && old?.position == position) return;
      entries[id] = (
        id: id,
        name: name,
        position: position,
        changedAt: max(now, (old?.changedAt ?? 0) + 1),
      );
    }

    for (final id in names.keys) {
      if (!next.containsKey(id)) put(id, '', 0);
    }
    for (final (index, entry) in next.entries.indexed) {
      put(entry.key, entry.value, index);
    }
    return FollowGroups._sorted(entries);
  }

  FollowGroups saveName(String value, {String? id}) {
    if (id != null && !names.containsKey(id)) {
      throw StateError(tr('分组已变更，请重试'));
    }
    final error = nameError(value, except: id);
    if (error != null) throw StateError(error);
    return _replace({...names, id ?? randomProfileToken(): value.trim()});
  }

  FollowGroups remove(String id) {
    if (!names.containsKey(id)) throw StateError(tr('分组已变更，请重试'));
    return _replace(Map.of(names)..remove(id));
  }

  FollowGroups reorder(List<String> ids) {
    if (ids.length != names.length || !ids.toSet().containsAll(names.keys)) {
      throw StateError(tr('分组已变更，请重试'));
    }
    return _replace({for (final id in ids) id: names[id]!});
  }

  FollowGroups merge(FollowGroups other) {
    final entries = Map.of(_entries);
    for (final group in other._entries.values) {
      final old = entries[group.id];
      if (old != null && old.name.isEmpty != group.name.isEmpty) {
        if (group.name.isEmpty) entries[group.id] = group;
        continue;
      }
      if (old == null ||
          group.changedAt > old.changedAt ||
          group.changedAt == old.changedAt &&
              (group.name.compareTo(old.name) < 0 ||
                  group.name == old.name && group.position < old.position)) {
        entries[group.id] = group;
      }
    }
    if (entries.length > _maxEntries) throw StateError(tr('分组数量已达上限'));
    return FollowGroups._sorted(entries);
  }
}
