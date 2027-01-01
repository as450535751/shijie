import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../cover_loader.dart';
import 'cover_aspect_cache.dart';
import '../../models.dart';
import '../../video_cover.dart';
import '../app_scope.dart';
import '../cover_blur.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import 'motion/motion_widgets.dart';

const vipGold = Color(0xFFF6C86B);
const onVipGold = Color(0xFF40300D);

class VipBadge extends StatelessWidget {
  const VipBadge({super.key});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
    decoration: BoxDecoration(
      color: vipGold,
      borderRadius: BorderRadius.circular(6),
    ),
    child: const Text(
      'VIP',
      style: TextStyle(
        color: onVipGold,
        fontSize: 11,
        fontWeight: FontWeight.w800,
        height: 1.2,
      ),
    ),
  );
}

class FollowCoverScope extends InheritedWidget {
  const FollowCoverScope({
    super.key,
    required this.isFollowing,
    required super.child,
  });

  final bool Function(Drama) isFollowing;

  @override
  bool updateShouldNotify(FollowCoverScope oldWidget) =>
      isFollowing != oldWidget.isFollowing;
}

class DramaCover extends StatelessWidget {
  const DramaCover({
    super.key,
    required this.drama,
    this.radius = 12,
    this.details = true,
    this.badgeText,
    this.rank,
    this.showScore = false,
    this.exploreBlur = false,
    this.thumbnail = false,
  });
  final Drama drama;
  final double radius;
  final bool details;
  final String? badgeText;
  final bool exploreBlur;
  final bool thumbnail;
  final bool showScore;
  final int? rank;
  static const imagesDisabled = bool.fromEnvironment('DISABLE_REMOTE_IMAGES');

  static double radiusFor(ThemeData theme, double radius) =>
      OperationSkin.isPictorial(theme) && radius > PictorialTheme.posterRadius
      ? PictorialTheme.posterRadius
      : radius;

  @override
  Widget build(BuildContext context) {
    final badge =
        badgeText ??
        (drama.badge.isNotEmpty
            ? drama.badge
            : drama.episodes > 0
            ? tr('共 {0} 集', [drama.episodes])
            : '');
    final following =
        context
            .dependOnInheritedWidgetOfExactType<FollowCoverScope>()
            ?.isFollowing(drama) ??
        false;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final compactLabels =
        OperationSkin.isIsle(theme) || OperationSkin.isPictorial(theme);
    final placeholder = ColoredBox(
      color: colors.surfaceContainerHighest,
      child: Center(
        child: Icon(
          Icons.movie_creation_outlined,
          size: 36,
          color: colors.onSurfaceVariant,
        ),
      ),
    );
    Widget image = Stack(
      fit: StackFit.expand,
      children: [
        placeholder,
        if (!imagesDisabled && drama.id.isNotEmpty)
          CoverImage(
            key: ValueKey('${drama.id}\u0000${drama.cover}'),
            drama: drama,
            repository: AppScope.of(context).repository,
            placeholder: placeholder,
            thumbnail: thumbnail,
          ),
      ],
    );
    final blurred =
        CoverBlurScope.of(context)?.blurs(drama, explore: exploreBlur) ?? false;
    image = ImageFiltered(
      enabled: blurred,
      imageFilter: ImageFilter.blur(
        sigmaX: 16,
        sigmaY: 16,
        tileMode: TileMode.clamp,
      ),
      child: image,
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(radiusFor(theme, radius)),
      child: Stack(
        fit: StackFit.expand,
        children: [
          image,
          if (compactLabels) ...[
            if (following ||
                (details && (drama.vip || badge.isNotEmpty)) ||
                rank != null ||
                (showScore && drama.score.isNotEmpty))
              IgnorePointer(
                child: _CoverLabels(
                  badge: details ? badge : '',
                  following: following,
                  vip: details && drama.vip,
                  rank: rank,
                  score: showScore ? drama.score : '',
                ),
              ),
            if (exploreBlur) DramaPlaybackMark(drama: drama),
          ] else ...[
            if (details && badgeText != '')
              const IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.center,
                      end: Alignment.bottomCenter,
                      colors: [Colors.transparent, Color(0xC7000000)],
                    ),
                  ),
                ),
              ),
            // 集数角标：右对齐，长标题截断
            if (details && badge.isNotEmpty)
              Positioned(
                left: 9,
                right: 9,
                bottom: 8,
                child: Text(
                  badge,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    height: 1.4,
                    shadows: [Shadow(color: Color(0xCC000000), blurRadius: 6)],
                  ),
                ),
              ),
            if (following || (details && drama.vip))
              Positioned(
                right: 6,
                top: 6,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  spacing: 3,
                  children: [
                    if (following)
                      Semantics(
                        label: '已追剧',
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: colors.primaryContainer,
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(4),
                            child: Icon(
                              Icons.bookmark_rounded,
                              size: 13,
                              color: colors.onPrimaryContainer,
                            ),
                          ),
                        ),
                      ),
                    if (details && drama.vip) const VipBadge(),
                  ],
                ),
              ),
            // 左上：榜单排名紧贴角落，评分紧随其后。
            // 两者可能同时出现，用 Row 并排避免重叠。
            if ((rank != null) || (showScore && drama.score.isNotEmpty))
              Positioned(
                left: 0,
                top: 0,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (rank case final rank?) RankBadge(rank: rank),
                    if (showScore && drama.score.isNotEmpty)
                      Padding(
                        padding: EdgeInsets.only(
                          // 有排名时排在角标右侧留 6 间隙，
                          // 没排名时自己贴左上角留 8 边距
                          left: rank == null ? 8 : 6,
                          top: rank == null ? 8 : 2,
                        ),
                        child: _ScoreBadge(score: drama.score),
                      ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }
}

class _CoverLabels extends StatelessWidget {
  const _CoverLabels({
    required this.badge,
    required this.following,
    required this.vip,
    required this.rank,
    required this.score,
  });

  final String badge;
  final bool following;
  final bool vip;
  final int? rank;
  final String score;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final left = [
      if (rank case final value?) RankBadge(rank: value),
      if (score.isNotEmpty) _ScoreBadge(score: score),
    ];
    final right = [
      if (following)
        DecoratedBox(
          decoration: BoxDecoration(
            color: colors.primaryContainer,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: Icon(
              Icons.bookmark_rounded,
              semanticLabel: tr('已追剧'),
              size: 15,
              color: colors.onPrimaryContainer,
            ),
          ),
        ),
      if (vip) const VipBadge(),
    ];
    final hasTop = left.isNotEmpty || right.isNotEmpty;
    return LayoutBuilder(
      builder: (context, constraints) {
        final inset = constraints.maxWidth < 80 ? 3.0 : 5.0;
        final labelHeight = badge.isEmpty
            ? 0.0
            : (MediaQuery.textScalerOf(context).scale(12) * 1.4 + 4).clamp(
                0.0,
                constraints.maxHeight * (hasTop ? .4 : .7),
              );
        return Stack(
          children: [
            if (hasTop)
              Positioned(
                top: inset,
                left: inset,
                right: inset,
                bottom: labelHeight + inset * 2,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (left.isNotEmpty)
                      Flexible(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.topLeft,
                          child: constraints.maxWidth >= 156
                              ? Row(spacing: 4, children: left)
                              : Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  spacing: 3,
                                  children: left,
                                ),
                        ),
                      )
                    else
                      const SizedBox.shrink(),
                    if (right.isNotEmpty)
                      Flexible(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.topRight,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            spacing: 3,
                            children: right,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            if (badge.isNotEmpty)
              Positioned(
                left: inset,
                right: inset,
                bottom: inset,
                height: labelHeight,
                child: Align(
                  alignment: Alignment.bottomRight,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: const Color(0xBC000000),
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 2,
                      ),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: (constraints.maxWidth - inset * 2 - 10)
                                .clamp(0.0, constraints.maxWidth),
                          ),
                          child: Text(
                            badge,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              height: 1.3,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class DramaPlaybackMark extends StatelessWidget {
  const DramaPlaybackMark({
    super.key,
    required this.drama,
    this.inline = false,
    this.showProgress = true,
  });

  final Drama drama;
  final bool inline;
  final bool showProgress;

  @override
  Widget build(BuildContext context) {
    final playback = AppScope.of(context).backgroundPlayback;
    if (playback == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: playback,
      builder: (context, _) {
        final session = playback.session;
        if (session == null ||
            !session.usable ||
            session.error != null ||
            session.paused ||
            !playback.matchesDrama(drama.id)) {
          return const SizedBox.shrink();
        }
        final player = session.player;
        return StreamBuilder<bool>(
          stream: player.stream.playing,
          initialData: player.state.playing,
          builder: (context, playing) {
            if (playing.data != true) return const SizedBox.shrink();
            final colors = Theme.of(context).colorScheme;
            final progress = StreamBuilder<Duration>(
              stream: player.stream.position.distinct(
                (a, b) => a.inSeconds == b.inSeconds,
              ),
              builder: (context, _) {
                final state = player.state;
                final duration = state.duration.inMilliseconds;
                if (duration <= 0) return const SizedBox.shrink();
                return LinearProgressIndicator(
                  minHeight: 3,
                  value: (state.position.inMilliseconds / duration).clamp(
                    0.0,
                    1.0,
                  ),
                  color: colors.primary,
                  backgroundColor: inline
                      ? colors.outlineVariant
                      : Colors.black54,
                  stopIndicatorColor: Colors.transparent,
                );
              },
            );
            final icon = Icon(
              Icons.equalizer_rounded,
              size: 18,
              color: inline ? colors.primary : Colors.white,
              semanticLabel: tr('正在播放'),
            );
            return IgnorePointer(
              child: inline
                  ? Row(
                      spacing: 6,
                      children: [
                        icon,
                        Expanded(child: progress),
                      ],
                    )
                  : Stack(
                      alignment: Alignment.center,
                      children: [
                        Positioned.fill(
                          child: Center(
                            child: DecoratedBox(
                              decoration: const BoxDecoration(
                                shape: BoxShape.circle,
                                color: Color(0xBC000000),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.all(5),
                                child: icon,
                              ),
                            ),
                          ),
                        ),
                        if (showProgress)
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: progress,
                          ),
                      ],
                    ),
            );
          },
        );
      },
    );
  }
}

/// 左上角的评分角标。带半透明底色，避免在亮封面上糊成一片。
class _ScoreBadge extends StatelessWidget {
  const _ScoreBadge({required this.score});

  final String score;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color:
          OperationSkin.isIsle(Theme.of(context)) ||
              OperationSkin.isPictorial(Theme.of(context))
          ? const Color(0xC7000000)
          : const Color(0x8C000000),
      borderRadius: BorderRadius.circular(6),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.star_rounded, size: 12, color: Color(0xFFFFC542)),
        const SizedBox(width: 2),
        Text(
          score,
          style: const TextStyle(
            color: Color(0xFFFFC542),
            fontSize: 12,
            fontWeight: FontWeight.w800,
            height: 1.3,
          ),
        ),
      ],
    ),
  );
}

class RankBadge extends StatelessWidget {
  const RankBadge({super.key, required this.rank});
  final int rank;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final top = rank <= 3;
    final pictorial = OperationSkin.isPictorial(theme);
    final compact = OperationSkin.isIsle(theme) || pictorial;
    final style = TextStyle(
      color: compact && top ? theme.colorScheme.onPrimaryFixed : Colors.white,
      fontSize: top ? 15 : 13,
      fontWeight: FontWeight.w800,
      height: 1,
    );
    return Container(
      constraints: const BoxConstraints(minWidth: 28),
      height: compact ? MediaQuery.textScalerOf(context).scale(15) + 11 : 26,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: compact
            ? (top ? theme.colorScheme.primaryFixed : const Color(0xBC000000))
            : !top
            ? const Color(0x8C000000)
            : theme.brightness == Brightness.dark
            ? theme.colorScheme.inversePrimary
            : theme.colorScheme.primary,
        borderRadius: compact
            ? BorderRadius.circular(6)
            : const BorderRadius.only(bottomRight: Radius.circular(10)),
      ),
      child: Text(
        '$rank',
        style: pictorial ? PictorialTheme.number(style) : style,
      ),
    );
  }
}

class CoverImage extends StatefulWidget {
  const CoverImage({
    super.key,
    required this.drama,
    required this.repository,
    required this.placeholder,
    this.retryable = true,
    this.thumbnail = false,
  });
  final Drama drama;
  final AppRepository repository;
  final Widget placeholder;
  final bool retryable;
  final bool thumbnail;

  @override
  State<CoverImage> createState() => _CoverImageState();
}

class _CoverImageState extends State<CoverImage> {
  static const _decodeWidth = 440;
  CoverRequest? _request;
  Future<String>? _file;
  String? _known;
  int _revision = 0;
  bool _failed = false;
  bool _retryOnFailure = false;
  bool _retryQueued = false;
  bool _autoRetryScheduled = false;
  int _autoRetries = 0;
  String? _failedPath;

  @override
  void initState() {
    super.initState();
    _revision = widget.repository.catalogUpdates.coverRevision(widget.drama.id);
    widget.repository.catalogUpdates.addDramaListener(
      widget.drama.id,
      _metadataChanged,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_file == null) _load();
  }

  @override
  void didUpdateWidget(covariant CoverImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.repository != widget.repository ||
        oldWidget.drama.id != widget.drama.id) {
      oldWidget.repository.catalogUpdates.removeDramaListener(
        oldWidget.drama.id,
        _metadataChanged,
      );
      widget.repository.catalogUpdates.addDramaListener(
        widget.drama.id,
        _metadataChanged,
      );
    }
    if (oldWidget.repository != widget.repository ||
        oldWidget.thumbnail != widget.thumbnail ||
        oldWidget.drama.id != widget.drama.id ||
        oldWidget.drama.cover != widget.drama.cover ||
        oldWidget.drama.source != widget.drama.source) {
      _failed = _retryOnFailure = false;
      _failedPath = null;
      _autoRetryScheduled = false;
      _autoRetries = 0;
      _revision = widget.repository.catalogUpdates.coverRevision(
        widget.drama.id,
      );
      _load();
    }
  }

  @override
  void dispose() {
    _request?.cancel();
    widget.repository.catalogUpdates.removeDramaListener(
      widget.drama.id,
      _metadataChanged,
    );
    super.dispose();
  }

  void _load() {
    _request?.cancel();
    _request = null;
    _known = widget.repository.knownCover(
      widget.drama,
      thumbnail: widget.thumbnail,
    );
    final cached = CoverLoader.cached(
      widget.repository,
      widget.drama,
      thumbnail: widget.thumbnail,
    );
    if (cached != null) {
      _file = _withVideoFallback(cached);
      return;
    }
    final request = _request = CoverLoader.request(
      widget.repository,
      widget.drama,
      thumbnail: widget.thumbnail,
      eager: !Scrollable.recommendDeferredLoadingForContext(context),
    );
    _file = _withVideoFallback(request.file);
  }

  Future<String> _withVideoFallback(Future<String> source) async {
    try {
      return await source;
    } catch (_) {
      if (!mounted) rethrow;
      final fallback = await VideoCoverExtractor.coverFor(
        widget.repository,
        widget.drama,
      );
      if (fallback != null) return fallback;
      rethrow;
    }
  }

  void _metadataChanged() {
    final revision = widget.repository.catalogUpdates.coverRevision(
      widget.drama.id,
    );
    if (revision == _revision) return;
    _revision = revision;
    _retryOnFailure = true;
    if (_failed) _queueRetry();
  }

  void _queueRetry() {
    if (_retryQueued || !_retryOnFailure) return;
    _retryQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _retryQueued = false;
      if (!mounted || !_retryOnFailure) return;
      _retryOnFailure = false;
      _retry(_failedPath);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _retry(String? path) async {
    if (path != null) {
      // 三个 key 都要清：带 cacheWidth 的、不带的、以及原始 FileImage。
      // 只清一个会让上一次的解码失败结果留在 memCache 里，封面永远出不来。
      await ResizeImage.resizeIfNeeded(
        _decodeWidth,
        null,
        FileImage(File(path)),
      ).evict();
      await FileImage(File(path)).evict();
      _scaledRetry.remove(path);
    }
    if (!mounted) return;
    _request?.cancel();
    setState(() {
      _known = null;
      _failed = _retryOnFailure = false;
      _failedPath = null;
      _autoRetryScheduled = false;
      final request = _request = CoverLoader.request(
        widget.repository,
        widget.repository.catalogUpdates.current(widget.drama),
        force: true,
        thumbnail: widget.thumbnail,
      );
      _file = _withVideoFallback(request.file);
    });
  }

  Widget _failure(String? path) {
    _failed = true;
    _failedPath = path;
    if (_retryOnFailure) _queueRetry();
    if (widget.retryable && !_autoRetryScheduled && _autoRetries < 2) {
      _autoRetryScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_failed || _file == null) return;
        _autoRetries++;
        _retry(path);
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    }
    if (!widget.retryable) return widget.placeholder;
    return Center(
      child: IconButton(
        tooltip: tr('重试海报'),
        onPressed: () => _retry(path),
        icon: Icon(
          Icons.refresh_rounded,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<String>(
    future: _file,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        final known = _known;
        return known == null ? widget.placeholder : _image(known);
      }
      if (snapshot.hasError || !snapshot.hasData) return _failure(null);
      return _image(snapshot.data!);
    },
  );

  /// 记录封面真实宽高比，供瀑布流排版。首次解码后写一次即可。
  void _reportAspect(String path) {
    final id = widget.drama.id;
    if (id.isEmpty || CoverAspectCache.of(id) != null) return;
    if (!_reportedAspect.add(path)) return;
    final stream = FileImage(File(path)).resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    listener = ImageStreamListener((info, synchronous) {
      final height = info.image.height;
      if (height > 0) {
        final aspect = info.image.width / height;
        if (synchronous) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && widget.drama.id == id) {
              CoverAspectCache.record(id, aspect);
            }
          });
        } else {
          CoverAspectCache.record(id, aspect);
        }
      }
      info.dispose();
      stream.removeListener(listener);
    }, onError: (_, _) => stream.removeListener(listener));
    stream.addListener(listener);
  }

  Widget _image(String path) {
    _reportAspect(path);
    return Image.file(
      File(path),
      fit: BoxFit.cover,
      // 动图（GIF）不能带 cacheWidth：Skia 的缩放路径对动图会报
      // "Failed to create image decoder with message 'unimplemented'"，
      // 一旦报错 errorBuilder 就会把封面永久判为失败。
      // 不传 cacheWidth：Impeller 下对解密出来的 JPEG/GIF 做缩放解码会报
      // "Failed to create image decoder with message 'unimplemented'"，封面直接变空。
      // 图片本身已按封面尺寸下载，交给引擎自己按显示尺寸解码即可。
      cacheWidth: null,
      excludeFromSemantics: true,
      frameBuilder: fadeInFrameBuilder,
      errorBuilder: (_, _, _) {
        // 带 cacheWidth 解码失败时，退回不缩放再给一次机会
        if (!_scaledRetry.contains(path)) {
          _scaledRetry.add(path);
          return Image.file(
            File(path),
            fit: BoxFit.cover,
            excludeFromSemantics: true,
            frameBuilder: fadeInFrameBuilder,
            errorBuilder: (_, _, _) => _failure(path),
          );
        }
        return _failure(path);
      },
    );
  }

  /// 已是完整尺寸解码失败过的路径，避免无限重试。
  static final _scaledRetry = <String>{};

  /// 已经上报过比例的图片路径，避免重复解析。
  final _reportedAspect = <String>{};
}
