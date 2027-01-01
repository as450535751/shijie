part of 'player_surface.dart';

class _BarItem {
  const _BarItem(this.child, {required this.id, this.width = 48});

  final Widget child;
  final Object id;
  final double width;
}

class _PlayerBar {
  const _PlayerBar(
    this.buttons, {
    required this.trackHeight,
    required this.separateClock,
    this.height = 48,
    this.bottomInset = 6,
    this.anchor,
  });

  final Widget buttons;
  final double height;
  final double trackHeight;
  final bool separateClock;
  final double bottomInset;
  final Rect? anchor;

  double get extent => bottomInset + height + trackHeight;

  factory _PlayerBar.isle({
    required double width,
    required double rowHeight,
    required List<_BarItem> playback,
    required List<_BarItem> actions,
    required double trackHeight,
    required bool separateClock,
    required _Popup? popup,
  }) {
    final cells = <Widget>[];
    Rect? anchor;
    var top = 0.0;
    double span(List<_BarItem> group) =>
        group.fold(0.0, (sum, item) => sum + item.width);

    void place(List<_BarItem> items, double left) {
      for (final item in items) {
        final size = math.min(width, item.width);
        final rect = Rect.fromLTWH(left, top, size, rowHeight);
        if (popup == item.id) anchor = rect;
        cells.add(
          Positioned.fromRect(
            key: ValueKey(item.id),
            rect: rect,
            child: item.child,
          ),
        );
        left += size;
      }
    }

    void wrap(List<_BarItem> items, {required bool trailing}) {
      var start = 0;
      while (start < items.length) {
        var end = start + 1;
        var used = math.min(width, items[start].width);
        while (end < items.length && used + items[end].width <= width) {
          used += items[end++].width;
        }
        place(items.sublist(start, end), trailing ? width - used : 0);
        top += rowHeight;
        start = end;
      }
    }

    final first = span(playback);
    final last = span(actions);
    if (first + last + 6 <= width) {
      place(playback, 0);
      place(actions, width - last);
      top += rowHeight;
    } else {
      wrap(playback, trailing: false);
      wrap(actions, trailing: true);
    }
    return _PlayerBar(
      Stack(clipBehavior: Clip.none, children: cells),
      height: top,
      separateClock: separateClock,
      trackHeight: trackHeight,
      anchor: anchor,
    );
  }
}
