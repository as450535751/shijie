import 'live_recording_models.dart';

typedef LiveRecordingIndexRead =
    Future<Object?> Function(String key, String userId);
typedef LiveRecordingIndexWrite =
    Future<void> Function(String key, String userId, Object? value);
typedef LiveRecordingPreferenceRead = LiveRecordingIndexRead;
typedef LiveRecordingPreferenceWrite = LiveRecordingIndexWrite;

abstract interface class LiveRecordingPersistence {
  static const indexKey = 'liveRecordingIndex';

  Future<Object?> read(String key, String userId);
  Future<void> write(String key, String userId, Object? value);
}

class CallbackLiveRecordingPersistence implements LiveRecordingPersistence {
  const CallbackLiveRecordingPersistence({
    required this.readIndex,
    required this.writeIndex,
  });

  final LiveRecordingIndexRead readIndex;
  final LiveRecordingIndexWrite writeIndex;

  @override
  Future<Object?> read(String key, String userId) => readIndex(key, userId);

  @override
  Future<void> write(String key, String userId, Object? value) =>
      writeIndex(key, userId, value);
}

abstract interface class LiveRecordingPreferenceStore {
  Future<LiveRecordingPreferences> read(String userId);
  Future<void> write(String userId, LiveRecordingPreferences value);
}

class CallbackLiveRecordingPreferenceStore
    implements LiveRecordingPreferenceStore {
  const CallbackLiveRecordingPreferenceStore({
    required this.readPreference,
    required this.writePreference,
  });

  final LiveRecordingPreferenceRead readPreference;
  final LiveRecordingPreferenceWrite writePreference;

  @override
  Future<LiveRecordingPreferences> read(String userId) async =>
      LiveRecordingPreferences.fromJson(
        await readPreference(LiveRecordingPreferences.storageKey, userId),
      );

  @override
  Future<void> write(String userId, LiveRecordingPreferences value) =>
      writePreference(
        LiveRecordingPreferences.storageKey,
        userId,
        value.toJson(),
      );
}

class MemoryLiveRecordingPersistence implements LiveRecordingPersistence {
  final values = <String, Object?>{};

  @override
  Future<Object?> read(String key, String userId) async =>
      values['$userId:$key'];

  @override
  Future<void> write(String key, String userId, Object? value) async {
    values['$userId:$key'] = value;
  }
}

class LiveRecordingCatalog {
  LiveRecordingCatalog({required this.scope, required this.persistence});

  final LiveRecordingScope scope;
  final LiveRecordingPersistence persistence;
  final List<LiveRecordingEntry> _entries = [];
  Future<void>? _loading;
  Future<void> _writes = Future<void>.value();
  var _loaded = false;

  List<LiveRecordingEntry> get entries => List.unmodifiable(_entries);

  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final raw = await persistence.read(
        LiveRecordingPersistence.indexKey,
        scope.userId,
      );
      final records = raw is Map ? raw['entries'] : raw;
      _entries
        ..clear()
        ..addAll([
          for (final item in records is List ? records : const [])
            if (item is Map)
              LiveRecordingEntry.fromJson(Map<String, dynamic>.from(item)),
        ]);
      _entries.removeWhere((entry) => entry.userId != scope.userId);
      _loaded = true;
    } catch (_) {
      _loaded = false;
      _loading = null;
      rethrow;
    }
  }

  Future<LiveRecordingEntry> create({
    required LiveRecordingTarget target,
    required DateTime createdAt,
    required DateTime? stopAt,
  }) async {
    await load();
    _ensureWritable(target.source);
    final entry = LiveRecordingEntry(
      id: _uniqueId(target.recordingId, createdAt),
      userId: scope.userId,
      profileEpoch: scope.profileEpoch,
      source: target.source,
      roomId: target.roomId,
      title: target.title,
      createdAt: createdAt,
      startedAt: createdAt,
      stopAt: stopAt,
      state: LiveRecordingState.queued,
      origin: target.origin,
      segments: const [],
    );
    _entries.insert(0, entry);
    await _persist();
    return entry;
  }

  Future<void> replace(LiveRecordingEntry entry) async {
    await load();
    _ensureWritable(entry.source);
    if (entry.userId != scope.userId ||
        entry.profileEpoch != scope.profileEpoch) {
      throw const LiveRecordingAccessLost('当前用户已变更，请重新操作');
    }
    final index = _entries.indexWhere((item) => item.id == entry.id);
    if (index < 0) {
      throw const LiveRecordingStorageError('录制记录不存在');
    }
    _entries[index] = entry;
    await _persist();
  }

  Future<bool> delete(String id) async {
    await load();
    _ensureCurrent();
    final index = _entries.indexWhere(
      (entry) => entry.id == id && entry.userId == scope.userId,
    );
    if (index < 0) return false;
    _entries.removeAt(index);
    await _persist();
    return true;
  }

  LiveRecordingEntry? find(String id) {
    for (final entry in _entries) {
      if (entry.id == id && entry.userId == scope.userId) return entry;
    }
    return null;
  }

  Future<void> _persist() {
    final value = <String, Object?>{
      'version': 1,
      'entries': [for (final entry in _entries) entry.toJson()],
    };
    final write = _writes.then((_) async {
      _ensureCurrent();
      await persistence.write(
        LiveRecordingPersistence.indexKey,
        scope.userId,
        value,
      );
    });
    _writes = write.catchError((Object _) {});
    return write;
  }

  void _ensureWritable(String source) {
    _ensureCurrent();
    if (!scope.canRecord) {
      throw const LiveRecordingAccessLost('当前用户没有录制权限');
    }
    if (!scope.allowsSource(source)) {
      throw const LiveRecordingAccessLost('当前用户无权使用此直播站源');
    }
  }

  void _ensureCurrent() {
    if (!_loaded || !scope.isCurrent()) {
      throw const LiveRecordingAccessLost('当前用户已变更，请重新操作');
    }
  }

  String _uniqueId(String? requested, DateTime createdAt) {
    final base = requested?.trim().isNotEmpty == true
        ? requested!.trim()
        : 'recording-${createdAt.microsecondsSinceEpoch}';
    var id = base;
    var suffix = 1;
    while (_entries.any((entry) => entry.id == id)) {
      id = '$base-$suffix';
      suffix++;
    }
    return id;
  }
}
