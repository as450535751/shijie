import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show Size;

import 'app_language.dart';
import 'catalog_sort.dart';
import 'desktop_player_bindings.dart';

const playbackSpeeds = [.5, .75, 1.0, 1.1, 1.25, 1.5, 2.0, 3.0];
const minPlaybackSpeed = 0.5;
const maxPlaybackSpeed = 3.0;
const playbackStepsPerUnit = 20;

double snapPlaybackSpeed(double speed) =>
    (speed * playbackStepsPerUnit).round() / playbackStepsPerUnit;

List<double> playbackSpeedOptions(double current) =>
    playbackSpeeds.contains(current)
    ? playbackSpeeds
    : ([...playbackSpeeds, current]..sort());
const boostSpeeds = [1.5, 2.0, 2.5, 3.0, 3.5, 4.0, 5.0, 6.0];
const defaultAutoFollowEpisodes = 3;
const defaultAutoFollowSeconds = 60;
const defaultMinimumWatchHistorySeconds = 10;
const maxAutoFollowEpisodes = 1000;
const maxWatchThresholdSeconds = 86400;

int _watchThreshold(
  Object? value, {
  required int fallback,
  required int minimum,
  required int maximum,
}) => value is int ? value.clamp(minimum, maximum) : fallback;

/// 双击快进/快退的可选秒数。
const seekStepOptions = [3, 5, 10, 15, 20, 30, 60, 120];

/// 横向滑动一整屏快进/快退的跨度（毫秒），档位从慢到快。
const swipeSeekSpans = [
  120000,
  180000,
  240000,
  360000,
  480000,
  600000,
  720000,
  900000,
  1200000,
  1800000,
  2700000,
  3600000,
];
const defaultSwipeSeekSpan = 600000;

String swipeSeekSpanLabel(int ms) => ms % 60000 == 0
    ? tr('{0} 分钟/屏', [ms ~/ 60000])
    : tr('{0} 秒/屏', [ms ~/ 1000]);
const defaultDanmakuColor = 0;
const danmakuColors = [
  defaultDanmakuColor,
  0xFFFFFFFF,
  0xFFFFE066,
  0xFF66E0FF,
  0xFFFF8FB8,
  0xFF8CF08C,
];

enum AndroidPlayerEngine { exoplayer, mpv }

enum TelevisionDecoder { optimized, hardware, software, hardwareDirect }

enum VideoEnhancement {
  off('关闭'),
  auto('智能增强'),
  light('轻量增强'),
  film('AI 超分 · 影视'),
  anime('AI 超分 · 动漫'),
  restore('AI 超分 · 低画质修复'),
  rtx('RTX 视频超分');

  const VideoEnhancement(this._label);

  final String _label;
  String get label => tr(_label);

  static bool get supported =>
      Platform.isWindows ||
      Platform.isAndroid ||
      Platform.isIOS ||
      Platform.isMacOS ||
      Platform.isLinux;

  static List<VideoEnhancement> options({required bool exo, bool? windows}) => [
    off,
    auto,
    light,
    if (!exo) film,
    anime,
    if (!exo) restore,
    if (!exo && (windows ?? Platform.isWindows)) rtx,
  ];

  VideoEnhancement forOptions(List<VideoEnhancement> modes) =>
      modes.contains(this) ? this : off;
}

enum DanmakuCoverage {
  quarter(.25, '顶部四分之一'),
  half(.5, '顶部一半'),
  full(1, '全部');

  const DanmakuCoverage(this.fraction, this._label);

  final double fraction;
  final String _label;
  String get label => tr(_label);
}

enum DanmakuMerge {
  off(0, '关闭'),
  ten(10, '10 秒'),
  twenty(20, '20 秒'),
  thirty(30, '30 秒');

  const DanmakuMerge(this.seconds, this._label);

  final int seconds;
  final String _label;
  String get label => tr(_label);
}

enum VideoFit {
  auto('自动'),
  stretch('拉伸'),
  crop('裁切'),
  fitWidth('等宽'),
  fitHeight('等高'),
  original('原始'),
  ratio4x3('4:3'),
  ratio16x9('16:9'),
  ratio9x16('9:16');

  const VideoFit(this._label);

  final String _label;
  String get label => tr(_label);

  Size size(Size box, Size video, double pixelRatio) {
    final aspect = video.width / video.height;
    double long(double ratio) => aspect < 1 ? 1 / ratio : ratio;
    Size fit(double aspect, double Function(double, double) pick) {
      final height = pick(box.height, box.width / aspect);
      return Size(height * aspect, height);
    }

    return switch (this) {
      auto => fit(aspect, math.min),
      stretch => box,
      crop => fit(aspect, math.max),
      fitWidth => Size(box.width, box.width / aspect),
      fitHeight => Size(box.height * aspect, box.height),
      original => video / pixelRatio,
      ratio4x3 => fit(long(4 / 3), math.min),
      ratio16x9 => fit(long(16 / 9), math.min),
      ratio9x16 => fit(9 / 16, math.min),
    };
  }
}

const danmakuScaleMin = .6;
const danmakuScaleMax = 2.0;

const danmakuStrokeMin = 0.0;
const danmakuStrokeMax = 6.0;

const danmakuShadowMin = 0.0;
const danmakuShadowMax = 12.0;

const danmakuSpeedMin = .5;
const danmakuSpeedMax = 2.0;

const danmakuWordLength = 40;

const equalizerBands = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000];

String equalizerBandLabel(int index) => switch (equalizerBands[index]) {
  1000 => '1K',
  2000 => '2K',
  4000 => '4K',
  8000 => '8K',
  16000 => '16K',
  final hz => '$hz',
};

const equalizerGainMin = -12.0;
const equalizerGainMax = 12.0;

enum EqualizerPreset {
  flat('平直', [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
  rock('摇滚', [5, 3, -1, -2, 1, 3, 4, 5, 5, 5]),
  pop('流行', [-1, 2, 4, 5, 3, 0, -1, -1, 1, 2]),
  vocal('人声', [-2, -3, -1, 3, 5, 5, 3, 0, -1, -2]),
  jazz('爵士', [3, 2, 1, 2, -1, -1, 0, 1, 2, 3]),
  classical('古典', [4, 3, 2, 1, -1, -1, 0, 2, 3, 4]),
  bass('低音', [6, 5, 4, 2, 0, -1, -2, -2, -1, 0]),
  treble('高音', [-3, -2, -1, 0, 1, 2, 4, 6, 7, 8]),
  custom('自定义', [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]);

  const EqualizerPreset(this.label, this.gains);

  final String label;
  final List<double> gains;
}

class PlaybackPreferences {
  const PlaybackPreferences({
    this.speed = 1,
    this.boostSpeed = 2,
    this.quality = 0,
    this.autoAdvance = true,
    this.recommendOnDiscoveryCompletion = false,
    this.returnToDiscoveryOnCompletion = true,
    this.autoFollow = false,
    this.autoFollowEpisodes = defaultAutoFollowEpisodes,
    this.autoFollowSeconds = defaultAutoFollowSeconds,
    this.incognito = false,
    this.limitWatchHistory = true,
    this.minimumWatchHistorySeconds = defaultMinimumWatchHistorySeconds,
    this.clearHistoryOnFinished = false,
    this.autoSwitchRoute = true,
    this.danmaku = true,
    this.danmakuScale = 1,
    this.danmakuColor = defaultDanmakuColor,
    this.danmakuOpacity = 1,
    this.danmakuBold = true,
    this.danmakuStroke = 0,
    this.danmakuShadow = 3,
    this.danmakuCoverage = DanmakuCoverage.half,
    this.danmakuSpeed = 1,
    this.danmakuMerge = DanmakuMerge.ten,
    this.danmakuWords = const [],
    this.danmakuBlockEnabled = true,
    this.preload = true,
    this.androidEngine = AndroidPlayerEngine.exoplayer,
    this.televisionDecoder = TelevisionDecoder.optimized,
    this.preopen,
    this.preloadNextEpisode = false,
    this.doubleTapSeek = true,
    this.seekStep = 10,
    this.swipeSeekSpan = defaultSwipeSeekSpan,
    this.swipeSeekHaptic = true,
    this.seekDragHaptic = true,
    this.autoLandscapeForWide = false,
    this.swipeLevels = true,
    this.swipeEpisodes = false,
    this.progressLine = true,
    this.showClock = true,
    this.showNetworkSpeed = true,
    this.autoHideControls = true,
    this.hideSystemBars = true,
    this.portraitStyleForWide = false,
    this.directPlay = false,
    this.autoPictureInPicture = false,
    this.backgroundPlayback = false,
    this.cacheSeconds = 300,
    this.keepPlayingOnExit = false,
    this.videoFit = VideoFit.auto,
    this.videoEnhancement = VideoEnhancement.off,
    this.liveVideoEnhancement = VideoEnhancement.off,
    this.desktopBindings = const DesktopPlayerBindings(),
    this.abLoop = false,
    this.thumbnailPreview = true,
    this.downloadWhilePlaying = false,
    this.equalizerPreset = EqualizerPreset.flat,
    this.equalizerGains = const [0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    this.screenshotDirectory,
  });

  final double speed;
  final int quality;
  final bool autoAdvance;
  final bool recommendOnDiscoveryCompletion;
  final bool returnToDiscoveryOnCompletion;
  final bool autoFollow;
  final int autoFollowEpisodes;
  final int autoFollowSeconds;
  final bool incognito;
  final bool limitWatchHistory;
  final int minimumWatchHistorySeconds;
  final bool clearHistoryOnFinished;

  /// 播放失败时自动换到下一路线重试。
  /// 与「自动换清晰度」互补：那是同一线路内换源，这是换线路。
  final bool autoSwitchRoute;
  final bool danmaku;
  final double danmakuScale;
  final int danmakuColor;
  final double danmakuOpacity;
  final bool danmakuBold;
  final double danmakuStroke;
  final double danmakuShadow;
  final DanmakuCoverage danmakuCoverage;
  final double danmakuSpeed;
  final DanmakuMerge danmakuMerge;
  final double boostSpeed;

  String get boostLabel =>
      tr('{0} 倍速', [boostSpeed % 1 == 0 ? boostSpeed.toInt() : boostSpeed]);
  final List<String> danmakuWords;
  final bool danmakuBlockEnabled;
  final bool preload;
  final AndroidPlayerEngine androidEngine;
  final TelevisionDecoder televisionDecoder;
  final bool? preopen;
  final bool preloadNextEpisode;
  final bool doubleTapSeek;

  /// 双击左右两侧快进/快退的秒数。
  final int seekStep;

  /// 横向滑动快进时一整屏对应的时间跨度（毫秒）。
  final int swipeSeekSpan;

  /// 滑动快进时是否按刻度轻震。
  final bool swipeSeekHaptic;

  /// 拖动进度条调节进度时是否按刻度轻震。
  final bool seekDragHaptic;

  /// 横屏视频一进入播放就自动切到锁定横屏。与 portraitStyleForWide 互斥。
  final bool autoLandscapeForWide;
  final bool swipeLevels;
  final bool swipeEpisodes;
  final bool progressLine;
  final bool showClock;
  final bool showNetworkSpeed;
  final bool autoHideControls;
  final bool hideSystemBars;
  final bool portraitStyleForWide;
  final bool directPlay;
  final bool autoPictureInPicture;
  final bool backgroundPlayback;
  final int cacheSeconds;
  final bool keepPlayingOnExit;
  final VideoFit videoFit;
  final VideoEnhancement videoEnhancement;
  final VideoEnhancement liveVideoEnhancement;
  final DesktopPlayerBindings desktopBindings;
  final bool abLoop;
  final bool thumbnailPreview;
  final bool downloadWhilePlaying;
  final EqualizerPreset equalizerPreset;
  final List<double> equalizerGains;
  final String? screenshotDirectory;

  bool preopens({required bool television}) => preopen ?? !television;

  PlaybackPreferences copyWith({
    double? speed,
    int? quality,
    bool? autoAdvance,
    bool? recommendOnDiscoveryCompletion,
    bool? returnToDiscoveryOnCompletion,
    bool? autoFollow,
    int? autoFollowEpisodes,
    int? autoFollowSeconds,
    bool? incognito,
    bool? limitWatchHistory,
    int? minimumWatchHistorySeconds,
    bool? clearHistoryOnFinished,
    bool? autoSwitchRoute,
    bool? danmaku,
    double? danmakuScale,
    int? danmakuColor,
    double? danmakuOpacity,
    bool? danmakuBold,
    double? danmakuStroke,
    double? danmakuShadow,
    DanmakuCoverage? danmakuCoverage,
    double? danmakuSpeed,
    DanmakuMerge? danmakuMerge,
    double? boostSpeed,
    List<String>? danmakuWords,
    bool? danmakuBlockEnabled,
    bool? preload,
    AndroidPlayerEngine? androidEngine,
    TelevisionDecoder? televisionDecoder,
    bool? preopen,
    bool? preloadNextEpisode,
    bool? doubleTapSeek,
    int? seekStep,
    int? swipeSeekSpan,
    bool? swipeSeekHaptic,
    bool? seekDragHaptic,
    bool? autoLandscapeForWide,
    bool? swipeLevels,
    bool? swipeEpisodes,
    bool? progressLine,
    bool? showClock,
    bool? showNetworkSpeed,
    bool? autoHideControls,
    bool? hideSystemBars,
    bool? portraitStyleForWide,
    bool? directPlay,
    bool? autoPictureInPicture,
    bool? backgroundPlayback,
    int? cacheSeconds,
    bool? keepPlayingOnExit,
    VideoFit? videoFit,
    VideoEnhancement? videoEnhancement,
    VideoEnhancement? liveVideoEnhancement,
    DesktopPlayerBindings? desktopBindings,
    bool? abLoop,
    bool? thumbnailPreview,
    bool? downloadWhilePlaying,
    EqualizerPreset? equalizerPreset,
    List<double>? equalizerGains,
    String? screenshotDirectory,
  }) => PlaybackPreferences(
    speed: speed ?? this.speed,
    quality: quality ?? this.quality,
    autoAdvance: autoAdvance ?? this.autoAdvance,
    recommendOnDiscoveryCompletion:
        recommendOnDiscoveryCompletion ?? this.recommendOnDiscoveryCompletion,
    returnToDiscoveryOnCompletion:
        returnToDiscoveryOnCompletion ?? this.returnToDiscoveryOnCompletion,
    autoFollow: autoFollow ?? this.autoFollow,
    autoFollowEpisodes: autoFollowEpisodes ?? this.autoFollowEpisodes,
    autoFollowSeconds: autoFollowSeconds ?? this.autoFollowSeconds,
    incognito: incognito ?? this.incognito,
    limitWatchHistory: limitWatchHistory ?? this.limitWatchHistory,
    clearHistoryOnFinished:
        clearHistoryOnFinished ?? this.clearHistoryOnFinished,
    minimumWatchHistorySeconds:
        minimumWatchHistorySeconds ?? this.minimumWatchHistorySeconds,
    autoSwitchRoute: autoSwitchRoute ?? this.autoSwitchRoute,
    danmaku: danmaku ?? this.danmaku,
    danmakuScale: danmakuScale ?? this.danmakuScale,
    danmakuColor: danmakuColor ?? this.danmakuColor,
    danmakuOpacity: danmakuOpacity ?? this.danmakuOpacity,
    danmakuBold: danmakuBold ?? this.danmakuBold,
    danmakuStroke: danmakuStroke ?? this.danmakuStroke,
    danmakuShadow: danmakuShadow ?? this.danmakuShadow,
    danmakuCoverage: danmakuCoverage ?? this.danmakuCoverage,
    danmakuSpeed: danmakuSpeed ?? this.danmakuSpeed,
    danmakuMerge: danmakuMerge ?? this.danmakuMerge,
    boostSpeed: boostSpeed ?? this.boostSpeed,
    danmakuWords: danmakuWords ?? this.danmakuWords,
    danmakuBlockEnabled: danmakuBlockEnabled ?? this.danmakuBlockEnabled,
    preload: preload ?? this.preload,
    androidEngine: androidEngine ?? this.androidEngine,
    televisionDecoder: televisionDecoder ?? this.televisionDecoder,
    preopen: preopen ?? this.preopen,
    preloadNextEpisode:
        (preopen ?? this.preopen) != false &&
        (preloadNextEpisode ?? this.preloadNextEpisode),
    doubleTapSeek: doubleTapSeek ?? this.doubleTapSeek,
    seekStep: seekStep ?? this.seekStep,
    swipeSeekSpan: swipeSeekSpan ?? this.swipeSeekSpan,
    swipeSeekHaptic: swipeSeekHaptic ?? this.swipeSeekHaptic,
    seekDragHaptic: seekDragHaptic ?? this.seekDragHaptic,
    autoLandscapeForWide: autoLandscapeForWide ?? this.autoLandscapeForWide,
    swipeLevels: swipeLevels ?? this.swipeLevels,
    swipeEpisodes: swipeEpisodes ?? this.swipeEpisodes,
    progressLine: progressLine ?? this.progressLine,
    showClock: showClock ?? this.showClock,
    showNetworkSpeed: showNetworkSpeed ?? this.showNetworkSpeed,
    autoHideControls: autoHideControls ?? this.autoHideControls,
    hideSystemBars: hideSystemBars ?? this.hideSystemBars,
    portraitStyleForWide: portraitStyleForWide ?? this.portraitStyleForWide,
    directPlay: directPlay ?? this.directPlay,
    autoPictureInPicture: autoPictureInPicture ?? this.autoPictureInPicture,
    backgroundPlayback: backgroundPlayback ?? this.backgroundPlayback,
    cacheSeconds: cacheSeconds ?? this.cacheSeconds,
    keepPlayingOnExit: keepPlayingOnExit ?? this.keepPlayingOnExit,
    videoFit: videoFit ?? this.videoFit,
    videoEnhancement: videoEnhancement ?? this.videoEnhancement,
    liveVideoEnhancement: liveVideoEnhancement ?? this.liveVideoEnhancement,
    desktopBindings: desktopBindings ?? this.desktopBindings,
    abLoop: abLoop ?? this.abLoop,
    thumbnailPreview: thumbnailPreview ?? this.thumbnailPreview,
    downloadWhilePlaying: downloadWhilePlaying ?? this.downloadWhilePlaying,
    equalizerPreset: equalizerPreset ?? this.equalizerPreset,
    equalizerGains: equalizerGains ?? this.equalizerGains,
    screenshotDirectory: screenshotDirectory ?? this.screenshotDirectory,
  );

  Map<String, dynamic> toJson() => {
    'speed': speed,
    'quality': quality,
    'autoAdvance': autoAdvance,
    'recommendOnDiscoveryCompletion': recommendOnDiscoveryCompletion,
    'returnToDiscoveryOnCompletion': returnToDiscoveryOnCompletion,
    'autoFollow': autoFollow,
    'autoFollowEpisodes': autoFollowEpisodes,
    'autoFollowSeconds': autoFollowSeconds,
    'incognito': incognito,
    'limitWatchHistory': limitWatchHistory,
    'minimumWatchHistorySeconds': minimumWatchHistorySeconds,
    'clearHistoryOnFinished': clearHistoryOnFinished,
    'autoSwitchRoute': autoSwitchRoute,
    'danmaku': danmaku,
    'danmakuScale': danmakuScale,
    'danmakuColor': danmakuColor,
    'danmakuOpacity': danmakuOpacity,
    'danmakuBold': danmakuBold,
    'danmakuStroke': danmakuStroke,
    'danmakuShadow': danmakuShadow,
    'danmakuCoverage': danmakuCoverage.name,
    'danmakuSpeed': danmakuSpeed,
    'danmakuMerge': danmakuMerge.name,
    'boostSpeed': boostSpeed,
    'danmakuWords': danmakuWords,
    'danmakuBlockEnabled': danmakuBlockEnabled,
    'preload': preload,
    if (androidEngine != AndroidPlayerEngine.exoplayer)
      'androidEngine': androidEngine.name,
    'televisionDecoder': televisionDecoder.name,
    if (preopen != null) 'preopen': preopen,
    'preloadNextEpisode': preloadNextEpisode && preopen != false,
    'doubleTapSeek': doubleTapSeek,
    'seekStep': seekStep,
    'swipeSeekSpan': swipeSeekSpan,
    'swipeSeekHaptic': swipeSeekHaptic,
    'seekDragHaptic': seekDragHaptic,
    'autoLandscapeForWide': autoLandscapeForWide,
    'swipeLevels': swipeLevels,
    'swipeEpisodes': swipeEpisodes,
    'progressLine': progressLine,
    'showClock': showClock,
    'showNetworkSpeed': showNetworkSpeed,
    'autoHideControls': autoHideControls,
    'hideSystemBars': hideSystemBars,
    'portraitStyleForWide': portraitStyleForWide,
    'directPlay': directPlay,
    'autoPictureInPicture': autoPictureInPicture,
    'backgroundPlayback': backgroundPlayback,
    'cacheSeconds': cacheSeconds,
    if (keepPlayingOnExit) 'keepPlayingOnExit': keepPlayingOnExit,
    'videoFit': videoFit.name,
    if (videoEnhancement != VideoEnhancement.off)
      'videoEnhancement': videoEnhancement.name,
    if (liveVideoEnhancement != VideoEnhancement.off)
      'liveVideoEnhancement': liveVideoEnhancement.name,
    if (!desktopBindings.isDefault) 'desktopBindings': desktopBindings.toJson(),
    'abLoop': abLoop,
    'thumbnailPreview': thumbnailPreview,
    'downloadWhilePlaying': downloadWhilePlaying,
    'equalizerPreset': equalizerPreset.name,
    'equalizerGains': equalizerGains,
    if (screenshotDirectory != null) 'screenshotDirectory': screenshotDirectory,
  };

  factory PlaybackPreferences.fromJson(Map<String, dynamic> value) {
    final speed = (value['speed'] as num? ?? 1).toDouble();
    final quality = value['quality'] as int? ?? 0;
    final boostSpeed = (value['boostSpeed'] as num? ?? 2).toDouble();
    final autoAdvance = value['autoAdvance'] as bool? ?? true;
    final danmaku = value['danmaku'] as bool? ?? true;
    final preload = value['preload'] as bool? ?? true;
    final danmakuScale = (value['danmakuScale'] as num? ?? 1).toDouble();
    final danmakuColor = value['danmakuColor'] as int? ?? defaultDanmakuColor;
    if (!speed.isFinite ||
        speed < minPlaybackSpeed ||
        speed > maxPlaybackSpeed ||
        speed != snapPlaybackSpeed(speed) ||
        quality < 0 ||
        quality > 4320) {
      throw FormatException(tr('播放偏好无效'));
    }
    return PlaybackPreferences(
      speed: speed,
      boostSpeed: boostSpeeds.contains(boostSpeed) ? boostSpeed : 2,
      quality: quality,
      autoAdvance: autoAdvance,
      recommendOnDiscoveryCompletion:
          value['recommendOnDiscoveryCompletion'] as bool? ?? false,
      returnToDiscoveryOnCompletion:
          value['returnToDiscoveryOnCompletion'] as bool? ?? true,
      autoFollow: value['autoFollow'] == true,
      autoFollowEpisodes: _watchThreshold(
        value['autoFollowEpisodes'],
        fallback: defaultAutoFollowEpisodes,
        minimum: 0,
        maximum: maxAutoFollowEpisodes,
      ),
      autoFollowSeconds: _watchThreshold(
        value['autoFollowSeconds'],
        fallback: defaultAutoFollowSeconds,
        minimum: 0,
        maximum: maxWatchThresholdSeconds,
      ),
      incognito: value['incognito'] == true,
      limitWatchHistory: value['limitWatchHistory'] != false,
      clearHistoryOnFinished: value['clearHistoryOnFinished'] == true,
      minimumWatchHistorySeconds: _watchThreshold(
        value['minimumWatchHistorySeconds'],
        fallback: defaultMinimumWatchHistorySeconds,
        minimum: 1,
        maximum: maxWatchThresholdSeconds,
      ),
      danmaku: danmaku,
      danmakuScale: danmakuScale.clamp(danmakuScaleMin, danmakuScaleMax),
      danmakuColor: danmakuColors.contains(danmakuColor)
          ? danmakuColor
          : defaultDanmakuColor,
      danmakuOpacity: (value['danmakuOpacity'] as num? ?? 1).toDouble().clamp(
        0.1,
        1.0,
      ),
      danmakuBold: value['danmakuBold'] as bool? ?? true,
      danmakuStroke: (value['danmakuStroke'] as num? ?? 0).toDouble().clamp(
        danmakuStrokeMin,
        danmakuStrokeMax,
      ),
      danmakuShadow: (value['danmakuShadow'] as num? ?? 3).toDouble().clamp(
        danmakuShadowMin,
        danmakuShadowMax,
      ),
      danmakuCoverage:
          DanmakuCoverage.values.asNameMap()[value['danmakuCoverage']] ??
          DanmakuCoverage.half,
      danmakuSpeed: (value['danmakuSpeed'] as num? ?? 1).toDouble().clamp(
        danmakuSpeedMin,
        danmakuSpeedMax,
      ),
      danmakuMerge:
          DanmakuMerge.values.asNameMap()[value['danmakuMerge']] ??
          DanmakuMerge.ten,
      danmakuWords: normalizeDanmakuWords(value['danmakuWords']),
      danmakuBlockEnabled: value['danmakuBlockEnabled'] as bool? ?? true,
      preload: preload,
      androidEngine:
          AndroidPlayerEngine.values.asNameMap()[value['androidEngine']] ??
          AndroidPlayerEngine.exoplayer,
      televisionDecoder: value['televisionDecoder'] == 'hardwareSwapUv'
          ? TelevisionDecoder.hardware
          : TelevisionDecoder.values.asNameMap()[value['televisionDecoder']] ??
                TelevisionDecoder.optimized,
      preopen: value['preopen'] as bool?,
      preloadNextEpisode:
          value['preopen'] != false && value['preloadNextEpisode'] == true,
      doubleTapSeek: value['doubleTapSeek'] as bool? ?? true,
      seekStep: seekStepOptions.contains((value['seekStep'] as num?)?.toInt())
          ? (value['seekStep'] as num).toInt()
          : 10,
      swipeSeekSpan:
          swipeSeekSpans.contains((value['swipeSeekSpan'] as num?)?.toInt())
          ? (value['swipeSeekSpan'] as num).toInt()
          : defaultSwipeSeekSpan,
      swipeSeekHaptic: value['swipeSeekHaptic'] as bool? ?? true,
      seekDragHaptic: value['seekDragHaptic'] as bool? ?? true,
      autoLandscapeForWide: value['autoLandscapeForWide'] as bool? ?? false,
      swipeLevels: value['swipeLevels'] as bool? ?? true,
      swipeEpisodes: value['swipeEpisodes'] as bool? ?? false,
      progressLine: value['progressLine'] as bool? ?? true,
      showClock: value['showClock'] as bool? ?? true,
      showNetworkSpeed: value['showNetworkSpeed'] as bool? ?? true,
      autoHideControls: value['autoHideControls'] as bool? ?? true,
      hideSystemBars: value['hideSystemBars'] as bool? ?? true,
      portraitStyleForWide: value['portraitStyleForWide'] as bool? ?? false,
      directPlay: value['directPlay'] as bool? ?? false,
      autoPictureInPicture: value['autoPictureInPicture'] as bool? ?? false,
      backgroundPlayback: value['backgroundPlayback'] as bool? ?? false,
      cacheSeconds: ((value['cacheSeconds'] as num?)?.toInt() ?? 300).clamp(
        60,
        1800,
      ),
      keepPlayingOnExit: value['keepPlayingOnExit'] as bool? ?? false,
      videoFit: VideoFit.values.asNameMap()[value['videoFit']] ?? VideoFit.auto,
      videoEnhancement:
          VideoEnhancement.values.asNameMap()[value['videoEnhancement']] ??
          VideoEnhancement.off,
      liveVideoEnhancement:
          VideoEnhancement.values.asNameMap()[value['liveVideoEnhancement']] ??
          VideoEnhancement.off,
      desktopBindings: DesktopPlayerBindings.fromJson(value['desktopBindings']),
      abLoop: value['abLoop'] as bool? ?? false,
      thumbnailPreview: value['thumbnailPreview'] as bool? ?? true,
      downloadWhilePlaying: value['downloadWhilePlaying'] as bool? ?? false,
      equalizerPreset:
          EqualizerPreset.values.asNameMap()[value['equalizerPreset']] ??
          EqualizerPreset.flat,
      equalizerGains: normalizeEqualizerGains(value['equalizerGains']),
      screenshotDirectory: value['screenshotDirectory'] as String?,
    );
  }
}

List<String> normalizeDanmakuWords(Object? value) {
  if (value is! List) return const [];
  final words = <String>[];
  final keys = <String>{};
  for (final entry in value) {
    if (entry is! String) continue;
    final word = entry.trim();
    if (word.length > danmakuWordLength) continue;
    final key = normalizedSearchText(word);
    if (key.isEmpty || !keys.add(key)) continue;
    words.add(word);
  }
  return List.unmodifiable(words);
}

List<double> normalizeEqualizerGains(Object? value) {
  if (value is! List) return const [0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
  final gains = <double>[];
  for (final entry in value) {
    if (entry is! num) continue;
    gains.add(
      entry.toDouble().clamp(equalizerGainMin, equalizerGainMax).toDouble(),
    );
    if (gains.length == equalizerBands.length) break;
  }
  while (gains.length < equalizerBands.length) {
    gains.add(0);
  }
  return List.unmodifiable(gains);
}
