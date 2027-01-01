import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../episode_routes.dart';
import '../theme/isle_theme.dart';
import '../theme/motion.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../widgets/cover_image.dart';
import '../widgets/focus_ring.dart';

double episodeChoiceHeight(BuildContext context) => math.max(
  IsleTheme.touchTarget.height,
  MediaQuery.textScalerOf(context).scale(14) * 1.5 + 14,
);

class IsleEpisodeChoice extends StatelessWidget {
  const IsleEpisodeChoice({
    super.key,
    required this.label,
    required this.selected,
    required this.onPressed,
    this.playing = false,
    this.route = false,
  });

  final String label;
  final bool selected;
  final bool playing;
  final bool route;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final title = playing ? tr('{0} · 正在播放', [label]) : label;
    return Semantics(
      selected: selected,
      hint: route && selected ? tr('正在浏览') : null,
      child: TextButton(
        onPressed: onPressed,
        style: TextButton.styleFrom(
          minimumSize: IsleTheme.touchTarget,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          foregroundColor: selected
              ? colors.onPrimaryContainer
              : colors.onSurfaceVariant,
          backgroundColor: selected ? colors.primaryContainer : null,
          overlayColor: IsleTheme.overlayInk(theme),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          textStyle: TextStyle(
            fontSize: 14,
            height: 1.3,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(IsleTheme.thumbnailRadius),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 4,
          children: [
            if (selected) const Icon(Icons.check_rounded, size: 16),
            if (playing) const Icon(Icons.equalizer_rounded, size: 16),
            Flexible(
              child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ],
        ),
      ),
    );
  }
}

class IsleEpisodeRoutes extends StatefulWidget {
  const IsleEpisodeRoutes({
    super.key,
    required this.routes,
    required this.selected,
    required this.playing,
    required this.onPick,
    this.showCounts = false,
    this.inset = 0,
  });

  final List<EpisodeRoute> routes;
  final String selected;
  final int? playing;
  final ValueChanged<String>? onPick;
  final bool showCounts;
  final double inset;

  @override
  State<IsleEpisodeRoutes> createState() => _IsleEpisodeRoutesState();
}

class _IsleEpisodeRoutesState extends State<IsleEpisodeRoutes> {
  final _keys = <String, GlobalKey>{};

  @override
  void initState() {
    super.initState();
    _reveal();
  }

  void _reveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final target = _keys[widget.selected]?.currentContext;
      if (target == null) return;
      final position = Scrollable.of(target, axis: Axis.horizontal).position;
      position.ensureVisible(target.findRenderObject()!, alignment: .5);
    });
  }

  @override
  void didUpdateWidget(IsleEpisodeRoutes oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected != oldWidget.selected) _reveal();
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollMetricsNotification>(
        onNotification: (notification) {
          if (notification.depth == 0) _reveal();
          return false;
        },
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.fromLTRB(widget.inset, 6, widget.inset, 0),
          child: Row(
            spacing: 6,
            children: [
              for (final route in widget.routes)
                IsleEpisodeChoice(
                  key: _keys.putIfAbsent(route.name, GlobalKey.new),
                  label: widget.showCounts
                      ? '${route.name} ${route.entries.length}'
                      : route.name,
                  selected: widget.selected == route.name,
                  playing:
                      widget.playing != null &&
                      route.entries.any(
                        (entry) => entry.index == widget.playing,
                      ),
                  route: true,
                  onPressed: widget.onPick == null
                      ? null
                      : () => widget.onPick!(route.name),
                ),
            ],
          ),
        ),
      );
}

class IsleEpisodeRanges extends StatefulWidget {
  const IsleEpisodeRanges({
    super.key,
    required this.count,
    required this.selected,
    required this.label,
    required this.onPick,
    this.inset = 0,
  });

  final int count;
  final int selected;
  final String Function(int) label;
  final ValueChanged<int> onPick;
  final double inset;

  @override
  State<IsleEpisodeRanges> createState() => _IsleEpisodeRangesState();
}

class _IsleEpisodeRangesState extends State<IsleEpisodeRanges> {
  final _scroll = ScrollController(keepScrollOffset: false);
  double _extent = 0;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(IsleEpisodeRanges oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected ||
        oldWidget.count != widget.count) {
      _reveal(animate: true);
    }
  }

  void _reveal({bool animate = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final position = _scroll.position;
      final start = widget.selected * _extent;
      final width = position.viewportDimension - widget.inset * 2;
      if (position.pixels <= start &&
          start + _extent <= position.pixels + width) {
        return;
      }
      final target = (start - (width - _extent) / 2).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if (animate && !Motion.reduced(context)) {
        _scroll.animateTo(
          target,
          duration: Motion.medium,
          curve: Motion.standard,
        );
      } else {
        _scroll.jumpTo(target);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final length = math.max(
      widget.label(0).length,
      widget.label(widget.count - 1).length,
    );
    final extent =
        MediaQuery.textScalerOf(context).scale(14) * length * .68 + 50;
    if (_extent != extent) {
      _extent = extent;
      _reveal();
    }
    return SizedBox(
      height: episodeChoiceHeight(context),
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: (notification) {
          if (notification.depth == 0) _reveal();
          return false;
        },
        child: ListView.builder(
          controller: _scroll,
          padding: EdgeInsets.symmetric(horizontal: widget.inset),
          scrollDirection: Axis.horizontal,
          itemExtent: extent,
          itemCount: widget.count,
          itemBuilder: (context, index) => Padding(
            padding: const EdgeInsetsDirectional.only(end: 6),
            child: IsleEpisodeChoice(
              label: widget.label(index),
              selected: index == widget.selected,
              onPressed: () => widget.onPick(index),
            ),
          ),
        ),
      ),
    );
  }
}

double isleEpisodeHeight(BuildContext context, {required bool twoLines}) {
  final scaler = MediaQuery.textScalerOf(context);
  final labelHeight = twoLines
      ? scaler.scale(13) * 2.4
      : scaler.scale(16) * 1.2;
  return math.max(
    48,
    labelHeight + math.max(16, scaler.scale(10) * 1.2 + 4) + 10,
  );
}

class IsleEpisodeTile extends StatelessWidget {
  const IsleEpisodeTile({
    super.key,
    required this.label,
    required this.fullLabel,
    required this.singleColumn,
    required this.twoLines,
    required this.vip,
    required this.current,
    required this.playing,
    required this.watched,
    required this.onPressed,
    this.progress,
    this.checked,
    this.downloaded = false,
    this.downloading = false,
    this.locked = false,
  });

  final String label;
  final String fullLabel;
  final bool singleColumn;
  final bool twoLines;
  final bool vip;
  final bool current;
  final bool playing;
  final bool watched;
  final VoidCallback? onPressed;
  final double? progress;
  final bool? checked;
  final bool downloaded;
  final bool downloading;
  final bool locked;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final pictorial = OperationSkin.isPictorial(theme);
    final selected = checked == true && !locked;
    final active = current && checked == null;
    final (currentFill, currentText) = pictorial
        ? (colors.primaryContainer, colors.onPrimaryContainer)
        : IsleTheme.selectedControl(colors);
    final highlighted = selected || active;
    final foreground = active
        ? currentText
        : selected
        ? colors.onPrimaryContainer
        : watched || locked
        ? colors.onSurfaceVariant
        : colors.onSurface;
    final progressColor = active ? foreground : colors.primary;
    final marker = downloaded
        ? Icons.check_rounded
        : downloading
        ? Icons.arrow_downward_rounded
        : locked
        ? Icons.lock_outline_rounded
        : selected
        ? Icons.check_circle_rounded
        : null;
    final description = [
      fullLabel,
      if (vip) 'VIP',
      if (playing) tr('正在播放') else if (current) tr('当前'),
      if (downloaded) tr('已下载') else if (downloading) tr('下载中'),
      if (locked) tr('已锁定'),
    ].join(tr('，'));
    final radius = pictorial
        ? PictorialTheme.controlRadius
        : IsleTheme.thumbnailRadius;
    final hasBadges = marker != null || current || vip;
    return Semantics(
      button: true,
      enabled: onPressed != null,
      selected: checked == null ? current : null,
      checked: checked == null ? null : selected,
      label: description,
      onTap: onPressed,
      excludeSemantics: true,
      child: Tooltip(
        message: description,
        excludeFromSemantics: true,
        child: FocusRing(
          radius: radius,
          child: Material(
            color: active
                ? currentFill
                : selected
                ? colors.primaryContainer
                : pictorial
                ? colors.surfaceContainer
                : colors.surfaceContainerHigh,
            borderRadius: pictorial ? null : BorderRadius.circular(radius),
            shape: pictorial
                ? RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(radius),
                    side: highlighted
                        ? BorderSide(color: colors.primary, width: 1.5)
                        : BorderSide(color: colors.outlineVariant),
                  )
                : null,
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onPressed,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      singleColumn ? 12 : 4,
                      hasBadges
                          ? math.max(
                              16,
                              MediaQuery.textScalerOf(context).scale(10) * 1.2 +
                                  4,
                            )
                          : 8,
                      singleColumn ? 12 : 4,
                      8,
                    ),
                    child: Align(
                      alignment: singleColumn
                          ? AlignmentDirectional.centerStart
                          : Alignment.center,
                      child: Text(
                        label,
                        maxLines: twoLines ? 2 : 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: singleColumn
                            ? TextAlign.start
                            : TextAlign.center,
                        style: TextStyle(
                          fontSize: twoLines ? 13 : 16,
                          height: 1.2,
                          fontWeight: highlighted
                              ? FontWeight.w700
                              : FontWeight.w500,
                          color: foreground,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ),
                  if (hasBadges)
                    Positioned(
                      left: 5,
                      right: 5,
                      top: 3,
                      child: Row(
                        children: [
                          if (marker != null)
                            Icon(marker, size: 14, color: foreground),
                          if (current)
                            Icon(
                              playing
                                  ? Icons.equalizer_rounded
                                  : Icons.history_rounded,
                              size: 14,
                              color: progressColor,
                            ),
                          if (vip)
                            Expanded(
                              child: Align(
                                alignment: Alignment.centerRight,
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      color: vipGold,
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: const Padding(
                                      padding: EdgeInsets.symmetric(
                                        horizontal: 3,
                                      ),
                                      child: Text(
                                        'VIP',
                                        style: TextStyle(
                                          fontSize: 10,
                                          height: 1.2,
                                          fontWeight: FontWeight.w800,
                                          color: onVipGold,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  if (current && progress != null)
                    Positioned(
                      left: 7,
                      right: 7,
                      bottom: 4,
                      child: LinearProgressIndicator(
                        value: progress!.clamp(0.0, 1.0),
                        color: progressColor,
                        backgroundColor: progressColor.withValues(alpha: .20),
                        minHeight: 3,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
