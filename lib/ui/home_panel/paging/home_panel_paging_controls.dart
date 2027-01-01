import 'package:flutter/gestures.dart' show HitTestResult;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../app_language.dart';
import '../../app_scope.dart' show desktopPlatform;
import '../../theme/motion.dart';
import '../../theme/operation_skin.dart';
import '../../theme/pictorial_theme.dart';
import '../../widgets/focus_ring.dart';
import 'home_panel_paging.dart';

class HomePanelIndicator extends StatelessWidget {
  const HomePanelIndicator({
    super.key,
    required this.page,
    required this.count,
  });

  final int page;
  final int count;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final pictorial = OperationSkin.isPictorial(theme);
    final duration = Motion.of(context, Motion.short);
    final dot = pictorial ? 4.0 : 5.0;
    final inactive = pictorial
        ? colors.onSurfaceVariant.withValues(
            alpha: MediaQuery.highContrastOf(context) ? 1 : .65,
          )
        : colors.onSurface.withValues(alpha: .32);
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      spacing: pictorial ? 6 : 5,
      children: [
        for (var index = 0; index < count; index++)
          AnimatedContainer(
            duration: duration,
            curve: Motion.standard,
            height: dot,
            width: page == index ? (pictorial ? 20 : 18) : dot,
            decoration: ShapeDecoration(
              color: page == index ? colors.primary : inactive,
              shape: const StadiumBorder(),
            ),
          ),
      ],
    );
  }
}

class HomePanelPagingControls extends StatefulWidget {
  const HomePanelPagingControls({
    super.key,
    required this.page,
    required this.count,
    required this.onMove,
  });

  final int page;
  final int count;
  final ValueChanged<int> onMove;

  @override
  State<HomePanelPagingControls> createState() =>
      _HomePanelPagingControlsState();
}

class _HomePanelPagingControlsState extends State<HomePanelPagingControls> {
  final _focus = FocusNode(skipTraversal: true);
  static final _desktopControls = <FocusNode>{};

  @override
  void initState() {
    super.initState();
    if (desktopPlatform) {
      if (_desktopControls.isEmpty) {
        FocusManager.instance.addLateKeyEventHandler(_focusControls);
      }
      _desktopControls.add(_focus);
    }
  }

  @override
  void dispose() {
    if (_desktopControls.remove(_focus) && _desktopControls.isEmpty) {
      FocusManager.instance.removeLateKeyEventHandler(_focusControls);
    }
    _focus.dispose();
    super.dispose();
  }

  static bool _visible(FocusNode node) {
    final context = node.context;
    if (context == null || !context.mounted || !node.canRequestFocus) {
      return false;
    }
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return false;
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(
      result,
      node.rect.center,
      View.of(context).viewId,
    );
    return result.path.any((entry) => entry.target == box);
  }

  static KeyEventResult _focusControls(KeyEvent event) {
    if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.f6) {
      return KeyEventResult.ignored;
    }
    final keys = HardwareKeyboard.instance;
    if (keys.isControlPressed ||
        keys.isAltPressed ||
        keys.isMetaPressed ||
        keyboardControlsFocused(event) ||
        focusedTextField() != null) {
      return KeyEventResult.ignored;
    }
    final visible = _desktopControls.where(_visible).toList()
      ..sort((a, b) => a.rect.top.compareTo(b.rect.top));
    if (visible.isEmpty) return KeyEventResult.ignored;
    final current = visible.indexWhere((node) => node.hasFocus);
    final next = keys.isShiftPressed
        ? (current < 0 ? 0 : current) - 1
        : current + 1;
    visible[next % visible.length].requestFocus();
    return KeyEventResult.handled;
  }

  bool _handles(KeyEvent event) => switch (event.logicalKey) {
    LogicalKeyboardKey.arrowLeft ||
    LogicalKeyboardKey.arrowRight ||
    LogicalKeyboardKey.enter ||
    LogicalKeyboardKey.numpadEnter ||
    LogicalKeyboardKey.space ||
    LogicalKeyboardKey.select => _visible(_focus),
    _ => false,
  };

  void _move(int delta) {
    final target = widget.page + delta;
    if (target < 0 || target >= widget.count) return;
    if (_focus.hasFocus) _focus.requestFocus();
    widget.onMove(delta);
  }

  Widget _button(IconData icon, String tooltip, int delta, bool enabled) =>
      SizedBox.square(
        dimension: HomePanelPaging.targetSize,
        child: FocusRing(
          radius: OperationSkin.isPictorial(Theme.of(context))
              ? PictorialTheme.controlRadius
              : HomePanelPaging.targetSize / 2,
          offset: -2,
          child: IconButton(
            tooltip: tooltip,
            icon: Icon(icon),
            onPressed: enabled ? () => _move(delta) : null,
            style: IconButton.styleFrom(
              visualDensity: VisualDensity.standard,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              padding: EdgeInsets.zero,
            ),
          ),
        ),
      );

  Widget _indicator(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final indicator = Semantics(
      container: true,
      liveRegion: true,
      label: tr('第 {0} 组，共 {1} 组', [widget.page + 1, widget.count]),
      child: ListenableBuilder(
        listenable: _focus,
        builder: (context, child) => Container(
          height: 26,
          decoration: ShapeDecoration(
            color: Colors.transparent,
            shape: StadiumBorder(
              side: _focus.hasPrimaryFocus
                  ? BorderSide(color: colors.primary, width: 2)
                  : BorderSide.none,
            ),
          ),
          child: child,
        ),
        child: HomePanelIndicator(page: widget.page, count: widget.count),
      ),
    );
    if (!desktopPlatform) return indicator;
    return Tooltip(message: tr('按 F6 选择卡片，按左右键翻组'), child: indicator);
  }

  @override
  Widget build(BuildContext context) {
    final forward = Directionality.of(context) == TextDirection.ltr ? 1 : -1;
    return KeyboardControls(
      handles: _handles,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
              _move(-forward),
          const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
              _move(forward),
        },
        child: Focus(
          focusNode: _focus,
          includeSemantics: false,
          child: SizedBox(
            width: HomePanelPaging.controlsWidth,
            height: HomePanelPaging.targetSize,
            child: Row(
              children: [
                _button(
                  Icons.chevron_left_rounded,
                  tr('上一组'),
                  -1,
                  widget.page > 0,
                ),
                Expanded(child: _indicator(context)),
                _button(
                  Icons.chevron_right_rounded,
                  tr('下一组'),
                  1,
                  widget.page + 1 < widget.count,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
