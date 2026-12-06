import 'dart:math' as math;

import 'package:flutter/material.dart';

int exploreGridPageCapacity(double height, int columns, double rowStride) =>
    math.max(1, (height / rowStride).ceil()) * columns;

int exploreListPageCapacity(double height, List<double> rowStarts) {
  if (rowStarts.isEmpty) return 1;
  var rows = rowStarts.takeWhile((offset) => offset < height).length;
  if (rows < rowStarts.length || rowStarts.length == 1) {
    return math.max(1, rows);
  }
  final stride = rowStarts.last / (rowStarts.length - 1);
  if (stride > 0) {
    rows += math.max(0, ((height - rowStarts.last) / stride).ceil() - 1);
  }
  return math.max(1, rows);
}

class ExploreRenderedItems {
  ExploreRenderedItems({required this.visibleIndex, required this.rowStarts});

  final int? visibleIndex;
  final List<double> rowStarts;

  factory ExploreRenderedItems.read(
    GlobalKey viewportKey,
    List<GlobalKey> collections,
    Map<String, int> indexes,
  ) {
    final viewport = viewportKey.currentContext?.findRenderObject();
    if (viewport is! RenderBox || !viewport.hasSize) {
      return ExploreRenderedItems(visibleIndex: null, rowStarts: const []);
    }
    final positions = <int, Rect>{};
    void visit(Element element) {
      final key = element.widget.key;
      final index = key is ValueKey<String> ? indexes[key.value] : null;
      if (index != null) {
        final box = element.findRenderObject();
        if (box is RenderBox && box.attached && box.hasSize) {
          final origin = box.localToGlobal(Offset.zero, ancestor: viewport);
          if (origin.isFinite) positions[index] = origin & box.size;
        }
        return;
      }
      element.visitChildren(visit);
    }

    for (final collection in collections) {
      collection.currentContext?.visitChildElements(visit);
    }
    final visible =
        positions.entries
            .where(
              (entry) =>
                  entry.value.bottom > 0 &&
                  entry.value.top < viewport.size.height,
            )
            .toList()
          ..sort((a, b) {
            final difference =
                math.max(0, a.value.top) - math.max(0, b.value.top);
            return difference == 0
                ? a.key.compareTo(b.key)
                : difference.sign.toInt();
          });
    final first = visible.firstOrNull;
    if (first == null) {
      return ExploreRenderedItems(visibleIndex: null, rowStarts: const []);
    }
    final starts = <double>[];
    for (var i = first.key; i < indexes.length; i++) {
      final rect = positions[i];
      if (rect == null ||
          (starts.isNotEmpty && rect.top <= first.value.top + starts.last)) {
        break;
      }
      starts.add(rect.top - first.value.top);
    }
    return ExploreRenderedItems(visibleIndex: first.key, rowStarts: starts);
  }
}
