import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../category_tree.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import 'choice_panel.dart';
import 'focus_ring.dart';
import 'library_layout.dart';

class CategoryTreePicker extends StatefulWidget {
  const CategoryTreePicker({
    super.key,
    required this.tree,
    required this.roots,
    required this.selected,
    required this.labelOf,
    required this.onSelected,
  });

  final CategoryTree tree;
  final List<CatalogCategory> roots;
  final String selected;
  final String Function(CatalogCategory) labelOf;
  final ValueChanged<String> onSelected;

  @override
  State<CategoryTreePicker> createState() => _CategoryTreePickerState();
}

class _CategoryTreePickerState extends State<CategoryTreePicker> {
  final _search = TextEditingController();
  List<CatalogCategory> _path = const [];
  String _query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _openPath(List<CatalogCategory> path) {
    FocusScope.of(context).unfocus();
    _search.clear();
    setState(() {
      _path = path;
      _query = '';
    });
  }

  @override
  Widget build(BuildContext context) {
    final form = AppScope.formFactorOf(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    final library = LibraryLayout.active(context);
    final adaptive = isle || pictorial || library;
    final fieldRadius = BorderRadius.circular(
      pictorial ? PictorialTheme.controlRadius : IsleTheme.thumbnailRadius,
    );
    final target = form == FormFactor.television
        ? IsleTheme.televisionTarget
        : IsleTheme.touchTarget;
    final tree = widget.tree;
    final searching = _query.isNotEmpty;
    final current = _path.lastOrNull;
    final rootIds = {for (final item in widget.roots) item.id};
    final leaves = searching
        ? const <CatalogCategory>[]
        : [
            for (final item in tree.leafDescendantsOf(current?.id))
              if (!rootIds.contains(item.id)) item,
          ];
    final items = searching
        ? [
            for (final item in [
              ...widget.roots,
              ...tree.categories.where((item) => item.parent.isNotEmpty),
            ])
              if (widget.labelOf(item).toLowerCase().contains(_query)) item,
          ]
        : [if (current == null) ...widget.roots, ...leaves];
    final showPaths = searching || current == null && leaves.isNotEmpty;
    final columns = switch (form) {
      FormFactor.phone => 3,
      FormFactor.pad || FormFactor.window => 5,
      FormFactor.television => 4,
    };
    final scale = MediaQuery.textScalerOf(context);
    final cellHeight = adaptive
        ? math.max(
            target.height,
            14 +
                scale.scale(14) * 1.4 +
                (showPaths ? scale.scale(13) * 1.4 : 0),
          )
        : categoryButtonHeight(form) + 6;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _search,
          onChanged: (value) =>
              setState(() => _query = value.trim().toLowerCase()),
          decoration: InputDecoration(
            isDense: true,
            constraints: library || pictorial
                ? BoxConstraints.tightFor(
                    height: LibraryLayout.searchHeight(context),
                  )
                : null,
            filled: isle || pictorial,
            fillColor: isle || pictorial ? colors.surfaceContainerHigh : null,
            contentPadding: EdgeInsets.symmetric(
              vertical: library || pictorial ? 0 : 8,
            ),
            prefixIcon: const Icon(Icons.search_rounded, size: 18),
            prefixIconConstraints: BoxConstraints(
              minWidth: 38,
              minHeight: adaptive ? target.height : 36,
            ),
            hintText: tr('搜索分类'),
            border: isle || pictorial
                ? OutlineInputBorder(
                    borderRadius: fieldRadius,
                    borderSide: BorderSide.none,
                  )
                : const OutlineInputBorder(),
            focusedBorder: isle || pictorial
                ? OutlineInputBorder(
                    borderRadius: fieldRadius,
                    borderSide: BorderSide(color: colors.primary, width: 2),
                  )
                : null,
          ),
        ),
        if (!searching && current != null)
          Row(
            children: [
              Expanded(
                flex: adaptive ? 2 : 1,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      _crumb(tr('全部分类'), () => _openPath(const [])),
                      for (var index = 0; index < _path.length; index++) ...[
                        const Icon(Icons.chevron_right_rounded, size: 16),
                        _crumb(
                          widget.labelOf(_path[index]),
                          index == _path.length - 1
                              ? null
                              : () => _openPath(_path.take(index + 1).toList()),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Flexible(
                flex: adaptive ? 1 : 0,
                child: TextButton(
                  style: TextButton.styleFrom(
                    minimumSize: adaptive ? target : const Size(0, 32),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  onPressed: () => widget.onSelected(current.id),
                  child: Text(
                    tr('查看此分类'),
                    maxLines: adaptive ? 2 : null,
                    overflow: adaptive ? TextOverflow.ellipsis : null,
                  ),
                ),
              ),
            ],
          ),

        const SizedBox(height: 4),
        if (items.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Center(child: Text(tr('没有匹配的分类'))),
          )
        else
          Flexible(
            child: LayoutBuilder(
              builder: (context, constraints) => GridView.builder(
                key: ValueKey((current?.id, _query)),
                shrinkWrap: true,
                padding: const EdgeInsets.all(6),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: adaptive
                      ? ((constraints.maxWidth - 4) /
                                (42 + scale.scale(14) * 3.5))
                            .floor()
                            .clamp(1, columns)
                      : columns,
                  mainAxisSpacing: adaptive ? 8 : 4,
                  crossAxisSpacing: 8,
                  mainAxisExtent: cellHeight,
                ),
                itemCount: items.length,
                itemBuilder: (context, index) => _cell(items[index], showPaths),
              ),
            ),
          ),
      ],
    );
  }

  Widget _crumb(String label, VoidCallback? onTap) => TextButton(
    style: TextButton.styleFrom(
      minimumSize: LibraryLayout.adaptive(context) ? null : const Size(0, 32),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      padding: const EdgeInsets.symmetric(horizontal: 6),
    ),
    onPressed: onTap,
    child: _groupLabel(label),
  );

  Widget _groupLabel(String label) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 144),
    child: LibraryLayout.adaptive(context)
        ? Text(label, maxLines: 1, overflow: TextOverflow.ellipsis)
        : FittedBox(fit: BoxFit.scaleDown, child: Text(label, maxLines: 1)),
  );

  Widget _cell(CatalogCategory item, bool showPath) {
    final tree = widget.tree;
    final branch = tree.childrenOf(item.id).isNotEmpty;
    final selected = item.id == widget.selected;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    final primarySelection = isle || pictorial;
    final radius = pictorial
        ? PictorialTheme.controlRadius
        : isle
        ? IsleTheme.thumbnailRadius
        : 12.0;
    final foreground = selected
        ? (primarySelection
              ? colors.onPrimaryContainer
              : colors.onSecondaryContainer)
        : colors.onSurface;
    final shownSubtitle = showPath ? _pathSubtitle(item) : '';
    return FocusRing(
      radius: radius,
      offset: primarySelection ? 0 : 3,
      child: Material(
        color: selected
            ? (primarySelection
                  ? colors.primaryContainer
                  : colors.secondaryContainer)
            : pictorial
            ? colors.surface
            : isle
            ? colors.surfaceContainerHigh
            : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radius),
          side: pictorial && selected
              ? BorderSide(color: colors.primary, width: 1.5)
              : selected || isle
              ? BorderSide.none
              : BorderSide(color: colors.outlineVariant),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: branch
              ? () => _openPath(tree.pathTo(item.id))
              : () => widget.onSelected(item.id),
          child: Semantics(
            selected: selected,
            button: true,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (primarySelection && selected)
                    Icon(Icons.check_rounded, color: foreground, size: 16),
                  Flexible(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child:
                              primarySelection || LibraryLayout.active(context)
                              ? Text(
                                  widget.labelOf(item),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    color: foreground,
                                    fontWeight: selected
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                  ),
                                )
                              : FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    widget.labelOf(item),
                                    maxLines: 1,
                                  ),
                                ),
                        ),
                        if (shownSubtitle.isNotEmpty)
                          Flexible(
                            child: Text(
                              shownSubtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: primarySelection
                                  ? theme.textTheme.bodySmall?.copyWith(
                                      color: foreground,
                                    )
                                  : theme.textTheme.bodySmall,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (branch) const Icon(Icons.chevron_right_rounded, size: 16),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  String _pathSubtitle(CatalogCategory item) {
    final path = widget.tree.pathTo(item.id);
    return path.length > 1
        ? path.take(path.length - 1).map(widget.labelOf).join(' / ')
        : '';
  }
}
