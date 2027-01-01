import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../catalog_sort.dart';
import '../../header_preferences.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../source_modules.dart';
import '../../watch_history.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../search/library_controls.dart';
import '../settings/settings_rows.dart';
import '../shell/app_shell.dart';
import '../theme/isle_theme.dart';
import '../theme/motion.dart';
import '../widgets/choice_panel.dart';
import '../widgets/cover_aspect_cache.dart';
import '../widgets/drama_grid.dart';
import '../widgets/drama_tile.dart';
import '../widgets/focus_ring.dart';
import '../widgets/frosted_header.dart';
import '../widgets/library_layout.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/page_header.dart';
import '../widgets/search_field.dart';
import '../widgets/status_view.dart';

typedef _View = ({
  List<WatchEntry> history,
  List<SourceSite> sources,
  String source,
  List<WatchEntry> shown,
  Set<String>? selection,
});

class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key, required this.store, this.root = false});
  final LocalStore store;
  final bool root;

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  final _query = TextEditingController();
  final _titleIndex = TitleSearchIndex();
  final _firstPoster = FocusNode();
  final _searchField = FocusNode();
  final _entered = <Object>{};
  var _source = '';
  var _searching = false;
  Set<String>? _selection;

  @override
  void initState() {
    super.initState();
    if (!widget.root) _keepFocus(_firstPoster);
  }

  @override
  void dispose() {
    _query.dispose();
    _firstPoster.dispose();
    _searchField.dispose();
    super.dispose();
  }

  void _keepFocus(FocusNode target, [FocusNode? fallback]) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !AppScope.of(context).television) return;
        final focused = FocusManager.instance.primaryFocus;
        if (focused != null && focused is! FocusScopeNode) return;
        for (final node in [target, ?fallback]) {
          if (node.context?.mounted ?? false) {
            revealFocus(node);
            return;
          }
        }
      });

  void _startSearch() {
    setState(() => _searching = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchField.requestFocus();
    });
  }

  void _stopSearch() {
    _searchField.unfocus();
    _query.clear();
    if (mounted) setState(() => _searching = false);
  }

  Future<void> _pickSource(_View view) async {
    if (view.sources.length < 2) return;
    ScrollChromeLock.acquire();
    try {
      final picked = await showChoicePanel<String>(
        context: context,
        library: true,
        title: tr('筛选来源'),
        options: [
          ChoiceOption('', tr('全部')),
          for (final site in view.sources) ChoiceOption(site.id, site.name),
        ],
        selected: view.source,
        grid: ChoiceGrid.sources,
        compact: true,
      );
      if (!mounted || picked == null) return;
      setState(() => _source = picked);
    } finally {
      ScrollChromeLock.release();
    }
  }

  Widget? _activeSourceChip(_View view) => activeLibrarySource(
    context,
    sources: view.sources,
    source: view.source,
    onClear: () => setState(() => _source = ''),
  );

  Widget _searchButton() => LibraryButtonFocus(
    child: IconButton(
      tooltip: tr('搜索'),
      onPressed: _startSearch,
      icon: const Icon(Icons.search_rounded),
    ),
  );

  Widget? _filterButton(_View view) {
    if (view.sources.length < 2) return null;
    final active = view.source.isNotEmpty;
    return LibraryButtonFocus(
      child: IconButton(
        tooltip: tr('筛选来源'),
        onPressed: () => _pickSource(view),
        icon: Icon(
          active ? Icons.filter_alt_rounded : Icons.filter_alt_outlined,
        ),
        color: active ? Theme.of(context).colorScheme.primary : null,
        style: IsleTheme.iconOverlay(context),
      ),
    );
  }

  List<Widget> _phoneBrowseActions(_View view) => [
    _searchButton(),
    ?_filterButton(view),
    _layoutButton(),
  ];

  Widget _layoutButton() {
    final layout = widget.store.historyLayout;
    final values = HistoryLayout.values;
    final next = values[(layout.index + 1) % values.length];
    return LibraryButtonFocus(
      child: IconButton(
        tooltip: switch (layout) {
          HistoryLayout.portrait => tr('竖图布局'),
          HistoryLayout.wide => tr('宽图布局'),
          HistoryLayout.waterfall => tr('瀑布流布局'),
        },
        icon: Icon(switch (layout) {
          HistoryLayout.portrait => Icons.grid_view_rounded,
          HistoryLayout.wide => Icons.view_module_rounded,
          HistoryLayout.waterfall => Icons.view_quilt_rounded,
        }, size: 22),
        onPressed: () =>
            saveSetting(context, () => widget.store.setHistoryLayout(next)),
      ),
    );
  }

  void _finishEditing() {
    setState(() => _selection = null);
    _keepFocus(_firstPoster, _searchField);
  }

  void _toggle(String id) => setState(() {
    final selection = {...?_selection};
    if (!selection.remove(id)) selection.add(id);
    _selection = selection;
  });

  Future<void> _remove(Set<String> ids, {required bool clear}) async {
    if (ids.isEmpty) return;
    final confirmed = await confirmLibraryRemoval(
      context: context,
      store: widget.store,
      title: clear ? tr('清空观看记录？') : tr('删除 {0} 条观看记录？', [ids.length]),
      message: clear
          ? tr('将删除当前列出的 {0} 条观看记录，追剧不受影响。', [ids.length])
          : tr('追剧不受影响。'),
      action: clear ? tr('清空') : tr('删除'),
      count: ids.length,
      selectedEntries: () =>
          ids.map(widget.store.watched).whereType<WatchEntry>(),
      onChanged: _finishEditing,
    );
    if (!confirmed || !mounted) return;
    await saveSetting(context, () => widget.store.removeHistory(ids));
    if (!mounted) return;
    setState(() => _selection = null);
    _keepFocus(_firstPoster, _searchField);
  }

  @override
  Widget build(BuildContext context) =>
      LibraryLayout(context: context, child: _page());

  Widget _page() => ListenableBuilder(
    listenable: Listenable.merge([widget.store, _query]),
    builder: (context, _) {
      final history = widget.store.history;
      final sources = watchedSources(history);
      final source = sources.any((site) => site.id == _source) ? _source : '';
      final matches = _titleIndex.matcher(_query.text);
      final shown = [
        for (final entry in history)
          if ((source.isEmpty || entry.drama.source == source) &&
              matches(entry.drama.title))
            entry,
      ];
      final view = (
        history: history,
        sources: sources,
        source: source,
        shown: shown,
        selection: _selection?.intersection({
          for (final entry in shown) entry.drama.id,
        }),
      );
      return PopScope(
        canPop: _selection == null && !_searching,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          if (_selection != null) {
            _finishEditing();
          } else if (_searching) {
            _stopSearch();
          }
        },
        child: switch (AppScope.formFactorOf(context)) {
          FormFactor.phone => _phone(context, view),
          FormFactor.pad || FormFactor.window => _wide(
            context,
            view,
            LibraryLayout.inset(context),
          ),
          FormFactor.television => _television(context, view),
        },
      );
    },
  );

  Set<String> _ids(_View view) => {
    for (final entry in view.shown) entry.drama.id,
  };

  Widget _search({FocusNode? focusNode, bool autofocus = false}) => SearchField(
    hint: tr('搜索观看记录'),
    controller: _query,
    focusNode: focusNode,
    autofocus: autofocus,
    height: LibraryLayout.searchHeight(context),
    onSubmitted: (_) {},
    letterKeyboard: widget.store.televisionKeyboard,
    matches: (query) async {
      final matches = _titleIndex.matcher(query);
      return {
        for (final entry in widget.store.history)
          if (matches(entry.drama.title)) entry.drama.title,
      }.toList();
    },
  );

  Widget _selectAll(_View view) => librarySelectAll(
    context,
    ids: _ids(view),
    selected: view.selection!.length,
    onChanged: (ids) => setState(() => _selection = ids),
  );

  Widget _deleteButton(_View view) {
    final colors = Theme.of(context).colorScheme;
    final selection = view.selection!;
    return LibraryButtonFocus(
      child: FilledButton.icon(
        style: FilledButton.styleFrom(
          backgroundColor: colors.error,
          foregroundColor: colors.onError,
        ),
        onPressed: selection.isEmpty
            ? null
            : () => _remove(selection, clear: false),
        icon: const Icon(Icons.delete_outline_rounded, size: 18),
        label: Text(tr('删除')),
      ),
    );
  }

  List<Widget> _editActions(_View view) => [
    _selectAll(view),
    _deleteButton(view),
    libraryTextButton(tr('完成'), _finishEditing),
  ];

  Widget? _sources(_View view, {required double inset}) => librarySources(
    context,
    keyPrefix: 'history',
    inset: inset,
    sources: view.sources,
    source: view.source,
    onSelected: (id) => setState(() => _source = id),
  );

  Widget _phone(BuildContext context, _View view) {
    final inset = LibraryLayout.inset(context);
    final headerHeight = LibraryLayout.toolbarHeight(context);
    final selection = view.selection;
    final root = widget.root;
    final showSearch = _searching && selection == null;
    final headerPrefs = widget.store.headerPreferences;
    final frosted = headerPrefs.style == HeaderStyle.frostedGradient;
    PreferredSizeWidget buildAppBar({required bool transparent}) => AppBar(
      primary: !transparent,
      toolbarHeight: headerHeight,
      backgroundColor: transparent ? Colors.transparent : null,
      surfaceTintColor: transparent ? Colors.transparent : null,
      elevation: transparent ? 0 : null,
      scrolledUnderElevation: transparent ? 0 : null,
      titleSpacing: showSearch ? 0 : null,
      leading: selection != null
          ? IconButton(
              tooltip: tr('退出编辑'),
              onPressed: _finishEditing,
              icon: const Icon(Icons.close_rounded),
            )
          : _searching
          ? IconButton(
              tooltip: tr('退出搜索'),
              onPressed: _stopSearch,
              icon: const Icon(Icons.close_rounded),
            )
          : null,
      title: showSearch
          ? _search(focusNode: _searchField, autofocus: true)
          : FadeSwitcher(
              duration: Motion.short,
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                key: ValueKey(selection == null),
                selection == null
                    ? tr('观看记录')
                    : tr('已选择 {0} 部', [selection.length]),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
      actions: [
        if (!showSearch)
          FadeSwitcher(
            duration: Motion.short,
            alignment: AlignmentDirectional.centerEnd,
            child: Row(
              key: ValueKey(selection == null),
              mainAxisSize: MainAxisSize.min,
              children: selection == null
                  ? _phoneBrowseActions(view)
                  : [_selectAll(view)],
            ),
          ),
        SizedBox(width: inset - 8),
      ],
    );
    final titleHeader = root
        ? FadeSwitcher(
            child: selection != null
                ? PageHeader(
                    key: const ValueKey('history-selection'),
                    title: tr('已选择 {0} 部', [selection.length]),
                    actions: [
                      _selectAll(view),
                      libraryTextButton(tr('完成'), _finishEditing),
                    ],
                  )
                : _searching
                ? LibrarySearchHeader(
                    key: const ValueKey('history-search'),
                    search: _search(focusNode: _searchField, autofocus: true),
                    onClose: _stopSearch,
                  )
                : PageHeader(
                    key: const ValueKey('history-browse'),
                    title: tr('观看记录'),
                    actions: _phoneBrowseActions(view),
                  ),
          )
        : null;
    final Widget body;
    if (frosted) {
      final topInset = MediaQuery.paddingOf(context).top;
      final headerExtent = topInset + headerHeight;
      final headerChild = root
          ? titleHeader!
          : SizedBox(
              height: headerHeight,
              child: buildAppBar(transparent: true),
            );
      body = SafeArea(
        top: false,
        bottom: false,
        child: Stack(
          fit: StackFit.expand,
          children: [
            _content(
              context,
              view,
              inset: inset,
              top: headerExtent,
              header: [?_activeSourceChip(view)],
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: FrostedPageHeader(
                topInset: topInset,
                opacity: headerPrefs.opacity,
                child: headerChild,
              ),
            ),
          ],
        ),
      );
    } else {
      body = SafeArea(
        top: root,
        bottom: false,
        child: _content(
          context,
          view,
          inset: inset,
          header: [?titleHeader, ?_activeSourceChip(view)],
        ),
      );
    }
    return Scaffold(
      appBar: root || frosted ? null : buildAppBar(transparent: false),
      body: body,
      bottomNavigationBar: selection == null
          ? null
          : LibraryActionBar(actions: [_deleteButton(view)]),
    );
  }

  Widget _wide(BuildContext context, _View view, double inset) => Scaffold(
    body: SafeArea(
      bottom: false,
      child: _content(
        context,
        view,
        inset: inset,
        header: [
          if (view.selection != null)
            LibrarySelectionHeader(
              count: view.selection!.length,
              onClose: _finishEditing,
              actions: _editActions(view),
            )
          else
            LibraryBrowseHeader(
              leading: widget.root ? null : const BackButton(),
              title: tr('观看记录'),
              search: _search(),
              actions: [_layoutButton()],
            ),
          ?_sources(view, inset: inset),
        ],
      ),
    ),
  );

  Widget _television(BuildContext context, _View view) => Scaffold(
    body: SafeArea(
      child: _content(
        context,
        view,
        inset: televisionInset,
        top: 27,
        header: [
          if (view.selection != null)
            LibrarySelectionHeader(
              count: view.selection!.length,
              actions: _editActions(view),
            )
          else
            LibraryToolbar(
              title: Text(
                tr('观看记录'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: libraryToolbarTitle(
                  context,
                  base: const TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              actions: [
                SizedBox(width: 260, child: _search(focusNode: _searchField)),
                _layoutButton(),
              ],
            ),
          ?_sources(view, inset: televisionInset),
        ],
      ),
    ),
  );

  Widget _content(
    BuildContext context,
    _View view, {
    required double inset,
    double top = 0,
    required List<Widget> header,
  }) => LayoutBuilder(
    builder: (context, constraints) {
      final width = (constraints.maxWidth - inset * 2).clamp(
        0.0,
        constraints.maxWidth,
      );
      final layout = widget.store.historyLayout;
      final now = DateTime.now();
      final periods = <WatchPeriod, List<WatchEntry>>{};
      for (final entry in view.shown) {
        periods
            .putIfAbsent(WatchPeriod.of(entry.updatedAt, now), () => [])
            .add(entry);
      }
      return CustomScrollView(
        key: const PageStorageKey('history-posters'),
        slivers: [
          SliverPadding(
            padding: EdgeInsets.only(top: top),
            sliver: SliverList.list(children: header),
          ),
          if (view.shown.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: FadeSwitcher(
                scale: true,
                child: StatusView(
                  key: ValueKey(view.history.isEmpty),
                  title: view.history.isEmpty ? tr('还没有观看记录') : tr('没有匹配的记录'),
                  message: view.history.isEmpty
                      ? missingSourceHint(
                          widget.store.missingSourceRecords().history,
                          tr('条观看记录'),
                        )
                      : null,
                  icon: view.history.isEmpty
                      ? Icons.history_rounded
                      : Icons.search_off_rounded,
                ),
              ),
            )
          else
            for (final MapEntry(key: period, value: entries)
                in periods.entries) ...[
              LibrarySectionHeader(
                inset: inset,
                label: period.label,
                divider: period != periods.keys.first,
              ),
              SliverPadding(
                padding: EdgeInsets.symmetric(horizontal: inset),
                sliver: _periodPosters(context, view, entries, width, layout),
              ),
            ],
          SliverPadding(
            padding: EdgeInsets.only(
              bottom: AppScope.of(context).television
                  ? 27
                  : 32 + ShellBars.bottomInsetOf(context),
            ),
          ),
        ],
      );
    },
  );

  Widget _periodPosters(
    BuildContext context,
    _View view,
    List<WatchEntry> entries,
    double width,
    HistoryLayout layout,
  ) {
    final first = view.shown.first;
    Widget poster(
      BuildContext context,
      int index,
      double width,
      double aspect, {
      int titleMaxLines = 1,
    }) {
      final entry = entries[index];
      return EnterOnce(
        key: ValueKey(entry.drama.id),
        id: entry.drama.id,
        played: _entered,
        index: index,
        child: _poster(
          context,
          entry,
          width,
          view.selection,
          coverAspect: aspect,
          titleMaxLines: titleMaxLines,
          focusNode: entry == first ? _firstPoster : null,
        ),
      );
    }

    if (layout == HistoryLayout.waterfall) {
      const titleMaxLines = 3;
      final (count, spacing) = SliverWaterfall.layout(context, width, 0);
      final tile = SliverWaterfall.tileWidth(width, count, spacing);
      final minimum = DramaTile.minimumCoverHeight(context);
      final gap = DramaTile.captionGap(context);
      final captions = [
        for (final entry in entries)
          gap +
              DramaTile.titleHeight(
                context,
                entry.drama.title,
                tile,
                titleMaxLines,
              ),
      ];
      return CoverAspectBuilder(
        dramaIds: entries.map((entry) => entry.drama.id),
        builder: (context) {
          final aspects = [
            for (final entry in entries)
              CoverAspectCache.of(entry.drama.id) ?? waterfallCoverAspect,
          ];
          return SliverWaterfall(
            width: width,
            itemCount: entries.length,
            estimateHeight: (context, index, tile) =>
                math.max(minimum, tile / aspects[index]) + captions[index],
            itemBuilder: (context, index, tile) => poster(
              context,
              index,
              tile,
              aspects[index],
              titleMaxLines: titleMaxLines,
            ),
          );
        },
      );
    }

    final grid = progressPosterGrid(
      context,
      width,
      wide: layout == HistoryLayout.wide,
      overlayCaption: true,
    );
    return SliverGrid.builder(
      gridDelegate: grid.delegate,
      itemCount: entries.length,
      itemBuilder: (context, index) {
        final child = poster(context, index, grid.tile, grid.aspect);
        return Focus(
          key: child.key,
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: (_, event) => wrapGridRow(
            index,
            grid.delegate.crossAxisCount,
            entries.length,
            event,
          ),
          child: child,
        );
      },
    );
  }

  Widget _poster(
    BuildContext context,
    WatchEntry entry,
    double width,
    Set<String>? selection, {
    required double coverAspect,
    required int titleMaxLines,
    FocusNode? focusNode,
  }) {
    final drama = entry.drama;
    final total = drama.episodes;
    final status = watchPosterProgress(entry, total);
    final overlayCaption = status.caption ?? tr('看到第 {0} 集', [entry.episode]);
    final caption =
        status.caption ??
        (total > 0
            ? tr('看到第 {0} 集 / 共 {1} 集', [entry.episode, total])
            : overlayCaption);
    return ProgressPoster(
      drama: drama,
      width: width,
      focusNode: focusNode,
      progress: status.progress,
      caption: caption,
      overlayCaption: overlayCaption,
      coverAspect: coverAspect,
      titleMaxLines: titleMaxLines,
      tag: SourceSite.byId(drama.source).name,
      selected: selection?.contains(drama.id),
      onTap: selection == null
          ? () => openPage<void>(
              context,
              (_) => DetailPage(store: widget.store, drama: drama),
            )
          : () => _toggle(drama.id),
      onMore: selection == null
          ? () => setState(() => _selection = {drama.id})
          : null,
    );
  }
}
