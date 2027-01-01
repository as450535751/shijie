import 'package:flutter/foundation.dart';

import '../../../app_language.dart';
import '../../../core_bridge.dart';
import '../../../local_store.dart';
import '../../../models.dart';
import '../channels/live_channel_organization.dart';
import '../live_library.dart';
import '../search/live_search.dart';

class LiveDirectoryAccess {
  LiveDirectoryAccess(this.store)
    : epoch = store.profileEpoch,
      _profile = store.locked ? null : store.profile.id;

  final LocalStore store;
  final int epoch;
  final String? _profile;
  Object? _importRows;
  Map<String, LiveChannel> _imported = const {};

  bool get current =>
      store.profileEpoch == epoch &&
      store.canBrowse &&
      store.profile.id == _profile;

  bool allowsSource(String source) =>
      current &&
      (source == importedLiveSource ||
          store.allowsSource(source) && SourceSite.byId(source).live);

  bool allows(LiveChannel channel) =>
      channel.room.id.isNotEmpty && allowsSource(channel.source);

  bool playable(LiveChannel channel) =>
      allows(channel) &&
      (channel.source == importedLiveSource
          ? stillImported(channel)
          : channel.url.isEmpty && channel.headers.isEmpty);

  List<LiveChannel> channels(String field) => current
      ? LiveChannel.read(store.liveLibrary[field])
            .where(
              (item) =>
                  allows(item) &&
                  (field != 'imports' || item.source == importedLiveSource),
            )
            .toList()
      : const [];

  LiveChannelOrganization get organization => LiveChannelOrganization.fromJson(
    current ? store.liveLibrary[liveChannelOrganizationKey] : null,
  );

  bool stillImported(LiveChannel channel) {
    if (!current || channel.source != importedLiveSource) return false;
    final rows = store.liveLibrary['imports'];
    if (!identical(rows, _importRows)) {
      _imported = {
        for (final item in channels('imports'))
          if (liveHttpUri(item.url)?.userInfo.isEmpty == true) item.key: item,
      };
      _importRows = rows;
    }
    final item = _imported[channel.key];
    return item != null &&
        item.url == channel.url &&
        mapEquals(item.headers, channel.headers);
  }

  Future<bool> toggleFavorite(LiveChannel channel) async {
    late bool favorite;
    await manager.updateLiveLibrary((library) {
      if (!allows(channel)) throw StateError(tr('频道不可用'));
      final saved = LiveChannel.read(library['favorites']);
      favorite = !saved.any((item) => item.key == channel.key);
      return {
        ...library,
        'favorites': [
          if (favorite) channel.toJson(),
          for (final item in saved)
            if (item.key != channel.key) item.toJson(),
        ],
      };
    });
    return favorite;
  }

  Future<void> remember(LiveChannel channel) async {
    if (!playable(channel)) return;
    await store.updateLiveLibrary((library) {
      if (!playable(channel)) return library;
      final saved = channel.toJson();
      return {
        ...library,
        'lastChannel': saved,
        'history': [
          saved,
          ...LiveChannel.read(library['history'])
              .where((item) => item.key != channel.key)
              .take(99)
              .map((item) => item.toJson()),
        ],
      };
    });
  }

  Future<LiveMedia> multiviewMedia(
    AppRepository repository,
    LiveChannel channel,
  ) async {
    if (!playable(channel)) throw AppFailure(tr('频道不可用'));
    if (channel.source == importedLiveSource) {
      return LiveMedia(url: channel.url, headers: channel.headers);
    }
    final media = await repository.livePlayback(
      channel.source,
      channel.room.id,
    );
    if (!playable(channel)) throw AppFailure(tr('频道不可用'));
    return media;
  }

  late final LocalStore manager = _LiveManagerStore(this);

  Future<void> refreshStale({
    required bool Function() active,
    required Future<void> Function(LocalStore) guides,
    required Future<void> Function(LocalStore) subscriptions,
  }) async {
    for (final (field, read, refresh) in [
      ('guideSources', readLiveGuideSources, guides),
      ('subscriptions', readLiveSubscriptions, subscriptions),
    ]) {
      if (!current || !active()) return;
      for (final item in read(store.liveLibrary[field])) {
        if (!current || !active()) return;
        final single = _RefreshStore(this, field, item, () {
          if (!active()) return false;
          final rows = store.liveLibrary[field];
          return rows is List &&
              rows.any((row) => row is Map && mapEquals(row, item));
        });
        if (!single.locked) await refresh(single);
      }
    }
  }
}

class _LiveManagerStore implements LocalStore {
  _LiveManagerStore(this.access);

  final LiveDirectoryAccess access;

  @override
  bool get locked => !access.current;

  @override
  int get profileEpoch => access.store.profileEpoch;

  @override
  bool allowsSource(String source) => access.allowsSource(source);

  @override
  Map<String, Object?> get liveLibrary =>
      locked ? const {} : access.store.liveLibrary;

  @override
  Future<void> updateLiveLibrary(
    Map<String, Object?> Function(Map<String, Object?>) update,
  ) async {
    if (locked) throw StateError(tr('当前用户已变更，请重试'));
    await access.store.updateLiveLibrary((data) {
      if (locked) throw StateError(tr('当前用户已变更，请重试'));
      return update(data);
    });
  }

  @override
  void addListener(VoidCallback listener) => access.store.addListener(listener);

  @override
  void removeListener(VoidCallback listener) =>
      access.store.removeListener(listener);

  @override
  Never noSuchMethod(Invocation invocation) =>
      throw UnsupportedError(invocation.memberName.toString());
}

class _RefreshStore extends _LiveManagerStore {
  _RefreshStore(super.access, this.field, this.item, this.available);

  final String field;
  final Map<String, dynamic> item;
  final bool Function() available;

  @override
  bool get locked => super.locked || !available();

  @override
  Map<String, Object?> get liveLibrary => locked
      ? const {}
      : {
          field: [item],
        };
}

class LiveDirectorySearch {
  LiveDirectorySearch(this.access, AppRepository repository) {
    controller = LiveSearchController(
      repository: repository,
      sources: sources,
      localChannels: _local,
      allowsSource: access.allowsSource,
      profileEpoch: () => access.store.profileEpoch,
      canSearch: () => access.current,
    );
  }

  final LiveDirectoryAccess access;
  late final LiveSearchController controller;
  Object? _imports;
  Object? _organization;
  List<LiveChannel> _searchable = const [];
  Map<String, LiveChannel> _originals = const {};

  List<LiveSearchSource> sources() => LiveSearchSource.fromSites(
    SourceSite.allValues,
    allowsSource: access.allowsSource,
  );

  List<LiveChannel> _local() {
    final library = access.store.liveLibrary;
    final raw = library['imports'];
    final metadata = library[liveChannelOrganizationKey];
    if (identical(raw, _imports) && identical(metadata, _organization)) {
      return _searchable;
    }
    _imports = raw;
    _organization = metadata;
    final organization = access.organization;
    _originals = {
      for (final channel in access.channels('imports')) channel.key: channel,
    };
    return _searchable = [
      for (final channel in _originals.values)
        if (organization.aliases[channel.key] case final alias?)
          channel.edited(name: '$alias · ${channel.room.name}')
        else
          channel,
    ];
  }

  LiveSearchSelection? resolve(LiveSearchSelection selection) {
    if (!access.current || controller.state.query.isEmpty) return null;
    _local();
    final playlist = <String, LiveChannel>{};
    for (final item in selection.switchableChannels) {
      final original = item.source == importedLiveSource
          ? _originals[item.key]
          : item;
      if (original != null &&
          access.playable(original) &&
          original.url == item.url &&
          mapEquals(original.headers, item.headers)) {
        playlist[item.key] = original;
      }
    }
    final channel = playlist[selection.channel.key];
    if (channel == null) return null;
    return LiveSearchSelection(
      channel: channel,
      sourceName: channel.sourceName,
      switchableChannels: playlist.values.toList(),
    );
  }
}
