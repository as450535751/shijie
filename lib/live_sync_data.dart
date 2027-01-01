const liveMaxFavorites = 5000;
const liveMaxHistory = 100;
const liveMaxImports = 20000;
const liveMaxGuide = 20000;
const liveMaxSubscriptions = 200;

String? liveChannelKey(Object? raw) {
  if (raw is! Map) return null;
  final source = raw['source'];
  final id = raw['id'];
  if (source is! String || source.isEmpty || id is! String || id.isEmpty) {
    return null;
  }
  return '$source:$id';
}

const _organization = 'channelOrganization';
const _limits = {
  'favorites': liveMaxFavorites,
  'history': liveMaxHistory,
  'imports': liveMaxImports,
};

Iterable<Map<String, dynamic>> _rows(Object? value) sync* {
  if (value is! List) return;
  for (final row in value) {
    if (row is Map && row.keys.every((key) => key is String)) {
      yield Map<String, dynamic>.from(row);
    }
  }
}

Iterable<Map<String, dynamic>> _liveChannels(Object? raw) =>
    _rows(raw).where((item) => liveChannelKey(item) != null);

final _privateText = RegExp(
  r'://|[\\\x00-\x1f]|(?:^|\s)//|(?:\d{1,3}\.){3}\d{1,3}|'
  r'(?:^|[^\w])(?:localhost|[\w.-]+\.local)\b|bearer\s|'
  r'(?:authorization|cookie|token|password|signature|api[_-]?key)["\x27]?\s*[:=]',
  caseSensitive: false,
);

String? _text(Object? value, [int limit = 512]) {
  if (value is! String ||
      value.isEmpty ||
      value.length > limit ||
      _privateText.hasMatch(value)) {
    return null;
  }
  return value;
}

String? _portableName(Map item) {
  final name = _text(item['name']);
  final url = item['url'];
  if (name == null || url is! String || url.isEmpty) return name;
  final host = Uri.tryParse(url)?.host;
  if (host != null &&
      host.isNotEmpty &&
      name.toLowerCase().contains(host.toLowerCase())) {
    return null;
  }
  return name;
}

Map<String, dynamic> _channelFields(Map item) => {
  'source': item['source'],
  'sourceName': _text(item['sourceName']) ?? item['source'],
  'id': item['id'],
  'name': _portableName(item) ?? item['id'],
  for (final key in ['nick', 'area', 'group', 'guideId', 'subscription'])
    key: ?_text(item[key]),
};

Map<String, Object> _annotation(Object? raw) {
  if (raw is! Map) return {};
  return {
    'alias': ?_text(raw['alias']),
    if (raw['order'] case final int order when order >= 0) 'order': order,
    if (_text(raw['groupId'], 128) case final id?)
      if (_text(raw['groupName']) case final name?) ...{
        'groupId': id,
        'groupName': name,
        if (raw['groupOrder'] case final int rank when rank >= 0)
          'groupOrder': rank,
      },
  };
}

List<Map<String, dynamic>> liveSyncList(Object? raw) {
  final channels = <Map<String, dynamic>>[];
  for (final item in _liveChannels(raw)) {
    if (_text(item['source'], 128) == null || _text(item['id']) == null) {
      continue;
    }
    final annotation = _annotation(item[_organization]);
    channels.add({
      ..._channelFields(item),
      if (annotation.isNotEmpty) _organization: annotation,
    });
  }
  return channels;
}

Map<String, Object?> _mergeOrganization(
  Object? local,
  Object? remote,
  Set<String> keys, {
  bool includeChecks = false,
}) {
  final aliases = <String, String>{};
  final order = <String>{};
  final groups = <String, Map<String, Object>>{};
  final assigned = <String>{};
  for (final data in [local, remote]) {
    if (data is! Map) continue;
    if (data['aliases'] case final Map values) {
      for (final key in values.keys.whereType<String>()) {
        if (!keys.contains(key)) continue;
        if (_text(values[key]) case final name?) {
          aliases.putIfAbsent(key, () => name);
        }
      }
    }
    if (data['channelOrder'] case final List list) {
      order.addAll(list.whereType<String>().where(keys.contains));
    }
    for (final group in _rows(data['groups'])) {
      final id = _text(group['id'], 128);
      final name = _text(group['name']);
      if (id == null || name == null) continue;
      if (!groups.containsKey(id) && groups.length >= liveMaxFavorites) break;
      final out = groups.putIfAbsent(
        id,
        () => {'id': id, 'name': name, 'channelKeys': <String>[]},
      );
      if (group['channelKeys'] case final List list) {
        (out['channelKeys'] as List<String>).addAll(
          list.whereType<String>().where(keys.contains).where(assigned.add),
        );
      }
    }
  }
  return {
    'version': 1,
    'groups': groups.values.toList(),
    'aliases': aliases,
    'channelOrder': order.toList(),
    if (includeChecks && local is Map && local['checks'] is Map)
      'checks': local['checks'],
  };
}

Set<String> _keys(Map<String, Object?> library) => {
  for (final field in _limits.keys)
    for (final channel in _liveChannels(library[field]))
      liveChannelKey(channel)!,
};

Map<String, Map<String, Object>> _annotations(Map<String, Object?> library) {
  final org = _mergeOrganization(library[_organization], null, _keys(library));
  final result = <String, Map<String, Object>>{};
  Map<String, Object> entry(String key) => result.putIfAbsent(key, () => {});
  (org['aliases'] as Map<String, String>).forEach((key, value) {
    entry(key)['alias'] = value;
  });
  for (final (i, key) in (org['channelOrder'] as List<String>).indexed) {
    entry(key)['order'] = i;
  }
  for (final (i, group) in _rows(org['groups']).indexed) {
    for (final key in group['channelKeys'] as List<String>) {
      entry(key).addAll({
        'groupId': group['id'],
        'groupName': group['name'],
        'groupOrder': i,
      });
    }
  }
  return result;
}

Map<String, Object?> _readAnnotations(Map<String, Object?> library) {
  final aliases = <String, String>{};
  final order = <String, int>{};
  final ranks = <String, int>{};
  final names = <String, String>{};
  final members = <String, Set<String>>{};
  for (final field in _limits.keys) {
    for (final row in _liveChannels(library[field])) {
      final key = liveChannelKey(row)!;
      final item = _annotation(row[_organization]);
      if (item['alias'] case final String name) aliases[key] = name;
      if (item['order'] case final int rank) order[key] = rank;
      if (item['groupId'] case final String id) {
        names[id] = item['groupName'] as String;
        ranks[id] = item['groupOrder'] as int? ?? liveMaxFavorites;
        (members[id] ??= {}).add(key);
      }
    }
  }
  List<String> sorted(Map<String, int> values) =>
      values.keys.toList()..sort((a, b) {
        final rank = values[a]!.compareTo(values[b]!);
        return rank == 0 ? a.compareTo(b) : rank;
      });
  return {
    'aliases': aliases,
    'channelOrder': sorted(order),
    'groups': [
      for (final id in sorted(ranks))
        {'id': id, 'name': names[id], 'channelKeys': members[id]!.toList()},
    ],
  };
}

List<Map<String, dynamic>> mergeLiveChannels(
  Object? local,
  Object? remote, {
  required int limit,
  required bool canonical,
}) {
  final byKey = <String, Map<String, dynamic>>{};
  final order = <String>[];
  for (final item in _liveChannels(local)) {
    final key = liveChannelKey(item)!;
    if (byKey.containsKey(key)) continue;
    byKey[key] = item;
    order.add(key);
  }
  for (final item in _liveChannels(remote)) {
    final key = liveChannelKey(item)!;
    if (byKey[key] case final existing?) {
      if (item.containsKey(_organization)) {
        existing[_organization] = {
          ..._annotation(item[_organization]),
          ..._annotation(existing[_organization]),
        };
      }
      continue;
    }
    byKey[key] = item;
    order.add(key);
  }
  if (canonical) order.sort();
  return [for (final key in order.take(limit)) byKey[key]!];
}

String? _guideKey(Object? raw) {
  if (raw is! Map) return null;
  final channel = raw['channel'];
  final title = raw['title'];
  final start = raw['start'];
  final stop = raw['stop'];
  if (channel is! String || title is! String || start is! int || stop is! int) {
    return null;
  }
  return '$channel\u0000$start\u0000$stop\u0000$title';
}

List<Map<String, dynamic>> mergeLiveGuide(
  Object? local,
  Object? remote, {
  required bool canonical,
}) {
  final byKey = <String, Map<String, dynamic>>{};
  final order = <String>[];
  for (final raw in [
    ...(local is List ? local : const []),
    ...(remote is List ? remote : const []),
  ]) {
    final key = _guideKey(raw);
    if (key == null || byKey.containsKey(key)) continue;
    final item = Map<String, dynamic>.from(raw as Map);
    byKey[key] = item;
    order.add(key);
  }
  int start(Map<String, dynamic> item) =>
      item['start'] is int ? item['start'] as int : 0;
  if (canonical) {
    order.sort((a, b) {
      final byStart = start(byKey[a]!).compareTo(start(byKey[b]!));
      return byStart != 0 ? byStart : a.compareTo(b);
    });
  } else {
    order.sort((a, b) => start(byKey[a]!).compareTo(start(byKey[b]!)));
  }
  return [for (final key in order.take(liveMaxGuide)) byKey[key]!];
}

Map<String, Object?> liveBackupSnapshot(Map<String, Object?> library) {
  final data = <String, Object?>{
    for (final field in _limits.keys)
      if (library[field] is List)
        field: [
          for (final row in liveSyncList(library[field]).take(_limits[field]!))
            _channelFields(row),
        ],
    if (liveSyncList([library['lastChannel']]).firstOrNull case final row?)
      'lastChannel': _channelFields(row),
    'lastSource': ?_text(library['lastSource'], 128),
    if (library['guide'] is List)
      'guide': [
        for (final row in _rows(library['guide']).take(liveMaxGuide))
          if (_text(row['channel']) != null && _text(row['title']) != null)
            if (row['start'] case final int start when start >= 0)
              if (row['stop'] case final int stop
                  when stop > start && stop <= 253402300799999)
                {
                  'channel': row['channel'],
                  'title': row['title'],
                  'start': start,
                  'stop': stop,
                  'desc': ?_text(row['desc'], 4096),
                  'source': ?_text(row['source']),
                },
      ],
    for (final field in ['subscriptions', 'guideSources'])
      if (library[field] is List)
        field: [
          for (final row in _rows(library[field]).take(liveMaxSubscriptions))
            if (_text(row['id']) case final id?)
              {
                'id': id,
                'name': _portableName(row) ?? id,
                if (row['count'] case final int count) 'count': count,
                if (field == 'subscriptions') 'autoRefresh': false,
              },
        ],
  };
  if (library[_organization] is Map) {
    data[_organization] = _mergeOrganization(
      library[_organization],
      null,
      _keys(data),
    );
  }
  return data;
}

Map<String, Object?> mergeLiveLibraryForBackup(
  Map<String, Object?> local,
  Map<String, Object?> incoming, {
  bool replace = false,
}) {
  final data = liveBackupSnapshot(incoming);
  final merged = _applyChannels(
    local,
    data,
    replace: replace,
    canonical: false,
  );
  for (final field in ['lastSource', 'lastChannel']) {
    if (data.containsKey(field) && (replace || !local.containsKey(field))) {
      merged[field] = data[field];
    }
  }
  if (data.containsKey('guide')) {
    merged['guide'] = mergeLiveGuide(
      replace ? null : local['guide'],
      data['guide'],
      canonical: false,
    );
  }
  for (final field in ['subscriptions', 'guideSources']) {
    if (!data.containsKey(field)) continue;
    final current = {for (final row in _rows(local[field])) row['id']: row};
    merged[field] = {
      if (!replace) ...current,
      for (final row in _rows(data[field]))
        row['id']: current[row['id']] ?? row,
    }.values.take(liveMaxSubscriptions).toList();
  }
  return merged;
}

bool hasLiveSyncData(Map<String, Object?> library) =>
    _limits.keys.any((field) => library[field] is List);

Map<String, Object?> liveSyncSnapshot(Map<String, Object?> library) {
  final annotations = _annotations(library);
  return {
    for (final field in _limits.keys)
      field: [
        for (final row in liveSyncList(library[field]).take(_limits[field]!))
          {...row, _organization: ?annotations[liveChannelKey(row)]},
      ],
  };
}

Map<String, Object?> mergeLiveSync(
  Map<String, Object?> local,
  Map<String, Object?> remote, {
  bool replace = false,
}) {
  final left = liveSyncSnapshot(local);
  final right = liveSyncSnapshot(remote);
  return {
    for (final field in _limits.keys)
      field: mergeLiveChannels(
        replace ? null : left[field],
        right[field],
        limit: _limits[field]!,
        canonical: !replace,
      ),
  };
}

Map<String, Object?> restoreLiveSync(
  Map<String, Object?> local,
  Map<String, Object?> incoming, {
  bool replace = false,
}) {
  final data = liveSyncSnapshot(incoming);
  final organization = _readAnnotations(data);
  if (organization.values.any(
    (value) =>
        value is List && value.isNotEmpty || value is Map && value.isNotEmpty,
  )) {
    data[_organization] = organization;
  }
  return _applyChannels(local, data, replace: replace, canonical: !replace);
}

Map<String, Object?> _applyChannels(
  Map<String, Object?> local,
  Map<String, Object?> data, {
  required bool replace,
  required bool canonical,
}) {
  final merged = {...local};
  final imports = {
    for (final item in _liveChannels(local['imports']))
      if (item['source'] == 'local:iptv' && item['url'] is String)
        liveChannelKey(item): item,
  };
  for (final field in _limits.keys) {
    if (data[field] is! List) continue;
    final rows = mergeLiveChannels(
      replace ? null : local[field],
      data[field],
      limit: _limits[field]!,
      canonical: canonical,
    );
    merged[field] = [
      for (final row in rows)
        if (field != 'imports' || row['source'] == 'local:iptv')
          imports[liveChannelKey(row)] ?? (row..remove(_organization)),
    ];
  }
  if (data[_organization] is Map) {
    final current = local[_organization];
    merged[_organization] = _mergeOrganization(
      replace && current is Map ? {'checks': current['checks']} : current,
      data[_organization],
      _keys(merged),
      includeChecks: true,
    );
  }
  return merged;
}

List<Map<String, dynamic>> canonicalLiveChannels(Object? raw) {
  final items = liveSyncList(raw);
  items.sort(
    (a, b) => (liveChannelKey(a) ?? '').compareTo(liveChannelKey(b) ?? ''),
  );
  return items;
}
