import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/painting.dart' show BoxFit;

Size fittedVideoBox(Size source, Size box, BoxFit fit) {
  if (fit == BoxFit.fill || source.isEmpty || box.isEmpty) return box;
  final horizontal = box.width / source.width;
  final vertical = box.height / source.height;
  return source *
      (fit == BoxFit.cover
          ? math.max(horizontal, vertical)
          : math.min(horizontal, vertical));
}

Size? videoOutputSize(
  Size? source,
  Iterable<Size> displays, {
  required bool allowUpscale,
  bool android = false,
}) {
  if (source == null || !source.isFinite || source.isEmpty) return null;
  var requested = 0.0;
  for (final box in displays) {
    if (!box.isFinite || box.isEmpty) continue;
    requested = math.max(
      requested,
      math.max(box.width / source.width, box.height / source.height),
    );
  }
  if (requested == 0) return null;
  final limit = allowUpscale
      ? math.min(
          2.0,
          math.min(
            (android ? 1920 : 3840) / source.longestSide,
            (android ? 1080 : 2160) / source.shortestSide,
          ),
        )
      : 1.0;
  final scale = math.min(requested, math.max(1.0, limit));
  return Size(
    math.max(1, (source.width * scale).roundToDouble()),
    math.max(1, (source.height * scale).roundToDouble()),
  );
}
