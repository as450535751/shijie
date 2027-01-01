import 'dart:math' as math;

import '../../../home_panel_preferences.dart';

typedef HomePanelGroupMeasure =
    ({int capacity, double height}) Function(double width, double maxHeight);

double homePanelCardBudget({
  required HomePanelDirection direction,
  required double availableHeight,
}) {
  if (availableHeight.isNaN || availableHeight <= 0) return 0;
  return switch (direction) {
    HomePanelDirection.horizontal => math.min(420, availableHeight * 0.58),
    HomePanelDirection.vertical => math.min(600, availableHeight * 0.85),
  };
}

class HomePanelPaging {
  const HomePanelPaging._({
    required this.horizontal,
    required this.itemCount,
    required this.capacity,
    required this.groupHeight,
  });

  static const targetSize = 44.0;
  static const controlsWidth = 2 * targetSize + 52;
  static const groupGap = 12.0;

  static double minimumGroupHeight(double titleLineHeight) {
    if (!titleLineHeight.isFinite) return targetSize;
    return math.max(targetSize, (titleLineHeight + 16).ceilToDouble());
  }

  factory HomePanelPaging({
    required HomePanelDirection direction,
    required int itemCount,
    required double width,
    required double maxHeight,
    required HomePanelGroupMeasure measure,
    double titleLineHeight = 20,
  }) {
    final horizontal = direction == HomePanelDirection.horizontal;
    final count = itemCount.clamp(0, direction.previewLimit);
    final minimum = minimumGroupHeight(titleLineHeight);
    final empty = HomePanelPaging._(
      horizontal: horizontal,
      itemCount: 0,
      capacity: 0,
      groupHeight: 0,
    );
    if (count == 0 ||
        !width.isFinite ||
        width < targetSize ||
        !maxHeight.isFinite ||
        maxHeight < minimum) {
      return empty;
    }

    HomePanelPaging fit(double height, int maxGroups) {
      final group = measure(width, height);
      if (group.capacity <= 0 ||
          !group.height.isFinite ||
          group.height <= 0 ||
          group.height > height) {
        return empty;
      }
      final capacity = math.min(
        group.capacity,
        HomePanelDirection.maxGroupSize,
      );
      return HomePanelPaging._(
        horizontal: horizontal,
        itemCount: math.min(count, maxGroups * capacity),
        capacity: capacity,
        groupHeight: math.max(minimum, group.height),
      );
    }

    final single = fit(maxHeight, 1);
    if (single.itemCount == 0 ||
        single.itemCount == count ||
        horizontal && width < controlsWidth) {
      return single;
    }
    final groupBudget = horizontal
        ? maxHeight - targetSize
        : (maxHeight - groupGap) / direction.maxGroups;
    if (groupBudget < minimum) return single;
    final multiple = fit(groupBudget, direction.maxGroups);
    return multiple.itemCount > single.itemCount ? multiple : single;
  }

  final bool horizontal;
  final int itemCount;
  final int capacity;
  final double groupHeight;

  int get groupCount =>
      itemCount == 0 ? 0 : (itemCount + capacity - 1) ~/ capacity;
  bool get paged => horizontal && groupCount > 1;
  double get height => switch (groupCount) {
    0 => 0,
    1 => groupHeight,
    _ when horizontal => groupHeight + targetSize,
    _ => groupCount * groupHeight + (groupCount - 1) * groupGap,
  };

  int clampPage(int page) => paged ? page.clamp(0, groupCount - 1) : 0;

  ({int start, int end}) range(int group) {
    RangeError.checkValidIndex(group, this, 'group', groupCount);
    final start = group * capacity;
    return (start: start, end: math.min(start + capacity, itemCount));
  }
}
