import 'package:flutter/widgets.dart';

class HomePanelInstantPagePhysics extends ClampingScrollPhysics {
  const HomePanelInstantPagePhysics({super.parent});

  @override
  HomePanelInstantPagePhysics applyTo(ScrollPhysics? ancestor) =>
      HomePanelInstantPagePhysics(parent: buildParent(ancestor));

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    if (position is! PageMetrics ||
        position.axis != Axis.horizontal ||
        position.viewportDimension <= 0) {
      return null;
    }
    final page = position.page;
    if (page == null) return null;
    final shift = velocity.abs() > toleranceFor(position).velocity
        ? velocity.sign * 0.5
        : 0.0;
    final width = position.viewportDimension * position.viewportFraction;
    final target = ((page + shift).round() * width).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (target == position.pixels) return null;
    return ScrollSpringSimulation(spring, target, target, 0);
  }
}
