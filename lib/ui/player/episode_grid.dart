import 'dart:async';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../episode_download_selection.dart';
import '../../episode_routes.dart';
import '../../models.dart';
import '../../playback_session.dart';
import '../detail/isle_episode_controls.dart';
import '../theme/motion.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../widgets/cover_image.dart';
import 'player_surface.dart' show PlaybackProgressBuilder;

const _cellHeight = 48.0;
const _descriptiveCellHeight = 52.0;
const _cellGap = 8.0;
const _listTop = 14.0;

class EpisodeGrid extends StatefulWidget {
  const EpisodeGrid({
    super.key,
    required this.episodes,
    required this.current,
    required this.onPick,
    this.selection,
    this.selectionEnabled = true,
    this.showPlayingRoute = true,
    this.onSelectionChanged,
    this.touch = false,
    this.singleColumn = false,
    this.header,
    this.onRoutePicked,
    this.downloaded = const {},
    this.downloading = const {},
    this.minCellWidth,
    this.inset = 16,
    this.currentProgress,
    this.playback,
  });
  final List<Episode> episodes;
  final int current;
  final EpisodeDownloadSelection? selection;
  final bool selectionEnabled;
  final bool showPlayingRoute;
  final VoidCallback? onSelectionChanged;
  final ValueChanged<int> onPick;
  final bool touch;
  final bool singleColumn;
  final Widget? header;
  final ValueChanged<String>? onRoutePicked;
  final Set<int> downloaded;
  final Set<int> downloading;
  final double? minCellWidth;
  final double inset;
  final double? currentProgress;
  final PlaybackSession? playback;

  @override
  State<EpisodeGrid> createState() => _EpisodeGridState();
}

class _EpisodeGridState extends State<EpisodeGrid> {
  final _scroll = ScrollController();
  final _headerKey = GlobalKey();
  final _rangeBarKey = GlobalKey();
  int _activeRange = 0;
  static const _rangeSize = 30;
  bool? _dragAdds;
  int _dragAnchor = 0;
  Set<int> _dragBase = const {};
  Offset? _dragPoint;
  Timer? _autoScroll;
  double _gridWidth = 0;
  int _columns = 5;
  double _activeCellHeight = _cellHeight;
  int _revealed = -1;
  String _selectedRoute = '';
  double _lastStart = 0;

  List<Episode> get _episodes => widget.episodes;
  bool get _canSelect => widget.selection != null && widget.selectionEnabled;
  bool _locked(int index) =>
      widget.downloaded.contains(index) ||
      widget.downloading.contains(index) ||
      (widget.selection?.locked(index) ?? false);

  Widget _currentTile(int index, Widget Function(double?) tile) {
    final session = widget.playback;
    if (session == null) return tile(widget.currentProgress);
    if (!widget.showPlayingRoute || widget.selection != null) return tile(null);
    final player = session.player;
    return PlaybackProgressBuilder(
      key: ValueKey(index),
      player: player,
      listenBuffer: false,
      minInterval: const Duration(seconds: 1),
      builder: (_) {
        if (!session.usable ||
            !session.ready ||
            session.switchingSeason ||
            session.index != index ||
            !identical(session.player, player) ||
            !identical(session.detail.episodes, widget.episodes)) {
          return tile(null);
        }
        final state = player.state;
        final duration = state.duration.inMilliseconds;
        return tile(
          duration > 0 ? state.position.inMilliseconds / duration : null,
        );
      },
    );
  }

  (List<EpisodeRoute>, String, List<RouteEntry>) _resolveEntries() {
    final routes = widget.selection?.routes ?? extractDetailRoutes(_episodes);
    if (routes.length < 2) {
      return (
        const [],
        '',
        [
          for (var i = 0; i < _episodes.length; i++)
            (
              episode: _episodes[i],
              index: i,
              label: episodeLabelWithoutRoute(
                _episodes[i].title,
                _episodes[i].number,
              ),
            ),
        ],
      );
    }
    var routeName = widget.selection?.routeName ?? _selectedRoute;
    if (!routes.any((r) => r.name == routeName)) {
      final matched = routes
          .where((r) => r.entries.any((e) => e.index == widget.current))
          .firstOrNull;
      routeName = (matched ?? routes.first).name;
    }
    final active = routes.firstWhere((r) => r.name == routeName);
    return (routes, active.name, active.entries);
  }

  @override
  void didUpdateWidget(EpisodeGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_canSelect ||
        oldWidget.selection != widget.selection ||
        oldWidget.singleColumn != widget.singleColumn) {
      _dragEnd();
    }
    if (oldWidget.singleColumn != widget.singleColumn) _revealed = -1;
    if (!identical(oldWidget.episodes, widget.episodes)) {
      _selectedRoute = '';
      _revealed = -1;
      _activeRange = 0;
    }
    if (oldWidget.current != widget.current && widget.onRoutePicked != null) {
      _selectedRoute = '';
    }
  }

  @override
  void dispose() {
    _autoScroll?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  double get _top =>
      _listTop + (_headerKey.currentContext?.size?.height ?? 0) + _rangeHeight;

  double get _rangeHeight => _rangeBarKey.currentContext?.size?.height ?? 0;

  double get _rowExtent => _activeCellHeight + _cellGap;

  double get _cellWidth =>
      (_gridWidth - widget.inset * 2 - _cellGap * (_columns - 1)) / _columns;

  int? _hit(Offset point, {bool exact = false}) {
    final (_, _, entries) = _resolveEntries();
    if (entries.isEmpty || !_scroll.hasClients || _cellWidth <= 0) return null;
    if (exact && point.dy < _rangeHeight) return null;
    final pitch = _cellWidth + _cellGap;
    final x = point.dx - widget.inset;
    final y = point.dy + _scroll.offset - _top;
    if (exact &&
        (x < 0 ||
            y < 0 ||
            x >= pitch * _columns ||
            x % pitch > _cellWidth ||
            y % _rowExtent > _activeCellHeight)) {
      return null;
    }
    final rows = (entries.length / _columns).ceil();
    final column = (x / pitch).floor().clamp(0, _columns - 1);
    final row = (y / _rowExtent).floor().clamp(0, rows - 1);
    final pos = row * _columns + column;
    if (pos < entries.length) return entries[pos].index;
    return exact ? null : entries.last.index;
  }

  void _mark(int index) {
    final adds = _dragAdds;
    final selection = widget.selection;
    if (adds == null || selection == null || !_canSelect) return;
    final first = index < _dragAnchor ? index : _dragAnchor;
    final last = index < _dragAnchor ? _dragAnchor : index;
    selection.selectRange(first, last, _dragBase, add: adds);
    widget.onSelectionChanged?.call();
  }

  void _toggle(int index) {
    if (!_canSelect || _locked(index)) return;
    widget.selection?.toggle(index);
    widget.onSelectionChanged?.call();
  }

  void _dragStart(Offset point) {
    final selection = widget.selection!;
    final index = _hit(point, exact: true);
    if (index == null || _locked(index)) return;
    _dragAdds = !selection.contains(index);
    _dragAnchor = index;
    _dragBase = selection.selectedIndexes.toSet();
    _dragPoint = point;
    _mark(index);
  }

  void _dragMove(Offset point) {
    if (_dragAdds == null) return;
    _dragPoint = point;
    final index = _hit(point);
    if (index != null) _mark(index);
    if (_edgeSpeed(point.dy) != 0) {
      _autoScroll ??= Timer.periodic(
        const Duration(milliseconds: 16),
        (_) => _autoScrollTick(),
      );
    }
  }

  void _dragEnd() {
    _dragAdds = null;
    _dragPoint = null;
    _autoScroll?.cancel();
    _autoScroll = null;
  }

  double _edgeSpeed(double y) {
    if (!_scroll.hasClients) return 0;
    final height = _scroll.position.viewportDimension;
    if (height <= 0) return 0;
    final zone = min(64.0, height / 2);
    final bottom = height - zone;
    final depth = y < zone
        ? y - zone
        : y > bottom
        ? y - bottom
        : 0.0;
    if (depth == 0) return 0;
    final t = (depth.abs() / zone).clamp(0.0, 2.0) / 2;
    return depth.sign * (120 + 1700 * t * t);
  }

  void _autoScrollTick() {
    final point = _dragPoint;
    final speed = point == null ? 0.0 : _edgeSpeed(point.dy);
    if (speed == 0 || !_scroll.hasClients) {
      _autoScroll?.cancel();
      _autoScroll = null;
      return;
    }
    final position = _scroll.position;
    final next = (position.pixels + speed * .016).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (next == position.pixels) return;
    _scroll.jumpTo(next);
    final index = _hit(point!);
    if (index != null) _mark(index);
  }

  void _jumpToRange(int group, int entryCount) {
    if (!_scroll.hasClients || entryCount <= 0) return;
    final position = _scroll.position;
    final offset =
        (_top - _rangeHeight + (group * _rangeSize ~/ _columns) * _rowExtent)
            .clamp(position.minScrollExtent, position.maxScrollExtent);
    setState(() => _activeRange = group);
    final duration = Motion.of(context, Motion.medium);
    if (duration == Duration.zero) {
      _scroll.jumpTo(offset);
    } else {
      unawaited(
        _scroll.animateTo(offset, duration: duration, curve: Motion.enter),
      );
    }
  }

  void _reveal({required bool animate}) {
    if (!mounted || !_scroll.hasClients || widget.current < 0) return;
    final (_, _, entries) = _resolveEntries();
    final pos = entries.indexWhere((e) => e.index == widget.current);
    if (pos < 0) return;
    final top = _top + pos ~/ _columns * _rowExtent;
    final position = _scroll.position;
    final view = position.viewportDimension;
    if (top >= position.pixels + _rangeHeight &&
        top + _activeCellHeight <= position.pixels + view) {
      return;
    }
    final target = (top - max(_rangeHeight, (view - _activeCellHeight) / 3))
        .clamp(position.minScrollExtent, position.maxScrollExtent);
    if (animate && !Motion.reduced(context)) {
      unawaited(
        _scroll.animateTo(
          target,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        ),
      );
    } else {
      _scroll.jumpTo(target);
    }
  }

  void _pickRoute(String name) {
    if (!widget.selectionEnabled) return;
    _dragEnd();
    final selection = widget.selection;
    setState(() {
      _activeRange = 0;
      if (selection == null) {
        _selectedRoute = name;
      } else {
        selection.selectRoute(name);
      }
    });
    if (selection == null) {
      widget.onRoutePicked?.call(name);
    } else {
      widget.onSelectionChanged?.call();
    }
  }

  void _keepVisibleRow(int previousColumns, double previousExtent) {
    if (!_scroll.hasClients || _scroll.offset <= _lastStart) return;
    final visibleRow = (_scroll.offset - _lastStart) / previousExtent;
    final first = visibleRow.floor() * previousColumns;
    final fraction = visibleRow - visibleRow.floor();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final position = _scroll.position;
      final offset =
          _top - _rangeHeight + (first ~/ _columns + fraction) * _rowExtent;
      _scroll.jumpTo(
        offset.clamp(position.minScrollExtent, position.maxScrollExtent),
      );
    });
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final theme = Theme.of(context);
      final isle = OperationSkin.isIsle(theme);
      final pictorial = OperationSkin.isPictorial(theme);
      final adaptive = isle || pictorial;
      final previousColumns = _columns;
      final previousExtent = _rowExtent;
      _gridWidth = constraints.maxWidth;
      final (routes, routeName, entries) = _resolveEntries();
      final descriptive = entries.any(
        (e) => widget.singleColumn
            ? isDescriptiveEpisodeLabel(e.label, e.episode.number)
            : episodeNeedsWideCell(e.label, e.episode.number),
      );
      final twoLines = descriptive && !widget.singleColumn;
      _activeCellHeight = adaptive
          ? isleEpisodeHeight(context, twoLines: twoLines)
          : descriptive
          ? _descriptiveCellHeight
          : _cellHeight;
      final effectiveMinWidth = adaptive
          ? max(
              widget.minCellWidth ?? 0,
              descriptive
                  ? 148.0
                  : max(
                      60.0,
                      MediaQuery.textScalerOf(context).scale(16) * 3 + 12,
                    ),
            )
          : widget.minCellWidth ?? (descriptive ? 148.0 : null);
      _columns = switch ((widget.singleColumn, effectiveMinWidth)) {
        (true, _) => 1,
        (false, null) => 5,
        (false, final minimum?) => max(
          1,
          ((_gridWidth - widget.inset * 2 + _cellGap) / (minimum + _cellGap))
              .floor(),
        ),
      };
      if (_revealed != widget.current) {
        final animate = _revealed >= 0;
        final active = entries.indexWhere(
          (entry) => entry.index == widget.current,
        );
        if (active >= 0) _activeRange = active ~/ _rangeSize;
        _revealed = widget.current;
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _reveal(animate: animate),
        );
      } else if (previousColumns != _columns || previousExtent != _rowExtent) {
        _dragEnd();
        _keepVisibleRow(previousColumns, previousExtent);
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients) _lastStart = _top - _rangeHeight;
      });
      final selection = widget.selection;
      final currentPos = entries.indexWhere(
        (entry) => entry.index == widget.current,
      );
      final multiRoute = routes.length > 1;
      final rows = SliverFixedExtentList(
        itemExtent: _rowExtent,
        delegate: SliverChildBuilderDelegate(
          childCount: (entries.length / _columns).ceil(),
          (context, row) => Padding(
            padding: const EdgeInsets.only(bottom: _cellGap),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: _cellGap,
              children: [
                for (
                  var pos = row * _columns;
                  pos < (row + 1) * _columns;
                  pos++
                )
                  Expanded(
                    child: pos < entries.length
                        ? () {
                            final item = entries[pos];
                            final index = item.index;
                            final label = episodePanelLabel(
                              item.label,
                              item.episode.number,
                              singleColumn: widget.singleColumn,
                            );
                            if (isle || pictorial && selection == null) {
                              final locked =
                                  selection != null && _locked(index);
                              Widget tile(double? progress) => IsleEpisodeTile(
                                key: ValueKey(index),
                                label: label,
                                fullLabel: episodePanelLabel(
                                  item.label,
                                  item.episode.number,
                                  singleColumn: true,
                                ),
                                vip: item.episode.vip,
                                twoLines: twoLines,
                                singleColumn: widget.singleColumn,
                                current: pos == currentPos,
                                playing:
                                    widget.showPlayingRoute &&
                                    pos == currentPos,
                                progress: progress,
                                watched: pos < currentPos,
                                checked: selection?.contains(index),
                                locked: locked,
                                downloaded: widget.downloaded.contains(index),
                                downloading: widget.downloading.contains(index),
                                onPressed: selection == null
                                    ? () => widget.onPick(index)
                                    : _canSelect && !locked
                                    ? () => _toggle(index)
                                    : null,
                              );
                              return pos == currentPos
                                  ? _currentTile(index, tile)
                                  : tile(null);
                            }
                            return _EpisodeCell(
                              episode: item.episode,
                              label: label,
                              descriptive: descriptive,
                              singleColumn: widget.singleColumn,
                              current: index == widget.current,
                              watched: index < widget.current,
                              selected: selection?.contains(index),
                              marker: widget.downloaded.contains(index)
                                  ? Icons.check_rounded
                                  : widget.downloading.contains(index)
                                  ? Icons.arrow_downward_rounded
                                  : null,
                              onPressed: selection == null
                                  ? () => widget.onPick(index)
                                  : _canSelect &&
                                        !_locked(index) &&
                                        widget.touch
                                  ? () => _toggle(index)
                                  : null,
                            );
                          }()
                        : const SizedBox.shrink(),
                  ),
              ],
            ),
          ),
        ),
      );
      final list = CustomScrollView(
        controller: _scroll,
        slivers: [
          if (!multiRoute && widget.header != null)
            SliverToBoxAdapter(
              child: KeyedSubtree(key: _headerKey, child: widget.header!),
            ),
          if (entries.length > _rangeSize)
            SliverPersistentHeader(
              pinned: true,
              delegate: _EpisodeRangeHeader(
                key: _rangeBarKey,
                extent: adaptive ? episodeChoiceHeight(context) : 44,
                inset: widget.inset,
                selected: _activeRange,
                labels: [
                  for (var i = 0; i < entries.length; i += _rangeSize)
                    '${i + 1}–${min(i + _rangeSize, entries.length)}',
                ],
                onPick: (group) => _jumpToRange(group, entries.length),
              ),
            ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              widget.inset,
              _listTop,
              widget.inset,
              8,
            ),
            sliver: rows,
          ),
        ],
      );
      final scrollable = _withDrag(list, isle: isle);
      if (!multiRoute) return scrollable;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ?widget.header,
          _routeBar(routes, routeName, isle: isle),
          Expanded(child: scrollable),
        ],
      );
    },
  );

  Widget _routeBar(
    List<EpisodeRoute> routes,
    String name, {
    required bool isle,
  }) {
    if (isle) {
      return IsleEpisodeRoutes(
        routes: routes,
        selected: name,
        playing: widget.showPlayingRoute ? widget.current : null,
        inset: widget.inset,
        onPick: widget.selectionEnabled ? _pickRoute : null,
      );
    }
    return SizedBox(
      height: OperationSkin.isPictorial(Theme.of(context))
          ? episodeChoiceHeight(context) + 8
          : 42,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.fromLTRB(widget.inset, 8, widget.inset, 0),
        itemCount: routes.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final route = routes[index];
          final playing =
              widget.showPlayingRoute &&
              route.entries.any((entry) => entry.index == widget.current);
          return ChoiceChip(
            visualDensity: VisualDensity.compact,
            label: Text(playing ? tr('{0} · 正在播放', [route.name]) : route.name),
            selected: route.name == name,
            onSelected: widget.selectionEnabled
                ? (_) => _pickRoute(route.name)
                : null,
          );
        },
      ),
    );
  }

  Widget _withDrag(Widget list, {required bool isle}) {
    if (widget.touch) {
      return GestureDetector(
        dragStartBehavior: DragStartBehavior.down,
        onHorizontalDragStart: _canSelect
            ? (details) => _dragStart(details.localPosition)
            : null,
        onHorizontalDragUpdate: _canSelect
            ? (details) => _dragMove(details.localPosition)
            : null,
        onHorizontalDragEnd: _canSelect ? (_) => _dragEnd() : null,
        onHorizontalDragCancel: _canSelect ? _dragEnd : null,
        child: list,
      );
    }
    if (isle) {
      return GestureDetector(
        dragStartBehavior: DragStartBehavior.down,
        onPanStart: _canSelect
            ? (details) => _dragStart(details.localPosition)
            : null,
        onPanUpdate: _canSelect
            ? (details) => _dragMove(details.localPosition)
            : null,
        onPanEnd: _canSelect ? (_) => _dragEnd() : null,
        onPanCancel: _canSelect ? _dragEnd : null,
        child: list,
      );
    }
    return Listener(
      onPointerDown: _canSelect
          ? (event) => _dragStart(event.localPosition)
          : null,
      onPointerMove: _canSelect
          ? (event) => _dragMove(event.localPosition)
          : null,
      onPointerUp: (_) => _dragEnd(),
      onPointerCancel: (_) => _dragEnd(),
      child: list,
    );
  }
}

class _EpisodeRangeHeader extends SliverPersistentHeaderDelegate {
  const _EpisodeRangeHeader({
    required this.key,
    required this.extent,
    required this.inset,
    required this.selected,
    required this.labels,
    required this.onPick,
  });

  final GlobalKey key;
  final double extent;
  final double inset;
  final int selected;
  final List<String> labels;
  final ValueChanged<int> onPick;

  @override
  double get minExtent => extent;

  @override
  double get maxExtent => extent;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) => Material(
    key: key,
    color: Theme.of(context).colorScheme.surface,
    child: OperationSkin.isIsle(Theme.of(context))
        ? IsleEpisodeRanges(
            count: labels.length,
            selected: selected,
            inset: inset,
            label: (index) => labels[index],
            onPick: onPick,
          )
        : ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.symmetric(horizontal: inset),
            itemCount: labels.length,
            separatorBuilder: (_, _) => const SizedBox(width: 8),
            itemBuilder: (context, index) => ChoiceChip(
              label: Text(labels[index]),
              selected: index == selected,
              visualDensity: VisualDensity.compact,
              onSelected: (_) => onPick(index),
            ),
          ),
  );

  @override
  bool shouldRebuild(covariant _EpisodeRangeHeader oldDelegate) => true;
}

class _EpisodeCell extends StatelessWidget {
  const _EpisodeCell({
    required this.episode,
    required this.label,
    required this.descriptive,
    required this.singleColumn,
    required this.current,
    required this.watched,
    required this.selected,
    required this.onPressed,
    this.marker,
  });
  final Episode episode;
  final String label;
  final bool descriptive;
  final bool singleColumn;
  final bool current;
  final bool watched;
  final bool? selected;
  final VoidCallback? onPressed;
  final IconData? marker;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final foreground = current
        ? colors.onPrimaryContainer
        : watched || marker != null
        ? colors.onSurfaceVariant
        : colors.onSurface;
    final pictorial = OperationSkin.isPictorial(theme);
    final radius = BorderRadius.circular(
      pictorial ? PictorialTheme.controlRadius : 12,
    );
    return Semantics(
      button: true,
      selected: selected ?? current,
      label: [
        label,
        if (episode.vip) 'VIP',
        if (marker != null)
          marker == Icons.check_rounded ? tr('已下载') : tr('下载中'),
      ].join(tr('，')),
      excludeSemantics: true,
      child: AnimatedContainer(
        duration: Motion.of(context, Motion.short),
        curve: Motion.standard,
        decoration: ShapeDecoration(
          color: current
              ? colors.primaryContainer
              : marker != null
              ? colors.surfaceContainer
              : theme.brightness == Brightness.dark
              ? colors.surfaceContainerHigh
              : colors.surfaceContainerLowest,
          shape: RoundedRectangleBorder(borderRadius: radius),
        ),
        foregroundDecoration: ShapeDecoration(
          shape: RoundedRectangleBorder(
            borderRadius: radius,
            side: BorderSide(
              color: selected == true
                  ? colors.primary
                  : pictorial
                  ? colors.outlineVariant
                  : colors.primary.withValues(alpha: 0),
              width: pictorial && selected != true ? 1 : 2,
            ),
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          shape: RoundedRectangleBorder(borderRadius: radius),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Align(
                  alignment: singleColumn
                      ? AlignmentDirectional.centerStart
                      : Alignment.center,
                  child: Padding(
                    padding: singleColumn
                        ? EdgeInsetsDirectional.only(
                            start: marker != null ? 26 : 14,
                            end: episode.vip ? 36 : 14,
                          )
                        : EdgeInsets.symmetric(
                            horizontal: descriptive ? 10 : 4,
                            vertical: descriptive ? 4 : 2,
                          ),
                    child: Row(
                      mainAxisAlignment: singleColumn
                          ? MainAxisAlignment.start
                          : MainAxisAlignment.center,
                      mainAxisSize: MainAxisSize.min,
                      spacing: 4,
                      children: [
                        if (current)
                          Icon(
                            Icons.equalizer_rounded,
                            size: 14,
                            color: foreground,
                          ),
                        Flexible(
                          child: Text(
                            label,
                            maxLines: descriptive && !singleColumn ? 2 : 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: singleColumn
                                ? TextAlign.start
                                : TextAlign.center,
                            style: TextStyle(
                              fontSize: descriptive && !singleColumn
                                  ? 12.5
                                  : 15,
                              height: descriptive ? 1.2 : 1.0,
                              fontWeight: current
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                              color: foreground,
                              fontFeatures: descriptive
                                  ? null
                                  : const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (marker case final marker?)
                  Positioned(
                    left: 6,
                    top: 6,
                    child: Icon(marker, size: 13, color: foreground),
                  ),
                if (episode.vip)
                  const Positioned(
                    right: 0,
                    top: 0,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: vipGold,
                        borderRadius: BorderRadius.only(
                          topRight: Radius.circular(12),
                          bottomLeft: Radius.circular(6),
                        ),
                      ),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 1,
                        ),
                        child: Text(
                          'VIP',
                          style: TextStyle(
                            fontSize: 9,
                            height: 12 / 9,
                            fontWeight: FontWeight.w800,
                            color: onVipGold,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
