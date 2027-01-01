import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show mapEquals;

import '../../../app_language.dart';
import '../live_library.dart';

const liveChannelOrganizationKey = 'channelOrganization';
const liveChannelOrganizationVersion = 1;
const liveChannelCheckMaxSelection = 200;
const liveChannelCheckDefaultConcurrency = 3;
const liveChannelCheckDefaultTimeout = Duration(seconds: 8);
const liveChannelCheckDefaultSlowThreshold = Duration(seconds: 2);
const liveChannelCheckDefaultMaxReadBytes = 4096;

enum LiveChannelCheckStatus {
  available,
  slow,
  indeterminate,
  temporaryError,
  unauthorized,
  duplicate,
  unsupported,
  cancelled,
}

extension LiveChannelCheckStatusWire on LiveChannelCheckStatus {
  String get wireName => name;

  static LiveChannelCheckStatus fromWire(Object? value) =>
      LiveChannelCheckStatus.values.firstWhere(
        (item) => item.name == value,
        orElse: () => LiveChannelCheckStatus.indeterminate,
      );
}

class LiveChannelCheckResult {
  const LiveChannelCheckResult({
    required this.key,
    required this.status,
    required this.checkedAt,
    this.responseMilliseconds = 0,
    this.detail = '',
    this.duplicateOf = '',
  });

  final String key;
  final LiveChannelCheckStatus status;
  final int checkedAt;
  final int responseMilliseconds;
  final String detail;
  final String duplicateOf;

  bool get canPlay =>
      status == LiveChannelCheckStatus.available ||
      status == LiveChannelCheckStatus.slow;

  Map<String, Object?> toJson() => {
    'status': status.wireName,
    'checkedAt': checkedAt,
    if (responseMilliseconds > 0) 'responseMilliseconds': responseMilliseconds,
    if (detail.isNotEmpty) 'detail': detail,
    if (duplicateOf.isNotEmpty) 'duplicateOf': duplicateOf,
  };

  static LiveChannelCheckResult? fromJson(String key, Object? value) {
    if (value is! Map) return null;
    final checkedAt = value['checkedAt'];
    if (checkedAt is! int) return null;
    final milliseconds = value['responseMilliseconds'];
    return LiveChannelCheckResult(
      key: key,
      status: LiveChannelCheckStatusWire.fromWire(value['status']),
      checkedAt: checkedAt,
      responseMilliseconds: milliseconds is int ? milliseconds : 0,
      detail: value['detail'] is String ? value['detail'] as String : '',
      duplicateOf: value['duplicateOf'] is String
          ? value['duplicateOf'] as String
          : '',
    );
  }
}

class LiveChannelGroup {
  const LiveChannelGroup({
    required this.id,
    required this.name,
    this.channelKeys = const [],
  });

  final String id;
  final String name;
  final List<String> channelKeys;

  LiveChannelGroup copyWith({String? name, List<String>? channelKeys}) =>
      LiveChannelGroup(
        id: id,
        name: name ?? this.name,
        channelKeys: List.unmodifiable(channelKeys ?? this.channelKeys),
      );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'channelKeys': channelKeys,
  };

  static LiveChannelGroup? fromJson(Object? value) {
    if (value is! Map || value['id'] is! String || value['name'] is! String) {
      return null;
    }
    final keys = <String>[
      for (final item
          in value['channelKeys'] is List
              ? value['channelKeys'] as List
              : const [])
        if (item is String && item.isNotEmpty) item,
    ];
    return LiveChannelGroup(
      id: value['id'] as String,
      name: value['name'] as String,
      channelKeys: List.unmodifiable(keys.toSet()),
    );
  }
}

class LiveChannelOrganization {
  const LiveChannelOrganization({
    this.groups = const [],
    this.aliases = const {},
    this.channelOrder = const [],
    this.checks = const {},
  });

  final List<LiveChannelGroup> groups;
  final Map<String, String> aliases;
  final List<String> channelOrder;
  final Map<String, LiveChannelCheckResult> checks;

  static const empty = LiveChannelOrganization();

  factory LiveChannelOrganization.fromJson(Object? value) {
    if (value is! Map) return LiveChannelOrganization.empty;
    final groups = <LiveChannelGroup>[];
    final groupIds = <String>{};
    for (final item
        in value['groups'] is List ? value['groups'] as List : const []) {
      final group = LiveChannelGroup.fromJson(item);
      if (group == null || group.id.isEmpty || !groupIds.add(group.id)) {
        continue;
      }
      groups.add(group);
    }
    final aliases = <String, String>{};
    if (value['aliases'] is Map) {
      for (final entry in (value['aliases'] as Map).entries) {
        if (entry.key is String &&
            entry.value is String &&
            (entry.key as String).isNotEmpty &&
            (entry.value as String).trim().isNotEmpty) {
          aliases[entry.key as String] = (entry.value as String).trim();
        }
      }
    }
    final channelOrder = <String>{};
    if (value['channelOrder'] is List) {
      for (final item in value['channelOrder'] as List) {
        if (item is String && item.isNotEmpty) {
          channelOrder.add(item);
        }
      }
    }
    final checks = <String, LiveChannelCheckResult>{};
    if (value['checks'] is Map) {
      for (final entry in (value['checks'] as Map).entries) {
        if (entry.key is! String) continue;
        final result = LiveChannelCheckResult.fromJson(
          entry.key as String,
          entry.value,
        );
        if (result != null) checks[entry.key as String] = result;
      }
    }
    return LiveChannelOrganization(
      groups: List.unmodifiable(groups),
      aliases: Map.unmodifiable(aliases),
      channelOrder: List.unmodifiable(channelOrder),
      checks: Map.unmodifiable(checks),
    );
  }

  Map<String, Object?> toJson() => {
    'version': liveChannelOrganizationVersion,
    'groups': [for (final group in groups) group.toJson()],
    'aliases': aliases,
    'channelOrder': channelOrder,
    'checks': {
      for (final entry in checks.entries) entry.key: entry.value.toJson(),
    },
  };

  String displayName(LiveChannel channel) =>
      aliases[channel.key] ?? channel.room.name;

  String? groupIdFor(String key) {
    for (final group in groups) {
      if (group.channelKeys.contains(key)) return group.id;
    }
    return null;
  }

  String? groupNameFor(String key) {
    final id = groupIdFor(key);
    if (id == null) return null;
    for (final group in groups) {
      if (group.id == id) return group.name;
    }
    return null;
  }

  LiveChannelOrganization setAlias(String key, String value) {
    final next = {...aliases};
    final alias = value.trim();
    if (alias.isEmpty) {
      next.remove(key);
    } else {
      next[key] = alias;
    }
    return _copy(aliases: next);
  }

  LiveChannelOrganization createGroup(String id, String name) {
    final cleanId = id.trim();
    final cleanName = name.trim();
    if (cleanId.isEmpty ||
        cleanName.isEmpty ||
        groups.any((item) => item.id == cleanId)) {
      return this;
    }
    return _copy(
      groups: [
        ...groups,
        LiveChannelGroup(id: cleanId, name: cleanName),
      ],
    );
  }

  LiveChannelOrganization renameGroup(String id, String name) {
    final cleanName = name.trim();
    if (cleanName.isEmpty) return this;
    return _copy(
      groups: [
        for (final group in groups)
          group.id == id ? group.copyWith(name: cleanName) : group,
      ],
    );
  }

  LiveChannelOrganization assignGroup(String key, String? id) {
    if (id != null && !groups.any((group) => group.id == id)) return this;
    return _copy(
      groups: [
        for (final group in groups)
          group.copyWith(
            channelKeys: [
              for (final item in group.channelKeys)
                if (item != key) item,
              if (id != null && group.id == id) key,
            ],
          ),
      ],
    );
  }

  LiveChannelOrganization dissolveGroup(String id) => _copy(
    groups: [
      for (final group in groups)
        if (group.id != id) group,
    ],
  );

  LiveChannelOrganization moveGroup(String id, int delta) {
    final index = groups.indexWhere((group) => group.id == id);
    final nextIndex = index + delta;
    if (index < 0 || nextIndex < 0 || nextIndex >= groups.length) return this;
    final next = [...groups];
    final group = next.removeAt(index);
    next.insert(nextIndex, group);
    return _copy(groups: next);
  }

  LiveChannelOrganization moveChannel(String key, int delta) {
    final index = channelOrder.indexOf(key);
    final nextIndex = index + delta;
    if (index < 0 || nextIndex < 0 || nextIndex >= channelOrder.length) {
      return this;
    }
    final next = [...channelOrder];
    final item = next.removeAt(index);
    next.insert(nextIndex, item);
    return _copy(channelOrder: next);
  }

  LiveChannelOrganization withChannels(Iterable<LiveChannel> channels) {
    return _copy(
      channelOrder: {
        ...channelOrder,
        for (final channel in channels) channel.key,
      }.toList(),
    );
  }

  LiveChannelOrganization swapChannels(String key, String adjacent) {
    final first = channelOrder.indexOf(key);
    final second = channelOrder.indexOf(adjacent);
    if (first < 0 || second < 0 || first == second) return this;
    final next = [...channelOrder];
    next[first] = adjacent;
    next[second] = key;
    return _copy(channelOrder: next);
  }

  LiveChannelOrganization withChecks(
    Iterable<LiveChannelCheckResult> results,
  ) => _copy(
    checks: {...checks, for (final result in results) result.key: result},
  );

  LiveChannelOrganization _copy({
    List<LiveChannelGroup>? groups,
    Map<String, String>? aliases,
    List<String>? channelOrder,
    Map<String, LiveChannelCheckResult>? checks,
  }) => LiveChannelOrganization(
    groups: List.unmodifiable(groups ?? this.groups),
    aliases: Map.unmodifiable(aliases ?? this.aliases),
    channelOrder: List.unmodifiable(channelOrder ?? this.channelOrder),
    checks: Map.unmodifiable(checks ?? this.checks),
  );
}

class LiveChannelDisplay {
  const LiveChannelDisplay({
    required this.channel,
    required this.displayName,
    required this.originalName,
    required this.groupId,
    required this.groupName,
    required this.check,
  });

  final LiveChannel channel;
  final String displayName;
  final String originalName;
  final String? groupId;
  final String? groupName;
  final LiveChannelCheckResult? check;
}

class LiveChannelCatalog {
  LiveChannelCatalog({
    required Iterable<LiveChannel> channels,
    required this.favoriteKeys,
    this.organization = LiveChannelOrganization.empty,
  }) : channels = List.unmodifiable(_unique(channels));

  final List<LiveChannel> channels;
  final Set<String> favoriteKeys;
  final LiveChannelOrganization organization;
  late final _groups = {
    for (final group in organization.groups.reversed)
      for (final key in group.channelKeys) key: group,
  };
  late final _order = {
    for (final (rank, key) in organization.channelOrder.indexed) key: rank,
  };

  LiveChannelDisplay display(LiveChannel channel) => LiveChannelDisplay(
    channel: channel,
    displayName: organization.displayName(channel),
    originalName: channel.room.name,
    groupId: _groups[channel.key]?.id,
    groupName: _groups[channel.key]?.name,
    check: organization.checks[channel.key],
  );

  List<LiveChannelDisplay> query({
    String text = '',
    String? groupId,
    bool favoritesOnly = false,
    bool importedOnly = false,
  }) {
    final needle = text.trim().toLowerCase();
    final ranked = <(int, LiveChannelDisplay)>[];
    for (var index = 0; index < channels.length; index++) {
      final channel = channels[index];
      if (favoritesOnly && !favoriteKeys.contains(channel.key)) continue;
      if (importedOnly && channel.source != importedLiveSource) continue;
      if (groupId != null && _groups[channel.key]?.id != groupId) continue;
      final item = display(channel);
      if (needle.isNotEmpty &&
          ![
            item.displayName,
            item.originalName,
            channel.room.nick,
            channel.room.area,
            channel.sourceName,
            item.groupName ?? '',
          ].any((field) => field.toLowerCase().contains(needle))) {
        continue;
      }
      ranked.add((
        _order[channel.key] ?? organization.channelOrder.length + index,
        item,
      ));
    }
    if (_order.isNotEmpty) ranked.sort((a, b) => a.$1.compareTo(b.$1));
    return [for (final item in ranked) item.$2];
  }

  static Iterable<LiveChannel> _unique(Iterable<LiveChannel> channels) sync* {
    final seen = <String>{};
    for (final channel in channels) {
      if (seen.add(channel.key)) yield channel;
    }
  }
}

typedef LiveChannelProbe =
    Future<LiveChannelProbeResponse> Function(
      LiveChannel channel, {
      required Duration timeout,
      LiveChannelCheckController? controller,
    });

class LiveChannelProbeResponse {
  const LiveChannelProbeResponse({
    required this.statusCode,
    required this.elapsed,
  });

  final int statusCode;
  final Duration elapsed;
}

class LiveChannelCheckController {
  final _cancelSignal = Completer<void>();
  bool _cancelled = false;

  bool get cancelled => _cancelled;
  Future<void> get cancellation => _cancelSignal.future;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _cancelSignal.complete();
  }
}

class LiveChannelAvailabilityChecker {
  LiveChannelAvailabilityChecker({
    LiveChannelProbe? probe,
    this.concurrency = liveChannelCheckDefaultConcurrency,
    this.timeout = liveChannelCheckDefaultTimeout,
    this.slowThreshold = liveChannelCheckDefaultSlowThreshold,
    this.now = DateTime.now,
  }) : probe = probe ?? probeLiveChannel {
    if (concurrency < 1) {
      throw ArgumentError.value(concurrency, 'concurrency');
    }
  }

  final LiveChannelProbe probe;
  final int concurrency;
  final Duration timeout;
  final Duration slowThreshold;
  final DateTime Function() now;

  Future<List<LiveChannelCheckResult>> check(
    Iterable<LiveChannel> selected, {
    LiveChannelCheckController? controller,
    void Function(int completed, int total)? onProgress,
  }) async {
    final channels = LiveChannelCatalog._unique(selected).toList();
    if (channels.length > liveChannelCheckMaxSelection) {
      throw StateError(tr('一次最多检测 {0} 个频道', [liveChannelCheckMaxSelection]));
    }
    if (channels.any((channel) => channel.source != importedLiveSource)) {
      throw StateError(tr('只能检测已导入的频道'));
    }
    final results = <LiveChannelCheckResult?>[
      for (var index = 0; index < channels.length; index++) null,
    ];
    final completed = <int>{};
    final duplicateUrl = <String, String>{};
    final pending = <int>[];
    for (var index = 0; index < channels.length; index++) {
      final channel = channels[index];
      final normalized = _normalizedUrl(channel.url);
      if (normalized != null && duplicateUrl.containsKey(normalized)) {
        results[index] = LiveChannelCheckResult(
          key: channel.key,
          status: LiveChannelCheckStatus.duplicate,
          checkedAt: now().millisecondsSinceEpoch,
          detail: '与其他选中频道使用相同地址',
          duplicateOf: duplicateUrl[normalized]!,
        );
        completed.add(index);
      } else {
        if (normalized != null) duplicateUrl[normalized] = channel.key;
        pending.add(index);
      }
    }
    void report() => onProgress?.call(completed.length, channels.length);
    report();
    var cursor = 0;
    Future<void> worker() async {
      while (true) {
        if (cursor >= pending.length) return;
        final position = cursor++;
        final index = pending[position];
        final channel = channels[index];
        final result = controller?.cancelled == true
            ? LiveChannelCheckResult(
                key: channel.key,
                status: LiveChannelCheckStatus.cancelled,
                checkedAt: now().millisecondsSinceEpoch,
                detail: '检测已取消',
              )
            : await _checkOne(channel, controller);
        results[index] = result;
        completed.add(index);
        report();
      }
    }

    final workers = [
      for (
        var index = 0;
        index < concurrency && index < pending.length;
        index++
      )
        worker(),
    ];
    await Future.wait(workers);
    return results.cast<LiveChannelCheckResult>();
  }

  Future<LiveChannelCheckResult> _checkOne(
    LiveChannel channel,
    LiveChannelCheckController? controller,
  ) async {
    final checkedAt = now().millisecondsSinceEpoch;
    if (liveHttpUri(channel.url) == null) {
      return LiveChannelCheckResult(
        key: channel.key,
        status: LiveChannelCheckStatus.unsupported,
        checkedAt: checkedAt,
        detail: '仅支持 HTTP 或 HTTPS 地址',
      );
    }
    try {
      final response = await _raceCancellation(
        probe(channel, timeout: timeout, controller: controller),
        controller,
      ).timeout(timeout);
      final status = switch (response.statusCode) {
        200 || 201 || 202 || 203 || 204 || 205 || 206 || 207 || 208 || 226 =>
          response.elapsed > slowThreshold
              ? LiveChannelCheckStatus.slow
              : LiveChannelCheckStatus.available,
        401 || 403 => LiveChannelCheckStatus.unauthorized,
        >= 300 && < 400 => LiveChannelCheckStatus.indeterminate,
        _ => LiveChannelCheckStatus.temporaryError,
      };
      return LiveChannelCheckResult(
        key: channel.key,
        status: status,
        checkedAt: checkedAt,
        responseMilliseconds: response.elapsed.inMilliseconds,
        detail: _httpDetail(response.statusCode),
      );
    } on TimeoutException {
      return LiveChannelCheckResult(
        key: channel.key,
        status: LiveChannelCheckStatus.temporaryError,
        checkedAt: checkedAt,
        detail: '检测超时',
      );
    } on _LiveChannelCancelled {
      return LiveChannelCheckResult(
        key: channel.key,
        status: LiveChannelCheckStatus.cancelled,
        checkedAt: checkedAt,
        detail: '检测已取消',
      );
    } on FormatException {
      return LiveChannelCheckResult(
        key: channel.key,
        status: LiveChannelCheckStatus.unsupported,
        checkedAt: checkedAt,
        detail: '仅支持 HTTP 或 HTTPS 地址',
      );
    } on SocketException {
      return LiveChannelCheckResult(
        key: channel.key,
        status: LiveChannelCheckStatus.temporaryError,
        checkedAt: checkedAt,
        detail: '网络暂时不可用',
      );
    } on HttpException {
      return LiveChannelCheckResult(
        key: channel.key,
        status: LiveChannelCheckStatus.temporaryError,
        checkedAt: checkedAt,
        detail: '连接暂时失败',
      );
    } catch (_) {
      return LiveChannelCheckResult(
        key: channel.key,
        status: LiveChannelCheckStatus.indeterminate,
        checkedAt: checkedAt,
        detail: '无法判断频道状态',
      );
    }
  }

  static String? _normalizedUrl(String value) {
    final uri = liveHttpUri(value);
    if (uri == null) return null;
    return uri
        .replace(
          scheme: uri.scheme.toLowerCase(),
          host: uri.host.toLowerCase(),
          fragment: '',
        )
        .toString();
  }

  static String _httpDetail(int statusCode) => switch (statusCode) {
    200 => 'HTTP 200',
    206 => 'HTTP 206',
    401 => '需要授权',
    403 => '无权访问',
    >= 300 && < 400 => '检测到重定向，未继续访问',
    >= 400 => 'HTTP $statusCode',
    _ => 'HTTP $statusCode',
  };
}

class _LiveChannelCancelled implements Exception {
  const _LiveChannelCancelled();
}

Future<T> _raceCancellation<T>(
  Future<T> future,
  LiveChannelCheckController? controller,
) {
  if (controller == null) return future;
  if (controller.cancelled) {
    return Future.error(const _LiveChannelCancelled());
  }
  return Future.any<T>([
    future,
    controller.cancellation.then<T>((_) => throw const _LiveChannelCancelled()),
  ]);
}

Future<LiveChannelProbeResponse> probeLiveChannel(
  LiveChannel channel, {
  required Duration timeout,
  LiveChannelCheckController? controller,
}) async {
  final uri = liveHttpUri(channel.url);
  if (uri == null || uri.userInfo.isNotEmpty) {
    throw const FormatException('仅支持 HTTP 或 HTTPS 地址');
  }
  final client = HttpClient()
    ..connectionTimeout = timeout
    ..autoUncompress = false;
  final started = DateTime.now();
  try {
    final request = await _raceCancellation(
      client.getUrl(uri).timeout(timeout),
      controller,
    );
    request.followRedirects = false;
    request.maxRedirects = 0;
    request.headers.set(
      HttpHeaders.rangeHeader,
      'bytes=0-${liveChannelCheckDefaultMaxReadBytes - 1}',
    );
    request.headers.set(
      HttpHeaders.acceptHeader,
      'application/vnd.apple.mpegurl,video/*,*/*;q=0.1',
    );
    final response = await _raceCancellation(
      request.close().timeout(timeout),
      controller,
    );
    if (response.statusCode >= 200 && response.statusCode < 300) {
      await _readProbeResponse(
        response,
        timeout: timeout,
        controller: controller,
      );
    }
    return LiveChannelProbeResponse(
      statusCode: response.statusCode,
      elapsed: DateTime.now().difference(started),
    );
  } finally {
    client.close(force: true);
  }
}

Future<void> _readProbeResponse(
  HttpClientResponse response, {
  required Duration timeout,
  required LiveChannelCheckController? controller,
}) async {
  final done = Completer<void>();
  late final StreamSubscription<List<int>> subscription;
  var read = 0;
  void complete() {
    if (!done.isCompleted) done.complete();
  }

  subscription = response
      .timeout(timeout)
      .listen(
        (chunk) {
          read += chunk.length;
          if (read >= liveChannelCheckDefaultMaxReadBytes ||
              controller?.cancelled == true) {
            unawaited(subscription.cancel());
            complete();
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          if (!done.isCompleted) done.completeError(error, stackTrace);
        },
        onDone: complete,
        cancelOnError: true,
      );
  try {
    await _raceCancellation(done.future, controller).timeout(timeout);
  } finally {
    await subscription.cancel();
  }
}

class LiveChannelCleanupPreview {
  const LiveChannelCleanupPreview({
    required this.channels,
    required this.createdAt,
  });

  final List<LiveChannel> channels;
  final int createdAt;

  Set<String> get keys => {for (final channel in channels) channel.key};

  bool matches(Iterable<LiveChannel> current) {
    final byKey = {for (final channel in current) channel.key: channel};
    return channels.every((channel) {
      final latest = byKey[channel.key];
      return channel.source == importedLiveSource &&
          latest != null &&
          latest.url == channel.url &&
          mapEquals(latest.headers, channel.headers);
    });
  }
}
