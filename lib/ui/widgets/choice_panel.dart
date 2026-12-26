import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../app_scope.dart';
import '../theme/operation_skin.dart';
import 'focus_ring.dart';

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

typedef ChoiceAction = ({String label, IconData icon, VoidCallback onPressed});

Future<T?> showChoicePanel<T>({
  required BuildContext context,
  required String title,
  required List<ChoiceOption<T>> options,
  required T? selected,
  required ChoiceGrid grid,
  List<ChoiceAction>? actions,
  WidgetBuilder? body,
  bool compact = false,
  bool showCount = true,
  Widget? headerTrailing,
}) {
  final form = AppScope.formFactorOf(context);
  final frosted = OperationSkin.isFrosted(Theme.of(context));
  Widget panel(BuildContext context) => _ChoicePanel<T>(
    form: form,
    title: title,
    options: options,
    selected: selected,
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
  switch (form) {
    case FormFactor.phone:
      return showModalBottomSheet<T>(
        context: context,
        isScrollControlled: true,
        showDragHandle: !frosted,
        useSafeArea: true,
        constraints: const BoxConstraints(maxHeight: 640),
        backgroundColor: frosted
            ? Colors.transparent
            : Theme.of(context).colorScheme.surfaceContainerLow,
        builder: frosted
            ? (context) => FrostedSurface(
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(22),
                ),
                child: panel(context),
              )
            : panel,
      );
    case FormFactor.pad || FormFactor.window:
      return showAnchoredPanel<T>(
        context: context,
        width: grid.wideWidth,
        builder: panel,
      );
    case FormFactor.television:
      return showGeneralDialog<T>(
        context: context,
        barrierDismissible: true,
        barrierLabel: MaterialLocalizations.of(
          context,
        ).modalBarrierDismissLabel,
        barrierColor: Colors.black54,
        transitionDuration: const Duration(milliseconds: 220),
        pageBuilder: (context, _, _) {
          final content = SizedBox(
            width: grid.televisionWidth,
            height: double.infinity,
            child: panel(context),
          );
          return Align(
            alignment: Alignment.centerRight,
            child: frosted
                ? FrostedSurface(
                    borderRadius: const BorderRadius.horizontal(
                      left: Radius.circular(22),
                    ),
                    child: content,
                  )
                : Material(
                    color: Theme.of(context).colorScheme.surfaceContainerLow,
                    elevation: 8,
                    child: content,
                  ),
          );
        },
        transitionBuilder: (_, animation, _, child) => SlideTransition(
          position: Tween(begin: const Offset(1, 0), end: Offset.zero).animate(
            CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
          ),
          child: child,
        ),
      );
  }
}

Future<T?> showAnchoredPanel<T>({
  required BuildContext context,
  required double width,
  required WidgetBuilder builder,
}) {
  final navigator = Navigator.of(context);
  final overlay = navigator.overlay!.context.findRenderObject()! as RenderBox;
  final anchor = context.findRenderObject()! as RenderBox;
  return navigator.push(
    _AnchoredRoute<T>(
      anchor:
          anchor.localToGlobal(Offset.zero, ancestor: overlay) & anchor.size,
      width: width,
      builder: builder,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    ),
  );
}

class _ChoicePanel<T> extends StatefulWidget {
  const _ChoicePanel({
    required this.form,
    required this.title,
    required this.options,
    required this.selected,
    required this.columns,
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
  final List<ChoiceAction>? actions;

  final Widget? headerTrailing;

  final WidgetBuilder? body;

  @override
  State<_ChoicePanel<T>> createState() => _ChoicePanelState<T>();
}

class _ChoicePanelState<T> extends State<_ChoicePanel<T>> {
  String? _activeGroup;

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
    final text = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    final television = form == FormFactor.television;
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
    Widget groupChip(String? group, String label, int count) => ChoiceChip(
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: compact ? MaterialTapTargetSize.shrinkWrap : null,
      showCheckmark: false,
      label: Text('$label $count'),
      selected: group == _activeGroup,
      selectedColor: colors.primary.withValues(alpha: 0.16),
      onSelected: (_) => setState(() => _activeGroup = group),
    );
    final delegate = SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: columns,
      mainAxisSpacing: compact ? 4 : spacing,
      crossAxisSpacing: spacing,
      mainAxisExtent: compact
          ? categoryButtonHeight(form)
          : switch (form) {
              FormFactor.phone => 44,
              FormFactor.pad || FormFactor.window => 36,
              FormFactor.television => 48,
            },
    );
    Widget cell(ChoiceOption<T> option) => _ChoiceCell<T>(
      option: option,
      selected: option.value == selected,
      form: form,
      compact: compact,
    );
    final header = Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: (television ? text.headlineSmall : text.titleLarge)
                    ?.copyWith(
                      fontWeight: FontWeight.w700,
                      fontSize: television || form == FormFactor.phone
                          ? null
                          : 17,
                    ),
              ),
              if (showCount)
                Text(
                  tr('{0} 个', [options.length]),
                  style: (television ? text.bodyMedium : text.bodySmall)
                      ?.copyWith(color: colors.onSurfaceVariant),
                ),
            ],
          ),
        ),
        if (widget.headerTrailing case final trailing?)
          Padding(padding: const EdgeInsets.only(left: 8), child: trailing),
        if (form == FormFactor.phone)
          IconButton(
            tooltip: tr('关闭'),
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.close_rounded),
          ),
      ],
    );
    return Padding(
      padding: switch (form) {
        FormFactor.phone => EdgeInsets.fromLTRB(
          16,
          0,
          4,
          20 + (custom == null ? 0 : MediaQuery.viewInsetsOf(context).bottom),
        ),
        FormFactor.pad ||
        FormFactor.window => const EdgeInsets.fromLTRB(16, 12, 16, 12),
        FormFactor.television => const EdgeInsets.fromLTRB(32, 36, 48, 32),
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
                child: GridView.builder(
                  key: ValueKey(_activeGroup),
                  shrinkWrap: true,
                  padding: EdgeInsets.all(television ? 12 : 6),
                  gridDelegate: delegate,
                  itemCount: visible.length,
                  itemBuilder: (context, index) => cell(visible[index]),
                ),
              ),
            ),
          ],
          if (actions case final actions? when actions.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Wrap(
                spacing: 6,
                runSpacing: 8,
                children: [
                  for (final action in actions)
                    FocusRing(
                      radius: 999,
                      child: TextButton.icon(
                        onPressed: () {
                          Navigator.pop(context);
                          action.onPressed();
                        },
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          minimumSize: const Size(0, 36),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        icon: Icon(action.icon, size: 18),
                        label: Text(action.label),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _ChoiceCell<T> extends StatelessWidget {
  const _ChoiceCell({
    required this.option,
    required this.selected,
    required this.form,
    required this.compact,
  });
  final ChoiceOption<T> option;
  final bool selected;
  final FormFactor form;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final radius = switch (form) {
      FormFactor.phone => 12.0,
      FormFactor.pad || FormFactor.window => 10.0,
      FormFactor.television => 14.0,
    };
    final label = Text(
      option.label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: form == FormFactor.television ? 15 : 14,
        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
        color: selected ? colors.onSecondaryContainer : colors.onSurface,
      ),
    );
    return FocusRing(
      radius: radius,
      child: Material(
        color: selected ? colors.secondaryContainer : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radius),
          side: selected
              ? BorderSide.none
              : BorderSide(color: colors.outlineVariant),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          autofocus: selected,
          focusColor: Colors.transparent,
          onTap: () => Navigator.pop(context, option.value),
          child: Semantics(
            selected: selected,
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: compact
                    ? FittedBox(fit: BoxFit.scaleDown, child: label)
                    : label,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _AnchoredRoute<T> extends PopupRoute<T> {
  _AnchoredRoute({
    required this.anchor,
    required this.width,
    required this.builder,
    required this.barrierLabel,
  });
  final Rect anchor;
  final double width;
  final WidgetBuilder builder;
  @override
  final String barrierLabel;

  @override
  Color? get barrierColor => null;
  @override
  bool get barrierDismissible => true;
  @override
  Duration get transitionDuration => const Duration(milliseconds: 150);

  @override
  Widget buildPage(BuildContext context, _, _) {
    final colors = Theme.of(context).colorScheme;
    return CustomSingleChildLayout(
      delegate: _AnchoredLayout(anchor, width),
      child: OperationSkin.isFrosted(Theme.of(context))
          ? FrostedSurface(
              borderRadius: BorderRadius.circular(16),
              child: builder(context),
            )
          : Material(
              color: colors.surfaceContainerHigh,
              elevation: 6,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: BorderSide(color: colors.outlineVariant),
              ),
              clipBehavior: Clip.antiAlias,
              child: builder(context),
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
    return BoxConstraints(
      maxWidth: math.min(width, constraints.maxWidth - _margin * 2),
      minWidth: math.min(width, constraints.maxWidth - _margin * 2),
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
