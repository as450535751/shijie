import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../playback_preferences.dart';
import '../../video_zoom.dart';
import '../app_scope.dart';
import '../player/video_zoom_slider.dart';
import '../theme/isle_theme.dart';
import '../theme/motion.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../widgets/focus_ring.dart' show FocusRing, KeyboardControls;
import '../widgets/isle_controls.dart';
import 'live_panel.dart' show livePanelAtSide;

part 'live_settings_home.dart';

enum LiveTool {
  reconnect(Icons.refresh_rounded, '重新连接', '重连'),
  lock(Icons.lock_outline_rounded, '锁定屏幕', '锁屏'),
  rotate(Icons.screen_rotation_alt_rounded, '切换横竖屏', '旋转'),
  record(Icons.fiber_manual_record_outlined, '录制直播', '录制'),
  stop(Icons.stop_circle_outlined, '停止录制', '停止录制'),
  share(Icons.ios_share_rounded, '分享直播间', '分享'),
  favorite(Icons.star_border_rounded, '下一收藏', '下一收藏');

  const LiveTool(this.icon, this.tooltip, this.label);

  final IconData icon;
  final String tooltip;
  final String label;
}

class LiveSettings extends StatefulWidget {
  const LiveSettings({
    super.key,
    required this.tools,
    required this.fit,
    required this.onFit,
    required this.videoZoom,
    required this.activeEnhancement,
    required this.selectedEnhancement,
    required this.onEnhancement,
    required this.backgroundAudio,
    required this.onBackgroundAudio,
    required this.sleepMinutes,
    required this.onSleep,
    required this.superChat,
    required this.onSuperChat,
    this.onRecordingOptions,
  });

  final List<LiveTool> tools;
  final BoxFit fit;
  final ValueChanged<BoxFit> onFit;
  final VideoZoom? videoZoom;
  final VideoEnhancement activeEnhancement;
  final VideoEnhancement selectedEnhancement;
  final ValueChanged<VideoEnhancement>? onEnhancement;
  final bool backgroundAudio;
  final ValueChanged<bool> onBackgroundAudio;
  final int sleepMinutes;
  final ValueChanged<int> onSleep;
  final bool superChat;
  final ValueChanged<bool>? onSuperChat;
  final VoidCallback? onRecordingOptions;

  @override
  State<LiveSettings> createState() => _LiveSettingsState();
}

enum _Page { home, enhancement, timer }

class _LiveSettingsState extends State<LiveSettings> {
  _Page _page = _Page.home;
  _Page _restore = _Page.home;
  bool _closing = false;

  @override
  void didUpdateWidget(LiveSettings oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onEnhancement == null && _restore == _Page.enhancement) {
      _restore = _Page.timer;
      _page = _Page.home;
    }
  }

  void _open(_Page page) {
    if (_closing || _page != _Page.home) return;
    setState(() => _restore = _page = page);
  }

  void _back() {
    if (_closing) return;
    if (_page == _Page.home) {
      _dismiss();
    } else {
      setState(() => _page = _Page.home);
    }
  }

  bool get _current =>
      mounted && !_closing && ModalRoute.isCurrentOf(context) == true;

  void _dismiss([LiveTool? tool]) {
    if (_current) Navigator.pop(context, tool);
  }

  @override
  Widget build(BuildContext context) => PopScope<LiveTool>(
    canPop: _page == _Page.home,
    onPopInvokedWithResult: (didPop, _) {
      if (didPop) {
        _closing = true;
      } else if (_page != _Page.home) {
        _back();
      }
    },
    child: _PanelFrame(
      key: ValueKey(_page),
      title: switch (_page) {
        _Page.home => tr('更多设置'),
        _Page.enhancement => tr('直播画质增强'),
        _Page.timer => tr('定时关闭'),
      },
      onDismiss: _dismiss,
      onBack: _page == _Page.home ? null : _back,
      builder: (layout) => switch (_page) {
        _Page.home => _Home(
          layout: layout,
          settings: widget,
          restore: _restore,
          onOpen: _open,
          onTool: _dismiss,
        ),
        _Page.enhancement => _enhancement(layout),
        _Page.timer => _timer(layout),
      },
    ),
  );

  Widget _enhancement(_Layout layout) {
    final selected = widget.selectedEnhancement;
    final active = widget.activeEnhancement;
    String summary(String choice, String output) =>
        tr('已选：{0} · 当前生效：{1}', [choice, output]);
    final full = summary(selected.label, active.label);
    return _choices(
      layout,
      info: layout.measure(full, _captionStyle).width <= layout.width
          ? full
          : summary(_shortMode(selected), _shortMode(active)),
      description: full,
      options: VideoEnhancement.options(exo: false),
      selected: selected,
      label: (mode) => mode.label,
      compact: (mode) =>
          mode == VideoEnhancement.restore ? tr('低画质修复') : _shortMode(mode),
      onSelect: (mode) {
        if (_current && _page == _Page.enhancement) {
          widget.onEnhancement?.call(mode);
        }
      },
    );
  }

  Widget _timer(_Layout layout) => _choices(
    layout,
    info: tr('到时暂停播放'),
    options: const [15, 30, 60, 90, 0],
    selected: widget.sleepMinutes,
    semantics: (minutes) =>
        minutes == 0 ? tr('关闭定时') : tr('{0} 分钟后暂停播放', [minutes]),
    label: (minutes) => minutes == 0 ? tr('关闭定时') : tr('{0} 分钟', [minutes]),
    onSelect: (minutes) {
      if (_current && _page == _Page.timer) widget.onSleep(minutes);
    },
  );
}

class LiveStreamChoices<T extends Object> extends StatelessWidget {
  const LiveStreamChoices({
    super.key,
    required this.title,
    required this.options,
    required this.selected,
  });

  final String title;
  final Map<T, String> options;
  final T? selected;

  @override
  Widget build(BuildContext context) {
    void close([T? value]) {
      if (ModalRoute.isCurrentOf(context) == true) {
        Navigator.pop<T>(context, value);
      }
    }

    return _PanelFrame(
      title: title,
      onDismiss: close,
      builder: (layout) => _choices<T>(
        layout,
        options: options.keys.toList(growable: false),
        selected: selected,
        label: (value) => options[value]!,
        onSelect: close,
        maxLines: 2,
      ),
    );
  }
}

class _PanelFrame extends StatefulWidget {
  const _PanelFrame({
    super.key,
    required this.title,
    required this.onDismiss,
    required this.builder,
    this.onBack,
  });

  final String title;
  final VoidCallback onDismiss;
  final VoidCallback? onBack;
  final Widget Function(_Layout layout) builder;

  @override
  State<_PanelFrame> createState() => _PanelFrameState();
}

class _PanelFrameState extends State<_PanelFrame> {
  double _drag = 0;

  void _dragStart(DragStartDetails _) => _drag = 0;
  void _dragUpdate(DragUpdateDetails delta) => _drag += delta.primaryDelta ?? 0;

  void _dragEnd(DragEndDetails end) {
    if (_drag >= 36 || (end.primaryVelocity ?? 0) > 250) widget.onDismiss();
  }

  @override
  Widget build(BuildContext context) => KeyboardControls(
    child: CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape, includeRepeats: false):
            widget.onBack ?? widget.onDismiss,
      },
      child: FocusScope(child: LayoutBuilder(builder: _panel)),
    ),
  );

  Widget _panel(BuildContext context, BoxConstraints bounds) {
    final layout = _Layout(context, bounds.maxWidth);
    final header = _header(context, layout);
    final body = Padding(
      padding: EdgeInsets.symmetric(horizontal: layout.inset),
      child: widget.builder(layout),
    );
    final duration = Motion.of(context, Motion.short);
    final content = duration == Duration.zero
        ? body
        : TweenAnimationBuilder<double>(
            tween: Tween(begin: .45, end: 1),
            duration: duration,
            builder: (_, opacity, child) =>
                Opacity(opacity: opacity, child: child),
            child: body,
          );
    if (bounds.maxHeight < 48 + layout.tapHeight) {
      return SingleChildScrollView(
        primary: false,
        child: Column(children: [header, content]),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: bounds.maxHeight - layout.tapHeight,
          ),
          child: header,
        ),
        Flexible(child: content),
      ],
    );
  }

  Widget _header(BuildContext context, _Layout layout) {
    final side = layout.side;
    final colors = layout.colors;
    final strings = MaterialLocalizations.of(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragStart: side ? _dragStart : null,
      onHorizontalDragUpdate: side ? _dragUpdate : null,
      onHorizontalDragEnd: side ? _dragEnd : null,
      onVerticalDragStart: side ? null : _dragStart,
      onVerticalDragUpdate: side ? null : _dragUpdate,
      onVerticalDragEnd: side ? null : _dragEnd,
      child: Stack(
        alignment: Alignment.topCenter,
        children: [
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: math.max(0, layout.inset - 7),
            ),
            child: Row(
              children: [
                if (widget.onBack case final back?)
                  SizedBox(
                    width: layout.tapWidth,
                    child: _Action(
                      label: strings.backButtonTooltip,
                      onTap: back,
                      height: 48,
                      child: Icon(
                        Icons.arrow_back_ios_new_rounded,
                        size: 21,
                        color: colors.primary,
                      ),
                    ),
                  )
                else
                  const SizedBox(width: 7),
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(top: side ? 4 : 12, bottom: 4),
                    child: Semantics(
                      header: true,
                      child: Text(
                        widget.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style:
                            (layout.pictorial
                                    ? PictorialTheme.heading(_titleStyle)
                                    : _titleStyle)
                                .copyWith(color: colors.onSurface),
                      ),
                    ),
                  ),
                ),
                SizedBox(
                  width: layout.tapWidth,
                  child: _Action(
                    label: strings.closeButtonTooltip,
                    onTap: widget.onDismiss,
                    height: 48,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: layout.controlColor,
                        shape: BoxShape.circle,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(5),
                        child: Icon(
                          Icons.close_rounded,
                          size: 20,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (!side)
            Positioned(
              top: 6,
              child: Container(
                width: 34,
                height: 4,
                decoration: BoxDecoration(
                  color: colors.outline,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

Widget _choices<T extends Object>(
  _Layout layout, {
  String? info,
  String? description,
  int? maxLines,
  required List<T> options,
  required T? selected,
  required String Function(T) label,
  String Function(T)? compact,
  String Function(T)? semantics,
  required ValueChanged<T> onSelect,
}) => SingleChildScrollView(
  primary: false,
  padding: EdgeInsets.only(bottom: layout.television ? 4 : 8),
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      if (info != null)
        Container(
          constraints: BoxConstraints(minHeight: layout.television ? 24 : 28),
          padding: const EdgeInsets.only(bottom: 6),
          alignment: AlignmentDirectional.centerStart,
          child: Text(
            info,
            semanticsLabel: description,
            style: _captionStyle.copyWith(
              color: layout.colors.onSurfaceVariant,
            ),
          ),
        ),
      LivePanelOptions<T>(
        options: options,
        selected: selected,
        label: label,
        compact: compact,
        semantics: semantics,
        onSelect: onSelect,
        autofocus: true,
        maxLines: maxLines,
      ),
    ],
  ),
);

class LivePanelOptions<T extends Object> extends StatelessWidget {
  const LivePanelOptions({
    super.key,
    required this.options,
    required this.label,
    required this.onSelect,
    this.selected,
    this.compact,
    this.semantics,
    this.enabled,
    this.autofocus = false,
    this.maxLines,
    this.columns = 2,
  }) : assert(columns > 0);

  final List<T> options;
  final String Function(T) label;
  final ValueChanged<T> onSelect;
  final T? selected;
  final String Function(T)? compact;
  final String Function(T)? semantics;
  final bool Function(T)? enabled;
  final bool autofocus;
  final int? maxLines;
  final int columns;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: _grid);

  Widget _grid(BuildContext context, BoxConstraints bounds) {
    if (options.isEmpty) return const SizedBox.shrink();
    final layout = _Layout(context, bounds.maxWidth);
    final colors = layout.colors;
    final isle = OperationSkin.isIsle(Theme.of(context));
    final filled = layout.neutral || layout.pictorial;
    final selection = filled
        ? colors.primaryContainer
        : colors.primary.withValues(alpha: .14);
    final onSelection = filled ? colors.onPrimaryContainer : colors.primary;
    final centerWithCheck = isle && selected != null;
    const padding = 6.0;
    const spacing = 6.0;
    const checkSize = 16.0;
    const checkGap = 4.0;
    final checkSpace = centerWithCheck
        ? 2 * IsleChoiceLabel.checkSize
        : selected == null
        ? 0.0
        : checkSize + checkGap;
    double cellWidth(int count) =>
        (bounds.maxWidth - spacing * (count - 1)) / count;
    bool fits(String text, double width) =>
        layout.measure(text, _choiceStyle).width + 2 * padding + checkSpace <=
        width;
    bool fitsColumns(int count) {
      if (cellWidth(count) < layout.tapWidth) return false;
      for (var i = 0; i < options.length; i += count) {
        final row = options.skip(i).take(count);
        if (row.length == 1) break;
        final width = cellWidth(row.length);
        if (row.any((value) => !fits((compact ?? label)(value), width))) {
          return false;
        }
      }
      return true;
    }

    var count = math.min(columns, options.length);
    while (count > 1 && !fitsColumns(count)) {
      count--;
    }
    final focus = options.contains(selected) ? selected : options.first;
    Widget choice(T value, double width) {
      final checked = selected == value;
      final available = enabled?.call(value) ?? true;
      final highlighted = checked && (available || !layout.neutral);
      final name = label(value);
      final text = count > 1 && compact != null && !fits(name, width)
          ? compact!(value)
          : name;
      final color = highlighted
          ? onSelection
          : available
          ? colors.onSurface
          : Theme.of(context).disabledColor;
      final style = _choiceStyle.copyWith(
        color: color,
        fontWeight: checked ? FontWeight.w700 : FontWeight.w500,
      );
      return DecoratedBox(
        decoration: BoxDecoration(
          color: checked ? selection : layout.controlColor,
          borderRadius: BorderRadius.circular(
            layout.pictorial ? PictorialTheme.controlRadius : 10,
          ),
          border: highlighted
              ? Border.all(color: colors.primary, width: 1.5)
              : null,
        ),
        child: _Action(
          label: semantics?.call(value) ?? name,
          selected: selected == null ? null : checked,
          autofocus: autofocus && focus == value,
          onTap: available ? () => onSelect(value) : null,
          height: layout.tapHeight,
          padding: const EdgeInsets.all(padding),
          child: centerWithCheck
              ? IsleChoiceLabel(
                  text,
                  selected: checked,
                  checkColor: color,
                  style: style,
                  maxLines: maxLines,
                )
              : Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Flexible(
                      child: Text(
                        text,
                        maxLines: maxLines,
                        overflow: maxLines == null
                            ? null
                            : TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: style,
                      ),
                    ),
                    if (checked) ...[
                      const SizedBox(width: checkGap),
                      Icon(Icons.check_rounded, size: checkSize, color: color),
                    ],
                  ],
                ),
        ),
      );
    }

    Widget optionRow(int start) {
      final row = options.skip(start).take(count);
      if (row.length == 1) return choice(row.first, bounds.maxWidth);
      final width = cellWidth(row.length);
      return IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: spacing,
          children: [
            for (final value in row) Expanded(child: choice(value, width)),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      spacing: layout.television ? 4 : spacing,
      children: [for (var i = 0; i < options.length; i += count) optionRow(i)],
    );
  }
}

String _shortMode(VideoEnhancement mode) => switch (mode) {
  VideoEnhancement.film => tr('影视超分'),
  VideoEnhancement.anime => tr('动漫超分'),
  VideoEnhancement.restore => tr('画质修复'),
  VideoEnhancement.rtx => tr('RTX 超分'),
  _ => mode.label,
};

const _titleStyle = TextStyle(
  fontSize: 18,
  height: 1.25,
  fontWeight: FontWeight.w700,
);
const _bodyStyle = TextStyle(
  fontSize: 15,
  height: 1.3,
  letterSpacing: 0,
  fontWeight: FontWeight.w500,
);
const _captionStyle = TextStyle(fontSize: 13, height: 1.3, letterSpacing: 0);
const _choiceStyle = TextStyle(
  fontSize: 14,
  height: 1.25,
  letterSpacing: 0,
  fontWeight: FontWeight.w700,
);

class _Layout {
  _Layout(BuildContext context, this.panelWidth)
    : colors = Theme.of(context).colorScheme,
      pictorial = OperationSkin.isPictorial(Theme.of(context)),
      glass = OperationSkin.isFrosted(Theme.of(context)),
      neutral = IsleTheme.usesNeutralControls(Theme.of(context)),
      television =
          context.dependOnInheritedWidgetOfExactType<AppScope>()?.television ??
          false,
      _style = DefaultTextStyle.of(context).style,
      _direction = Directionality.of(context),
      _locale = Localizations.maybeLocaleOf(context),
      _media = MediaQuery.of(context);

  final ColorScheme colors;
  final bool pictorial;
  final bool glass;
  final bool neutral;
  Color get controlColor =>
      glass ? FrostedTheme.control(colors) : colors.surfaceContainerHigh;
  final double panelWidth;
  final bool television;
  final TextStyle _style;
  final TextDirection _direction;
  final Locale? _locale;
  final MediaQueryData _media;

  double get tapWidth => television ? 52 : 44;
  double get tapHeight => television ? 48 : 44;
  double get inset => panelWidth <= 320 ? 12 : 16;
  double get width => panelWidth - 2 * inset;
  bool get side => livePanelAtSide(_media.size, _media.viewPadding);

  Size measure(String label, TextStyle style) {
    final painter = TextPainter(
      text: TextSpan(
        text: label,
        style: _style
            .merge(style)
            .copyWith(
              fontWeight: _media.boldText ? FontWeight.bold : null,
              height: _media.lineHeightScaleFactorOverride,
              letterSpacing: _media.letterSpacingOverride,
              wordSpacing: _media.wordSpacingOverride,
            ),
      ),
      textDirection: _direction,
      locale: _locale,
      textScaler: _media.textScaler,
    )..layout();
    final size = painter.size;
    painter.dispose();
    return size;
  }
}

class _Action extends StatelessWidget {
  const _Action({
    super.key,
    required this.label,
    required this.onTap,
    this.onLongPress,
    this.hint,
    required this.height,
    required this.child,
    this.padding = EdgeInsets.zero,
    this.selected,
    this.toggled,
    this.autofocus = false,
  });

  final String label;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final String? hint;
  final double height;
  final EdgeInsetsGeometry padding;
  final bool? selected;
  final bool? toggled;
  final bool autofocus;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pictorial = OperationSkin.isPictorial(theme);
    final radius = pictorial ? PictorialTheme.controlRadius : 10.0;
    final action = Semantics(
      container: true,
      label: label,
      hint: hint,
      enabled: onTap != null,
      button: toggled == null,
      toggled: toggled,
      selected: selected,
      child: Tooltip(
        message: [label, ?hint].join(' · '),
        triggerMode: onLongPress == null ? null : TooltipTriggerMode.manual,
        excludeFromSemantics: true,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onTap,
            onLongPress: onLongPress,
            autofocus: autofocus,
            focusColor: pictorial || IsleTheme.usesNeutralControls(theme)
                ? null
                : theme.colorScheme.onSurface.withValues(alpha: .24),
            onFocusChange: (focused) {
              if (focused &&
                  (autofocus ||
                      FocusManager.instance.highlightMode ==
                          FocusHighlightMode.traditional)) {
                final box = context.findRenderObject();
                if (box is RenderBox && box.attached && box.hasSize) {
                  box.showOnScreen();
                }
              }
            },
            borderRadius: BorderRadius.circular(radius),
            child: ExcludeSemantics(
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: height),
                child: Padding(
                  padding: padding,
                  child: Center(heightFactor: 1, child: child),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return pictorial
        ? FocusRing(radius: radius, offset: 0, scale: 1, child: action)
        : action;
  }
}
