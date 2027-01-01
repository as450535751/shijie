import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../local_store.dart';
import '../../../models.dart';
import 'live_insights_models.dart';

class LiveDataSaverSettings {
  const LiveDataSaverSettings({
    this.mobileQualityLimitEnabled = false,
    this.mobileQualityRank,
    this.audioOnlyOnScreenOff = false,
  });

  final bool mobileQualityLimitEnabled;
  final int? mobileQualityRank;
  final bool audioOnlyOnScreenOff;

  factory LiveDataSaverSettings.fromJson(Object? value) {
    if (value is! Map) return const LiveDataSaverSettings();
    final rank = value['mobileQualityRank'];
    return LiveDataSaverSettings(
      mobileQualityLimitEnabled: value['mobileQualityLimitEnabled'] == true,
      mobileQualityRank: rank is int && rank >= 0 ? rank : null,
      audioOnlyOnScreenOff: value['audioOnlyOnScreenOff'] == true,
    );
  }

  Map<String, Object?> toJson() => {
    'mobileQualityLimitEnabled': mobileQualityLimitEnabled,
    if (mobileQualityRank != null) 'mobileQualityRank': mobileQualityRank,
    'audioOnlyOnScreenOff': audioOnlyOnScreenOff,
  };

  LiveDataSaverSettings copyWith({
    bool? mobileQualityLimitEnabled,
    int? mobileQualityRank,
    bool clearMobileQualityRank = false,
    bool? audioOnlyOnScreenOff,
  }) => LiveDataSaverSettings(
    mobileQualityLimitEnabled:
        mobileQualityLimitEnabled ?? this.mobileQualityLimitEnabled,
    mobileQualityRank: clearMobileQualityRank
        ? null
        : mobileQualityRank ?? this.mobileQualityRank,
    audioOnlyOnScreenOff: audioOnlyOnScreenOff ?? this.audioOnlyOnScreenOff,
  );
}

LiveDataSaverSettings readLiveDataSaver(Map<String, Object?> library) =>
    LiveDataSaverSettings.fromJson(library['liveDataSaver']);

Future<void> saveLiveDataSaver(
  LocalStore store,
  LiveDataSaverSettings settings,
) async {
  final epoch = store.profileEpoch;
  if (store.locked) throw StateError('当前用户已锁定，请解锁后重试');
  await store.updateLiveLibrary((data) {
    if (store.profileEpoch != epoch || store.locked) {
      throw StateError('当前用户已变更，请重试');
    }
    return {...data, 'liveDataSaver': settings.toJson()};
  });
}

class LiveQualityDecision {
  const LiveQualityDecision({
    this.quality,
    required this.manual,
    required this.limited,
    required this.networkKnown,
  });

  final LiveQuality? quality;
  final bool manual;
  final bool limited;
  final bool networkKnown;
}

LiveQualityDecision chooseLiveQuality({
  required Iterable<LiveQuality> qualities,
  required LiveNetworkStatus network,
  required LiveDataSaverSettings settings,
  LiveQuality? requested,
  bool manuallySelected = false,
}) {
  final available = qualities.toList();
  if (available.isEmpty) {
    return LiveQualityDecision(
      manual: manuallySelected,
      limited: false,
      networkKnown: network.type != LiveNetworkType.unknown,
    );
  }
  if (manuallySelected) {
    return LiveQualityDecision(
      quality: requested ?? _highestQuality(available),
      manual: true,
      limited: false,
      networkKnown: network.type != LiveNetworkType.unknown,
    );
  }
  if (!network.isCellular ||
      !settings.mobileQualityLimitEnabled ||
      settings.mobileQualityRank == null) {
    return LiveQualityDecision(
      quality: requested ?? _highestQuality(available),
      manual: false,
      limited: false,
      networkKnown: network.type != LiveNetworkType.unknown,
    );
  }
  final rank = settings.mobileQualityRank!;
  final permitted = available.where((quality) => quality.rank <= rank).toList();
  final selected = permitted.isEmpty
      ? _lowestQuality(available)
      : requested != null && requested.rank <= rank
      ? requested
      : _highestQuality(permitted);
  return LiveQualityDecision(
    quality: selected,
    manual: false,
    limited: true,
    networkKnown: true,
  );
}

LiveQuality _highestQuality(List<LiveQuality> qualities) =>
    qualities.reduce((a, b) => a.rank >= b.rank ? a : b);

LiveQuality _lowestQuality(List<LiveQuality> qualities) =>
    qualities.reduce((a, b) => a.rank <= b.rank ? a : b);

enum LiveAudioAction {
  dedicatedSource,
  audioTrack,
  restoredVideo,
  blocked,
  unavailable,
  unchanged,
}

class LiveAudioActionResult {
  const LiveAudioActionResult(this.action, {this.source, this.reason});

  final LiveAudioAction action;
  final LiveMedia? source;
  final String? reason;

  bool get savesNetwork => action == LiveAudioAction.dedicatedSource;
}

typedef LiveAudioSourceSelector = Future<bool> Function(LiveMedia source);
typedef LiveAudioTrackSelector = Future<bool> Function();
typedef LiveVideoRestorer = Future<bool> Function();

class LiveAudioController extends ChangeNotifier {
  LiveAudioController({
    required this.selectSource,
    required this.restoreVideoAction,
    this.selectAudioTrack,
    this.isUsable,
    this.allowsSource,
  });

  final LiveAudioSourceSelector selectSource;
  final LiveVideoRestorer restoreVideoAction;
  final LiveAudioTrackSelector? selectAudioTrack;
  final bool Function()? isUsable;
  final bool Function(LiveMedia source)? allowsSource;
  bool _manualAudio = false;
  bool _automaticAudio = false;
  bool _disposed = false;

  bool get manualAudio => _manualAudio;
  bool get automaticAudio => _automaticAudio;

  bool get _active => !_disposed && (isUsable?.call() ?? true);

  Future<LiveAudioActionResult> selectAudio(Iterable<LiveMedia> streams) async {
    if (!_active) {
      return const LiveAudioActionResult(LiveAudioAction.unavailable);
    }
    final source = chooseDedicatedAudioSource(streams);
    if (source == null || !(allowsSource?.call(source) ?? true)) {
      return const LiveAudioActionResult(LiveAudioAction.unavailable);
    }
    if (!await selectSource(source) || !_active) {
      return const LiveAudioActionResult(LiveAudioAction.unavailable);
    }
    _manualAudio = true;
    _automaticAudio = false;
    notifyListeners();
    return LiveAudioActionResult(
      LiveAudioAction.dedicatedSource,
      source: source,
    );
  }

  Future<LiveAudioActionResult> restoreVideo() async {
    if (!_active) {
      return const LiveAudioActionResult(LiveAudioAction.unavailable);
    }
    if (!await restoreVideoAction() || !_active) {
      return const LiveAudioActionResult(LiveAudioAction.unavailable);
    }
    _manualAudio = false;
    _automaticAudio = false;
    notifyListeners();
    return const LiveAudioActionResult(LiveAudioAction.restoredVideo);
  }

  Future<LiveAudioActionResult> syncScreenState({
    required bool screenOff,
    required bool userPaused,
    required bool backgroundPlaybackAllowed,
    required LiveDataSaverSettings settings,
    required Iterable<LiveMedia> streams,
  }) async {
    if (!_active) {
      return const LiveAudioActionResult(LiveAudioAction.unavailable);
    }
    if (!screenOff) {
      if (!_automaticAudio) {
        return const LiveAudioActionResult(LiveAudioAction.unchanged);
      }
      final result = await restoreVideo();
      if (result.action == LiveAudioAction.restoredVideo) {
        _manualAudio = false;
      }
      return result;
    }
    if (!settings.audioOnlyOnScreenOff ||
        userPaused ||
        !backgroundPlaybackAllowed ||
        _manualAudio) {
      return LiveAudioActionResult(
        !backgroundPlaybackAllowed && settings.audioOnlyOnScreenOff
            ? LiveAudioAction.blocked
            : LiveAudioAction.unchanged,
        reason: !backgroundPlaybackAllowed && settings.audioOnlyOnScreenOff
            ? 'background-playback-disabled'
            : null,
      );
    }
    final source = chooseDedicatedAudioSource(streams);
    if (source != null &&
        (allowsSource?.call(source) ?? true) &&
        await selectSource(source) &&
        _active) {
      _automaticAudio = true;
      notifyListeners();
      return LiveAudioActionResult(
        LiveAudioAction.dedicatedSource,
        source: source,
      );
    }
    if (selectAudioTrack case final select?) {
      if (await select() && _active) {
        _automaticAudio = true;
        notifyListeners();
        return const LiveAudioActionResult(LiveAudioAction.audioTrack);
      }
    }
    return const LiveAudioActionResult(LiveAudioAction.unavailable);
  }

  void reset() {
    if (_disposed) return;
    _manualAudio = false;
    _automaticAudio = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
