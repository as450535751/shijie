import 'dart:async';

import 'package:flutter/foundation.dart';

import '../channels/live_channel_organization.dart';
import '../live_library.dart';

class LiveChannelRecall {
  LiveChannelRecall(this.epoch);

  factory LiveChannelRecall.forOwner(
    Object owner,
    int epoch,
    Iterable<LiveChannel> allowed,
  ) {
    final result = LiveChannelRecall(epoch);
    final saved = _sessions[owner];
    if (saved != null && saved.epoch > epoch) return result;
    if (saved != null && saved.epoch == epoch) {
      for (final key in saved.keys) {
        final item = allowed.where((channel) => channel.key == key).firstOrNull;
        if (item != null) result._recent.add(item);
      }
    }
    result._remember();
    _sessions[owner] = (epoch: epoch, keys: result._keys);
    return result;
  }

  static final _sessions = Expando<({int epoch, List<String> keys})>();
  final int epoch;
  final _recent = <LiveChannel>[];
  final _keys = <String>[];

  void _remember() {
    _keys
      ..clear()
      ..addAll(_recent.map((item) => item.key));
  }

  void started(LiveChannel channel) {
    _recent.removeWhere((other) => other.key == channel.key);
    _recent.insert(0, channel);
    if (_recent.length > 2) _recent.removeLast();
    _remember();
  }

  void retain(bool Function(LiveChannel) allowed) {
    _recent.removeWhere((channel) => !allowed(channel));
    _remember();
  }

  LiveChannel? previous(String currentKey) =>
      _recent.where((channel) => channel.key != currentKey).firstOrNull;

  void clear() {
    _recent.clear();
    _remember();
  }
}

class LiveAudioProgress {
  LiveAudioProgress(this.minimum);

  final Duration minimum;
  Duration? _first;

  bool ready(Duration position, {required bool playingAudio}) {
    if (!playingAudio) {
      _first = null;
      return false;
    }
    final start = _first;
    if (start == null || position < start) {
      _first = position;
      return false;
    }
    return position - start >= minimum;
  }
}

class LivePlayerChannels {
  LivePlayerChannels({
    required Map<String, Object?> library,
    required this.allowsSource,
    required List<LiveChannel> playlist,
    required LiveChannel current,
  }) : organization = LiveChannelOrganization.fromJson(
         library[liveChannelOrganizationKey],
       ),
       _imports = {
         for (final item in _read(library['imports']))
           if (item.source == importedLiveSource &&
               liveHttpUri(item.url)?.userInfo.isEmpty == true)
             item.key: item,
       } {
    final entries = playlist.where(allows).toList();
    if (!entries.any((entry) => entry.key == current.key) && allows(current)) {
      entries.insert(0, current);
    }
    channels = _unique(entries);
    history = _unique(_read(library['history']).where(allows));
    final saved = _read(library['favorites']).where(allows).toList();
    final catalog = LiveChannelCatalog(
      channels: saved,
      favoriteKeys: {for (final channel in saved) channel.key},
      organization: organization,
    );
    final sections = <String, List<LiveChannel>>{};
    favorites = [];
    for (final item in catalog.query(favoritesOnly: true)) {
      favorites.add(item.channel);
      final id = item.groupId;
      if (id != null) (sections[id] ??= []).add(item.channel);
    }
    groups = {
      '频道': channels,
      if (favorites.isNotEmpty) '收藏': favorites,
      for (final group in organization.groups)
        'group:${group.id}': ?sections[group.id],
      if (history.isNotEmpty) '历史': history,
      if (_imports.isNotEmpty) '导入': _imports.values.toList(),
    };
  }

  final bool Function(String) allowsSource;
  final LiveChannelOrganization organization;
  final Map<String, LiveChannel> _imports;
  late final List<LiveChannel> channels;
  late final List<LiveChannel> history;
  late final List<LiveChannel> favorites;
  late final Map<String, List<LiveChannel>> groups;

  static Iterable<LiveChannel> _read(Object? rows) sync* {
    if (rows is! List) return;
    for (final row in rows) {
      try {
        final item = LiveChannel.read([row]).single;
        if (item.room.id.isEmpty || item.source.isEmpty) continue;
        yield LiveChannel(
          item.source,
          item.sourceName,
          item.room,
          url: item.url,
          headers: Map.unmodifiable(item.headers),
          group: item.group,
          guideId: item.guideId,
          subscription: item.subscription,
        );
      } catch (_) {
        continue;
      }
    }
  }

  static List<LiveChannel> _unique(Iterable<LiveChannel> items) {
    final seen = <String>{};
    return [
      for (final item in items)
        if (seen.add(item.key)) item,
    ];
  }

  bool allows(LiveChannel channel) {
    if (channel.source != importedLiveSource) {
      return channel.room.id.isNotEmpty &&
          channel.url.isEmpty &&
          channel.headers.isEmpty &&
          allowsSource(channel.source);
    }
    final source = _imports[channel.key];
    return source != null &&
        source.url == channel.url &&
        mapEquals(source.headers, channel.headers);
  }

  LiveChannel original(LiveChannel channel) => _imports[channel.key] ?? channel;
}

enum LiveStreamFailure { unknown, network, ended, line, drm }

LiveStreamFailure classifyLiveFailure(String message) {
  final lower = message.toLowerCase();
  if (RegExp(
    r'drm|decrypt|版权|加密|解密|无法解码|protected|widevine|fairplay|playready|'
    r'无权|未授权|(?:unsupported|not supported).*(?:codec|video|audio|format)',
  ).hasMatch(lower)) {
    return LiveStreamFailure.drm;
  }
  if (RegExp(r'下播|未开播|直播已结束|stream (?:has )?ended').hasMatch(lower)) {
    return LiveStreamFailure.ended;
  }
  if (RegExp(
    r'timeout|timed out|超时|socket|连接失败|连接重置|connection (?:reset|failed)|network|网络|offline|temporarily unavailable',
  ).hasMatch(lower)) {
    return LiveStreamFailure.network;
  }
  return LiveStreamFailure.line;
}

extension LiveStreamRecovery on LiveStreamFailure {
  bool get terminal =>
      this == LiveStreamFailure.drm || this == LiveStreamFailure.ended;
}

class LivePlayerFlow {
  LivePlayerFlow({
    required this.recall,
    required this.epoch,
    required this.permitted,
    this.schedule = Timer.new,
  });

  static const maxRecoveries = 5;
  final LiveChannelRecall recall;
  final int Function() epoch;
  final bool Function() permitted;
  final Timer Function(Duration, VoidCallback) schedule;
  int _generation = 0;
  bool _closed = false;
  Timer? _backoff;
  VoidCallback? _deferred;
  int recoveries = 0;
  bool _userPaused = false;
  bool _held = false;
  int _holdRevision = 0;
  Future<void>? _covering;
  bool visible = true;
  bool offline = false;

  int get generation => _generation;
  bool get usable => !_closed && epoch() == recall.epoch && permitted();
  bool get userPaused => _userPaused;
  bool get held => _held;
  bool get covering => _covering != null;
  bool get canMonitor =>
      usable && visible && !_held && !covering && !userPaused && !offline;
  bool accepts(int generation) => generation == _generation && usable;

  set userPaused(bool value) {
    _userPaused = value;
    _cancelHold();
  }

  void _cancelHold() {
    _held = false;
    _covering = null;
    _holdRevision++;
  }

  Future<void> cover(
    bool covered, {
    required Future<void> Function(bool) setPaused,
    required VoidCallback onFailure,
  }) async {
    if (!usable || userPaused) return;
    final previous = _covering;
    if (_held == covered) {
      await previous;
      return;
    }
    final revision = ++_holdRevision;
    final done = Completer<void>();
    _covering = done.future;
    _held = covered;
    try {
      if (previous != null) await previous;
      if (revision != _holdRevision || !usable) return;
      await setPaused(covered);
    } catch (_) {
      if (revision != _holdRevision || !usable) return;
      _cancelHold();
      onFailure();
    } finally {
      if (revision == _holdRevision) _covering = null;
      done.complete();
    }
  }

  int begin({bool manual = false}) {
    _cancelHold();
    _backoff?.cancel();
    _backoff = null;
    _deferred = null;
    if (manual) recoveries = 0;
    return ++_generation;
  }

  bool started(int generation, LiveChannel channel) {
    if (!accepts(generation)) return false;
    recall.started(channel);
    return true;
  }

  bool retry(int generation, LiveStreamFailure reason, VoidCallback reconnect) {
    if (!accepts(generation) || reason.terminal || userPaused) return false;
    if (_backoff != null || _deferred != null) return true;
    if (recoveries == maxRecoveries) return false;
    _cancelHold();
    final wait = Duration(seconds: 1 << recoveries++);
    _backoff = schedule(wait, () {
      if (!accepts(generation)) return;
      _backoff = null;
      _deferred = reconnect;
      resume();
    });
    return true;
  }

  void resume() {
    if (!canMonitor) return;
    final resume = _deferred;
    _deferred = null;
    resume?.call();
  }

  void close({bool revoked = false}) {
    if (revoked) recall.clear();
    if (_closed) return;
    _closed = true;
    begin();
  }
}
