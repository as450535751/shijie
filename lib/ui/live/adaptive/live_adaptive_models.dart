enum LiveAdaptiveMode { fastest, balanced, stable }

enum LiveAdaptiveMenuAction {
  fastest,
  balanced,
  stable,
  pinCurrentLine,
  restoreAutomaticLine,
  probeLines,
}

class LiveAdaptiveMenuOption {
  const LiveAdaptiveMenuOption({
    required this.action,
    required this.labelKey,
    required this.selected,
    required this.enabled,
  });

  final LiveAdaptiveMenuAction action;
  final String labelKey;
  final bool selected;
  final bool enabled;
}

class LiveAdaptiveSettings {
  const LiveAdaptiveSettings({
    this.mode = LiveAdaptiveMode.balanced,
    this.pinnedLineKey,
    this.qualityCapId,
    this.autoQuality = true,
  });

  static const storageKey = 'adaptivePlayback';

  final LiveAdaptiveMode mode;
  final String? pinnedLineKey;
  final String? qualityCapId;
  final bool autoQuality;

  factory LiveAdaptiveSettings.fromJson(Object? value) {
    if (value is! Map) return const LiveAdaptiveSettings();
    final mode = switch (value['mode']) {
      'fastest' => LiveAdaptiveMode.fastest,
      'stable' => LiveAdaptiveMode.stable,
      _ => LiveAdaptiveMode.balanced,
    };
    final pinned = _readOpaqueKey(value['pinnedLineKey']);
    final qualityCap = _readText(value['qualityCapId']);
    return LiveAdaptiveSettings(
      mode: mode,
      pinnedLineKey: pinned,
      qualityCapId: qualityCap,
      autoQuality: value['autoQuality'] != false,
    );
  }

  Map<String, Object?> toJson() {
    final data = <String, Object?>{
      'mode': mode.name,
      'autoQuality': autoQuality,
    };
    if (pinnedLineKey case final key?) data['pinnedLineKey'] = key;
    if (qualityCapId case final id?) data['qualityCapId'] = id;
    return data;
  }

  LiveAdaptiveSettings copyWith({
    LiveAdaptiveMode? mode,
    Object? pinnedLineKey = _unset,
    Object? qualityCapId = _unset,
    bool? autoQuality,
  }) => LiveAdaptiveSettings(
    mode: mode ?? this.mode,
    pinnedLineKey: identical(pinnedLineKey, _unset)
        ? this.pinnedLineKey
        : _readOpaqueKey(pinnedLineKey),
    qualityCapId: identical(qualityCapId, _unset)
        ? this.qualityCapId
        : _readText(qualityCapId),
    autoQuality: autoQuality ?? this.autoQuality,
  );

  LiveAdaptiveSettings restoreAutomaticLine() => copyWith(pinnedLineKey: null);
}

class LiveAdaptiveCandidate<T> {
  LiveAdaptiveCandidate({
    required String key,
    required this.value,
    this.qualityId = '',
    this.qualityRank,
    required this.hasVideo,
  }) : key = _opaqueKey(key);

  final String key;
  final T value;
  final String qualityId;
  final int? qualityRank;
  final bool hasVideo;
}

String? _readOpaqueKey(Object? value) {
  if (value is! String || value.trim().isEmpty) return null;
  try {
    return _opaqueKey(value);
  } on ArgumentError {
    return null;
  }
}

String? _readText(Object? value) {
  if (value is! String) return null;
  final text = value.trim();
  return text.isEmpty || text.length > 128 ? null : text;
}

String _opaqueKey(String value) {
  final key = value.trim();
  if (key.isEmpty ||
      key.length > 128 ||
      key.contains('://') ||
      key.runes.any((rune) => rune < 0x20 || rune == 0x7f)) {
    throw ArgumentError.value(value, 'key');
  }
  return key;
}

const _unset = Object();
