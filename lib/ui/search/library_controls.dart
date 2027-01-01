import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../widgets/focus_ring.dart';
import '../widgets/library_layout.dart';

double librarySearchHeight(BuildContext context) {
  final theme = Theme.of(context);
  if (OperationSkin.isPictorial(theme)) {
    return LibraryLayout.searchHeight(context);
  }
  return OperationSkin.isIsle(theme)
      ? LibraryLayout.target(context).height
      : 40;
}

TextStyle libraryToolbarTitle(
  BuildContext context, {
  TextStyle base = LibraryToolbar.titleStyle,
}) {
  final theme = Theme.of(context);
  return OperationSkin.isPictorial(theme)
      ? PictorialTheme.heading(theme.textTheme.titleLarge!.merge(base))
      : base;
}

class LibraryButtonFocus extends StatelessWidget {
  const LibraryButtonFocus({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => FocusRing(
    radius: OperationSkin.isPictorial(Theme.of(context))
        ? PictorialTheme.controlRadius
        : 20,
    child: child,
  );
}

Widget? activeLibrarySource(
  BuildContext context, {
  required List<SourceSite> sources,
  required String source,
  required VoidCallback onClear,
}) {
  final name = sources.where((site) => site.id == source).firstOrNull?.name;
  if (name == null || name.isEmpty) return null;
  final theme = Theme.of(context);
  final isle = OperationSkin.isIsle(theme);
  final pictorial = OperationSkin.isPictorial(theme);
  final inset = LibraryLayout.inset(context);
  final label = ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 220),
    child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
  );
  return Padding(
    padding: EdgeInsets.fromLTRB(inset, 0, inset, 4),
    child: Align(
      alignment: AlignmentDirectional.centerStart,
      child: SizedBox(
        height: LibraryLayout.searchHeight(context),
        child: isle || pictorial
            ? Tooltip(
                message: tr('清除筛选'),
                child: FilledButton.tonalIcon(
                  style: pictorial
                      ? FilledButton.styleFrom(
                          backgroundColor: theme.colorScheme.primaryContainer,
                          foregroundColor: theme.colorScheme.onPrimaryContainer,
                        )
                      : IsleTheme.tonalButton(theme.colorScheme),
                  onPressed: onClear,
                  iconAlignment: IconAlignment.end,
                  icon: const Icon(Icons.close_rounded, size: 18),
                  label: label,
                ),
              )
            : InputChip(
                label: label,
                onDeleted: onClear,
                deleteButtonTooltipMessage: tr('清除筛选'),
              ),
      ),
    ),
  );
}

class LibraryChoice extends StatelessWidget {
  const LibraryChoice({
    super.key,
    required this.label,
    required this.selected,
    required VoidCallback this.onSelected,
  });

  const LibraryChoice.menu({
    super.key,
    required this.label,
    required this.selected,
  }) : onSelected = null;

  final String label;
  final bool selected;
  final VoidCallback? onSelected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final target = LibraryLayout.target(context);
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    final radius = BorderRadius.circular(
      pictorial
          ? PictorialTheme.controlRadius
          : isle
          ? IsleTheme.thumbnailRadius
          : 8,
    );
    final background = isle || pictorial
        ? selected
              ? colors.primaryContainer
              : pictorial
              ? colors.surfaceContainer
              : colors.surfaceContainerHigh
        : selected
        ? colors.secondaryContainer
        : Colors.transparent;
    final foreground = selected
        ? (isle || pictorial
              ? colors.onPrimaryContainer
              : colors.onSecondaryContainer)
        : colors.onSurface;
    final edge = pictorial && selected
        ? BorderSide(color: colors.primary, width: 1.5)
        : isle || selected
        ? BorderSide.none
        : BorderSide(color: colors.outlineVariant);
    final labelRow = Container(
      constraints: BoxConstraints(
        minWidth: target.width,
        minHeight: target.height,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (selected) ...[
            Icon(Icons.check_rounded, size: 18, color: foreground),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: foreground,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
          if (onSelected == null)
            Icon(Icons.arrow_drop_down_rounded, size: 18, color: foreground),
        ],
      ),
    );
    return Semantics(
      selected: selected,
      button: true,
      child: onSelected == null
          ? Ink(
              decoration: BoxDecoration(
                color: background,
                borderRadius: radius,
                border: pictorial ? Border.fromBorderSide(edge) : null,
              ),
              child: labelRow,
            )
          : FocusRing(
              radius: radius.topLeft.x,
              child: Material(
                color: background,
                shape: RoundedRectangleBorder(borderRadius: radius, side: edge),
                clipBehavior: Clip.antiAlias,
                child: InkWell(onTap: onSelected, child: labelRow),
              ),
            ),
    );
  }
}

Widget? librarySources(
  BuildContext context, {
  required String keyPrefix,
  required double inset,
  required List<SourceSite> sources,
  required String source,
  required ValueChanged<String> onSelected,
}) {
  if (sources.length < 2) return null;
  Widget chip(String id, String label) => LibraryChoice(
    key: ValueKey('$keyPrefix-source-$id'),
    label: label,
    selected: source == id,
    onSelected: () => onSelected(id),
  );

  return Padding(
    padding: EdgeInsets.fromLTRB(inset, 4, inset, 8),
    child: Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        chip('', tr('全部')),
        for (final site in sources) chip(site.id, site.name),
      ],
    ),
  );
}

class LibrarySectionHeader extends StatelessWidget {
  const LibrarySectionHeader({
    super.key,
    required this.inset,
    required this.label,
    this.count,
    this.divider = false,
  });

  final double inset;
  final String label;
  final int? count;
  final bool divider;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pictorial = OperationSkin.isPictorial(theme);
    final countStyle = TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w500,
      color: pictorial
          ? theme.colorScheme.primary
          : theme.colorScheme.onSurfaceVariant,
    );
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(inset, 8, inset, 10),
      sliver: SliverToBoxAdapter(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (divider) const Divider(height: 24),
            Semantics(
              header: true,
              child: Text.rich(
                TextSpan(
                  text: label,
                  children: [
                    if (count != null)
                      TextSpan(
                        text: '  $count',
                        style: pictorial
                            ? PictorialTheme.number(countStyle)
                            : countStyle,
                      ),
                  ],
                ),
                style: pictorial
                    ? theme.appBarTheme.titleTextStyle
                    : theme.textTheme.titleLarge,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Widget libraryTextButton(String label, VoidCallback? onPressed) =>
    LibraryButtonFocus(
      child: TextButton(onPressed: onPressed, child: Text(label)),
    );

Widget libraryToolbarButton(
  BuildContext context,
  String label,
  VoidCallback? onPressed, {
  required IconData icon,
}) => LibraryButtonFocus(
  child: AppScope.formFactorOf(context) == FormFactor.phone
      ? IconButton(tooltip: label, onPressed: onPressed, icon: Icon(icon))
      : TextButton.icon(
          onPressed: onPressed,
          icon: Icon(icon, size: 18),
          label: Text(label),
        ),
);

Widget librarySelectAll(
  BuildContext context, {
  required Set<String> ids,
  required int selected,
  required ValueChanged<Set<String>> onChanged,
}) {
  final isle = OperationSkin.isIsle(Theme.of(context));
  final everything = selected == ids.length && (!isle || ids.isNotEmpty);
  final label = everything ? tr('取消全选') : tr('全选');
  void toggle() => onChanged(everything ? {} : ids);
  final onPressed = isle && ids.isEmpty ? null : toggle;
  if (AppScope.formFactorOf(context) == FormFactor.phone) {
    return IconButton(
      tooltip: label,
      onPressed: onPressed,
      icon: Icon(
        everything ? Icons.deselect_rounded : Icons.select_all_rounded,
      ),
    );
  }
  return libraryTextButton(label, onPressed);
}

class LibrarySearchHeader extends StatelessWidget {
  const LibrarySearchHeader({
    super.key,
    required this.search,
    required this.onClose,
  });

  final Widget search;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final inset = LibraryLayout.inset(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(inset, 0, inset - 8, 0),
      child: SizedBox(
        height: LibraryLayout.toolbarHeight(context),
        child: Row(
          children: [
            Expanded(child: search),
            LibraryButtonFocus(
              child: IconButton(
                tooltip: tr('退出搜索'),
                onPressed: onClose,
                icon: const Icon(Icons.close_rounded),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class LibraryBrowseHeader extends StatelessWidget {
  const LibraryBrowseHeader({
    super.key,
    this.leading,
    required this.title,
    required this.search,
    required this.actions,
  });

  final Widget? leading;
  final String title;
  final Widget search;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => LibraryToolbar(
      leading: leading,
      title: Text(
        title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: libraryToolbarTitle(context),
      ),
      actions: [
        SizedBox(
          width: (constraints.maxWidth - 400).clamp(160.0, 280.0),
          child: search,
        ),
        ...actions,
      ],
    ),
  );
}

class LibrarySelectionHeader extends StatelessWidget {
  const LibrarySelectionHeader({
    super.key,
    required this.count,
    required this.actions,
    this.onClose,
  });

  final int count;
  final List<Widget> actions;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) => LibraryToolbar(
    leading: onClose == null
        ? null
        : IconButton(
            tooltip: tr('退出编辑'),
            onPressed: onClose,
            icon: const Icon(Icons.close_rounded),
          ),
    title: Text(
      tr('已选择 {0} 部', [count]),
      style: Theme.of(context).textTheme.titleLarge,
    ),
    actions: actions,
  );
}

Future<bool> confirmLibraryRemoval({
  required BuildContext context,
  required LocalStore store,
  required String title,
  required String message,
  required String action,
  required int count,
  required Iterable<Object> Function() selectedEntries,
  required VoidCallback onChanged,
}) async {
  if (store.locked) return false;
  final epoch = store.profileEpoch;
  bool invalidate() {
    onChanged();
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(tr('片库已变更，请重新选择'))));
    return false;
  }

  final before = Set<Object>.identity()..addAll(selectedEntries());
  if (before.length != count) return invalidate();
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) {
      final colors = Theme.of(context).colorScheme;
      return AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          LibraryButtonFocus(
            child: TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(context, false),
              child: Text(tr('取消')),
            ),
          ),
          LibraryButtonFocus(
            child: FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: colors.error,
                foregroundColor: colors.onError,
              ),
              onPressed: () => Navigator.pop(context, true),
              child: Text(action),
            ),
          ),
        ],
      );
    },
  );
  if (!context.mounted ||
      confirmed != true ||
      store.locked ||
      store.profileEpoch != epoch) {
    return false;
  }
  final current = selectedEntries().toList();
  if (current.length == count && before.containsAll(current)) return true;
  return invalidate();
}
