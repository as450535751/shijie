import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../theme/isle_theme.dart';
import '../theme/motion.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../widgets/choice_panel.dart';
import '../widgets/focus_ring.dart';
import 'detail_access.dart';

class SeasonStrip extends StatefulWidget {
  const SeasonStrip({
    super.key,
    required this.seasons,
    required this.current,
    required this.store,
    required this.metaSize,
    required this.tagSize,
    required this.sectionSize,
    required this.currentStatus,
    required this.collapsed,
    required this.onSelected,
  });
  final bool collapsed;
  final List<DramaSeason> seasons;
  final String current;
  final LocalStore store;
  final double metaSize, tagSize, sectionSize;
  final String currentStatus;
  final ValueChanged<DramaSeason> onSelected;

  @override
  State<SeasonStrip> createState() => _SeasonStripState();
}

class _SeasonStripState extends State<SeasonStrip> {
  static const _cardWidth = 116.0;
  static const _gap = 8.0;
  final _scroll = ScrollController();
  double _width = _cardWidth;

  double _height(BuildContext context) {
    final theme = Theme.of(context);
    if (!OperationSkin.isIsle(theme) && !OperationSkin.isPictorial(theme)) {
      return 82;
    }
    final scaler = MediaQuery.textScalerOf(context);
    return math.max(
      82,
      24 +
          1.5 *
              (scaler.scale(widget.metaSize) +
                  scaler.scale(widget.tagSize) +
                  scaler.scale(widget.tagSize * .85)),
    );
  }

  @override
  void initState() {
    super.initState();
    _reveal(animate: false);
  }

  @override
  void didUpdateWidget(SeasonStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.current != widget.current ||
        oldWidget.collapsed != widget.collapsed) {
      _reveal(animate: true);
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _reveal({required bool animate}) {
    final index = widget.seasons.indexWhere(
      (season) => season.drama.id == widget.current,
    );
    if (index < 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final offset =
          (index * (_width + _gap) -
                  (_scroll.position.viewportDimension - _width) / 2 +
                  12)
              .clamp(0.0, _scroll.position.maxScrollExtent);
      if (animate && !Motion.reduced(context)) {
        _scroll.animateTo(
          offset,
          duration: Motion.medium,
          curve: Curves.easeOut,
        );
      } else {
        _scroll.jumpTo(offset);
      }
    });
  }

  String _status(DramaSeason season, bool selected) {
    if (selected) return widget.currentStatus;
    final watched = widget.store.watched(season.drama.id);
    if (watched != null && !watched.finished) {
      return tr('看至第{0}集', [watched.episode]);
    }
    if (season.upcoming) return tr('待上线');
    return season.drama.episodes > 0
        ? tr('共 {0} 集', [season.drama.episodes])
        : '';
  }

  void _openMenu() {
    final store = widget.store;
    final epoch = store.profileEpoch;
    final current = widget.current;
    final source = widget.seasons
        .where((season) => season.drama.id == current)
        .firstOrNull
        ?.drama
        .source;
    bool allowed() =>
        mounted &&
        widget.current == current &&
        store.profileEpoch == epoch &&
        !store.locked &&
        (source == null || store.allowsSource(source));
    unawaited(
      showAnchoredPanel<void>(
        context: context,
        width: context.size!.width,
        builder: (_) => DetailAccess(
          store: store,
          allowed: allowed,
          builder: (context) => GridView.builder(
            shrinkWrap: true,
            padding: const EdgeInsets.all(12),
            itemCount: widget.seasons.length,
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: math.max(150, _width),
              mainAxisExtent: _height(context),
              mainAxisSpacing: _gap,
              crossAxisSpacing: _gap,
            ),
            itemBuilder: (menu, index) {
              if (!allowed() || index >= widget.seasons.length) {
                return const SizedBox.shrink();
              }
              return _card(menu, widget.seasons[index], (season) {
                if (!allowed() || !store.allowsSource(season.drama.source)) {
                  return;
                }
                Navigator.pop(menu);
                widget.onSelected(season);
              });
            },
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final pictorial = OperationSkin.isPictorial(theme);
    final adaptive = OperationSkin.isIsle(theme) || pictorial;
    final radius = BorderRadius.circular(
      pictorial
          ? PictorialTheme.groupRadius
          : adaptive
          ? IsleTheme.groupRadius
          : 16,
    );
    final title = TextStyle(
      fontSize: widget.sectionSize,
      fontWeight: FontWeight.w700,
    );
    final background = adaptive
        ? colors.surfaceContainer
        : colors.surfaceContainerHighest.withValues(alpha: .55);
    final width = adaptive
        ? math.max(
            124.0,
            MediaQuery.textScalerOf(context).scale(widget.tagSize) * 8 + 20,
          )
        : _cardWidth;
    if (_width != width) {
      _width = width;
      _reveal(animate: false);
    }
    final currentLabel = widget.seasons
        .where((season) => season.drama.id == widget.current)
        .firstOrNull
        ?.label;
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 10,
      children: [
        if (adaptive)
          Row(
            spacing: 8,
            children: [
              Expanded(
                child: Wrap(
                  spacing: 10,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      tr('系列多季'),
                      style: pictorial ? PictorialTheme.heading(title) : title,
                    ),
                    Text(
                      tr('共 {0} 季', [widget.seasons.length]),
                      style: theme.textTheme.bodySmall,
                    ),
                    if (widget.collapsed && currentLabel != null)
                      Text(
                        currentLabel,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: colors.primary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
              ),
              if (widget.collapsed)
                Icon(Icons.expand_more_rounded, color: colors.primary)
              else
                Tooltip(
                  message: tr('左右滑动切换'),
                  child: Icon(
                    Icons.swipe_outlined,
                    color: colors.onSurfaceVariant,
                    size: 18,
                  ),
                ),
            ],
          )
        else
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                Icon(Icons.layers_rounded, size: 16, color: colors.primary),
                const SizedBox(width: 6),
                Text(
                  tr('系列多季'),
                  style: TextStyle(
                    fontSize: widget.sectionSize,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: colors.primary.withValues(alpha: .16),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    tr('共 {0} 季', [widget.seasons.length]),
                    style: TextStyle(
                      fontSize: widget.tagSize,
                      color: colors.primary,
                    ),
                  ),
                ),
                const Spacer(),
                if (widget.collapsed) ...[
                  if (currentLabel != null)
                    Text(
                      currentLabel,
                      style: TextStyle(
                        fontSize: widget.tagSize,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  Icon(
                    Icons.expand_more_rounded,
                    size: 20,
                    color: colors.onSurfaceVariant,
                  ),
                ] else
                  Text(
                    tr('左右滑动切换'),
                    style: TextStyle(
                      fontSize: widget.tagSize,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
        if (!widget.collapsed)
          SizedBox(
            height: _height(context) + 8,
            child: ListView.separated(
              controller: _scroll,
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.symmetric(
                horizontal: adaptive ? 0 : 12,
                vertical: 4,
              ),
              itemCount: widget.seasons.length,
              separatorBuilder: (_, _) => const SizedBox(width: _gap),
              itemBuilder: (context, index) =>
                  _card(context, widget.seasons[index], widget.onSelected),
            ),
          ),
      ],
    );
    if (widget.collapsed) {
      return Material(
        color: background,
        borderRadius: radius,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: _openMenu,
          child: Padding(
            padding: adaptive
                ? const EdgeInsets.symmetric(horizontal: 10, vertical: 12)
                : const EdgeInsets.fromLTRB(4, 10, 4, 10),
            child: content,
          ),
        ),
      );
    }
    return Container(
      padding: adaptive
          ? const EdgeInsets.symmetric(vertical: 8)
          : const EdgeInsets.fromLTRB(4, 10, 4, 12),
      decoration: BoxDecoration(color: background, borderRadius: radius),
      child: content,
    );
  }

  Widget _card(
    BuildContext context,
    DramaSeason season,
    ValueChanged<DramaSeason> onSelected,
  ) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final pictorial = OperationSkin.isPictorial(theme);
    final adaptive = OperationSkin.isIsle(theme) || pictorial;
    final radius = pictorial ? PictorialTheme.controlRadius : 12.0;
    final selected = season.drama.id == widget.current;
    final foreground = selected ? colors.onPrimaryContainer : colors.onSurface;
    final muted = selected && pictorial
        ? colors.onPrimaryContainer
        : selected && !adaptive
        ? colors.onPrimaryContainer.withValues(alpha: .8)
        : colors.onSurfaceVariant;
    final status = _status(season, selected);
    final online = season.onlineLabel;
    return Semantics(
      selected: selected,
      child: FocusRing(
        radius: radius,
        child: Material(
          color: selected
              ? colors.primaryContainer
              : adaptive
              ? colors.surfaceContainerHigh
              : colors.surfaceContainer,
          borderRadius: BorderRadius.circular(radius),
          child: InkWell(
            borderRadius: BorderRadius.circular(radius),
            onTap: selected || !widget.store.allowsSource(season.drama.source)
                ? null
                : () => onSelected(season),
            child: Container(
              width: _width,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                spacing: 3,
                children: [
                  Row(
                    spacing: 4,
                    children: [
                      Flexible(
                        child: Text(
                          season.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: widget.metaSize,
                            fontWeight: FontWeight.w700,
                            color: foreground,
                          ),
                        ),
                      ),
                      if (selected && adaptive)
                        Icon(
                          Icons.check_circle_rounded,
                          size: 16,
                          color: foreground,
                        )
                      else if (selected)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: colors.onPrimaryContainer.withValues(
                              alpha: .14,
                            ),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            tr('当前'),
                            style: TextStyle(
                              fontSize: widget.tagSize * .85,
                              color: colors.onPrimaryContainer,
                            ),
                          ),
                        ),
                    ],
                  ),
                  if (status.isNotEmpty)
                    Text(
                      status,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: widget.tagSize, color: muted),
                    ),
                  if (online != null)
                    Text(
                      online,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: widget.tagSize * .85,
                        color: adaptive ? muted : muted.withValues(alpha: .7),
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
