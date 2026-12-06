import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../category_tree.dart';
import '../../models.dart';
import '../app_scope.dart';
import 'choice_panel.dart';
import 'focus_ring.dart';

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
            contentPadding: const EdgeInsets.symmetric(vertical: 8),
            prefixIcon: const Icon(Icons.search_rounded, size: 18),
            prefixIconConstraints: const BoxConstraints(
              minWidth: 38,
              minHeight: 36,
            ),
            hintText: tr('搜索分类'),
            border: const OutlineInputBorder(),
          ),
        ),
        if (!searching && current != null)
          Row(
            children: [
              Expanded(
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
              TextButton(
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 32),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                onPressed: () => widget.onSelected(current.id),
                child: Text(tr('查看此分类')),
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
            child: GridView.builder(
              key: ValueKey((current?.id, _query)),
              shrinkWrap: true,
              padding: const EdgeInsets.all(6),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: switch (form) {
                  FormFactor.phone => 3,
                  FormFactor.pad || FormFactor.window => 5,
                  FormFactor.television => 4,
                },
                mainAxisSpacing: 4,
                crossAxisSpacing: 8,
                mainAxisExtent: categoryButtonHeight(form) + 6,
              ),
              itemCount: items.length,
              itemBuilder: (context, index) => _cell(items[index], showPaths),
            ),
          ),
      ],
    );
  }

  Widget _crumb(String label, VoidCallback? onTap) => TextButton(
    style: TextButton.styleFrom(
      minimumSize: const Size(0, 32),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      padding: const EdgeInsets.symmetric(horizontal: 6),
    ),
    onPressed: onTap,
    child: _groupLabel(label),
  );

  Widget _groupLabel(String label) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 144),
    child: FittedBox(fit: BoxFit.scaleDown, child: Text(label, maxLines: 1)),
  );

  Widget _cell(CatalogCategory item, bool showPath) {
    final tree = widget.tree;
    final branch = tree.childrenOf(item.id).isNotEmpty;
    final selected = item.id == widget.selected;
    final colors = Theme.of(context).colorScheme;
    final shownSubtitle = showPath ? _pathSubtitle(item) : '';
    return FocusRing(
      radius: 12,
      child: Material(
        color: selected ? colors.secondaryContainer : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: selected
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
                  Flexible(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(widget.labelOf(item), maxLines: 1),
                          ),
                        ),
                        if (shownSubtitle.isNotEmpty)
                          Flexible(
                            child: Text(
                              shownSubtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodySmall,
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
