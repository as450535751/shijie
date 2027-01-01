import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../../models.dart';
import '../adaptive/live_adaptive.dart';
import '../insights/live_insights.dart';
import '../live_playback_watchdog.dart';

bool playableLiveMedia(LiveMedia media) {
  final uri = Uri.tryParse(media.url);
  return uri != null &&
      const {'http', 'https', 'rtmp', 'rtmps'}.contains(uri.scheme) &&
      uri.host.isNotEmpty;
}

bool safeQualityId(String id) =>
    id.length <= 128 &&
    !id.contains(RegExp(r'[:/?&=#\s]')) &&
    sanitizeLiveLabel(id).isNotEmpty;

class LiveStreamPolicy {
  LiveStreamPolicy({
    required this.channelKey,
    required this.settings,
    required this.saver,
    required this.preference,
    required String savedQuality,
    required String savedLine,
  }) : manual = safeQualityId(savedQuality) ? savedQuality : '',
       _legacyLine = savedLine.contains('|') ? savedLine : '' {
    if (RegExp(r'^line-[0-9a-f]{24}$').hasMatch(savedLine)) {
      selector.pinLine(savedLine);
    }
  }

  final String channelKey;
  final Object? preference;
  final selector = LiveAdaptiveSelector<LiveMedia>();
  LiveAdaptiveSettings settings;
  LiveDataSaverSettings saver;
  LiveNetworkStatus network = const LiveNetworkStatus.unknown();
  List<LiveQuality> qualities = const [];
  List<LiveAdaptiveCandidate<LiveMedia>> candidates = const [];
  String manual;
  String _legacyLine;
  bool _adjusted = false;
  LiveQuality? _ceiling;
  LiveAdaptiveQualityController? _adaptive;
  String quality = '';

  LiveAdaptivePolicy get policy => LiveAdaptivePolicy(
    settings.copyWith(
      pinnedLineKey: selector.pinnedLineKey,
      qualityCapId: _ceiling?.id,
    ),
  );

  List<LiveQuality> get limits => {
    for (final level in qualities)
      if (level.rank >= 0) level.rank: level,
  }.values.toList();

  LiveQuality? _find(String id) =>
      qualities.where((q) => q.id == id).firstOrNull;

  void configure({String? selected}) {
    _adjusted = false;
    if (selected != null) manual = selected;
    if (qualities.isNotEmpty && _find(manual) == null) manual = '';
    final requested =
        _find(manual) ??
        switch (preference) {
          'highest' => qualities.firstOrNull,
          'lowest' => qualities.lastOrNull,
          _ => null,
        };
    final decision = chooseLiveQuality(
      qualities: qualities,
      network: network,
      settings: saver,
      requested: requested,
      manuallySelected: manual.isNotEmpty,
    );
    _ceiling = decision.limited || manual.isNotEmpty || preference == 'lowest'
        ? decision.quality
        : null;
    quality = decision.limited ? decision.quality!.id : requested?.id ?? manual;
    _adaptive = LiveAdaptiveQualityController(
      levels: [
        for (final q in qualities)
          LiveAdaptiveQualityLevel(id: q.id, label: q.label, rank: q.rank),
      ],
      qualityCapId: _ceiling?.id,
      autoQuality: settings.autoQuality,
    )..setCurrent(quality);
  }

  void pin(LiveMedia? media) {
    _legacyLine = '';
    final key = keyOf(media);
    if (key == null) {
      selector.restoreAutomatic();
    } else {
      selector.pinLine(key);
    }
  }

  LiveQuality? _identify(LiveMedia media) {
    for (final level in qualities) {
      if (media.qualityLabel.isNotEmpty &&
          (level.label == media.qualityLabel ||
              level.id == media.qualityLabel)) {
        return level;
      }
    }
    if (media.quality <= 0) return null;
    return qualities.where((level) => level.rank == media.quality).firstOrNull;
  }

  String? keyOf(LiveMedia? media) => candidates
      .where((candidate) => identical(candidate.value, media))
      .firstOrNull
      ?.key;

  List<LiveMedia> resolve(LiveMedia root) {
    final seen = <String>{};
    final occurrences = <String, int>{};
    final next = <LiveAdaptiveCandidate<LiveMedia>>[];
    for (final stream in [root, ...root.variants]) {
      if (!playableLiveMedia(stream) || !seen.add(stream.url)) continue;
      final level = _identify(stream);
      final video = !stream.likelyAudioOnly;
      final host = Uri.parse(stream.url).host;
      final family = '$channelKey|$host|${stream.quality}|$video';
      final ordinal = occurrences.update(
        family,
        (n) => n + 1,
        ifAbsent: () => 0,
      );
      final digest = sha256.convert(utf8.encode('$family|$ordinal')).toString();
      next.add(
        LiveAdaptiveCandidate(
          key: 'line-${digest.substring(0, 24)}',
          value: stream,
          qualityId: level?.id ?? '',
          qualityRank: level?.rank,
          hasVideo: video,
        ),
      );
    }
    candidates = next;
    return [for (final candidate in next) candidate.value];
  }

  List<LiveMedia> order({LiveMedia? previous, bool audio = false}) {
    final preferred = _find(quality);
    final fallbackLevel = previous == null ? null : _identify(previous);
    final cap = _adjusted ? preferred?.rank ?? _ceiling?.rank : _ceiling?.rank;
    final video = candidates.where((c) => c.hasVideo).toList();
    final audioOnly = candidates.where((c) => !c.hasVideo).toList();
    final legacy = _legacyLine;
    if (legacy.isNotEmpty) {
      video.sort((a, b) {
        int priority(LiveMedia m) =>
            '${m.quality}|${m.qualityLabel}' == legacy ? 0 : 1;
        return priority(a.value).compareTo(priority(b.value));
      });
    }
    final ordered = selector.rank(
      video,
      preferredQualityId: preferred?.id ?? fallbackLevel?.id,
      maxQualityRank: cap,
    );
    final sounds = selector.rank(audioOnly, preferVideo: false);
    final preferAudio =
        audio ||
        sounds.any((entry) => entry.candidate.key == selector.pinnedLineKey);
    return [
      if (preferAudio)
        for (final item in sounds) item.candidate.value,
      for (final item in ordered) item.candidate.value,
      if (!preferAudio && (ordered.isNotEmpty || video.isEmpty))
        for (final item in sounds) item.candidate.value,
    ];
  }

  void playing(LiveMedia media) {
    final id = _identify(media)?.id ?? quality;
    _adaptive?.setCurrent(id);
  }

  LiveAdaptiveQualityAction observe(
    LivePlaybackHealth health,
    LivePlaybackStallReason reason, {
    required bool allowChange,
    DateTime? now,
  }) {
    final decision = _adaptive?.observe(
      allowChange && selector.pinnedLineKey == null
          ? health
          : LivePlaybackHealth.monitoring,
      reason: reason,
      at: now,
    );
    if (decision?.target case final target?) {
      quality = target.id;
      _adjusted = true;
      return decision!.action;
    }
    return LiveAdaptiveQualityAction.none;
  }
}

class LiveLineObservation {
  LiveLineObservation(this.key);

  final String key;
  final _elapsed = Stopwatch()..start();
  Duration? openedAt;
  Duration? firstFrame;
  Duration _observed = Duration.zero;
  Duration _buffered = Duration.zero;
  Duration? _last;

  void opened() => openedAt = _elapsed.elapsed;
  void ready() => firstFrame = _elapsed.elapsed;

  void sample({required bool active, required bool buffering}) {
    final current = _elapsed.elapsed;
    final last = _last;
    _last = active ? current : null;
    if (!active ||
        last == null ||
        current - last > const Duration(seconds: 5)) {
      return;
    }
    _observed += current - last;
    if (buffering) _buffered += current - last;
  }

  LiveAdaptiveAttempt finish({required bool failure}) => LiveAdaptiveAttempt(
    candidateKey: key,
    opened: firstFrame != null,
    openDuration: openedAt,
    firstFrameDuration: firstFrame,
    observedDuration: _observed,
    bufferingDuration: _buffered,
    failedAfterOpen: failure && firstFrame != null,
  );
}
