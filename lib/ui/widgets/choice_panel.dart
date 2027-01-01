import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../app_scope.dart';
import '../theme/isle_theme.dart';
import '../theme/motion.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../theme/tokens.dart' show Radii;
import 'focus_ring.dart';
import 'library_layout.dart';

class ChoiceOption<T> {
  const ChoiceOption(this.value, this.label, {this.group = ''});
  final String group;
  final T value;
  final String label;
}

class ChoiceGrid {
  const ChoiceGrid({
    required this.phone,
    required this.wide,
    required this.television,
    required this.wideWidth,
    required this.televisionWidth,
  });
  final int phone;
  final int wide;
  final int television;
  final double wideWidth;
  final double televisionWidth;

  static const sources = ChoiceGrid(
    phone: 3,
    wide: 3,
    television: 2,
    wideWidth: 420,
    televisionWidth: 400,
  );
  static const categories = ChoiceGrid(
    phone: 4,
    wide: 5,
    television: 4,
    wideWidth: 520,
    televisionWidth: 440,
  );
}

double categoryButtonHeight(FormFactor form) => switch (form) {
  FormFactor.phone => 38,
  FormFactor.pad || FormFactor.window => 34,
  FormFactor.television => 40,
};

double _choiceFontSize(FormFactor form) =>
    form == FormFactor.television ? 15 : 14;

typedef ChoiceAction = ({String label, IconData icon, VoidCallback onPressed});

ThemeData? _localPanelTheme(BuildContext context, NavigatorState navigator) {
  final local = Theme.of(context);
  if (!OperationSkin.isPictorial(local)) return null;
  final outer = Theme.of(navigator.context);
  if (OperationSkin.isPictorial(outer) &&
      outer.colorScheme == local.colorScheme) {
    return null;
  }
  return local;
}

Widget _themedPanel(
  BuildContext context,
  ThemeData? theme,
  WidgetBuilder builder,
) => theme == null
    ? builder(context)
    : Theme(
        data: theme,
        child: Builder(builder: builder),
      );

Future<T?> showChoicePanel<T>({
  required BuildContext context,
  required String title,
  required List<ChoiceOption<T>> options,
  required T? selected,
  required ChoiceGrid grid,
  List<ChoiceAction>? actions,
  WidgetBuilder? body,
  bool compact = false,
  bool library = false,
  bool showCount = true,
  Widget? headerTrailing,
  ThemeData? panelTheme,
}) {
  final form = AppScope.formFactorOf(context);
  final landscape =
      form == FormFactor.phone &&
      (library || OperationSkin.isIsle(panelTheme ?? Theme.of(context))) &&
      MediaQuery.orientationOf(context) == Orientation.landscape;
  final panelKey = GlobalKey();
  Widget panel(BuildContext context) {
    final content = _ChoicePanel<T>(
      key: panelKey,
      form: form,
      title: title,
      options: options,
      selected: selected,
      sourceGrid: grid == ChoiceGrid.sources,
      columns: switch (form) {
        FormFactor.phone => grid.phone,
        FormFactor.pad || FormFactor.window => grid.wide,
        FormFactor.television => grid.television,
      },
      actions: actions,
      body: body,
      compact: compact,
      showCount: showCount,
      headerTrailing: headerTrailing,
    );
    return library ? LibraryLayout(context: context, child: content) : content;
  }

  switch (form) {
    case FormFactor.phone when !landscape:
      return showModalBottomSheet<T>(
        context: context,
        isScrollControlled: true,
        showDragHandle: false,
        useSafeArea: true,
        sheetAnimationStyle: Motion.reduced(context)
            ? AnimationStyle.noAnimation
            : null,
        constraints: const BoxConstraints(maxHeight: 640),
        backgroundColor: Colors.transparent,
        elevation: 0,
        builder: (context) => _themedPanel(
          context,
          panelTheme,
          (context) => _ChoiceSheet(library: library, child: panel(context)),
        ),
      );
    case FormFactor.pad || FormFactor.window:
      return showAnchoredPanel<T>(
        context: context,
        width: grid.wideWidth,
        builder: panel,
        panelTheme: panelTheme,
      );
    case FormFactor.television || FormFactor.phone:
      Widget sidePanel(BuildContext context) {
        final theme = Theme.of(context);
        final pictorial = OperationSkin.isPictorial(theme);
        final radius = BorderRadius.horizontal(
          left: Radius.circular(
            pictorial ? PictorialTheme.groupRadius : Radii.xl,
          ),
        );
        final content = SizedBox(
          width: landscape
              ? (MediaQuery.sizeOf(context).width / 2).clamp(320, 416)
              : grid.televisionWidth,
          height: double.infinity,
          child: landscape
              ? SafeArea(
                  bottom: false,
                  minimum: const EdgeInsets.only(top: 12),
                  child: GestureDetector(
                    onHorizontalDragEnd: (details) {
                      if ((details.primaryVelocity ?? 0) > 400) {
                        Navigator.pop(context);
                      }
                    },
                    child: panel(context),
                  ),
                )
              : panel(context),
        );
        return Align(
          alignment: Alignment.centerRight,
          child: OperationSkin.isFrosted(theme)
              ? FrostedSurface(borderRadius: radius, child: content)
              : Material(
                  color: pictorial
                      ? theme.colorScheme.surfaceContainer
                      : theme.colorScheme.surfaceContainerLow,
                  elevation: pictorial || OperationSkin.isIsle(theme) ? 0 : 8,
                  borderRadius: landscape ? radius : null,
                  clipBehavior: landscape ? Clip.antiAlias : Clip.none,
                  child: content,
                ),
        );
      }

      final root = form == FormFactor.television;
      final sideTheme =
          panelTheme ??
          _localPanelTheme(context, Navigator.of(context, rootNavigator: root));
      return showGeneralDialog<T>(
        context: context,
        useRootNavigator: root,
        barrierDismissible: true,
        barrierLabel: MaterialLocalizations.of(
          context,
        ).modalBarrierDismissLabel,
        barrierColor: Colors.black54,
        transitionDuration: Motion.reduced(context)
            ? Duration.zero
            : const Duration(milliseconds: 220),
        pageBuilder: (context, _, _) =>
            _themedPanel(context, sideTheme, sidePanel),
        transitionBuilder: (_, animation, _, child) => SlideTransition(
          position: Tween(begin: const Offset(1, 0), end: Offset.zero).animate(
            CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
          ),
          child: child,
        ),
      );
  }
}

class _ChoiceSheet extends StatelessWidget {
  const _ChoiceSheet({required this.library, required this.child});

  final bool library;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (OperationSkin.isFrosted(theme)) {
      return FrostedSheet(child: child);
    }
    final isle = OperationSkin.isIsle(theme);
    return Material(
      color: OperationSkin.isPictorial(theme)
          ? theme.colorScheme.surfaceContainer
          : theme.colorScheme.surfaceContainerLow,
      shape:
          theme.bottomSheetTheme.shape ??
          const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
          ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            button: true,
            label: MaterialLocalizations.of(context).modalBarrierDismissLabel,
            onTap: () => Navigator.pop(context),
            child: SizedBox.square(
              dimension: isle || library
                  ? IsleTheme.touchTarget.height
                  : kMinInteractiveDimension,
              child: Center(
                child: Container(
                  width: 32,
                  height: 4,
                  decoration: BoxDecoration(
                    color: theme.colorScheme.onSurfaceVariant,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ),
          ),
          Flexible(child: child),
        ],
      ),
    );
  }
}

Future<T?> showAnchoredPanel<T>({
  required BuildContext context,
  required double width,
  required WidgetBuilder builder,
  ThemeData? panelTheme,
}) {
  final navigator = Navigator.of(context);
  final overlay = navigator.overlay!.context.findRenderObject()! as RenderBox;
  final anchor = context.findRenderObject()! as RenderBox;
  return navigator.push(
    _AnchoredRoute<T>(
      panelTheme: panelTheme ?? _localPanelTheme(context, navigator),
      anchor:
          anchor.localToGlobal(Offset.zero, ancestor: overlay) & anchor.size,
      width: width,
      builder: builder,
      reduced: Motion.reduced(context),
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    ),
  );
}

class _ChoicePanel<T> extends StatefulWidget {
  const _ChoicePanel({
    super.key,
    required this.form,
    required this.title,
    required this.options,
    required this.selected,
    required this.columns,
    required this.sourceGrid,
    required this.actions,
    required this.compact,
    required this.showCount,
    this.body,
    this.headerTrailing,
  });
  final FormFactor form;
  final bool compact;
  final bool showCount;
  final String title;
  final List<ChoiceOption<T>> options;
  final T? selected;
  final int columns;
  final bool sourceGrid;
  final List<ChoiceAction>? actions;

  final Widget? headerTrailing;

  final WidgetBuilder? body;

  @override
  State<_ChoicePanel<T>> createState() => _ChoicePanelState<T>();
}

class _ChoicePanelState<T> extends State<_ChoicePanel<T>> {
  String? _activeGroup;
  final _gridScroll = ScrollController();
  bool _positioned = false;

  @override
  void dispose() {
    _gridScroll.dispose();
    super.dispose();
  }

  void _initialPosition(double offset) {
    if (_positioned) return;
    _positioned = true;
    if (offset <= 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_gridScroll.hasClients || _activeGroup != null) return;
      final position = _gridScroll.position;
      if (position.pixels == 0 && position.maxScrollExtent > 0) {
        position.jumpTo(math.min(position.maxScrollExtent, offset));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final _ChoicePanel(
      :form,
      :title,
      :options,
      :selected,
      :columns,
      :actions,
      :compact,
      :showCount,
    ) = widget;
    final theme = Theme.of(context);
    final text = theme.textTheme;
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    final primarySelection = isle || pictorial;
    final library = LibraryLayout.active(context);
    final adaptive = library || primarySelection || widget.sourceGrid;
    final television = form == FormFactor.television;
    final target = television
        ? IsleTheme.televisionTarget
        : IsleTheme.touchTarget;
    final spacing = television ? 12.0 : 8.0;
    final custom = widget.body;
    final grouped =
        custom == null && options.any((option) => option.group.isNotEmpty);
    final groups = <String, List<ChoiceOption<T>>>{};
    if (grouped) {
      for (final option in options) {
        (groups[option.group] ??= []).add(option);
      }
    }
    final visible = groups[_activeGroup] ?? options;
    final footer = actions == null || actions.isEmpty
        ? null
        : Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Wrap(
              spacing: 6,
              runSpacing: 8,
              children: [
                for (final action in actions)
                  FocusRing(
                    radius: pictorial
                        ? PictorialTheme.controlRadius
                        : isle
                        ? Radii.sm
                        : Radii.pill,
                    child: TextButton.icon(
                      onPressed: () {
                        Navigator.pop(context);
                        action.onPressed();
                      },
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        minimumSize: adaptive ? target : const Size(0, 36),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      icon: Icon(action.icon, size: 18),
                      label: Text(action.label),
                    ),
                  ),
              ],
            ),
          );
    final scrollActions = (library || isle) && custom == null && footer != null;
    Widget groupChip(String? group, String label, int count) {
      final active = group == _activeGroup;
      return ChoiceChip(
        visualDensity: adaptive
            ? VisualDensity.standard
            : VisualDensity.compact,
        materialTapTargetSize: adaptive
            ? MaterialTapTargetSize.padded
            : compact
            ? MaterialTapTargetSize.shrinkWrap
            : null,
        showCheckmark: primarySelection,
        checkmarkColor: primarySelection ? colors.onPrimaryContainer : null,
        label: Text('$label $count'),
        labelStyle: primarySelection
            ? text.bodyMedium?.copyWith(
                color: active ? colors.onPrimaryContainer : colors.onSurface,
                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              )
            : null,
        selected: active,
        selectedColor: primarySelection
            ? colors.primaryContainer
            : colors.primary.withValues(alpha: 0.16),
        onSelected: (_) => setState(() => _activeGroup = group),
      );
    }

    final positionSelection = television && (library || isle);
    final focusedIndex = positionSelection
        ? visible.indexWhere((option) => option.value == selected)
        : -1;
    final labelSize = MediaQuery.textScalerOf(
      context,
    ).scale(_choiceFontSize(form));
    final minCellWidth = math.max(target.width, 4 * labelSize + 12);
    final rowHeight = adaptive
        ? math.max(target.height, labelSize * 1.4 + 12)
        : compact
        ? categoryButtonHeight(form)
        : switch (form) {
            FormFactor.phone => 44.0,
            FormFactor.pad || FormFactor.window => 36.0,
            FormFactor.television => 48.0,
          };
    Widget grid(BuildContext context, BoxConstraints constraints) {
      final inset = television ? 12.0 : 6.0;
      final available = constraints.maxWidth - 2 * inset;
      final count = adaptive
          ? ((available + spacing) / (minCellWidth + spacing)).floor().clamp(
              1,
              columns,
            )
          : columns;
      final rowSpacing = compact ? 4.0 : spacing;
      if (positionSelection) {
        _initialPosition(
          (focusedIndex ~/ count - 1) * (rowHeight + rowSpacing),
        );
      }
      return CustomScrollView(
        key: ValueKey(_activeGroup),
        controller: television ? _gridScroll : null,
        shrinkWrap: true,
        semanticChildCount: visible.length,
        slivers: [
          SliverPadding(
            padding: EdgeInsets.all(inset),
            sliver: SliverGrid.builder(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: count,
                mainAxisSpacing: rowSpacing,
                crossAxisSpacing: spacing,
                mainAxisExtent: rowHeight,
              ),
              itemCount: visible.length,
              itemBuilder: (context, index) {
                final option = visible[index];
                final active = option.value == selected;
                return _ChoiceCell<T>(
                  option: option,
                  selected: active,
                  autofocus: positionSelection
                      ? index == math.max(0, focusedIndex)
                      : active,
                  form: form,
                  compact: compact,
                );
              },
            ),
          ),
          if (scrollActions) SliverToBoxAdapter(child: footer),
        ],
      );
    }

    final header = Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                maxLines: adaptive ? 1 : null,
                overflow: adaptive ? TextOverflow.ellipsis : null,
                style: pictorial
                    ? theme.appBarTheme.titleTextStyle
                    : (television ? text.headlineSmall : text.titleLarge)
                          ?.copyWith(
                            fontWeight: FontWeight.w700,
                            fontSize: library && !television
                                ? 21
                                : isle || television || form == FormFactor.phone
                                ? null
                                : 17,
                          ),
              ),
              if (showCount)
                Text(
                  tr('{0} 个', [options.length]),
                  style: (television ? text.bodyMedium : text.bodySmall)
                      ?.copyWith(
                        color: colors.onSurfaceVariant,
                        fontSize: library && !television ? 13 : null,
                      ),
                ),
            ],
          ),
        ),
        if (widget.headerTrailing case final trailing?)
          Padding(
            padding: const EdgeInsets.only(left: 8),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: adaptive
                    ? math.min(168, MediaQuery.sizeOf(context).width * .42)
                    : double.infinity,
              ),
              child: trailing,
            ),
          ),
        if (form == FormFactor.phone)
          IconButton(
            tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.close_rounded),
          ),
      ],
    );
    return Padding(
      padding: switch (form) {
        FormFactor.phone => EdgeInsets.fromLTRB(
          adaptive ? IsleTheme.pageInset : 16,
          0,
          adaptive ? IsleTheme.pageInset - 12 : 4,
          adaptive
              ? 12 +
                    math.max(
                      MediaQuery.viewPaddingOf(context).bottom,
                      MediaQuery.viewInsetsOf(context).bottom,
                    )
              : 20 +
                    (custom == null
                        ? 0
                        : MediaQuery.viewInsetsOf(context).bottom),
        ),
        FormFactor.pad ||
        FormFactor.window => const EdgeInsets.fromLTRB(16, 12, 16, 12),
        FormFactor.television => EdgeInsets.fromLTRB(
          32,
          36,
          adaptive ? IsleTheme.televisionInset : 48,
          32,
        ),
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          header,
          SizedBox(height: compact || !showCount ? 6 : (television ? 20 : 12)),
          if (custom != null)
            Flexible(
              child: Padding(
                padding: EdgeInsets.only(
                  right: form == FormFactor.phone ? 12 : 0,
                ),
                child: custom(context),
              ),
            )
          else ...[
            if (grouped)
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Row(
                  spacing: 8,
                  children: [
                    groupChip(null, tr('全部'), options.length),
                    for (final entry in groups.entries)
                      groupChip(
                        entry.key,
                        entry.key.isEmpty ? tr('未分组') : entry.key,
                        entry.value.length,
                      ),
                  ],
                ),
              ),
            Flexible(
              child: Padding(
                padding: EdgeInsets.only(
                  right: form == FormFactor.phone ? 12 : 0,
                ),
                child: LayoutBuilder(builder: grid),
              ),
            ),
          ],
          if (!scrollActions) ?footer,
        ],
      ),
    );
  }
}

class _ChoiceCell<T> extends StatelessWidget {
  const _ChoiceCell({
    required this.option,
    required this.selected,
    required this.autofocus,
    required this.form,
    required this.compact,
  });
  final ChoiceOption<T> option;
  final bool selected;
  final bool autofocus;
  final FormFactor form;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    final glass = OperationSkin.isFrosted(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    final adaptive = LibraryLayout.adaptive(context);
    final (selection, onSelection) = pictorial
        ? (colors.primaryContainer, colors.onPrimaryContainer)
        : isle
        ? IsleTheme.selectedControl(colors)
        : (colors.secondaryContainer, colors.onSecondaryContainer);
    final radius = pictorial
        ? PictorialTheme.controlRadius
        : isle
        ? IsleTheme.thumbnailRadius
        : switch (form) {
            FormFactor.phone => 12.0,
            FormFactor.pad || FormFactor.window => 10.0,
            FormFactor.television => 14.0,
          };
    final label = Text(
      option.label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: _choiceFontSize(form),
        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
        color: selected && !glass ? onSelection : colors.onSurface,
      ),
    );
    final cell = FocusRing(
      radius: radius,
      offset: pictorial || isle && !selected ? 0 : 3,
      child: Material(
        color: glass
            ? FrostedTheme.control(colors, selected: selected)
            : selected
            ? selection
            : pictorial
            ? colors.surface
            : isle
            ? colors.surfaceContainerHigh
            : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radius),
          side: pictorial && selected
              ? BorderSide(color: colors.primary, width: 1.5)
              : glass
              ? FrostedTheme.edge(colors, selected: selected)
              : isle || selected
              ? BorderSide.none
              : BorderSide(color: colors.outlineVariant),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          autofocus: autofocus,
          focusColor: (isle || pictorial) && form != FormFactor.television
              ? null
              : Colors.transparent,
          onTap: () => Navigator.pop(context, option.value),
          child: Semantics(
            button: true,
            selected: selected,
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: compact && !adaptive
                    ? FittedBox(fit: BoxFit.scaleDown, child: label)
                    : label,
              ),
            ),
          ),
        ),
      ),
    );
    if (!adaptive || form == FormFactor.television) {
      return cell;
    }
    return Tooltip(
      message: option.label,
      excludeFromSemantics: true,
      child: cell,
    );
  }
}

class _AnchoredRoute<T> extends PopupRoute<T> {
  _AnchoredRoute({
    this.panelTheme,
    required this.anchor,
    required this.width,
    required this.builder,
    required this.reduced,
    required this.barrierLabel,
  });
  final ThemeData? panelTheme;
  final Rect anchor;
  final double width;
  final WidgetBuilder builder;
  final bool reduced;
  final _contentKey = GlobalKey();
  @override
  final String barrierLabel;

  @override
  Color? get barrierColor => null;
  @override
  bool get barrierDismissible => true;
  @override
  Duration get transitionDuration => reduced ? Duration.zero : Motion.short;

  @override
  Widget buildPage(BuildContext context, _, _) =>
      _themedPanel(context, panelTheme, _buildPanel);

  Widget _buildPanel(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    final content = KeyedSubtree(key: _contentKey, child: builder(context));
    return CustomSingleChildLayout(
      delegate: _AnchoredLayout(anchor, width),
      child: OperationSkin.isFrosted(theme)
          ? FrostedSurface(
              borderRadius: BorderRadius.circular(16),
              child: content,
            )
          : Material(
              color: isle || pictorial
                  ? colors.surfaceContainer
                  : colors.surfaceContainerHigh,
              elevation: isle || pictorial ? 0 : 6,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(
                  pictorial
                      ? PictorialTheme.groupRadius
                      : isle
                      ? IsleTheme.groupRadius
                      : 16,
                ),
                side: BorderSide(color: colors.outlineVariant),
              ),
              clipBehavior: Clip.antiAlias,
              child: content,
            ),
    );
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    _,
    Widget child,
  ) => FadeTransition(
    opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut),
    child: child,
  );
}

class _AnchoredLayout extends SingleChildLayoutDelegate {
  const _AnchoredLayout(this.anchor, this.width);
  final Rect anchor;
  final double width;
  static const _margin = 16.0;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final panelWidth = math.max(
      0.0,
      math.min(width, constraints.maxWidth - _margin * 2),
    );
    return BoxConstraints(
      maxWidth: panelWidth,
      minWidth: panelWidth,
      maxHeight: math.max(0, constraints.maxHeight - _margin * 2),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final maxTop = math.max(_margin, size.height - childSize.height - _margin);
    return Offset(
      (anchor.right - childSize.width).clamp(
        _margin,
        math.max(_margin, size.width - childSize.width - _margin),
      ),
      math.min(anchor.bottom + 6, maxTop),
    );
  }

  @override
  bool shouldRelayout(_AnchoredLayout oldDelegate) =>
      anchor != oldDelegate.anchor || width != oldDelegate.width;
}
