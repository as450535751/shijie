import 'dart:convert';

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

List<Map<String, dynamic>> _liveChannels(Object? raw) => [
  for (final item in raw is List ? raw : const [])
    if (item is Map && liveChannelKey(item) != null)
      Map<String, dynamic>.from(item),
];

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
    if (byKey.containsKey(key)) continue;
    byKey[key] = item;
    order.add(key);
  }
  if (canonical) order.sort();
  return [
    for (final key in order.take(limit)) byKey[key]!,
  ];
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
    order.sort(
      (a, b) => start(byKey[a]!).compareTo(start(byKey[b]!)),
    );
  }
  return [
    for (final key in order.take(liveMaxGuide)) byKey[key]!,
  ];
}

String _recordKey(Map<String, dynamic> item, List<String> fields) => jsonEncode([
  for (final field in fields) item[field],
]);

List<Map<String, dynamic>> _mergeLiveRecords(
  Object? local,
  Object? remote, {
  required List<String> fields,
  required int limit,
  required bool canonical,
}) {
  final byKey = <String, Map<String, dynamic>>{};
  final order = <String>[];
  for (final raw in [
    ...(local is List ? local : const []),
    ...(remote is List ? remote : const []),
  ]) {
    if (raw is! Map) continue;
    final item = Map<String, dynamic>.from(raw);
    final key = _recordKey(item, fields);
    if (byKey.containsKey(key)) continue;
    byKey[key] = item;
    order.add(key);
  }
  if (canonical) order.sort();
  return [
    for (final key in order.take(limit)) byKey[key]!,
  ];
}

Map<String, Object?> mergeLiveLibraryForBackup(
  Map<String, Object?> local,
  Map<String, Object?> incoming,
) {
  final merged = <String, Object?>{...local};
  for (final entry in incoming.entries) {
    if (entry.value == null) continue;
    if (const {
      'favorites',
      'history',
      'imports',
      'guide',
      'subscriptions',
      'guideSources',
    }.contains(entry.key)) {
      continue;
    }
    merged.putIfAbsent(entry.key, () => entry.value);
  }
  merged['favorites'] = mergeLiveChannels(
    local['favorites'],
    incoming['favorites'],
    limit: liveMaxFavorites,
    canonical: false,
  );
  merged['history'] = mergeLiveChannels(
    local['history'],
    incoming['history'],
    limit: liveMaxHistory,
    canonical: false,
  );
  merged['imports'] = mergeLiveChannels(
    local['imports'],
    incoming['imports'],
    limit: liveMaxImports,
    canonical: false,
  );
  merged['guide'] = mergeLiveGuide(
    local['guide'],
    incoming['guide'],
    canonical: false,
  );
  merged['subscriptions'] = _mergeLiveRecords(
    local['subscriptions'],
    incoming['subscriptions'],
    fields: const ['id'],
    limit: liveMaxSubscriptions,
    canonical: false,
  );
  merged['guideSources'] = _mergeLiveRecords(
    local['guideSources'],
    incoming['guideSources'],
    fields: const ['id'],
    limit: liveMaxSubscriptions,
    canonical: false,
  );
  return merged;
}

Map<String, Object?> liveSyncSnapshot(Map<String, Object?> library) => {
  'favorites': _liveChannels(library['favorites']),
  'history': _liveChannels(library['history']),
  'imports': _liveChannels(library['imports']),
};

Map<String, Object?> mergeLiveSync(
  Map<String, Object?> local,
  Map<String, Object?> remote, {
  bool replace = false,
}) {
  final merged = <String, Object?>{...local};
  if (replace) {
    merged['favorites'] = _liveChannels(remote['favorites']);
    merged['history'] = _liveChannels(remote['history']);
    merged['imports'] = _liveChannels(remote['imports']);
    return merged;
  }
  merged['favorites'] = mergeLiveChannels(
    local['favorites'],
    remote['favorites'],
    limit: liveMaxFavorites,
    canonical: true,
  );
  merged['history'] = mergeLiveChannels(
    local['history'],
    remote['history'],
    limit: liveMaxHistory,
    canonical: true,
  );
  merged['imports'] = mergeLiveChannels(
    local['imports'],
    remote['imports'],
    limit: liveMaxImports,
    canonical: true,
  );
  return merged;
}

List<Map<String, dynamic>> liveSyncList(Object? raw) =>
    _liveChannels(raw);

List<Map<String, dynamic>> canonicalLiveChannels(Object? raw) {
  final items = _liveChannels(raw);
  items.sort(
    (a, b) => (liveChannelKey(a) ?? '').compareTo(liveChannelKey(b) ?? ''),
  );
  return items;
}
