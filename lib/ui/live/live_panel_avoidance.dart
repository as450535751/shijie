import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../video_zoom.dart';
import '../theme/motion.dart';
import 'live_panel.dart';

class LivePanelAvoidance {
  LivePanelAvoidance(this._pictureSize, this._zoom) {
    _zoom.addListener(schedule);
  }

  final Size? Function() _pictureSize;
  final VideoZoom _zoom;
  final viewport = GlobalKey();
  final _information = GlobalKey();
  final visible = ValueNotifier(false);
  final lift = ValueNotifier(0.0);
  final _channelHeight = ValueNotifier<double?>(null);
  LivePanelAnchor? _active;
  bool _scheduled = false;

  LivePanelAnchor open({required bool channels}) {
    _channelHeight.value = null;
    final anchor = LivePanelAnchor(
      onLayout: schedule,
      channelHeight: channels ? _channelHeight : null,
    );
    _active = anchor;
    visible.value = true;
    return anchor;
  }

  bool current(LivePanelAnchor anchor) => identical(anchor, _active);

  void close(LivePanelAnchor anchor) {
    if (!current(anchor)) return;
    _active = null;
    visible.value = false;
    lift.value = 0;
  }

  void dispose() {
    _zoom.removeListener(schedule);
    _active?.dismiss();
    _active = null;
    visible.dispose();
    lift.dispose();
    _channelHeight.dispose();
  }

  void schedule() {
    if (_scheduled || _active == null) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      final anchor = _active;
      if (anchor == null) return;
      final area = _bounds(viewport);
      final info = _bounds(_information);
      final panel = _bounds(anchor.key);
      final source = _pictureSize();
      if (anchor.side ||
          area == null ||
          area.width >= area.height ||
          info == null ||
          panel == null ||
          source == null ||
          !source.isFinite ||
          source.width <= source.height ||
          source.height <= 1) {
        lift.value = 0;
        _channelHeight.value = null;
        return;
      }
      final fitted = applyBoxFit(BoxFit.contain, source, area.size);
      final picture = Alignment.center.inscribe(
        _zoom.apply(fitted.destination),
        area,
      );
      final needed = math.max(0.0, picture.bottom + 8 - panel.top);
      final room = math.max(0.0, picture.top - info.bottom - 8);
      lift.value = math.min(needed, room);
      if (anchor.channelHeight != null) {
        final limit = panel.bottom - info.bottom - picture.height - 16;
        _channelHeight.value = limit >= 210 ? limit.floorToDouble() : null;
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Rect? _bounds(GlobalKey key) {
    final box = key.currentContext?.findRenderObject();
    if (box is! RenderBox ||
        !box.attached ||
        !box.hasSize ||
        box.size.isEmpty) {
      return null;
    }
    final rect = box.localToGlobal(Offset.zero) & box.size;
    return rect.isFinite ? rect : null;
  }
}

class LivePanelInformation extends StatelessWidget {
  const LivePanelInformation({
    super.key,
    required this.panels,
    required this.child,
  });

  final LivePanelAvoidance panels;
  final Widget child;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: LayoutBuilder(
      builder: (context, bounds) {
        final safe = MediaQuery.viewPaddingOf(context);
        final reserve = livePanelAtSide(bounds.biggest, safe)
            ? livePanelSideWidth(bounds.maxWidth - safe.horizontal) + 12
            : 0.0;
        panels.schedule();
        return SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(20, 16, 20 + reserve, 0),
            child: Align(
              alignment: Alignment.topLeft,
              child: NotificationListener<SizeChangedLayoutNotification>(
                onNotification: (_) {
                  panels.schedule();
                  return false;
                },
                child: SizeChangedLayoutNotifier(
                  key: panels._information,
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: 1),
                    duration: Motion.of(context, Motion.short),
                    curve: const Interval(.5, 1),
                    builder: (_, opacity, child) =>
                        Opacity(opacity: opacity, child: child),
                    child: child,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    ),
  );
}

class LivePanelTranslation extends StatelessWidget {
  const LivePanelTranslation({
    super.key,
    required this.lift,
    required this.child,
    this.enabled = true,
  });

  final ValueListenable<double> lift;
  final Widget child;
  final bool enabled;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<double>(
    valueListenable: lift,
    child: child,
    builder: (context, value, child) => TweenAnimationBuilder<double>(
      duration: enabled ? Motion.of(context, Motion.short) : Duration.zero,
      curve: Motion.standard,
      tween: Tween(end: enabled ? value : 0),
      child: child,
      builder: (_, shift, child) => ClipRect(
        child: Transform.translate(
          offset: enabled ? Offset(0, -shift) : Offset.zero,
          child: child,
        ),
      ),
    ),
  );
}
