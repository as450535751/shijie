import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';

class VideoZoom extends ValueNotifier<int> {
  VideoZoom() : super(normal);

  static const minimum = 50;
  static const normal = 100;
  static const maximum = 200;

  @override
  set value(int percent) => super.value = percent.clamp(minimum, maximum);

  Size apply(Size size) => value == normal ? size : size * (value / normal);

  void reset() => value = normal;
}
