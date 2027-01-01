import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../dock_preferences.dart';
import '../theme/isle_theme.dart';
import '../theme/motion.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import 'dock_glass.dart';
import 'dock_motion.dart';
import 'page_transition.dart';

class NavigationDock extends StatefulWidget {
  const NavigationDock({
    super.key,
    this.translation,
    this.preferences = const DockPreferences(),
    this.frostedSkin = false,
    this.bottomInset = 0,
    this.preview = false,
    required this.destinations,
    required this.selectedIndex,
    required this.onSelected,
  });

  static double _barHeight(BuildContext context) =>
      64.0 + (MediaQuery.textScalerOf(context).scale(12) - 12).clamp(0.0, 3.6);
  static const _bottomGap = 10.0;
  static const _floatingItemWidth = 76.5;
  static const _floatingSideGap = 24.0;
  static const _classicHeight = 72.0;
  static const _compactHeight = 60.0;

  static double extentOf(
    BuildContext context, {
    DockStyle style = DockStyle.floating,
  }) {
    if (style == DockStyle.classic) {
      final theme = Theme.of(context);
      return OperationSkin.isIsle(theme) || OperationSkin.isPictorial(theme)
          ? _compactHeight
          : _classicHeight;
    }
    return DockGlass.bleed + _barHeight(context) + _bottomGap;
  }

  final Animation<double>? translation;
  final DockPreferences preferences;
  final bool frostedSkin;
  final double bottomInset;
  final bool preview;
  final List<NavigationDestination> destinations;
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  @override
  State<NavigationDock> createState() => _NavigationDockState();
}

class _NavigationDockState extends State<NavigationDock>
    with SingleTickerProviderStateMixin {
  static const _inset = 4.0;
  bool _isle = false;
  bool _pictorial = false;
  DockMaterial get _material => !_pictorial && (_isle || widget.frostedSkin)
      ? widget.preferences.material
      : DockMaterial.solid;
  double get _opacity =>
      _pictorial ? 1.0 : widget.preferences.opacityFor(_material);
  bool get _isLiquid => _material == DockMaterial.liquidGlass;
  late final _motion = DockMotion(this, widget.selectedIndex, liquid: _isLiquid)
    ..addListener(_syncHighlight);
  late int _highlighted = widget.selectedIndex;
  int? _pointer;
  Offset _downAt = Offset.zero;
  Offset _touch = Offset.zero;
  int? _preview;
  bool _dragging = false;
  VelocityTracker? _velocity;
  bool _reduced = false;

  void _syncHighlight() {
    final nearest = _motion.position.round().clamp(
      0,
      widget.destinations.length - 1,
    );
    if (!_dragging && nearest != (_preview ?? widget.selectedIndex)) return;
    if (_highlighted != nearest) setState(() => _highlighted = nearest);
  }

  void _jump(int index) {
    _highlighted = index;
    _motion.jump(index);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    if (isle != _isle || pictorial != _pictorial) {
      _isle = isle;
      _pictorial = pictorial;
      _clearTouch();
      _jump(widget.selectedIndex);
      _motion.setLiquid(_isLiquid);
    }
    final active = TickerMode.valuesOf(context).enabled;
    _reduced =
        !active ||
        Motion.reduced(context) ||
        MediaQuery.highContrastOf(context);
    if (!active) _clearTouch();
    if (_reduced) _jump(_preview ?? widget.selectedIndex);
  }

  @override
  void didUpdateWidget(NavigationDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.preferences.material != oldWidget.preferences.material ||
        widget.frostedSkin != oldWidget.frostedSkin) {
      _motion.setLiquid(_isLiquid);
    }
    if (widget.preferences.style != oldWidget.preferences.style ||
        widget.destinations.length != oldWidget.destinations.length ||
        _pointer != null &&
            widget.destinations.indexed.any((entry) {
              final (index, item) = entry;
              final previous = oldWidget.destinations[index];
              return previous.key != item.key ||
                  previous.label != item.label ||
                  previous.enabled != item.enabled;
            })) {
      _clearTouch();
      _jump(widget.selectedIndex);
    } else if (widget.preferences.style == DockStyle.floating &&
        _pointer == null &&
        widget.selectedIndex != oldWidget.selectedIndex) {
      _moveLens(widget.selectedIndex.toDouble());
    }
  }

  @override
  void dispose() {
    _clearTouch();
    _motion.dispose();
    super.dispose();
  }

  void _clearTouch() {
    _pointer = null;
    _preview = null;
    _velocity = null;
    _dragging = false;
  }

  double _index(double dx, double pitch, double leftEdge) {
    final raw = (dx - leftEdge) / pitch - .5;
    final edge = raw.clamp(0.0, widget.destinations.length - 1.0);
    if (!_isLiquid) return edge;
    final over = raw - edge;
    return edge + over / (1 + over.abs() * 8);
  }

  void _moveLens(double index, {double? releaseSpeed}) {
    if (_reduced ||
        _pictorial ||
        widget.preferences.style == DockStyle.classic) {
      _jump(index.round());
    } else {
      _motion.move(index, held: _pointer != null, releaseSpeed: releaseSpeed);
    }
  }

  void _down(PointerDownEvent event, double pitch, double leftEdge) {
    if (_pointer != null || event.buttons != kPrimaryButton) return;
    _pointer = event.pointer;
    _downAt = _touch = event.localPosition;
    _velocity = VelocityTracker.withKind(event.kind)
      ..addPosition(event.timeStamp, _touch);
    setState(() => _preview = _index(_touch.dx, pitch, leftEdge).round());
    _moveLens(_preview!.toDouble());
  }

  void _move(PointerMoveEvent event, double pitch, double leftEdge) {
    if (event.pointer != _pointer) return;
    _touch = event.localPosition;
    _velocity!.addPosition(event.timeStamp, _touch);
    if (!_dragging && (_touch.dx - _downAt.dx).abs() < 4) return;
    _dragging = true;
    final next = _index(_touch.dx, pitch, leftEdge);
    if (next.round() != _preview && event.kind == PointerDeviceKind.touch) {
      HapticFeedback.selectionClick();
    }
    setState(() => _preview = next.round());
    _moveLens(next);
  }

  void _release(PointerEvent event, double pitch, double leftEdge) {
    if (event.pointer != _pointer) return;
    final point = event.localPosition;
    final cancel =
        event is PointerCancelEvent || point.dy > 110 || point.dy < -48;
    double? speed;
    if (_dragging && !cancel) {
      _velocity!.addPosition(event.timeStamp, point);
      speed = _velocity!.getVelocity().pixelsPerSecond.dx;
    }
    final travel = speed != null && speed.abs() > 650
        ? (speed * .06).clamp(-pitch, pitch)
        : 0.0;
    final target = cancel
        ? widget.selectedIndex
        : _index(point.dx + travel, pitch, leftEdge).round();
    final activate = !cancel && widget.destinations[target].enabled;
    setState(_clearTouch);
    _moveLens(
      (activate ? target : widget.selectedIndex).toDouble(),
      releaseSpeed: speed == null ? null : speed / pitch,
    );
    if (activate) widget.onSelected(target);
  }

  Widget _trackDrag({
    required double pitch,
    required double leftEdge,
    required Widget child,
  }) => Listener(
    behavior: HitTestBehavior.opaque,
    onPointerDown: (event) => _down(event, pitch, leftEdge),
    onPointerMove: (event) => _move(event, pitch, leftEdge),
    onPointerUp: (event) => _release(event, pitch, leftEdge),
    onPointerCancel: (event) => _release(event, pitch, leftEdge),
    child: child,
  );

  Widget _floatingSurface(
    double width,
    double pitch,
    double barHeight,
    double opacity,
    Widget buttons,
  ) {
    if (_pictorial) {
      final colors = Theme.of(context).colorScheme;
      return DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surfaceContainer,
          borderRadius: BorderRadius.circular(PictorialTheme.groupRadius),
          border: Border.all(
            color: MediaQuery.highContrastOf(context)
                ? colors.outline
                : colors.outlineVariant,
          ),
        ),
        child: buttons,
      );
    }
    final liquid = _isLiquid;
    final lift = liquid ? _motion.lift.clamp(0.0, 1.05) : 0.0;
    final stretch = liquid ? _motion.stretch.clamp(-.05, .22) : 0.0;
    final drag = (_touch.dx - _downAt.dx) / width;
    final pull = (drag * 8).clamp(-2.5, 2.5) * lift;
    final center = _inset + (_motion.position + .5) * pitch;
    final rest = Rect.fromCenter(
      center: Offset(center, barHeight / 2),
      width: pitch,
      height: barHeight - 2 * _inset,
    );
    final Rect lens;
    if (liquid) {
      final lensWidth = (pitch * (1 + stretch) + 12 * lift).clamp(1.0, width);
      final half = lensWidth / 2;
      lens = Rect.fromCenter(
        center: Offset(
          center.clamp(half - 2 - pull, width - half + 2 - pull),
          barHeight / 2 - lift,
        ),
        width: lensWidth,
        height: rest.height + 16 * lift - 23 * stretch,
      );
    } else {
      lens = rest;
    }
    return Transform.translate(
      offset: Offset(pull, 0),
      child: DockGlass(
        selection: rest,
        lens: lens,
        focusOffset:
            lens.center -
            Offset(
              _inset + (_motion.position.round() + .5) * pitch,
              barHeight / 2,
            ),
        lift: lift,
        touch: _touch - Offset(pull, 0),
        leftEdge: _inset,
        material: _material,
        opacity: opacity,
        child: buttons,
      ),
    );
  }

  double _minimumWidth(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(12) / 12;
    return widget.destinations.length *
        IsleTheme.touchTarget.width *
        scale.clamp(1.0, 1.3);
  }

  Widget _classicBar(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final media = MediaQuery.of(context);
    final padding = widget.preview
        ? EdgeInsets.zero
        : media.padding.copyWith(top: 0, bottom: widget.bottomInset);
    if (_pictorial) return _compactBar(context, padding, colors.surface);
    final requestedOpacity = _opacity;
    final frosted =
        _material == DockMaterial.frosted &&
        (!_isle || requestedOpacity > 0) &&
        !OperationSkin.usesStaticGlass(theme);
    final opacity = media.highContrast ? 1.0 : requestedOpacity;
    final background = colors.surfaceContainer.withValues(alpha: opacity);
    final bar = _isle
        ? _compactBar(context, padding, background)
        : widget.destinations.length == 1
        ? ColoredBox(
            color: background,
            child: Padding(
              padding: padding,
              child: SizedBox(
                width: double.infinity,
                height: NavigationDock._classicHeight,
                child: _DockButton(
                  key: widget.destinations.single.key,
                  item: widget.destinations.single,
                  active: true,
                  selected: true,
                  compact: false,
                  handleTap: true,
                  onTap: () => widget.onSelected(0),
                ),
              ),
            ),
          )
        : Theme(
            data: theme.copyWith(splashFactory: NoSplash.splashFactory),
            child: NavigationBar(
              height: NavigationDock._classicHeight,
              indicatorColor: Colors.transparent,
              overlayColor: const WidgetStatePropertyAll(Colors.transparent),
              backgroundColor: background,
              labelTextStyle: WidgetStateProperty.resolveWith((states) {
                final selected = states.contains(WidgetState.selected);
                return theme.textTheme.labelMedium?.copyWith(
                  fontSize: 12,
                  height: 1.33,
                  letterSpacing: .5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? colors.onSurface : colors.onSurfaceVariant,
                );
              }),
              selectedIndex: widget.selectedIndex,
              onDestinationSelected: widget.onSelected,
              destinations: widget.destinations,
            ),
          );
    return ClipRect(
      child: BackdropFilter(
        enabled:
            frosted && opacity < .995 && TickerMode.valuesOf(context).enabled,
        filter: DockGlass.frostedBlur,
        child: MediaQuery(
          data: media.copyWith(padding: padding),
          child: LayoutBuilder(
            builder: (context, constraints) {
              if (!_isle &&
                  widget.destinations.length > 1 &&
                  constraints.maxWidth - padding.horizontal <
                      _minimumWidth(context)) {
                return _compactBar(context, padding, background);
              }
              return bar;
            },
          ),
        ),
      ),
    );
  }

  Widget _compactBar(
    BuildContext context,
    EdgeInsets padding,
    Color background,
  ) {
    final colors = Theme.of(context).colorScheme;
    final count = widget.destinations.length;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: background,
        border: Border(
          top: BorderSide(
            color: _pictorial && MediaQuery.highContrastOf(context)
                ? colors.outline
                : colors.outlineVariant.withValues(alpha: background.a),
            width: _pictorial ? 1 : .7,
          ),
        ),
      ),
      child: Padding(
        padding: padding,
        child: SizedBox(
          height: NavigationDock.extentOf(context, style: DockStyle.classic),
          child: MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.3,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final minWidth = _minimumWidth(context);
                final scroll = constraints.maxWidth < minWidth;
                final width = math.max(minWidth, constraints.maxWidth);
                final pitch = width / count;
                final buttons = Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final (index, item) in widget.destinations.indexed)
                      Expanded(
                        key: item.key,
                        child: _DockButton(
                          item: item,
                          active: (_preview ?? widget.selectedIndex) == index,
                          selected: widget.selectedIndex == index,
                          compact: pitch < 60,
                          isle: _isle,
                          handleTap: scroll,
                          onTap: () => widget.onSelected(index),
                        ),
                      ),
                  ],
                );
                if (scroll) {
                  return SingleChildScrollView(
                    primary: false,
                    scrollDirection: Axis.horizontal,
                    child: SizedBox(width: width, child: buttons),
                  );
                }
                return _trackDrag(pitch: pitch, leftEdge: 0, child: buttons);
              },
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.preferences.style == DockStyle.classic) {
      return _classicBar(context);
    }
    final count = widget.destinations.length;
    assert(count > 0);
    final padding = widget.preview
        ? EdgeInsets.zero
        : MediaQuery.paddingOf(context);
    final preferredGap = count > 5 ? 12.0 : NavigationDock._floatingSideGap;
    final barHeight = NavigationDock._barHeight(context);
    final opacity = _opacity;
    final transparent =
        _isle && opacity == 0 && !MediaQuery.highContrastOf(context);
    final refracting =
        _isLiquid && !transparent && DockGlass.canRefract(context);
    final Listenable? translation = !refracting
        ? null
        : widget.preview
        ? Scrollable.maybeOf(context, axis: Axis.vertical)?.position
        : widget.translation;

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final safeWidth = constraints.maxWidth - padding.horizontal;
          final minWidth = _minimumWidth(context) + 2 * _inset;
          final sideGap = _isle || _pictorial
              ? ((safeWidth - minWidth) / 2).clamp(4.0, preferredGap)
              : preferredGap;
          final available = safeWidth - 2 * sideGap;
          final scroll = available < minWidth;
          final width = scroll
              ? minWidth
              : math.min(
                  available,
                  NavigationDock._floatingItemWidth * count + 2 * _inset,
                );
          final pitch = (width - 2 * _inset) / count;
          if (pitch < 12) return const SizedBox.shrink();
          final surface = AnimatedBuilder(
            animation: translation != null
                ? Listenable.merge([_motion, translation])
                : _motion,
            builder: (context, child) => transparent
                ? child!
                : _floatingSurface(width, pitch, barHeight, opacity, child!),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: _inset),
              child: Row(
                children: [
                  for (final (index, item) in widget.destinations.indexed)
                    Expanded(
                      child: _DockButton(
                        key: item.key,
                        item: item,
                        active: _pictorial
                            ? (_preview ?? widget.selectedIndex) == index
                            : _highlighted == index,
                        selected: widget.selectedIndex == index,
                        compact: pitch < 60,
                        isle: _isle,
                        handleTap: scroll,
                        onTap: () => widget.onSelected(index),
                      ),
                    ),
                ],
              ),
            ),
          );
          final dock = SizedBox(
            width: width,
            height: barHeight,
            child: refracting ? surface : RepaintBoundary(child: surface),
          );
          return Padding(
            padding: EdgeInsets.fromLTRB(
              sideGap + padding.left,
              DockGlass.bleed,
              sideGap + padding.right,
              NavigationDock._bottomGap + padding.bottom,
            ),
            child: Center(
              heightFactor: 1,
              child: scroll
                  ? SingleChildScrollView(
                      primary: false,
                      scrollDirection: Axis.horizontal,
                      child: dock,
                    )
                  : _trackDrag(pitch: pitch, leftEdge: _inset, child: dock),
            ),
          );
        },
      ),
    );
  }
}

class _DockButton extends StatefulWidget {
  const _DockButton({
    super.key,
    required this.item,
    required this.active,
    required this.selected,
    required this.compact,
    required this.onTap,
    this.isle = false,
    this.handleTap = false,
  });
  final NavigationDestination item;
  final bool active;
  final bool selected;
  final bool compact;
  final bool isle;
  final bool handleTap;
  final VoidCallback onTap;

  @override
  State<_DockButton> createState() => _DockButtonState();
}

class _DockButtonState extends State<_DockButton> {
  bool _highlight = false;
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final pictorial = OperationSkin.isPictorial(theme);
    final rectangular = widget.isle || pictorial;
    final item = widget.item;
    final color = switch ((item.enabled, rectangular, widget.active)) {
      (false, _, _) => theme.disabledColor,
      (true, true, true) => colors.primary,
      (true, true, false) => colors.onSurfaceVariant,
      (true, false, true) => Color.lerp(colors.onSurface, colors.primary, .64)!,
      (true, false, false) => Color.lerp(
        colors.onSurface,
        colors.onSurfaceVariant,
        .46,
      )!,
    };
    final side = _highlight
        ? BorderSide(
            color: pictorial ? colors.onSurface : colors.primary,
            width: 2,
          )
        : BorderSide.none;
    final duration = Motion.of(context, Motion.short);
    final button = Semantics(
      button: true,
      enabled: item.enabled,
      selected: widget.selected,
      onTap: item.enabled ? widget.onTap : null,
      child: FocusableActionDetector(
        enabled: item.enabled,
        mouseCursor: item.enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onShowFocusHighlight: (value) => setState(() => _highlight = value),
        onShowHoverHighlight: (value) => setState(() => _hover = value),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onTap();
              return null;
            },
          ),
        },
        child: AnimatedContainer(
          duration: duration,
          margin: EdgeInsets.all(widget.compact ? 2 : 4),
          decoration: ShapeDecoration(
            color: _hover && !widget.active
                ? colors.onSurface.withValues(alpha: .06)
                : Colors.transparent,
            shape: rectangular
                ? RoundedRectangleBorder(
                    side: side,
                    borderRadius: BorderRadius.circular(
                      pictorial
                          ? PictorialTheme.controlRadius
                          : IsleTheme.thumbnailRadius,
                    ),
                  )
                : StadiumBorder(side: side),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            spacing: widget.compact ? 1 : 2,
            children: [
              TweenAnimationBuilder<Color?>(
                duration: duration,
                tween: ColorTween(end: color),
                builder: (context, value, child) => IconTheme(
                  data: IconThemeData(
                    color: value,
                    size: widget.compact && !rectangular ? 20 : 24,
                  ),
                  child: child!,
                ),
                child: widget.active
                    ? item.selectedIcon ?? item.icon
                    : item.icon,
              ),
              Flexible(
                child: AnimatedDefaultTextStyle(
                  duration: duration,
                  curve: PageMotion.nonlinearCurve,
                  style: theme.textTheme.labelSmall!.copyWith(
                    fontSize: rectangular
                        ? 11
                        : widget.compact
                        ? 10
                        : null,
                    height: rectangular ? 1.2 : null,
                    color: color,
                    fontWeight: widget.active
                        ? FontWeight.w600
                        : FontWeight.w500,
                  ),
                  child: Text(
                    item.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (!rectangular && !widget.handleTap) return button;
    return Tooltip(
      message: item.tooltip ?? item.label,
      excludeFromSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTap: widget.handleTap && item.enabled ? widget.onTap : null,
        child: pictorial
            ? Stack(
                fit: StackFit.expand,
                children: [
                  button,
                  if (widget.active && item.enabled)
                    Align(
                      alignment: Alignment.topCenter,
                      child: SizedBox(
                        width: 32,
                        height: 3,
                        child: ColoredBox(color: colors.primary),
                      ),
                    ),
                ],
              )
            : button,
      ),
    );
  }
}
