import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../home_panel_preferences.dart';
import '../../theme/motion.dart';
import '../../theme/tokens.dart' show TypeScale;
import 'home_panel_page_physics.dart';
import 'home_panel_paging.dart';
import 'home_panel_paging_controls.dart';

export 'home_panel_paging.dart';

double _titleLineHeight(BuildContext context) {
  final size = MediaQuery.textScalerOf(context).scale(TypeScale.title);
  return size *
      (MediaQuery.maybeLineHeightScaleFactorOverrideOf(context) ?? 1.4);
}

double homePanelMinimumGroupHeight(BuildContext context) =>
    HomePanelPaging.minimumGroupHeight(_titleLineHeight(context));

class HomePanelPager extends StatefulWidget {
  const HomePanelPager({
    super.key,
    required this.direction,
    required this.itemCount,
    required this.maxHeight,
    required this.measure,
    required this.buildGroup,
  });

  final HomePanelDirection direction;
  final int itemCount;
  final double maxHeight;
  final HomePanelGroupMeasure measure;
  final Widget Function(BuildContext context, int start, int end) buildGroup;

  @override
  State<HomePanelPager> createState() => _HomePanelPagerState();
}

class _HomePanelPagerState extends State<HomePanelPager> {
  int _page = 0;

  @override
  void initState() {
    super.initState();
    if (widget.key case final key?) {
      final value = PageStorage.maybeOf(
        context,
      )?.readState(context, identifier: (HomePanelPager, key));
      if (value is int) _page = value;
    }
  }

  void _remember(int page) {
    if (_page == page) return;
    _page = page;
    if (widget.key case final key?) {
      PageStorage.maybeOf(
        context,
      )?.writeState(context, page, identifier: (HomePanelPager, key));
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final paging = HomePanelPaging(
        direction: widget.direction,
        itemCount: widget.itemCount,
        width: constraints.maxWidth,
        maxHeight: math.min(widget.maxHeight, constraints.maxHeight),
        measure: widget.measure,
        titleLineHeight: _titleLineHeight(context),
      );
      if (paging.groupCount == 0) return const SizedBox.shrink();
      _remember(paging.clampPage(_page));

      final buildGroup = widget.buildGroup;
      Widget group(BuildContext context, int index) {
        final range = paging.range(index);
        return buildGroup(context, range.start, range.end);
      }

      if (paging.paged) {
        return _HorizontalGroups(
          key: ValueKey(paging.groupCount),
          paging: paging,
          initialPage: _page,
          onPageChanged: _remember,
          itemBuilder: group,
        );
      }
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: HomePanelPaging.groupGap,
        children: [
          for (var index = 0; index < paging.groupCount; index++)
            SizedBox(
              height: paging.groupHeight,
              child: Builder(builder: (context) => group(context, index)),
            ),
        ],
      );
    },
  );
}

class _HorizontalGroups extends StatefulWidget {
  const _HorizontalGroups({
    super.key,
    required this.paging,
    required this.initialPage,
    required this.onPageChanged,
    required this.itemBuilder,
  });

  final HomePanelPaging paging;
  final int initialPage;
  final ValueChanged<int> onPageChanged;
  final IndexedWidgetBuilder itemBuilder;

  @override
  State<_HorizontalGroups> createState() => _HorizontalGroupsState();
}

class _HorizontalGroupsState extends State<_HorizontalGroups> {
  late final _controller = PageController(
    initialPage: widget.initialPage,
    keepPage: false,
  );
  late final _page = ValueNotifier(widget.initialPage);

  @override
  void dispose() {
    _controller.dispose();
    _page.dispose();
    super.dispose();
  }

  void _move(int delta) {
    final target = widget.paging.clampPage(_page.value + delta);
    if (target == _page.value || !_controller.hasClients) return;
    final duration = Motion.of(context, Motion.medium);
    if (duration == Duration.zero) {
      _controller.jumpToPage(target);
    } else {
      unawaited(
        _controller.animateToPage(
          target,
          duration: duration,
          curve: Motion.standard,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final paging = widget.paging;
    final reduced = Motion.reduced(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: paging.groupHeight,
          child: NotificationListener<ScrollNotification>(
            onNotification: (event) => event.metrics.axis == Axis.horizontal,
            child: PageView.builder(
              controller: _controller,
              scrollDirection: Axis.horizontal,
              pageSnapping: !reduced,
              physics: reduced
                  ? const HomePanelInstantPagePhysics()
                  : const ClampingScrollPhysics(),
              scrollBehavior: ScrollConfiguration.of(context).copyWith(
                scrollbars: false,
                overscroll: false,
                pointerAxisModifiers: const {},
              ),
              itemCount: paging.groupCount,
              itemBuilder: widget.itemBuilder,
              onPageChanged: (index) {
                _page.value = index;
                widget.onPageChanged(index);
              },
            ),
          ),
        ),
        ValueListenableBuilder(
          valueListenable: _page,
          builder: (context, page, _) => HomePanelPagingControls(
            page: page,
            count: paging.groupCount,
            onMove: _move,
          ),
        ),
      ],
    );
  }
}
