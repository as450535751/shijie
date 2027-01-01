import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../app_scope.dart';
import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import 'bar_button.dart';
import 'library_layout.dart';
import 'page_header.dart';
import 'search_field.dart';

class SourceBar extends StatelessWidget {
  const SourceBar({
    super.key,
    required this.source,
    required this.onSwitchSource,
    required this.onOpenSearch,
    required this.onSearchSubmitted,
    this.searchController,
    this.searchKey,
    this.recentSearches = const [],
    this.onForgetSearch,
    this.televisionLeading,
    this.afterSearch = const [],
    this.actions = const [],
  });
  final String source;
  final void Function(BuildContext anchor) onSwitchSource;
  final VoidCallback onOpenSearch;
  final ValueChanged<String> onSearchSubmitted;
  final TextEditingController? searchController;
  final Key? searchKey;
  final List<String> recentSearches;
  final ValueChanged<String>? onForgetSearch;
  final Widget? televisionLeading;
  final List<Widget> afterSearch;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final form = AppScope.formFactorOf(context);
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final hint = tr('在 {0} 中搜索', [source]);
    final switcher = Builder(
      builder: (anchor) => BarButton(
        icon: isle ? Icons.public_outlined : Icons.public_rounded,
        tooltip: tr('切换站源'),
        onPressed: () => onSwitchSource(anchor),
      ),
    );
    final search = BarButton(
      icon: isle ? Icons.search_outlined : Icons.search_rounded,
      tooltip: hint,
      onPressed: onOpenSearch,
    );
    final trailing = [...afterSearch, switcher, ...actions];
    final searchWidth = MediaQuery.sizeOf(context).width >= 900 ? 320.0 : 240.0;
    Widget field(double width) => _RecentSearchField(
      key: searchKey,
      width: width,
      hint: hint,
      controller: searchController,
      recent: recentSearches,
      onSubmitted: onSearchSubmitted,
      onForget: onForgetSearch,
    );
    return switch (form) {
      FormFactor.phone || FormFactor.pad => PageHeader(
        discovery: true,
        title: source,
        actions: [search, ...trailing],
      ),
      FormFactor.window => LayoutBuilder(
        builder: (context, constraints) {
          final inset = LibraryLayout.inset(context);
          final available = math.max(0.0, constraints.maxWidth - inset * 2 + 8);
          final buttonWidth = LibraryLayout.target(context).width;
          final room = available - trailing.length * buttonWidth - 4;
          if (room < 176) {
            final fitsOnOneRow = room >= 120;
            final gap = fitsOnOneRow || afterSearch.isNotEmpty ? 4.0 : 0.0;
            final fieldWidth = fitsOnOneRow
                ? room
                : math.max(
                    0.0,
                    available - afterSearch.length * buttonWidth - gap,
                  );
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                PageHeader(title: source, discovery: true),
                Padding(
                  padding: EdgeInsets.fromLTRB(inset, 0, inset - 8, 4),
                  child: Wrap(
                    alignment: WrapAlignment.end,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      field(fieldWidth),
                      if (gap > 0) SizedBox(width: gap),
                      ...trailing,
                    ],
                  ),
                ),
              ],
            );
          }
          return PageHeader(
            discovery: true,
            title: source,
            actions: [
              field(math.min(searchWidth, room - 56)),
              const SizedBox(width: 4),
              ...trailing,
            ],
          );
        },
      ),
      FormFactor.television => SizedBox(
        height: 48,
        child: Row(
          spacing: 10,
          children: [
            ?televisionLeading,
            Expanded(
              child: Text(
                source,
                textAlign: TextAlign.end,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            search,
            ...trailing,
          ],
        ),
      ),
    };
  }
}

class _RecentSearchField extends StatefulWidget {
  const _RecentSearchField({
    super.key,
    required this.width,
    required this.hint,
    required this.controller,
    required this.recent,
    required this.onSubmitted,
    required this.onForget,
  });
  final double width;
  final String hint;
  final TextEditingController? controller;
  final List<String> recent;
  final ValueChanged<String> onSubmitted;
  final ValueChanged<String>? onForget;

  @override
  State<_RecentSearchField> createState() => _RecentSearchFieldState();
}

class _RecentSearchFieldState extends State<_RecentSearchField> {
  final _ownController = TextEditingController();
  final _focus = FocusNode();
  final _overlay = OverlayPortalController()..show();
  final _link = LayerLink();
  var _active = false;

  TextEditingController get _controller => widget.controller ?? _ownController;

  @override
  void dispose() {
    _ownController.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _pick(String query) {
    _focus.unfocus();
    widget.onSubmitted(query);
  }

  Widget _options(BuildContext context) => ListenableBuilder(
    listenable: _controller,
    builder: (context, _) {
      if (!_active || _controller.text.isNotEmpty || widget.recent.isEmpty) {
        return const SizedBox.shrink();
      }
      final theme = Theme.of(context);
      final isle = OperationSkin.isIsle(theme);
      final pictorial = OperationSkin.isPictorial(theme);
      final colors = theme.colorScheme;
      return CompositedTransformFollower(
        link: _link,
        showWhenUnlinked: false,
        targetAnchor: Alignment.bottomLeft,
        offset: const Offset(0, 4),
        child: Align(
          alignment: Alignment.topLeft,
          child: TextFieldTapRegion(
            child: SizedBox(
              width: widget.width,
              child: Material(
                elevation: isle || pictorial ? 0 : 3,
                color: isle || pictorial ? colors.surfaceContainer : null,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(
                    pictorial
                        ? PictorialTheme.groupRadius
                        : isle
                        ? IsleTheme.groupRadius
                        : 12,
                  ),
                  side: isle || pictorial
                      ? BorderSide(color: colors.outlineVariant)
                      : BorderSide.none,
                ),
                clipBehavior: Clip.antiAlias,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight:
                        (MediaQuery.sizeOf(context).height -
                                MediaQuery.viewInsetsOf(context).bottom -
                                128)
                            .clamp(0.0, 360.0),
                  ),
                  child: ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    children: [
                      for (final query in widget.recent)
                        GestureDetector(
                          onSecondaryTap: () => widget.onForget?.call(query),
                          child: ListTile(
                            minTileHeight: LibraryLayout.target(context).height,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 10,
                            ),
                            leading: const Icon(
                              Icons.history_rounded,
                              size: 18,
                            ),
                            title: Text(
                              query,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            onTap: () => _pick(query),
                            onLongPress: () => widget.onForget?.call(query),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onFocusChange: (value) => setState(() => _active = value),
    child: CompositedTransformTarget(
      link: _link,
      child: OverlayPortal(
        controller: _overlay,
        overlayChildBuilder: _options,
        child: SizedBox(
          width: widget.width,
          child: SearchField(
            height: LibraryLayout.searchHeight(context),
            hint: widget.hint,
            controller: _controller,
            focusNode: _focus,
            onSubmitted: widget.onSubmitted,
          ),
        ),
      ),
    ),
  );
}
