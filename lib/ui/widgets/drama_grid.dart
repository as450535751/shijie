import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../drama_feed.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../theme/motion.dart';
import 'cover_aspect_cache.dart';
import 'cover_image.dart';
import 'drama_tile.dart';
import 'focus_ring.dart';
import 'motion/motion_widgets.dart';

(int, double, double) _gridLayout(
  BuildContext context,
  double width,
  int override, {
  bool wideCovers = false,
}) {
  final form = AppScope.formFactorOf(context);
  final (defaultColumns, spacing, runSpacing) = switch (form) {
    FormFactor.phone => (3, 6.0, 6.0),
    FormFactor.television => (
      ((width + 20) / 120).floor().clamp(3, 8),
      20.0,
      12.0,
    ),
    FormFactor.window => (
      math.max(2, ((width + 18) / 178).floor()),
      18.0,
      12.0,
    ),
    FormFactor.pad => ((width / 180).floor().clamp(4, 9), 18.0, 10.0),
  };
  final columns = switch ((override, wideCovers, form)) {
    (> 0, _, _) => override,
    (_, false, _) => defaultColumns,
    (_, true, FormFactor.phone) => 2,
    (_, true, _) => ((width + spacing) / (220 + spacing)).floor().clamp(2, 6),
  };
  return (columns, spacing, runSpacing);
}

double dramaTileWidth(BuildContext context, double width, [int override = 0]) {
  final (columns, spacing, _) = _gridLayout(context, width, override);
  return (width - (columns - 1) * spacing) / columns;
}

SliverGridDelegateWithFixedCrossAxisCount dramaGridDelegate(
  BuildContext context,
  double width, {
  required int columns,
  required bool showSubtitle,
  required bool wideCovers,
  int titleLines = 1,
}) {
  final (count, spacing, runSpacing) = _gridLayout(
    context,
    width,
    columns,
    wideCovers: wideCovers,
  );
  final tile = (width - (count - 1) * spacing) / count;
  return SliverGridDelegateWithFixedCrossAxisCount(
    crossAxisCount: count,
    crossAxisSpacing: spacing,
    mainAxisSpacing: runSpacing,
    mainAxisExtent: DramaTile.extentFor(
      context,
      tile,
      showSubtitle: showSubtitle,
      coverAspect: wideCovers ? listCoverAspect : defaultCoverAspect,
      titleLines: titleLines,
    ),
  );
}

KeyEventResult wrapGridRow(int index, int columns, int count, KeyEvent event) {
  if (event is KeyUpEvent) return KeyEventResult.ignored;
  final primary = FocusManager.instance.primaryFocus;
  final last = count - 1;
  switch (event.logicalKey) {
    case LogicalKeyboardKey.arrowRight
        when index % columns == columns - 1 || index == last:
      if (index < last) primary?.nextFocus();
      return KeyEventResult.handled;
    case LogicalKeyboardKey.arrowLeft when index % columns == 0 && index > 0:
      primary?.previousFocus();
      return KeyEventResult.handled;
    default:
      return KeyEventResult.ignored;
  }
}

class DramaSliverGrid extends StatelessWidget {
  const DramaSliverGrid({
    super.key,
    required this.width,
    required this.items,
    required this.onOpen,
    this.onMore,
    this.rankOf,
    this.watchedOf,
    this.autofocus = false,
    this.entered,
    this.showScore = false,
    this.exploreBlur = false,
    this.heroScope,
    this.subtitleOf,
    this.showSubtitle = true,
    this.columns = 0,
    this.wideCovers = false,
    this.titleLines = 1,
  });

  /// 自定义列数；0 表示按屏幕宽度自动。
  final int columns;
  final bool wideCovers;
  final int titleLines;
  final bool exploreBlur;
  final String? heroScope;
  final String? Function(Drama drama)? subtitleOf;
  final bool showSubtitle;
  final double width;
  final List<Drama> items;
  final ValueChanged<Drama> onOpen;
  final ValueChanged<Drama>? onMore;
  final int? Function(Drama drama)? rankOf;
  final bool Function(Drama drama)? watchedOf;
  final bool autofocus;
  final Set<Object>? entered;
  final bool showScore;

  @override
  Widget build(BuildContext context) {
    final delegate = dramaGridDelegate(
      context,
      width,
      columns: columns,
      showSubtitle: showSubtitle,
      wideCovers: wideCovers,
      titleLines: titleLines,
    );
    return SliverGrid.builder(
      gridDelegate: delegate,
      itemCount: items.length,
      itemBuilder: (context, index) {
        final drama = items[index];
        final tile = Focus(
          key: ValueKey(drama.id),
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: (_, event) =>
              wrapGridRow(index, delegate.crossAxisCount, items.length, event),
          child: DramaTile(
            drama: drama,
            radius: 6,
            coverAspect: wideCovers ? listCoverAspect : defaultCoverAspect,
            titleLines: titleLines,
            rank: rankOf?.call(drama),
            watched: watchedOf?.call(drama) ?? false,
            autofocus: autofocus && index == 0,
            showScore: showScore,
            exploreBlur: exploreBlur,
            subtitle: subtitleOf?.call(drama),
            showSubtitle: showSubtitle,
            onTap: () => onOpen(drama),
            onMore: onMore == null ? null : () => onMore!(drama),
          ),
        );
        final played = entered;
        if (played == null) return tile;
        return EnterOnce(
          key: ValueKey(drama.id),
          id: drama.id,
          played: played,
          index: index,
          child: tile,
        );
      },
    );
  }
}

class AutoLoadMore extends StatefulWidget {
  const AutoLoadMore({
    super.key,
    required this.feed,
    required this.child,
    this.paused = false,
  });
  final DramaFeed feed;
  final Widget child;
  final bool paused;

  @override
  State<AutoLoadMore> createState() => _AutoLoadMoreState();
}

class _AutoLoadMoreState extends State<AutoLoadMore> {
  BuildContext? _scrollable;

  @override
  void initState() {
    super.initState();
    widget.feed.addListener(_feedChanged);
  }

  @override
  void didUpdateWidget(covariant AutoLoadMore oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.feed != widget.feed) {
      oldWidget.feed.removeListener(_feedChanged);
      widget.feed.addListener(_feedChanged);
    }
    if (oldWidget.paused && !widget.paused) _feedChanged();
  }

  @override
  void dispose() {
    widget.feed.removeListener(_feedChanged);
    super.dispose();
  }

  void _feedChanged() {
    if (widget.paused || !widget.feed.canLoadMore) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final scrollable = _scrollable;
      if (!mounted || scrollable == null || !scrollable.mounted) return;
      final state = scrollable.findAncestorStateOfType<ScrollableState>();
      if (state?.position case final position?
          when position.hasContentDimensions) {
        _check(position, 0, scrollable);
      }
    });
  }

  bool _check(ScrollMetrics metrics, int depth, BuildContext? context) {
    if (depth != 0 || metrics.axis != Axis.vertical) return false;
    _scrollable = context;
    final feed = widget.feed;
    if (!widget.paused && metrics.extentAfter < 600 && feed.canLoadMore) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !widget.paused && identical(widget.feed, feed)) {
          feed.loadMore();
        }
      });
    }
    return false;
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollMetricsNotification>(
        onNotification: (notification) => _check(
          notification.metrics,
          notification.depth,
          notification.context,
        ),
        child: NotificationListener<ScrollUpdateNotification>(
          onNotification: (notification) => _check(
            notification.metrics,
            notification.depth,
            notification.context,
          ),
          child: widget.child,
        ),
      );
}

class FeedFooter extends StatelessWidget {
  const FeedFooter({super.key, required this.feed});
  final DramaFeed feed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final caption = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return SizedBox(
      height: 72,
      child: FadeSwitcher(
        duration: Motion.short,
        child: KeyedSubtree(
          key: ValueKey(
            feed.loadingMore
                ? 0
                : feed.error.isNotEmpty
                ? 1
                : feed.hasMore
                ? 2
                : 3,
          ),
          child: Center(
            child: feed.loadingMore
                ? const SizedBox.square(
                    dimension: 24,
                    child: CircularProgressIndicator(strokeWidth: 3),
                  )
                : feed.error.isNotEmpty
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          feed.error,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: caption,
                        ),
                      ),
                      const SizedBox(width: 8),
                      FocusRing(
                        radius: 999,
                        child: TextButton(
                          onPressed: feed.hasMore
                              ? feed.loadMore
                              : () => feed.reload(force: true),
                          child: Text(tr('重试')),
                        ),
                      ),
                    ],
                  )
                : feed.hasMore
                ? null
                : Text(tr('已经到底了'), style: caption),
          ),
        ),
      ),
    );
  }
}

class DramaGridSkeleton extends StatefulWidget {
  const DramaGridSkeleton({
    super.key,
    required this.padding,
    this.showSubtitle = true,
    this.columns = 0,
    this.wideCovers = false,
    this.titleLines = 1,
  });
  final EdgeInsets padding;
  final bool showSubtitle;
  final int columns;
  final bool wideCovers;
  final int titleLines;

  @override
  State<DramaGridSkeleton> createState() => _DramaGridSkeletonState();
}

class _DramaGridSkeletonState extends State<DramaGridSkeleton>
    with SingleTickerProviderStateMixin {
  late final _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );
  late final _opacity = Tween(
    begin: .45,
    end: 1.0,
  ).animate(CurvedAnimation(parent: _pulse, curve: Motion.standard));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (Motion.reduced(context)) {
      _pulse
        ..stop()
        ..value = 1;
    } else if (!_pulse.isAnimating) {
      _pulse.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    label: tr('正在加载'),
    child: ExcludeSemantics(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final padding = widget.padding;
          final width = constraints.maxWidth - padding.horizontal;
          final delegate = dramaGridDelegate(
            context,
            width,
            columns: widget.columns,
            showSubtitle: widget.showSubtitle,
            wideCovers: widget.wideCovers,
            titleLines: widget.titleLines,
          );
          final rows = constraints.hasBoundedHeight
              ? ((constraints.maxHeight - padding.vertical) /
                        (delegate.mainAxisExtent! + delegate.mainAxisSpacing))
                    .ceil()
                    .clamp(1, 12)
              : 4;
          final fill = Theme.of(context).colorScheme.surfaceContainerHighest;
          return FadeTransition(
            opacity: _opacity,
            child: GridView.builder(
              primary: false,
              physics: const NeverScrollableScrollPhysics(),
              padding: padding,
              gridDelegate: delegate,
              itemCount: rows * delegate.crossAxisCount,
              itemBuilder: (context, _) =>
                  _SkeletonTile(
                    fill: fill,
                    showSubtitle: widget.showSubtitle,
                    titleLines: widget.titleLines,
                  ),
            ),
          );
        },
      ),
    ),
  );
}

class _SkeletonTile extends StatelessWidget {
  const _SkeletonTile({
    required this.fill,
    required this.showSubtitle,
    required this.titleLines,
  });
  final Color fill;
  final bool showSubtitle;
  final int titleLines;

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    final title = scaler.scale(DramaTile.titleStyle(context).fontSize!) * 1.3;
    final subtitle =
        scaler.scale(DramaTile.subtitleStyle(context).fontSize!) * 1.3;
    Widget bar(double height, double width) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: SizedBox(
        height: height,
        child: FractionallySizedBox(
          alignment: Alignment.centerLeft,
          widthFactor: width,
          heightFactor: .7,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: fill,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: fill,
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        ),
        const SizedBox(height: 9),
        for (var line = 0; line < titleLines; line++)
          bar(title, line == 0 ? .9 : .6),
        if (showSubtitle) ...[const SizedBox(height: 4), bar(subtitle, .4)],
      ],
    );
  }
}

/// 列表布局：单列，封面用宽图铺满，标题完整显示。
///
/// 适合封面本身是横向截图、标题较长的站源 —— 网格里图会被裁掉大半。
class DramaSliverList extends StatelessWidget {
  const DramaSliverList({
    super.key,
    required this.width,
    required this.items,
    required this.onOpen,
    this.onMore,
    this.rankOf,
    this.watchedOf,
    this.autofocus = false,
    this.showScore = false,
    this.exploreBlur = false,
    this.subtitleOf,
  });

  final double width;
  final List<Drama> items;
  final ValueChanged<Drama> onOpen;
  final ValueChanged<Drama>? onMore;
  final int? Function(Drama drama)? rankOf;
  final bool Function(Drama drama)? watchedOf;
  final bool autofocus;
  final bool showScore;
  final bool exploreBlur;
  final String? Function(Drama drama)? subtitleOf;

  @override
  Widget build(BuildContext context) {
    return SliverList.builder(
      itemCount: items.length,
      itemBuilder: (context, index) {
        final drama = items[index];
        return Padding(
          padding: EdgeInsets.only(bottom: index == items.length - 1 ? 0 : 6),
          child: _ListCard(
            key: ValueKey(drama.id),
            drama: drama,
            rank: rankOf?.call(drama),
            watched: watchedOf?.call(drama) ?? false,
            autofocus: autofocus && index == 0,
            showScore: showScore,
            exploreBlur: exploreBlur,
            subtitle: subtitleOf?.call(drama),
            onTap: () => onOpen(drama),
            onMore: onMore == null ? null : () => onMore!(drama),
          ),
        );
      },
    );
  }
}

class _ListCard extends StatelessWidget {
  const _ListCard({
    super.key,
    required this.drama,
    required this.watched,
    required this.autofocus,
    required this.showScore,
    required this.exploreBlur,
    required this.onTap,
    this.rank,
    this.subtitle,
    this.onMore,
  });

  final Drama drama;
  final bool watched;
  final bool autofocus;
  final bool showScore;
  final bool exploreBlur;
  final VoidCallback onTap;
  final int? rank;
  final String? subtitle;
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      label:
          '${drama.title}，${drama.episodes}集'
          '${drama.vip ? '，VIP' : ''}${watched ? '，已看过' : ''}',
      excludeSemantics: true,
      child: InkWell(
        autofocus: autofocus,
        onTap: onTap,
        onLongPress: desktopPlatform ? null : onMore,
        onSecondaryTap: desktopPlatform ? null : onMore,
        borderRadius: BorderRadius.circular(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: AspectRatio(
                aspectRatio: listCoverAspect,
                child: DramaCover(
                  drama: drama,
                  radius: 0,
                  rank: rank,
                  showScore: showScore,
                  exploreBlur: exploreBlur,
                  thumbnail: exploreBlur,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(2, 4, 2, 0),
              child: Text(
                drama.title,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: DramaTile.titleStyle(context, watched: watched),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(2, 4, 2, 0),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      subtitle ?? drama.subtitleLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: DramaTile.subtitleStyle(context),
                    ),
                  ),
                  if (drama.episodes > 0)
                    Text(
                      '${drama.episodes} 集',
                      style: DramaTile.subtitleStyle(
                        context,
                      ).copyWith(color: colors.onSurfaceVariant),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String _compactMeta(Drama drama, String? subtitle) {
  final primary = subtitle ?? drama.subtitleLabel;
  final parts = [
    if (primary.isNotEmpty) primary,
    if (drama.onlineDate.isNotEmpty) drama.onlineDate,
  ];
  if (parts.isNotEmpty) return parts.join(' · ');
  if (drama.episodes > 0) return '共 ${drama.episodes} 集';
  if (drama.releaseStatus.isNotEmpty) return drama.releaseLabel;
  return '';
}

String _sideCoverMeta(
  Drama drama,
  String? subtitle,
  int? rank,
  bool showScore,
) {
  return [
    if ((subtitle ?? drama.subtitleLabel).isNotEmpty)
      subtitle ?? drama.subtitleLabel,
    if (rank != null) '第$rank名',
    if (showScore && drama.score.isNotEmpty) '★ ${drama.score}',
    if (drama.badge.isNotEmpty) drama.badge,
    if (drama.episodes > 0) '共 ${drama.episodes} 集',
    if (drama.vip) 'VIP',
    if (drama.onlineDate.isNotEmpty) drama.onlineDate,
  ].join(' · ');
}

class DramaSliverListLeft extends StatelessWidget {
  const DramaSliverListLeft({
    super.key,
    required this.width,
    required this.items,
    required this.onOpen,
    this.onMore,
    this.rankOf,
    this.watchedOf,
    this.autofocus = false,
    this.showScore = false,
    this.exploreBlur = false,
    this.subtitleOf,
  });

  final double width;
  final List<Drama> items;
  final ValueChanged<Drama> onOpen;
  final ValueChanged<Drama>? onMore;
  final int? Function(Drama drama)? rankOf;
  final bool Function(Drama drama)? watchedOf;
  final bool autofocus;
  final bool showScore;
  final bool exploreBlur;
  final String? Function(Drama drama)? subtitleOf;

  @override
  Widget build(BuildContext context) {
    return SliverList.builder(
      itemCount: items.length,
      itemBuilder: (context, index) {
        final drama = items[index];
        return Padding(
          padding: EdgeInsets.only(bottom: index == items.length - 1 ? 0 : 6),
          child: _ListLeftCard(
            key: ValueKey(drama.id),
            width: width,
            drama: drama,
            rank: rankOf?.call(drama),
            watched: watchedOf?.call(drama) ?? false,
            autofocus: autofocus && index == 0,
            showScore: showScore,
            exploreBlur: exploreBlur,
            subtitle: subtitleOf?.call(drama),
            onTap: () => onOpen(drama),
            onMore: onMore == null ? null : () => onMore!(drama),
          ),
        );
      },
    );
  }
}

class _ListLeftCard extends StatelessWidget {
  const _ListLeftCard({
    super.key,
    required this.width,
    required this.drama,
    required this.watched,
    required this.autofocus,
    required this.showScore,
    required this.exploreBlur,
    required this.onTap,
    this.rank,
    this.subtitle,
    this.onMore,
  });

  final double width;
  final Drama drama;
  final bool watched;
  final bool autofocus;
  final bool showScore;
  final bool exploreBlur;
  final VoidCallback onTap;
  final int? rank;
  final String? subtitle;
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    final coverWidth = math.min(104.0, width * 0.25);
    final meta = _sideCoverMeta(drama, subtitle, rank, showScore);
    return Semantics(
      button: true,
      label:
          '${drama.title}，${drama.episodes}集'
          '${drama.vip ? '，VIP' : ''}${watched ? '，已看过' : ''}',
      excludeSemantics: true,
      child: InkWell(
        autofocus: autofocus,
        onTap: onTap,
        onLongPress: desktopPlatform ? null : onMore,
        onSecondaryTap: desktopPlatform ? null : onMore,
        borderRadius: BorderRadius.circular(12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: SizedBox(
                width: coverWidth,
                child: AspectRatio(
                  aspectRatio: defaultCoverAspect,
                  child: DramaCover(
                    drama: drama,
                    radius: 0,
                    details: false,
                    exploreBlur: exploreBlur,
                    thumbnail: exploreBlur,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    drama.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: DramaTile.titleStyle(context, watched: watched),
                  ),
                  if (meta.isNotEmpty) ...[
                    const SizedBox(height: 1),
                    Text(
                      meta,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: DramaTile.subtitleStyle(context),
                    ),
                  ],
                  if (drama.description.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      drama.description,
                      maxLines: 5,
                      overflow: TextOverflow.ellipsis,
                      style: DramaTile.subtitleStyle(context),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class DramaSliverWideSideList extends StatelessWidget {
  const DramaSliverWideSideList({
    super.key,
    required this.width,
    required this.items,
    required this.coverOnLeft,
    required this.onOpen,
    this.onMore,
    this.rankOf,
    this.watchedOf,
    this.autofocus = false,
    this.showScore = false,
    this.exploreBlur = false,
    this.subtitleOf,
  });

  final double width;
  final List<Drama> items;
  final ValueChanged<Drama> onOpen;
  final ValueChanged<Drama>? onMore;
  final int? Function(Drama drama)? rankOf;
  final bool Function(Drama drama)? watchedOf;
  final bool autofocus;
  final bool showScore;
  final bool exploreBlur;
  final String? Function(Drama drama)? subtitleOf;
  final bool coverOnLeft;

  @override
  Widget build(BuildContext context) {
    return SliverList.builder(
      itemCount: items.length,
      itemBuilder: (context, index) {
        final drama = items[index];
        return Padding(
          padding: EdgeInsets.only(bottom: index == items.length - 1 ? 0 : 6),
          child: _WideSideListCard(
            width: width,
            coverOnLeft: coverOnLeft,
            key: ValueKey(drama.id),
            drama: drama,
            rank: rankOf?.call(drama),
            watched: watchedOf?.call(drama) ?? false,
            autofocus: autofocus && index == 0,
            showScore: showScore,
            exploreBlur: exploreBlur,
            subtitle: subtitleOf?.call(drama),
            onTap: () => onOpen(drama),
            onMore: onMore == null ? null : () => onMore!(drama),
          ),
        );
      },
    );
  }
}

class _WideSideListCard extends StatelessWidget {
  final double width;
  final bool coverOnLeft;
  const _WideSideListCard({
    required this.width,
    required this.coverOnLeft,
    super.key,
    required this.drama,
    required this.watched,
    required this.autofocus,
    required this.showScore,
    required this.exploreBlur,
    required this.onTap,
    this.rank,
    this.subtitle,
    this.onMore,
  });

  final Drama drama;
  final bool watched;
  final bool autofocus;
  final bool showScore;
  final bool exploreBlur;
  final VoidCallback onTap;
  final int? rank;
  final String? subtitle;
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    final meta = _sideCoverMeta(drama, subtitle, rank, showScore);
    final cover = !coverOnLeft && drama.cover.isEmpty
        ? null
        : SizedBox(
            width: math.min(width / 3, 240),
            child: AspectRatio(
              aspectRatio: listCoverAspect,
              child: DramaCover(
                drama: drama,
                radius: 10,
                details: false,
                exploreBlur: exploreBlur,
                thumbnail: exploreBlur,
              ),
            ),
          );
    return Semantics(
      button: true,
      label:
          '${drama.title}，${drama.episodes}集'
          '${drama.vip ? '，VIP' : ''}${watched ? '，已看过' : ''}',
      excludeSemantics: true,
      child: InkWell(
        autofocus: autofocus,
        onTap: onTap,
        onLongPress: desktopPlatform ? null : onMore,
        onSecondaryTap: desktopPlatform ? null : onMore,
        borderRadius: BorderRadius.circular(10),
        child: Row(
          children: [
            if (coverOnLeft) ?cover,
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.start,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      drama.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: DramaTile.titleStyle(context, watched: watched),
                    ),
                    if (meta.isNotEmpty) ...[
                      const SizedBox(height: 1),
                      Text(
                        meta,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: DramaTile.subtitleStyle(context),
                      ),
                    ],
                    if (drama.description.isNotEmpty) ...[
                      const SizedBox(height: 1),
                      Text(
                        drama.description,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: DramaTile.subtitleStyle(context),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            if (!coverOnLeft) ?cover,
          ],
        ),
      ),
    );
  }
}

class DramaSliverTextOnly extends StatelessWidget {
  const DramaSliverTextOnly({
    super.key,
    required this.width,
    required this.items,
    required this.onOpen,
    this.onMore,
    this.rankOf,
    this.watchedOf,
    this.autofocus = false,
    this.showScore = false,
    this.exploreBlur = false,
    this.subtitleOf,
  });

  final double width;
  final List<Drama> items;
  final ValueChanged<Drama> onOpen;
  final ValueChanged<Drama>? onMore;
  final int? Function(Drama drama)? rankOf;
  final bool Function(Drama drama)? watchedOf;
  final bool autofocus;
  final bool showScore;
  final bool exploreBlur;
  final String? Function(Drama drama)? subtitleOf;

  @override
  Widget build(BuildContext context) {
    return SliverList.builder(
      itemCount: items.length,
      itemBuilder: (context, index) {
        final drama = items[index];
        return Padding(
          padding: EdgeInsets.only(bottom: index == items.length - 1 ? 0 : 2),
          child: _TextOnlyCard(
            key: ValueKey(drama.id),
            drama: drama,
            rank: rankOf?.call(drama),
            watched: watchedOf?.call(drama) ?? false,
            autofocus: autofocus && index == 0,
            showScore: showScore,
            exploreBlur: exploreBlur,
            subtitle: subtitleOf?.call(drama),
            onTap: () => onOpen(drama),
            onMore: onMore == null ? null : () => onMore!(drama),
          ),
        );
      },
    );
  }
}

class _TextOnlyCard extends StatelessWidget {
  const _TextOnlyCard({
    super.key,
    required this.drama,
    required this.watched,
    required this.autofocus,
    required this.showScore,
    required this.exploreBlur,
    required this.onTap,
    this.rank,
    this.subtitle,
    this.onMore,
  });

  final Drama drama;
  final bool watched;
  final bool autofocus;
  final bool showScore;
  final bool exploreBlur;
  final VoidCallback onTap;
  final int? rank;
  final String? subtitle;
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    final meta = _compactMeta(drama, subtitle);
    final description = drama.description.trim();
    final titleStyle = DramaTile.titleStyle(context, watched: watched);
    final subtitleStyle = DramaTile.subtitleStyle(
      context,
    ).copyWith(height: 1.15);
    return Semantics(
      button: true,
      label:
          '${drama.title}，${drama.episodes}集'
          '${drama.vip ? '，VIP' : ''}${watched ? '，已看过' : ''}'
          '${description.isEmpty ? '' : '，$description'}',
      excludeSemantics: true,
      child: InkWell(
        autofocus: autofocus,
        onTap: onTap,
        onLongPress: desktopPlatform ? null : onMore,
        onSecondaryTap: desktopPlatform ? null : onMore,
        borderRadius: BorderRadius.circular(10),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  drama.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: titleStyle.copyWith(
                    fontSize: titleStyle.fontSize! + 2,
                    height: 1.2,
                  ),
                ),
                if (meta.isNotEmpty) ...[
                  const SizedBox(height: 1),
                  Text(
                    meta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: subtitleStyle,
                  ),
                ],
                if (description.isNotEmpty) ...[
                  const SizedBox(height: 1),
                  Text(
                    description,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: subtitleStyle,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 瀑布流：多列，每列宽度相同，卡片高度随标题行数变化。
///
/// 与瀑布流不同的是封面用 3:4（比海报宽），宽图不会被裁太多；
/// 标题按长度占 1-3 行，形成自然的高低错落。
class DramaSliverWaterfall extends StatelessWidget {
  const DramaSliverWaterfall({
    super.key,
    required this.width,
    required this.items,
    required this.onOpen,
    this.onMore,
    this.rankOf,
    this.watchedOf,
    this.autofocus = false,
    this.showScore = false,
    this.exploreBlur = false,
    this.subtitleOf,
    this.columns = 0,
    this.showSubtitle = true,
    this.titleLines = 0,
  });

  final double width;
  final List<Drama> items;
  final ValueChanged<Drama> onOpen;
  final ValueChanged<Drama>? onMore;
  final int? Function(Drama drama)? rankOf;
  final bool Function(Drama drama)? watchedOf;
  final bool autofocus;
  final bool showScore;
  final bool exploreBlur;
  final String? Function(Drama drama)? subtitleOf;
  final bool showSubtitle;

  /// 自定义列数；0 表示自动。
  final int columns;

  /// 自定义标题行数；0 表示按标题长度自动。
  final int titleLines;

  static const _gap = 8.0;
  static const _maxTitleLines = 3;

  static int resolveColumns(double width, int columns) {
    if (columns >= 2 && columns <= 8) return columns;
    // 窄屏两列，宽屏按 180 一列估
    return width < 520 ? 2 : (width / 180).floor().clamp(2, 6);
  }

  static int resolveTitleLines(int titleLines) =>
      titleLines >= 1 && titleLines <= _maxTitleLines ? titleLines : 0;

  /// 估算标题占几行：中文按「每行 width/fontSize 个字」粗算。
  static int _titleLines(
    BuildContext context,
    String title,
    double colWidth,
    int fixed,
  ) {
    if (fixed > 0) return fixed;
    final fontSize = DramaTile.titleStyle(context).fontSize ?? 14;
    final scaler = MediaQuery.textScalerOf(context).scale(fontSize);
    final perLine = (colWidth / scaler).floor().clamp(2, 100);
    final length = title.runes.length;
    return (length / perLine).ceil().clamp(1, _maxTitleLines);
  }

  static double _estimatedExtent(
    BuildContext context,
    Drama drama,
    double columnWidth,
    bool showSubtitle,
    int titleLines,
  ) {
    final lines = _titleLines(
      context,
      drama.title,
      columnWidth,
      resolveTitleLines(titleLines),
    );
    final aspect = CoverAspectCache.of(drama.id) ?? waterfallCoverAspect;
    return columnWidth / aspect +
        4 +
        lines * 20 +
        (showSubtitle ? 20 : 0) +
        _gap;
  }

  static int capacityFor(
    BuildContext context,
    double width,
    int columns,
    double height,
    List<Drama> sample,
    bool showSubtitle,
    int titleLines,
  ) {
    final count = resolveColumns(width, columns);
    final columnWidth = (width - _gap * (count - 1)) / count;
    final extents = [
      for (final drama in sample)
        _estimatedExtent(context, drama, columnWidth, showSubtitle, titleLines),
    ];
    final fallback = extents.isEmpty
        ? columnWidth / waterfallCoverAspect +
              4 +
              20 +
              (showSubtitle ? 20 : 0) +
              _gap
        : extents.reduce((a, b) => a + b) / extents.length;
    final heights = List.filled(count, 0.0);
    var capacity = 0;
    while (true) {
      final column = _shortestColumn(heights);
      if (heights[column] >= height && capacity > 0) return capacity;
      heights[column] += capacity < extents.length
          ? extents[capacity]
          : math.max(fallback, 1);
      capacity++;
    }
  }

  static int _shortestColumn(List<double> heights) {
    var target = 0;
    for (var column = 1; column < heights.length; column++) {
      if (heights[column] < heights[target]) target = column;
    }
    return target;
  }

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SliverToBoxAdapter(child: SizedBox());
    // 封面真实比例是解码后才知道的，监听缓存变化重排一次。
    return ValueListenableBuilder<int>(
      valueListenable: CoverAspectCache.revision,
      builder: (context, _, _) => _buildColumns(context),
    );
  }

  Widget _buildColumns(BuildContext context) {
    final count = resolveColumns(width, columns);
    final colWidth = (width - _gap * (count - 1)) / count;

    // 贪心分配：每条放进当前最矮的列，尽量让各列底部齐平
    final buckets = List.generate(count, (_) => <int>[]);
    final heights = List.filled(count, 0.0);
    for (var i = 0; i < items.length; i++) {
      final target = _shortestColumn(heights);
      buckets[target].add(i);
      heights[target] += _estimatedExtent(
        context,
        items[i],
        colWidth,
        showSubtitle,
        titleLines,
      );
    }

    return SliverCrossAxisGroup(
      slivers: [
        for (var column = 0; column < count; column++) ...[
          if (column > 0)
            const SliverConstrainedCrossAxis(
              maxExtent: _gap,
              sliver: SliverToBoxAdapter(child: SizedBox.shrink()),
            ),
          SliverList.builder(
            itemCount: buckets[column].length,
            itemBuilder: (context, row) {
              final index = buckets[column][row];
              final drama = items[index];
              return Padding(
                key: ValueKey(drama.id),
                padding: const EdgeInsets.only(bottom: _gap),
                child: _WaterfallCard(
                  drama: drama,
                  rank: rankOf?.call(drama),
                  watched: watchedOf?.call(drama) ?? false,
                  autofocus: autofocus && column == 0 && row == 0,
                  showScore: showScore,
                  exploreBlur: exploreBlur,
                  subtitle: subtitleOf?.call(drama),
                  showSubtitle: showSubtitle,
                  titleLines: resolveTitleLines(titleLines),
                  onTap: () => onOpen(drama),
                  onMore: onMore == null ? null : () => onMore!(drama),
                ),
              );
            },
          ),
        ],
      ],
    );
  }
}

class _WaterfallCard extends StatelessWidget {
  const _WaterfallCard({
    required this.drama,
    required this.watched,
    required this.autofocus,
    required this.showScore,
    required this.exploreBlur,
    required this.showSubtitle,
    required this.onTap,
    this.rank,
    this.subtitle,
    this.titleLines = 0,
    this.onMore,
  });

  final Drama drama;
  final bool watched;
  final bool autofocus;
  final bool showScore;
  final bool exploreBlur;
  final bool showSubtitle;
  final VoidCallback onTap;
  final int? rank;
  final String? subtitle;
  final int titleLines;
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label:
          '${drama.title}，${drama.episodes}集'
          '${drama.vip ? '，VIP' : ''}${watched ? '，已看过' : ''}',
      excludeSemantics: true,
      child: InkWell(
        autofocus: autofocus,
        onTap: onTap,
        onLongPress: desktopPlatform ? null : onMore,
        onSecondaryTap: desktopPlatform ? null : onMore,
        borderRadius: BorderRadius.circular(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: AspectRatio(
                aspectRatio:
                    CoverAspectCache.of(drama.id) ?? waterfallCoverAspect,
                child: DramaCover(
                  drama: drama,
                  radius: 0,
                  rank: rank,
                  showScore: showScore,
                  exploreBlur: exploreBlur,
                  thumbnail: exploreBlur,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(2, 4, 2, 0),
              child: Text(
                drama.title,
                maxLines: titleLines > 0
                    ? titleLines
                    : DramaSliverWaterfall._maxTitleLines,
                overflow: TextOverflow.ellipsis,
                style: DramaTile.titleStyle(context, watched: watched),
              ),
            ),
            if (showSubtitle)
              Padding(
                padding: const EdgeInsets.fromLTRB(2, 3, 2, 0),
                child: Text(
                  subtitle ?? drama.subtitleLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DramaTile.subtitleStyle(context),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
