import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../drama_feed.dart';
import '../../explore_caption.dart';
import '../../explore_layout.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../theme/isle_theme.dart';
import '../theme/motion.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import 'cover_aspect_cache.dart';
import 'cover_image.dart';
import 'drama_tile.dart';
import 'focus_ring.dart';
import 'library_layout.dart';
import 'motion/motion_widgets.dart';

(int, double) _fitColumns(
  BuildContext context,
  double width,
  int requested,
  double gap,
) {
  final target = LibraryLayout.target(context);
  final count = ((width + 3) / (target.width + 3)).floor().clamp(1, requested);
  final spacing = count == 1
      ? gap
      : math.min(gap, (width - count * target.width) / (count - 1));
  return (count, spacing);
}

(int, double, double) _gridLayout(
  BuildContext context,
  double width,
  int override, {
  bool wideCovers = false,
  bool waterfall = false,
}) {
  if (waterfall) {
    final (count, gap) = SliverWaterfall.layout(context, width, override);
    return (count, gap, gap);
  }
  final form = AppScope.formFactorOf(context);
  final cardScale = AppScope.desktopCardWidthScaleOf(context);
  final (defaultColumns, spacing, runSpacing) = switch (form) {
    FormFactor.phone => (3, 6.0, 6.0),
    FormFactor.television => (
      ((width + 20) / 120).floor().clamp(3, 8),
      20.0,
      12.0,
    ),
    FormFactor.window => (
      ((width + 18) / (192 * cardScale + 18)).round().clamp(2, 16),
      18.0,
      12.0,
    ),
    FormFactor.pad => ((width / 180).floor().clamp(4, 9), 18.0, 10.0),
  };
  final columns = switch ((override, wideCovers, form)) {
    (> 0, _, _) => override,
    (_, false, _) => defaultColumns,
    (_, true, FormFactor.phone) => 2,
    (_, true, _) =>
      ((width + spacing) / (220 * cardScale + spacing)).floor().clamp(2, 6),
  };
  if (LibraryLayout.adaptive(context)) {
    final rail = MediaQuery.sizeOf(context).width < 840;
    final preferred = switch (form) {
      FormFactor.window when override == 0 && !wideCovers =>
        ((width + 16) / (166 * cardScale + 16)).round().clamp(3, 16),
      FormFactor.pad when override == 0 && !wideCovers => rail ? 4 : 5,
      _ => columns,
    };
    final (count, gap) = _fitColumns(context, width, preferred, switch (form) {
      FormFactor.phone =>
        OperationSkin.isPictorial(Theme.of(context))
            ? PictorialTheme.posterGap
            : IsleTheme.posterGap,
      FormFactor.television => 22,
      _ => 16,
    });
    return (count, gap, form == FormFactor.phone ? 17.0 : 20.0);
  }
  return (columns, spacing, runSpacing);
}

double _gridAspect(BuildContext context, bool wide) {
  if (wide) return listCoverAspect;
  if (OperationSkin.isPictorial(Theme.of(context))) return defaultCoverAspect;
  return LibraryLayout.active(context) ||
          OperationSkin.isIsle(Theme.of(context))
      ? IsleTheme.posterAspect
      : defaultCoverAspect;
}

({
  SliverGridDelegateWithFixedCrossAxisCount delegate,
  double tile,
  double aspect,
})
progressPosterGrid(
  BuildContext context,
  double width, {
  bool wide = false,
  required bool overlayCaption,
}) {
  final (columns, gap, rowGap) = _gridLayout(
    context,
    width,
    0,
    wideCovers: wide,
  );
  final tile = (width - gap * (columns - 1)) / columns;
  final aspect = _gridAspect(context, wide);
  return (
    tile: tile,
    aspect: aspect,
    delegate: SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: columns,
      crossAxisSpacing: gap,
      mainAxisSpacing: rowGap,
      mainAxisExtent: ProgressPoster.extentFor(
        context,
        tile,
        overlayCaption: overlayCaption,
        coverAspect: aspect,
      ).ceilToDouble(),
    ),
  );
}

SliverGridDelegateWithFixedCrossAxisCount dramaGridDelegate(
  BuildContext context,
  double width, {
  required int columns,
  required bool showSubtitle,
  required bool wideCovers,
  int titleLines = 1,
  bool waterfall = false,
}) {
  final (count, spacing, runSpacing) = _gridLayout(
    context,
    width,
    columns,
    wideCovers: wideCovers,
    waterfall: waterfall,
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
      coverAspect: waterfall
          ? waterfallCoverAspect
          : _gridAspect(context, wideCovers),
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
    this.captionOf,
    this.showSubtitle = true,
    this.columns = 0,
    this.wideCovers = false,
    this.titleLines = 1,
    this.animateAutoColumns = false,
  });

  /// 自定义列数；0 表示按屏幕宽度自动。
  final int columns;
  final bool wideCovers;
  final int titleLines;
  final bool animateAutoColumns;
  final bool exploreBlur;
  final String? heroScope;
  final String? Function(Drama drama)? subtitleOf;
  final ExploreCaption Function(Drama drama)? captionOf;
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
    final isle = OperationSkin.isIsle(Theme.of(context));
    final delegate = dramaGridDelegate(
      context,
      width,
      columns: columns,
      showSubtitle: showSubtitle,
      wideCovers: wideCovers,
      titleLines: titleLines,
    );
    final grid = SliverGrid.builder(
      gridDelegate: delegate,
      itemCount: items.length,
      itemBuilder: (context, index) {
        final drama = items[index];
        final caption = showSubtitle ? captionOf?.call(drama) : null;
        final tile = Focus(
          key: ValueKey(drama.id),
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: (_, event) =>
              wrapGridRow(index, delegate.crossAxisCount, items.length, event),
          child: DramaTile(
            drama: drama,
            radius: isle ? IsleTheme.thumbnailRadius : 6,
            coverAspect: _gridAspect(context, wideCovers),
            titleLines: titleLines,
            rank: rankOf?.call(drama),
            watched: watchedOf?.call(drama) ?? false,
            autofocus: autofocus && index == 0,
            showScore: showScore,
            exploreBlur: exploreBlur,
            subtitle: caption?.subtitle ?? subtitleOf?.call(drama),
            badgeText: caption?.badge,
            showSubtitle:
                showSubtitle && (caption?.subtitle.isNotEmpty ?? true),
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
    if (!animateAutoColumns ||
        columns != 0 ||
        AppScope.formFactorOf(context) != FormFactor.window) {
      return grid;
    }
    final count = delegate.crossAxisCount.toDouble();
    return TweenAnimationBuilder<double>(
      tween: Tween(end: count),
      duration: Motion.of(context, Motion.short),
      curve: Motion.enter,
      builder: (_, value, child) => SliverOpacity(
        opacity: 1 - (count - value).abs().clamp(0.0, 1.0) * 0.12,
        sliver: child,
      ),
      child: grid,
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
                        radius: OperationSkin.isPictorial(Theme.of(context))
                            ? PictorialTheme.controlRadius
                            : 999,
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
    required this.layout,
    this.showSubtitle = true,
    this.columns = 0,
    this.titleLines = 1,
  });
  final EdgeInsets padding;
  final ExploreLayout layout;
  final bool showSubtitle;
  final int columns;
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
          final width = math.max(
            0.0,
            constraints.maxWidth - padding.horizontal,
          );
          final fill = Theme.of(context).colorScheme.surfaceContainerHighest;
          final layout = widget.layout;
          if (layout.columnsKey == null) {
            return FadeTransition(
              opacity: _opacity,
              child: ListView.separated(
                primary: false,
                physics: const NeverScrollableScrollPhysics(),
                padding: padding,
                itemCount: constraints.hasBoundedHeight
                    ? (constraints.maxHeight /
                              LibraryLayout.target(context).height)
                          .ceil()
                    : 4,
                separatorBuilder: (_, _) => SizedBox(
                  height: layout == ExploreLayout.textOnly
                      ? _textSpacing
                      : _listSpacing,
                ),
                itemBuilder: (_, _) => _SkeletonTile(
                  fill: fill,
                  layout: layout,
                  width: width,
                  showSubtitle: true,
                  titleLines: 1,
                ),
              ),
            );
          }
          final delegate = dramaGridDelegate(
            context,
            width,
            columns: widget.columns,
            showSubtitle: widget.showSubtitle,
            wideCovers: layout == ExploreLayout.wideGrid,
            waterfall: layout == ExploreLayout.waterfall,
            titleLines: widget.titleLines,
          );
          final rows = constraints.hasBoundedHeight
              ? ((constraints.maxHeight - padding.vertical) /
                        (delegate.mainAxisExtent! + delegate.mainAxisSpacing))
                    .ceil()
                    .clamp(1, 12)
              : 4;
          return FadeTransition(
            opacity: _opacity,
            child: GridView.builder(
              primary: false,
              physics: const NeverScrollableScrollPhysics(),
              padding: padding,
              gridDelegate: delegate,
              itemCount: rows * delegate.crossAxisCount,
              itemBuilder: (context, _) => _SkeletonTile(
                fill: fill,
                layout: layout,
                width: width,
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
    required this.layout,
    required this.width,
    required this.showSubtitle,
    required this.titleLines,
  });
  final Color fill;
  final ExploreLayout layout;
  final double width;
  final bool showSubtitle;
  final int titleLines;

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final textOnly = layout == ExploreLayout.textOnly;
    final list = layout.columnsKey == null;
    final title = list
        ? scaler.scale(16) * (textOnly ? 1.2 : 1.3)
        : scaler.scale(DramaTile.titleStyle(context).fontSize!) * 1.3;
    final subtitle = DramaTile.subtitleHeight(context);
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
    final cover = DecoratedBox(
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(
          DramaCover.radiusFor(theme, isle ? IsleTheme.thumbnailRadius : 12),
        ),
      ),
    );
    final caption = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var line = 0; line < titleLines; line++)
          bar(title, line == 0 ? .9 : .6),
        if (showSubtitle) ...[
          if (titleLines > 0) SizedBox(height: list ? 4 : 2),
          bar(subtitle, .4),
        ],
      ],
    );
    if (textOnly) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: caption,
      );
    }
    if (list && layout != ExploreLayout.list) {
      final portrait = layout == ExploreLayout.listLeft;
      final right = layout == ExploreLayout.listRight;
      final thumbnail = SizedBox(
        width: _sideCoverWidth(width, portrait: portrait),
        child: AspectRatio(
          aspectRatio: portrait ? defaultCoverAspect : listCoverAspect,
          child: cover,
        ),
      );
      return ConstrainedBox(
        constraints: BoxConstraints(
          minHeight: DramaTile.minimumCoverHeight(context),
        ),
        child: Row(
          spacing: 12,
          crossAxisAlignment: portrait
              ? CrossAxisAlignment.start
              : CrossAxisAlignment.center,
          children: [
            if (!right) thumbnail,
            Expanded(child: caption),
            if (right) thumbnail,
          ],
        ),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (list)
          AspectRatio(aspectRatio: listCoverAspect, child: cover)
        else
          Expanded(child: cover),
        if (titleLines > 0 || showSubtitle)
          SizedBox(height: DramaTile.captionGap(context)),
        caption,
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
    required this.captionOf,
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
  final ExploreCaption Function(Drama drama) captionOf;

  @override
  Widget build(BuildContext context) {
    return SliverList.builder(
      itemCount: items.length,
      itemBuilder: (context, index) {
        final drama = items[index];
        return Padding(
          padding: _listGap(index, items.length),
          child: _ListCard(
            key: ValueKey(drama.id),
            drama: drama,
            rank: rankOf?.call(drama),
            watched: watchedOf?.call(drama) ?? false,
            autofocus: autofocus && index == 0,
            showScore: showScore,
            exploreBlur: exploreBlur,
            caption: captionOf(drama),
            onTap: () => onOpen(drama),
            onMore: onMore == null ? null : () => onMore!(drama),
          ),
        );
      },
    );
  }
}

String _cardLabel(Drama drama, ExploreCaption? caption, bool watched) => [
  drama.title,
  if (caption != null) ...[
    if (caption.subtitle.isNotEmpty) caption.subtitle,
    if (caption.badge.isNotEmpty) caption.badge,
  ] else if (drama.badge.isNotEmpty)
    drama.badge
  else if (drama.episodes > 0)
    tr('{0}集', [drama.episodes]),
  if (drama.vip) 'VIP',
  if (watched) tr('已看过'),
].join(tr('，'));

const _listSpacing = 16.0;
const _textSpacing = 2.0;

double _sideCoverWidth(double width, {required bool portrait}) =>
    portrait ? math.min(104.0, width * .25) : math.min(width / 3, 240.0);

EdgeInsets _listGap(int index, int count) =>
    EdgeInsets.only(bottom: index == count - 1 ? 0 : _listSpacing);

class _ListCardAction extends StatelessWidget {
  const _ListCardAction({
    required this.label,
    required this.autofocus,
    required this.onTap,
    required this.onMore,
    required this.child,
    this.radius = 12,
  });

  final String label;
  final bool autofocus;
  final VoidCallback onTap;
  final VoidCallback? onMore;
  final Widget child;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final outlined = isle || OperationSkin.isPictorial(theme);
    final corner = DramaCover.radiusFor(
      theme,
      isle ? IsleTheme.thumbnailRadius : radius,
    );
    final more = desktopPlatform ? null : onMore;
    final action = InkWell(
      autofocus: autofocus,
      onTap: onTap,
      onLongPress: more,
      onSecondaryTap: more,
      borderRadius: BorderRadius.circular(corner),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minHeight: DramaTile.minimumCoverHeight(context),
        ),
        child: child,
      ),
    );
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: outlined ? onTap : null,
      onLongPress: outlined ? more : null,
      child: outlined
          ? FocusRing(radius: corner, offset: 0, scale: 1, child: action)
          : action,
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
    required this.caption,
    this.onMore,
  });

  final Drama drama;
  final bool watched;
  final bool autofocus;
  final bool showScore;
  final bool exploreBlur;
  final VoidCallback onTap;
  final int? rank;
  final ExploreCaption caption;
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    return _ListCardAction(
      label: _cardLabel(drama, caption, watched),
      autofocus: autofocus,
      onTap: onTap,
      onMore: onMore,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(
              DramaCover.radiusFor(theme, isle ? IsleTheme.bannerRadius : 12),
            ),
            child: AspectRatio(
              aspectRatio: listCoverAspect,
              child: DramaCover(
                drama: drama,
                badgeText: caption.badge,
                radius: 0,
                rank: rank,
                showScore: showScore,
                exploreBlur: exploreBlur,
                thumbnail: exploreBlur,
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(
              2,
              DramaTile.captionGap(context),
              2,
              0,
            ),
            child: Text(
              drama.title,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: _listTitleStyle(context, watched),
            ),
          ),
          if (caption.subtitle.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(2, 4, 2, 0),
              child: Text(
                caption.subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: DramaTile.subtitleStyle(context),
              ),
            ),
        ],
      ),
    );
  }
}

TextStyle _listTitleStyle(BuildContext context, bool watched) =>
    DramaTile.titleStyle(context, watched: watched).copyWith(fontSize: 16);

String _compactMeta(Drama drama, ExploreCaption caption) {
  return <String>{
    if (caption.subtitle.isNotEmpty) caption.subtitle,
    if (caption.subtitle.isEmpty && caption.badge.isNotEmpty) caption.badge,
    if (drama.onlineDate.isNotEmpty) drama.onlineDate,
  }.join(' · ');
}

String _sideCoverMeta(
  Drama drama,
  ExploreCaption caption,
  int? rank,
  bool showScore,
) {
  return <String>{
    if (caption.subtitle.isNotEmpty) caption.subtitle,
    if (rank != null) tr('第{0}名', [rank]),
    if (showScore && drama.score.isNotEmpty) '★ ${drama.score}',
    if (caption.badge.isNotEmpty) caption.badge,
    if (drama.vip) 'VIP',
    if (drama.onlineDate.isNotEmpty) drama.onlineDate,
  }.join(' · ');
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
    required this.captionOf,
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
  final ExploreCaption Function(Drama drama) captionOf;

  @override
  Widget build(BuildContext context) {
    return SliverList.builder(
      itemCount: items.length,
      itemBuilder: (context, index) {
        final drama = items[index];
        return Padding(
          padding: _listGap(index, items.length),
          child: _ListLeftCard(
            key: ValueKey(drama.id),
            width: width,
            drama: drama,
            rank: rankOf?.call(drama),
            watched: watchedOf?.call(drama) ?? false,
            autofocus: autofocus && index == 0,
            showScore: showScore,
            exploreBlur: exploreBlur,
            caption: captionOf(drama),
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
    required this.caption,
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
  final ExploreCaption caption;
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    final coverWidth = _sideCoverWidth(width, portrait: true);
    final meta = _sideCoverMeta(drama, caption, rank, showScore);
    return _ListCardAction(
      label: _cardLabel(drama, caption, watched),
      autofocus: autofocus,
      onTap: onTap,
      onMore: onMore,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(
              DramaCover.radiusFor(Theme.of(context), 10),
            ),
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
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  drama.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: _listTitleStyle(context, watched),
                ),
                if (meta.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    meta,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: DramaTile.subtitleStyle(context),
                  ),
                ],
                if (drama.description.isNotEmpty) ...[
                  const SizedBox(height: 5),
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
    required this.captionOf,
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
  final ExploreCaption Function(Drama drama) captionOf;
  final bool coverOnLeft;

  @override
  Widget build(BuildContext context) {
    return SliverList.builder(
      itemCount: items.length,
      itemBuilder: (context, index) {
        final drama = items[index];
        return Padding(
          padding: _listGap(index, items.length),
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
            caption: captionOf(drama),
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
    required this.caption,
    this.onMore,
  });

  final Drama drama;
  final bool watched;
  final bool autofocus;
  final bool showScore;
  final bool exploreBlur;
  final VoidCallback onTap;
  final int? rank;
  final ExploreCaption caption;
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    final meta = _sideCoverMeta(drama, caption, rank, showScore);
    final theme = Theme.of(context);
    final showPlayback =
        OperationSkin.isIsle(theme) || OperationSkin.isPictorial(theme);
    final cover = !coverOnLeft && drama.cover.isEmpty
        ? null
        : SizedBox(
            width: _sideCoverWidth(width, portrait: false),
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
    return _ListCardAction(
      label: _cardLabel(drama, caption, watched),
      autofocus: autofocus,
      onTap: onTap,
      onMore: onMore,
      radius: 10,
      child: Row(
        children: [
          if (coverOnLeft) ?cover,
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(
                left: coverOnLeft ? 12 : 0,
                right: !coverOnLeft && cover != null ? 12 : 0,
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.start,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    drama.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: _listTitleStyle(context, watched),
                  ),
                  if (meta.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      meta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: DramaTile.subtitleStyle(context),
                    ),
                  ],
                  if (drama.description.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      drama.description,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: DramaTile.subtitleStyle(context),
                    ),
                  ],
                  if (showPlayback && cover == null)
                    DramaPlaybackMark(drama: drama, inline: true),
                ],
              ),
            ),
          ),
          if (!coverOnLeft) ?cover,
        ],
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
    required this.captionOf,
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
  final ExploreCaption Function(Drama drama) captionOf;

  @override
  Widget build(BuildContext context) {
    return SliverList.builder(
      itemCount: items.length,
      itemBuilder: (context, index) {
        final drama = items[index];
        return Padding(
          padding: EdgeInsets.only(
            bottom: index == items.length - 1 ? 0 : _textSpacing,
          ),
          child: _TextOnlyCard(
            key: ValueKey(drama.id),
            drama: drama,
            rank: rankOf?.call(drama),
            watched: watchedOf?.call(drama) ?? false,
            autofocus: autofocus && index == 0,
            showScore: showScore,
            exploreBlur: exploreBlur,
            caption: captionOf(drama),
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
    required this.caption,
    this.onMore,
  });

  final Drama drama;
  final bool watched;
  final bool autofocus;
  final bool showScore;
  final bool exploreBlur;
  final VoidCallback onTap;
  final int? rank;
  final ExploreCaption caption;
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    final meta = _compactMeta(drama, caption);
    final theme = Theme.of(context);
    final ruled =
        OperationSkin.isIsle(theme) || OperationSkin.isPictorial(theme);
    final description = drama.description.trim();
    final titleStyle = DramaTile.titleStyle(context, watched: watched);
    final subtitleStyle = DramaTile.subtitleStyle(context);
    return _ListCardAction(
      label: [
        _cardLabel(drama, caption, watched),
        if (description.isNotEmpty) description,
      ].join(tr('，')),
      autofocus: autofocus,
      onTap: onTap,
      onMore: onMore,
      radius: 10,
      child: Container(
        foregroundDecoration: ruled
            ? BoxDecoration(
                border: Border(
                  bottom: BorderSide(color: theme.colorScheme.outlineVariant),
                ),
              )
            : null,
        constraints: const BoxConstraints(minHeight: 44),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 2),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                drama.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: titleStyle.copyWith(fontSize: 16, height: 1.2),
              ),
              if (meta.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  meta,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: subtitleStyle,
                ),
              ],
              if (description.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: subtitleStyle,
                ),
              ],
              if (ruled) DramaPlaybackMark(drama: drama, inline: true),
            ],
          ),
        ),
      ),
    );
  }
}

class SliverWaterfall extends StatelessWidget {
  const SliverWaterfall({
    super.key,
    required this.width,
    this.columns = 0,
    required this.itemCount,
    required this.estimateHeight,
    required this.itemBuilder,
  });

  final double width;
  final int columns;
  final int itemCount;
  final double Function(BuildContext context, int index, double width)
  estimateHeight;
  final Widget Function(BuildContext context, int index, double width)
  itemBuilder;

  static (int, double) layout(BuildContext context, double width, int columns) {
    final count = columns >= 2 && columns <= 8
        ? columns
        : (width / 180).floor().clamp(2, 6);
    return _fitColumns(context, width, count, IsleTheme.posterGap);
  }

  static double tileWidth(double width, int columns, double spacing) =>
      math.max(0.0, width - spacing * (columns - 1)) / columns;

  static int _shortestColumn(List<double> heights) {
    var target = 0;
    for (var column = 1; column < heights.length; column++) {
      if (heights[column] < heights[target]) target = column;
    }
    return target;
  }

  @override
  Widget build(BuildContext context) {
    final (columns, spacing) = layout(context, width, this.columns);
    final columnWidth = tileWidth(width, columns, spacing);
    final buckets = List.generate(columns, (_) => <int>[]);
    final heights = List.filled(columns, 0.0);
    for (var index = 0; index < itemCount; index++) {
      final target = _shortestColumn(heights);
      buckets[target].add(index);
      heights[target] += estimateHeight(context, index, columnWidth) + spacing;
    }

    return SliverCrossAxisGroup(
      slivers: [
        for (var column = 0; column < columns; column++) ...[
          if (column > 0)
            SliverConstrainedCrossAxis(
              maxExtent: spacing,
              sliver: const SliverToBoxAdapter(child: SizedBox.shrink()),
            ),
          SliverList.builder(
            itemCount: buckets[column].length,
            itemBuilder: (context, row) {
              final child = itemBuilder(
                context,
                buckets[column][row],
                columnWidth,
              );
              return Padding(
                key: child.key,
                padding: EdgeInsets.only(bottom: spacing),
                child: child,
              );
            },
          ),
        ],
      ],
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
    required this.captionOf,
    this.columns = 0,
    this.showSubtitle = true,
    this.titleLines,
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
  final ExploreCaption Function(Drama drama) captionOf;
  final bool showSubtitle;

  /// 自定义列数；0 表示自动。
  final int columns;

  /// 自定义标题行数；null 表示自动，0 表示隐藏。
  final int? titleLines;

  static int? _resolveTitleLines(int? titleLines) => switch (titleLines) {
    final int lines
        when lines >= 0 && lines <= ExploreLayout.maxManualTitleLines =>
      lines,
    _ => null,
  };

  static double _captionExtent(
    BuildContext context,
    Drama drama,
    double colWidth,
    bool showSubtitle,
    int? titleLines,
    bool watched,
  ) {
    final lines =
        _resolveTitleLines(titleLines) ?? ExploreLayout.maxAutoTitleLines;
    final title = lines > 0
        ? DramaTile.titleHeight(
            context,
            drama.title,
            colWidth,
            lines,
            watched: watched,
          )
        : 0.0;
    final subtitle = showSubtitle ? DramaTile.subtitleHeight(context) : 0.0;
    return (lines > 0 || showSubtitle ? DramaTile.captionGap(context) : 0) +
        title +
        (lines > 0 && showSubtitle ? 2 : 0) +
        subtitle;
  }

  static double _coverHeight(
    BuildContext context,
    Drama drama,
    double columnWidth,
  ) {
    final aspect = CoverAspectCache.of(drama.id) ?? waterfallCoverAspect;
    return math.max(
      DramaTile.minimumCoverHeight(context),
      columnWidth / aspect,
    );
  }

  static int capacityFor(
    BuildContext context,
    double width,
    int columns,
    double height,
    List<Drama> sample,
    bool showSubtitle,
    int? titleLines,
    ExploreCaption Function(Drama) captionOf,
    bool Function(Drama) watchedOf,
  ) {
    final (count, gap) = SliverWaterfall.layout(context, width, columns);
    final columnWidth = SliverWaterfall.tileWidth(width, count, gap);
    final extents = [
      for (final drama in sample)
        _coverHeight(context, drama, columnWidth) +
            _captionExtent(
              context,
              drama,
              columnWidth,
              showSubtitle && captionOf(drama).subtitle.isNotEmpty,
              titleLines,
              watchedOf(drama),
            ) +
            gap,
    ];
    final fallback = extents.isEmpty
        ? DramaTile.extentFor(
                context,
                columnWidth,
                coverAspect: waterfallCoverAspect,
                showSubtitle: showSubtitle,
                titleLines: _resolveTitleLines(titleLines) ?? 1,
              ) +
              gap
        : extents.reduce((a, b) => a + b) / extents.length;
    final heights = List.filled(count, 0.0);
    var capacity = 0;
    while (true) {
      final column = SliverWaterfall._shortestColumn(heights);
      if (heights[column] >= height && capacity > 0) return capacity;
      heights[column] += capacity < extents.length
          ? extents[capacity]
          : math.max(fallback, 1);
      capacity++;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SliverToBoxAdapter(child: SizedBox());
    final captions = showSubtitle
        ? items.map(captionOf).toList(growable: false)
        : null;
    final (count, gap) = SliverWaterfall.layout(context, width, columns);
    final columnWidth = SliverWaterfall.tileWidth(width, count, gap);
    final captionHeights = [
      for (var i = 0; i < items.length; i++)
        _captionExtent(
          context,
          items[i],
          columnWidth,
          captions?[i].subtitle.isNotEmpty ?? false,
          titleLines,
          watchedOf?.call(items[i]) ?? false,
        ),
    ];
    // 封面真实比例是解码后才知道的，监听缓存变化重排一次。
    return CoverAspectBuilder(
      dramaIds: items.map((drama) => drama.id),
      builder: (context) => SliverWaterfall(
        width: width,
        columns: columns,
        itemCount: items.length,
        estimateHeight: (context, index, columnWidth) =>
            _coverHeight(context, items[index], columnWidth) +
            captionHeights[index],
        itemBuilder: (context, index, _) {
          final drama = items[index];
          return _WaterfallCard(
            key: ValueKey(drama.id),
            drama: drama,
            rank: rankOf?.call(drama),
            watched: watchedOf?.call(drama) ?? false,
            autofocus: autofocus && index == 0,
            showScore: showScore,
            exploreBlur: exploreBlur,
            caption: captions?[index],
            titleLines: _resolveTitleLines(titleLines),
            onTap: () => onOpen(drama),
            onMore: onMore == null ? null : () => onMore!(drama),
          );
        },
      ),
    );
  }
}

class _WaterfallCard extends StatelessWidget {
  const _WaterfallCard({
    super.key,
    required this.drama,
    required this.watched,
    required this.autofocus,
    required this.showScore,
    required this.exploreBlur,
    required this.onTap,
    required this.titleLines,
    this.rank,
    this.caption,
    this.onMore,
  });

  final Drama drama;
  final bool watched;
  final bool autofocus;
  final bool showScore;
  final bool exploreBlur;
  final VoidCallback onTap;
  final int? rank;
  final ExploreCaption? caption;
  final int? titleLines;
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    return _ListCardAction(
      label: _cardLabel(drama, caption, watched),
      autofocus: autofocus,
      onTap: onTap,
      onMore: onMore,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(
              DramaCover.radiusFor(Theme.of(context), 10),
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: DramaTile.minimumCoverHeight(context),
              ),
              child: AspectRatio(
                aspectRatio:
                    CoverAspectCache.of(drama.id) ?? waterfallCoverAspect,
                child: DramaCover(
                  drama: drama,
                  badgeText: caption?.badge,
                  radius: 0,
                  rank: rank,
                  showScore: showScore,
                  exploreBlur: exploreBlur,
                  thumbnail: exploreBlur,
                ),
              ),
            ),
          ),
          if (titleLines != 0)
            Padding(
              padding: EdgeInsets.fromLTRB(
                2,
                DramaTile.captionGap(context),
                2,
                0,
              ),
              child: Text(
                drama.title,
                maxLines: titleLines ?? ExploreLayout.maxAutoTitleLines,
                overflow: TextOverflow.ellipsis,
                style: DramaTile.titleStyle(context, watched: watched),
              ),
            ),
          if (caption case final value? when value.subtitle.isNotEmpty)
            Padding(
              padding: EdgeInsets.fromLTRB(
                2,
                titleLines == 0 ? DramaTile.captionGap(context) : 2,
                2,
                0,
              ),
              child: SizedBox(
                height: DramaTile.subtitleHeight(context),
                child: Text(
                  value.subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DramaTile.subtitleStyle(context),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
