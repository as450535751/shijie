import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../app_language.dart';
import '../app_scope.dart';
import '../theme/isle_theme.dart';
import '../theme/motion.dart';
import '../theme/operation_skin.dart';
import 'bar_button.dart';
import 'choice_panel.dart';
import 'focus_ring.dart';
import 'library_layout.dart';

class CategoryTabs<T> extends StatefulWidget {
  const CategoryTabs({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelected,
    this.onShowAll,
    this.pager,
    this.forceShowAll = false,
  });
  final List<ChoiceOption<T>> options;
  final T selected;
  final PageController? pager;
  final ValueChanged<T> onSelected;
  final void Function(BuildContext anchor)? onShowAll;

  final bool forceShowAll;

  @override
  State<CategoryTabs<T>> createState() => _CategoryTabsState<T>();
}

class _CategoryTabsState<T> extends State<CategoryTabs<T>> {
  final _scroll = ScrollController();
  final _keys = <T, GlobalKey>{};
  final _row = GlobalKey();
  final _allButton = GlobalKey();
  bool _overflows = false;
  Rect? _indicator;
  bool _sliding = false;

  @override
  void initState() {
    super.initState();
    widget.pager?.addListener(_followPage);
  }

  @override
  void didUpdateWidget(covariant CategoryTabs<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pager != widget.pager) {
      oldWidget.pager?.removeListener(_followPage);
      widget.pager?.addListener(_followPage);
    }
    if (oldWidget.selected != widget.selected && widget.pager == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
    }
  }

  @override
  void dispose() {
    widget.pager?.removeListener(_followPage);
    _scroll.dispose();
    super.dispose();
  }

  void _followPage() {
    final page = _pageOf(widget.pager);
    if (page == null || widget.options.isEmpty || !_scroll.hasClients) return;
    final position = _scroll.position;
    if (!position.hasContentDimensions || position.maxScrollExtent <= 0) return;

    double? offsetFor(int index) {
      final tab = _keys[widget.options[index].value]?.currentContext
          ?.findRenderObject();
      if (tab is! RenderBox || !tab.hasSize) return null;
      return RenderAbstractViewport.of(tab)
          .getOffsetToReveal(tab, .5)
          .offset
          .clamp(position.minScrollExtent, position.maxScrollExtent);
    }

    final value = page.clamp(0.0, widget.options.length - 1.0);
    final low = value.floor();
    final from = offsetFor(low);
    if (from == null) return;
    final to = value == low ? from : offsetFor(low + 1) ?? from;
    final offset = from + (to - from) * (value - low);
    if ((position.pixels - offset).abs() > .01) _scroll.jumpTo(offset);
  }

  void _reveal({bool onlyIfClipped = false}) {
    final context = _keys[widget.selected]?.currentContext;
    if (context == null || !mounted) return;
    if (onlyIfClipped) {
      final position = _scroll.positions.singleOrNull;
      final tab = context.findRenderObject();
      if (position == null ||
          !position.hasContentDimensions ||
          tab is! RenderBox ||
          !tab.hasSize ||
          !tab.attached ||
          position.isScrollingNotifier.value) {
        return;
      }
      final viewport = RenderAbstractViewport.of(tab);
      final start = viewport.getOffsetToReveal(tab, 0).offset;
      final end = viewport.getOffsetToReveal(tab, 1).offset;
      if (position.pixels <= start && position.pixels >= end) return;
      position.ensureVisible(tab, alignment: .5);
      return;
    }
    Scrollable.ensureVisible(
      context,
      alignment: 0.5,
      duration: Motion.of(context, const Duration(milliseconds: 200)),
      curve: Curves.easeOutCubic,
    );
  }

  void _measure(double inset, bool isle) {
    if (!mounted) return;
    final tab = _keys[widget.selected]?.currentContext?.findRenderObject();
    final row = _row.currentContext?.findRenderObject();
    if (tab is! RenderBox || row is! RenderBox || !tab.attached) return;
    final origin = tab.localToGlobal(Offset.zero, ancestor: row);
    final rect = _indicatorRect(origin.dx, tab.size.width, inset, isle);
    if (rect == _indicator) return;
    setState(() {
      _sliding = _indicator != null;
      _indicator = rect;
    });
  }

  bool _metricsChanged(ScrollMetricsNotification notification) {
    final adaptive =
        LibraryLayout.active(context) ||
        OperationSkin.isIsle(Theme.of(context));
    final button = _allButton.currentContext?.size?.width ?? 0;
    final overflows =
        notification.metrics.maxScrollExtent >
        (adaptive && !widget.forceShowAll ? button + .01 : 0);
    if (overflows != _overflows) setState(() => _overflows = overflows);
    if (adaptive && overflows) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _reveal(onlyIfClipped: true),
      );
    }
    return false;
  }

  void _scrollWithWheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent ||
        desktopPlatform && event.kind != PointerDeviceKind.mouse ||
        event.scrollDelta.dx != 0 ||
        event.scrollDelta.dy == 0) {
      return;
    }
    final position = _scroll.positions.singleOrNull;
    if (position == null ||
        !position.hasContentDimensions ||
        !position.physics.shouldAcceptUserOffset(position)) {
      return;
    }
    final delta = axisDirectionIsReversed(position.axisDirection)
        ? -event.scrollDelta.dy
        : event.scrollDelta.dy;
    if (desktopPlatform) {
      GestureBinding.instance.pointerSignalResolver.register(event, (_) {
        position.pointerScroll(delta);
        event.respond(allowPlatformDefault: false);
      });
      return;
    }
    final target = (position.pixels + delta).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (target == position.pixels) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {});
    position.jumpTo(target);
  }

  @override
  Widget build(BuildContext context) {
    final form = AppScope.formFactorOf(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    final padding = LibraryLayout.tabPadding(context);
    final (baseSize, fade) = switch (form) {
      FormFactor.phone => (15.0, 32.0),
      FormFactor.pad || FormFactor.window => (14.0, 40.0),
      FormFactor.television => (16.0, 48.0),
    };
    final values = {for (final option in widget.options) option.value};
    _keys.removeWhere((value, _) => !values.contains(value));
    final television = form == FormFactor.television;
    final adaptive = LibraryLayout.adaptive(context);
    final fontSize = adaptive ? (television ? 18.0 : 16.0) : baseSize;
    final height = adaptive
        ? LibraryLayout.tabHeight(context, fontSize)
        : categoryButtonHeight(form);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _measure(padding, isle),
    );
    final indicator = _indicator;
    final showAll = switch (widget.onShowAll) {
      final onShowAll? when _overflows || widget.forceShowAll => Padding(
        key: _allButton,
        padding: EdgeInsets.only(right: television ? 10 : 0),
        child: Builder(
          builder: (anchor) => BarButton(
            icon: isle ? Icons.expand_more_rounded : Icons.grid_view_rounded,
            tooltip: tr('全部分类'),
            onPressed: () => onShowAll(anchor),
          ),
        ),
      ),
      _ => null,
    };
    final bar = Container(
      height: height,
      decoration: BoxDecoration(
        color: isle || pictorial ? colors.surface : null,
        border: Border(bottom: BorderSide(color: colors.outlineVariant)),
      ),
      child: Row(
        children: [
          if (television) ?showAll,
          Expanded(
            child: Stack(
              children: [
                NotificationListener<ScrollMetricsNotification>(
                  onNotification: _metricsChanged,
                  child: SingleChildScrollView(
                    controller: _scroll,
                    scrollDirection: Axis.horizontal,
                    padding: EdgeInsets.only(
                      left: form == FormFactor.phone
                          ? (adaptive ? IsleTheme.pageInset - padding : 4)
                          : 0,
                    ),
                    child: Stack(
                      key: _row,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final (index, option)
                                in widget.options.indexed)
                              KeyedSubtree(
                                key: _keys.putIfAbsent(
                                  option.value,
                                  GlobalKey.new,
                                ),
                                child: _Tab(
                                  pager: widget.pager,
                                  index: index,
                                  label: option.label,
                                  selected: option.value == widget.selected,
                                  fontSize: fontSize,
                                  padding: padding,
                                  onTap: () => widget.onSelected(option.value),
                                ),
                              ),
                          ],
                        ),
                        if (widget.pager case final pager?)
                          Positioned.fill(
                            child: IgnorePointer(
                              child: CustomPaint(
                                painter: _PagerIndicator(
                                  pager: pager,
                                  row: _row,
                                  tabs: [
                                    for (final option in widget.options)
                                      _keys[option.value]!,
                                  ],
                                  selected: widget.options.indexWhere(
                                    (option) => option.value == widget.selected,
                                  ),
                                  inset: padding,
                                  isle: isle,
                                  color: colors.primary,
                                ),
                              ),
                            ),
                          )
                        else if (indicator != null)
                          AnimatedPositioned(
                            duration: _sliding
                                ? Motion.of(context, Motion.medium)
                                : Duration.zero,
                            curve: Motion.standard,
                            left: indicator.left,
                            width: indicator.width,
                            bottom: 0,
                            height: 3,
                            child: IgnorePointer(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: colors.primary,
                                  borderRadius: const BorderRadius.vertical(
                                    top: Radius.circular(3),
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                if (_overflows && !isle && !pictorial)
                  Positioned(
                    top: 0,
                    right: 0,
                    bottom: 0,
                    width: fade,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: [
                              colors.surface.withValues(alpha: 0),
                              colors.surface,
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (!television) ?showAll,
        ],
      ),
    );
    final android = defaultTargetPlatform == TargetPlatform.android;
    return (desktopPlatform || android) && !television
        ? Listener(
            behavior: HitTestBehavior.opaque,
            onPointerSignal: _scrollWithWheel,
            child: bar,
          )
        : bar;
  }
}

class _Tab extends StatelessWidget {
  const _Tab({
    required this.pager,
    required this.index,
    required this.label,
    required this.selected,
    required this.fontSize,
    required this.padding,
    required this.onTap,
  });
  final PageController? pager;
  final int index;
  final String label;
  final bool selected;
  final double fontSize;
  final double padding;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    final target = AppScope.of(context).television
        ? IsleTheme.televisionTarget
        : IsleTheme.touchTarget;
    Widget title(BuildContext context, Widget? child) {
      final page = _pageOf(pager);
      final weight = page == null
          ? (selected ? 1.0 : 0.0)
          : (1.0 - (page - index).abs()).clamp(0.0, 1.0);
      return Text(
        label,
        maxLines: 1,
        style: TextStyle(
          fontSize: fontSize,
          fontWeight: weight > .5 ? FontWeight.w700 : FontWeight.w500,
          color: Color.lerp(
            colors.onSurfaceVariant,
            isle || pictorial ? colors.primary : colors.onSurface,
            weight,
          ),
        ),
      );
    }

    return Semantics(
      selected: selected,
      child: FocusRing(
        radius: 8,
        offset: -3,
        child: InkWell(
          onTap: onTap,
          focusColor: Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          child: Container(
            constraints: LibraryLayout.adaptive(context)
                ? BoxConstraints(minWidth: target.width)
                : null,
            padding: EdgeInsets.symmetric(horizontal: padding),
            child: Center(
              child: pager == null
                  ? title(context, null)
                  : ListenableBuilder(listenable: pager!, builder: title),
            ),
          ),
        ),
      ),
    );
  }
}

double? _pageOf(PageController? pager) =>
    pager != null &&
        pager.positions.length == 1 &&
        pager.position.hasContentDimensions
    ? pager.page
    : null;

Rect _indicatorRect(double left, double width, double inset, bool isle) {
  final length = isle ? math.min(26.0, width - 8) : width - inset * 2;
  return Rect.fromLTWH(left + (width - length) / 2, 0, length, 0);
}

class _PagerIndicator extends CustomPainter {
  _PagerIndicator({
    required this.pager,
    required this.row,
    required this.tabs,
    required this.selected,
    required this.inset,
    required this.isle,
    required this.color,
  }) : super(repaint: pager);
  final PageController pager;
  final GlobalKey row;
  final List<GlobalKey> tabs;
  final int selected;
  final double inset;
  final bool isle;
  final Color color;

  Rect? _rect(int index) {
    if (index < 0 || index >= tabs.length) return null;
    final tab = tabs[index].currentContext?.findRenderObject();
    final parent = row.currentContext?.findRenderObject();
    if (tab is! RenderBox || parent is! RenderBox || !tab.hasSize) return null;
    final origin = tab.localToGlobal(Offset.zero, ancestor: parent);
    return _indicatorRect(origin.dx, tab.size.width, inset, isle);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final page =
        pager.hasClients &&
            pager.positions.length == 1 &&
            pager.position.hasContentDimensions
        ? pager.page ?? selected.toDouble()
        : selected.toDouble();
    final low = page.floor();
    final from = _rect(low);
    final to = _rect(low + 1) ?? from;
    if (from == null || to == null) return;
    final rect = Rect.lerp(from, to, page - low)!;
    canvas.drawRRect(
      RRect.fromRectAndCorners(
        Rect.fromLTWH(rect.left, size.height - 3, rect.width, 3),
        topLeft: const Radius.circular(3),
        topRight: const Radius.circular(3),
      ),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_PagerIndicator oldDelegate) => true;
}
