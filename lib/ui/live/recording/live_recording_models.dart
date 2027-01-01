enum LiveRecordingState {
  queued,
  recording,
  retrying,
  stopping,
  completed,
  cancelled,
  failed,
  blocked,
}

enum LiveRecordingSegmentState {
  recording,
  verified,
  exported,
  invalid,
  failed,
}

enum LiveRecordingOrigin { manual, scheduled }

class LiveRecordingScope {
  const LiveRecordingScope({
    required this.userId,
    required this.profileEpoch,
    this.isCurrent = _alwaysCurrent,
    this.allowsSource = _alwaysAllowed,
    this.canRecord = true,
  });

  final String userId;
  final int profileEpoch;
  final bool Function() isCurrent;
  final bool Function(String source) allowsSource;
  final bool canRecord;

  bool validFor(String source) =>
      canRecord && isCurrent() && allowsSource(source);
}

bool _alwaysCurrent() => true;
bool _alwaysAllowed(String _) => true;

class LiveRecordingTarget {
  const LiveRecordingTarget({
    required this.source,
    required this.roomId,
    required this.title,
    this.origin = LiveRecordingOrigin.manual,
    this.recordingId,
  });

  final String source;
  final String roomId;
  final String title;
  final LiveRecordingOrigin origin;
  final String? recordingId;

  LiveRecordingTarget copyWith({
    String? source,
    String? roomId,
    String? title,
    LiveRecordingOrigin? origin,
    String? recordingId,
  }) => LiveRecordingTarget(
    source: source ?? this.source,
    roomId: roomId ?? this.roomId,
    title: title ?? this.title,
    origin: origin ?? this.origin,
    recordingId: recordingId ?? this.recordingId,
  );
}

class LiveRecordingRetryPolicy {
  const LiveRecordingRetryPolicy({
    this.maxAttempts = 5,
    this.initialDelay = const Duration(seconds: 2),
    this.maxDelay = const Duration(seconds: 30),
    this.multiplier = 2,
  }) : assert(maxAttempts >= 0),
       assert(multiplier >= 1);

  final int maxAttempts;
  final Duration initialDelay;
  final Duration maxDelay;
  final int multiplier;

  Duration delayFor(int attempt) {
    if (attempt <= 0) return Duration.zero;
    var delay = initialDelay;
    for (var index = 1; index < attempt; index++) {
      delay *= multiplier;
      if (delay >= maxDelay) return maxDelay;
    }
    return delay > maxDelay ? maxDelay : delay;
  }
}

class LiveRecordingOptions {
  const LiveRecordingOptions({
    this.maxDuration = const Duration(hours: 2),
    this.maxBytes = 2 * 1024 * 1024 * 1024,
    this.minFreeBytes = 0,
    this.retry = const LiveRecordingRetryPolicy(),
    this.stopAt,
  });

  final Duration maxDuration;
  final int maxBytes;
  final int minFreeBytes;
  final LiveRecordingRetryPolicy retry;
  final DateTime? stopAt;
}

class LiveRecordingPreferences {
  const LiveRecordingPreferences({
    this.maxDuration = const Duration(hours: 2),
    this.maxBytes = 2 * 1024 * 1024 * 1024,
    this.minFreeBytes = 0,
    this.maxRetryAttempts = 5,
    this.retryInitialDelay = const Duration(seconds: 2),
    this.retryMaxDelay = const Duration(seconds: 30),
  });

  static const storageKey = 'liveRecordingPrefs';

  final Duration maxDuration;
  final int maxBytes;
  final int minFreeBytes;
  final int maxRetryAttempts;
  final Duration retryInitialDelay;
  final Duration retryMaxDelay;

  LiveRecordingOptions toOptions({DateTime? stopAt}) => LiveRecordingOptions(
    maxDuration: maxDuration,
    maxBytes: maxBytes,
    minFreeBytes: minFreeBytes,
    stopAt: stopAt,
    retry: LiveRecordingRetryPolicy(
      maxAttempts: maxRetryAttempts,
      initialDelay: retryInitialDelay,
      maxDelay: retryMaxDelay,
    ),
  );

  Map<String, Object?> toJson() => {
    'maxDuration': maxDuration.inMilliseconds,
    'maxBytes': maxBytes,
    'minFreeBytes': minFreeBytes,
    'maxRetryAttempts': maxRetryAttempts,
    'retryInitialDelay': retryInitialDelay.inMilliseconds,
    'retryMaxDelay': retryMaxDelay.inMilliseconds,
  };

  factory LiveRecordingPreferences.fromJson(Object? raw) {
    final value = raw is Map ? raw : const {};
    return LiveRecordingPreferences(
      maxDuration: Duration(
        milliseconds: _positiveInt(value['maxDuration'], 2 * 60 * 60 * 1000),
      ),
      maxBytes: _positiveInt(value['maxBytes'], 2 * 1024 * 1024 * 1024),
      minFreeBytes: _nonNegativeInt(value['minFreeBytes']),
      maxRetryAttempts: _nonNegativeInt(value['maxRetryAttempts'], 5),
      retryInitialDelay: Duration(
        milliseconds: _nonNegativeInt(value['retryInitialDelay'], 2000),
      ),
      retryMaxDelay: Duration(
        milliseconds: _nonNegativeInt(value['retryMaxDelay'], 30000),
      ),
    );
  }
}

class LiveRecordingSegment {
  const LiveRecordingSegment({
    required this.sequence,
    required this.path,
    required this.startedAt,
    required this.endedAt,
    required this.duration,
    required this.bytes,
    required this.state,
    this.gapBefore = Duration.zero,
    this.exportedPath = '',
    this.failure = '',
  });

  final int sequence;
  final String path;
  final DateTime startedAt;
  final DateTime endedAt;
  final Duration duration;
  final int bytes;
  final LiveRecordingSegmentState state;
  final Duration gapBefore;
  final String exportedPath;
  final String failure;

  LiveRecordingSegment copyWith({
    String? path,
    DateTime? startedAt,
    DateTime? endedAt,
    Duration? duration,
    int? bytes,
    LiveRecordingSegmentState? state,
    Duration? gapBefore,
    String? exportedPath,
    String? failure,
  }) => LiveRecordingSegment(
    sequence: sequence,
    path: path ?? this.path,
    startedAt: startedAt ?? this.startedAt,
    endedAt: endedAt ?? this.endedAt,
    duration: duration ?? this.duration,
    bytes: bytes ?? this.bytes,
    state: state ?? this.state,
    gapBefore: gapBefore ?? this.gapBefore,
    exportedPath: exportedPath ?? this.exportedPath,
    failure: failure ?? this.failure,
  );

  Map<String, Object?> toJson() => {
    'sequence': sequence,
    'path': path,
    'startedAt': startedAt.toUtc().millisecondsSinceEpoch,
    'endedAt': endedAt.toUtc().millisecondsSinceEpoch,
    'duration': duration.inMilliseconds,
    'bytes': bytes,
    'state': state.name,
    'gapBefore': gapBefore.inMilliseconds,
    if (exportedPath.isNotEmpty) 'exportedPath': exportedPath,
    if (failure.isNotEmpty) 'failure': failure,
  };

  factory LiveRecordingSegment.fromJson(Map<String, dynamic> json) {
    final state = LiveRecordingSegmentState.values
        .where((value) => value.name == json['state'])
        .firstOrNull;
    return LiveRecordingSegment(
      sequence: _intValue(json['sequence']),
      path: _stringValue(json['path']),
      startedAt: _dateValue(json['startedAt']),
      endedAt: _dateValue(json['endedAt']),
      duration: Duration(milliseconds: _intValue(json['duration'])),
      bytes: _intValue(json['bytes']),
      state: state ?? LiveRecordingSegmentState.invalid,
      gapBefore: Duration(milliseconds: _intValue(json['gapBefore'])),
      exportedPath: _stringValue(json['exportedPath']),
      failure: _stringValue(json['failure']),
    );
  }
}

class LiveRecordingEntry {
  const LiveRecordingEntry({
    required this.id,
    required this.userId,
    required this.profileEpoch,
    required this.source,
    required this.roomId,
    required this.title,
    required this.createdAt,
    required this.state,
    required this.segments,
    required this.origin,
    this.startedAt,
    this.endedAt,
    this.stopAt,
    this.failure = '',
    this.retryAttempt = 0,
  });

  final String id;
  final String userId;
  final int profileEpoch;
  final String source;
  final String roomId;
  final String title;
  final DateTime createdAt;
  final DateTime? startedAt;
  final DateTime? endedAt;
  final DateTime? stopAt;
  final LiveRecordingState state;
  final LiveRecordingOrigin origin;
  final List<LiveRecordingSegment> segments;
  final String failure;
  final int retryAttempt;

  bool get terminal => switch (state) {
    LiveRecordingState.completed ||
    LiveRecordingState.cancelled ||
    LiveRecordingState.failed ||
    LiveRecordingState.blocked => true,
    _ => false,
  };

  Duration get duration =>
      segments.fold(Duration.zero, (total, item) => total + item.duration);

  int get bytes => segments.fold(0, (total, item) => total + item.bytes);

  bool get hasPlayableSegment => segments.any(
    (segment) =>
        segment.state == LiveRecordingSegmentState.verified ||
        segment.state == LiveRecordingSegmentState.exported,
  );

  String? get primaryPath {
    for (final segment in segments) {
      if (segment.exportedPath.isNotEmpty) return segment.exportedPath;
      if (segment.path.isNotEmpty) return segment.path;
    }
    return null;
  }

  LiveRecordingEntry copyWith({
    DateTime? startedAt,
    DateTime? endedAt,
    DateTime? stopAt,
    LiveRecordingState? state,
    List<LiveRecordingSegment>? segments,
    String? failure,
    int? retryAttempt,
  }) => LiveRecordingEntry(
    id: id,
    userId: userId,
    profileEpoch: profileEpoch,
    source: source,
    roomId: roomId,
    title: title,
    createdAt: createdAt,
    startedAt: startedAt ?? this.startedAt,
    endedAt: endedAt ?? this.endedAt,
    stopAt: stopAt ?? this.stopAt,
    state: state ?? this.state,
    origin: origin,
    segments: segments ?? this.segments,
    failure: failure ?? this.failure,
    retryAttempt: retryAttempt ?? this.retryAttempt,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'userId': userId,
    'profileEpoch': profileEpoch,
    'source': source,
    'roomId': roomId,
    'title': title,
    'createdAt': createdAt.toUtc().millisecondsSinceEpoch,
    if (startedAt != null)
      'startedAt': startedAt!.toUtc().millisecondsSinceEpoch,
    if (endedAt != null) 'endedAt': endedAt!.toUtc().millisecondsSinceEpoch,
    if (stopAt != null) 'stopAt': stopAt!.toUtc().millisecondsSinceEpoch,
    'state': state.name,
    'origin': origin.name,
    'segments': [for (final segment in segments) segment.toJson()],
    if (failure.isNotEmpty) 'failure': failure,
    'retryAttempt': retryAttempt,
  };

  factory LiveRecordingEntry.fromJson(Map<String, dynamic> json) {
    final state = LiveRecordingState.values
        .where((value) => value.name == json['state'])
        .firstOrNull;
    final origin = LiveRecordingOrigin.values
        .where((value) => value.name == json['origin'])
        .firstOrNull;
    return LiveRecordingEntry(
      id: _stringValue(json['id']),
      userId: _stringValue(json['userId']),
      profileEpoch: _intValue(json['profileEpoch']),
      source: _stringValue(json['source']),
      roomId: _stringValue(json['roomId']),
      title: _stringValue(json['title']),
      createdAt: _dateValue(json['createdAt']),
      startedAt: _optionalDate(json['startedAt']),
      endedAt: _optionalDate(json['endedAt']),
      stopAt: _optionalDate(json['stopAt']),
      state: state ?? LiveRecordingState.failed,
      origin: origin ?? LiveRecordingOrigin.manual,
      segments: [
        for (final item in (json['segments'] as List? ?? const []))
          if (item is Map)
            LiveRecordingSegment.fromJson(Map<String, dynamic>.from(item)),
      ],
      failure: _stringValue(json['failure']),
      retryAttempt: _intValue(json['retryAttempt']),
    );
  }
}

class LiveRecordingResult {
  const LiveRecordingResult({required this.entry, this.failure = ''});

  final LiveRecordingEntry entry;
  final String failure;

  bool get hasPlayableSegment => entry.hasPlayableSegment;
  String? get primaryPath => entry.primaryPath;
}

class LiveRecordingProgress {
  const LiveRecordingProgress({
    required this.entry,
    required this.recorded,
    required this.currentSegment,
    required this.bytes,
    required this.currentSegmentBytes,
    required this.retryAttempt,
    required this.currentPath,
    required this.storage,
    required this.limit,
  });

  final LiveRecordingEntry entry;
  final Duration recorded;
  final Duration currentSegment;
  final int bytes;
  final int currentSegmentBytes;
  final int retryAttempt;
  final String currentPath;
  final LiveRecordingStorageAvailability storage;
  final Duration limit;

  double get fraction {
    if (limit <= Duration.zero) return 0;
    return (recorded.inMilliseconds / limit.inMilliseconds).clamp(0, 1);
  }
}

class LiveRecordingStorageAvailability {
  const LiveRecordingStorageAvailability({
    required this.supported,
    this.availableBytes,
    this.reason = '',
  });

  final bool supported;
  final int? availableBytes;
  final String reason;

  bool allows(int minimumBytes) =>
      supported && (availableBytes == null || availableBytes! >= minimumBytes);
}

class LiveRecordingConflict implements Exception {
  const LiveRecordingConflict(this.message);

  final String message;

  @override
  String toString() => message;
}

class LiveRecordingAccessLost implements Exception {
  const LiveRecordingAccessLost(this.message);

  final String message;

  @override
  String toString() => message;
}

class LiveRecordingStorageError implements Exception {
  const LiveRecordingStorageError(this.message);

  final String message;

  @override
  String toString() => message;
}

String _stringValue(Object? value) => value is String ? value : '';

int _intValue(Object? value) => value is int ? value : 0;

int _positiveInt(Object? value, int fallback) {
  final number = _intValue(value);
  return number > 0 ? number : fallback;
}

int _nonNegativeInt(Object? value, [int fallback = 0]) {
  if (value is! int || value < 0) return fallback;
  return value;
}

DateTime _dateValue(Object? value) =>
    DateTime.fromMillisecondsSinceEpoch(_intValue(value), isUtc: true);

DateTime? _optionalDate(Object? value) => value is int
    ? DateTime.fromMillisecondsSinceEpoch(value, isUtc: true)
    : null;
