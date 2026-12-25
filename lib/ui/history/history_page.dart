import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../header_preferences.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../source_modules.dart';
import '../../watch_history.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../settings/settings_rows.dart';
import '../shell/app_shell.dart';
import '../theme/motion.dart';
import '../widgets/choice_panel.dart';
import '../widgets/drama_grid.dart';
import '../widgets/drama_tile.dart';
import '../widgets/focus_ring.dart';
import '../widgets/frosted_header.dart';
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

  String _sourceName(_View view) {
    for (final site in view.sources) {
      if (site.id == view.source) return site.name;
    }
    return '';
  }

  Widget? _activeSourceChip(_View view) {
    final name = _sourceName(view);
    if (name.isEmpty) return null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: InputChip(
          label: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 220),
            child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          onDeleted: () => setState(() => _source = ''),
          deleteButtonTooltipMessage: tr('清除筛选'),
        ),
      ),
    );
  }

  Widget _searchButton() => FocusRing(
    radius: 20,
    child: IconButton(
      tooltip: tr('搜索'),
      onPressed: _startSearch,
      icon: const Icon(Icons.search_rounded),
    ),
  );

  Widget? _filterButton(_View view) {
    if (view.sources.length < 2) return null;
    final active = view.source.isNotEmpty;
    return FocusRing(
      radius: 20,
      child: IconButton(
        tooltip: tr('筛选来源'),
        onPressed: () => _pickSource(view),
        icon: Icon(
          active ? Icons.filter_alt_rounded : Icons.filter_alt_outlined,
        ),
        color: active ? Theme.of(context).colorScheme.primary : null,
      ),
    );
  }

  List<Widget> _phoneBrowseActions(_View view) => [
    _searchButton(),
    ?_filterButton(view),
    _wideGridButton(),
  ];

  Widget _wideGridButton() {
    final wide = widget.store.historyWideLayout;
    return FocusRing(
      radius: 20,
      child: IconButton(
        tooltip: tr('宽图布局'),
        isSelected: wide,
        icon: const Icon(Icons.grid_view_rounded, size: 22),
        selectedIcon: const Icon(Icons.view_module_rounded, size: 22),
        onPressed: () async {
          final next = !widget.store.historyWideLayout;
          await saveSetting(
            context,
            () => widget.store.setHistoryWideLayout(next),
          );
          if (mounted) setState(() {});
        },
      ),
    );
  }

  Widget _searchHeader() => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 8, 0),
    child: SizedBox(
      height: PageHeader.phoneHeight,
      child: Row(
        children: [
          Expanded(child: _search(focusNode: _searchField, autofocus: true)),
          FocusRing(
            radius: 20,
            child: IconButton(
              tooltip: tr('退出搜索'),
              onPressed: _stopSearch,
              icon: const Icon(Icons.close_rounded),
            ),
          ),
        ],
      ),
    ),
  );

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
    final colors = Theme.of(context).colorScheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(clear ? tr('清空观看记录？') : tr('删除 {0} 条观看记录？', [ids.length])),
        content: Text(
          clear
              ? tr('将删除当前列出的 {0} 条观看记录，追剧不受影响。', [ids.length])
              : tr('追剧不受影响。'),
        ),
        actions: [
          FocusRing(
            radius: 20,
            child: TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(context, false),
              child: Text(tr('取消')),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: colors.error,
                foregroundColor: colors.onError,
              ),
              onPressed: () => Navigator.pop(context, true),
              child: Text(clear ? tr('清空') : tr('删除')),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await saveSetting(context, () => widget.store.removeHistory(ids));
    if (!mounted) return;
    setState(() => _selection = null);
    _keepFocus(_firstPoster, _searchField);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.store, _query]),
    builder: (context, _) {
      final history = widget.store.history;
      final sources = watchedSources(history);
      final source = sources.any((site) => site.id == _source) ? _source : '';
      final shown = [
        for (final entry in history)
          if ((source.isEmpty || entry.drama.source == source) &&
              matchesWatchTitle(entry, _query.text))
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
          FormFactor.pad || FormFactor.window => _wide(context, view),
          FormFactor.television => _television(context, view),
        },
      );
    },
  );

  Set<String> _ids(_View view) => {
    for (final entry in view.shown) entry.drama.id,
  };

  Widget _search({
    double height = 40,
    FocusNode? focusNode,
    bool autofocus = false,
  }) => SearchField(
    hint: tr('搜索观看记录'),
    controller: _query,
    focusNode: focusNode,
    autofocus: autofocus,
    height: height,
    onSubmitted: (_) {},
    letterKeyboard: widget.store.televisionKeyboard,
    matches: (query) async => {
      for (final entry in widget.store.history)
        if (matchesWatchTitle(entry, query)) entry.drama.title,
    }.toList(),
  );

  Widget _textButton(
    String label,
    VoidCallback? onPressed, {
    IconData? icon,
    FocusNode? focusNode,
  }) => FocusRing(
    radius: 20,
    child: icon == null
        ? TextButton(
            focusNode: focusNode,
            onPressed: onPressed,
            child: Text(label),
          )
        : TextButton.icon(
            focusNode: focusNode,
            onPressed: onPressed,
            icon: Icon(icon, size: 18),
            label: Text(label),
          ),
  );

  Widget _selectAll(_View view) {
    final all = _ids(view);
    final everything = view.selection!.length == all.length;
    return _textButton(
      everything ? tr('取消全选') : tr('全选'),
      () => setState(() => _selection = everything ? {} : all),
    );
  }

  Widget _deleteButton(_View view) {
    final colors = Theme.of(context).colorScheme;
    final selection = view.selection!;
    return FocusRing(
      radius: 20,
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
    _textButton(tr('完成'), _finishEditing),
  ];

  Widget _title(_View view, double size) => Semantics(
    header: true,
    child: FadeSwitcher(
      duration: Motion.short,
      alignment: AlignmentDirectional.centerStart,
      child: Text(
        key: ValueKey(view.selection == null),
        view.selection == null
            ? tr('观看记录')
            : tr('已选择 {0} 部', [view.selection!.length]),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: size, fontWeight: FontWeight.w800),
      ),
    ),
  );

  Widget _trailing(_View view, Widget search, {double spacing = 8}) =>
      FadeSwitcher(
        duration: Motion.short,
        alignment: AlignmentDirectional.centerEnd,
        child: Row(
          key: ValueKey(view.selection == null),
          mainAxisSize: MainAxisSize.min,
          spacing: spacing,
          children: view.selection == null
              ? [search, _wideGridButton()]
              : _editActions(view),
        ),
      );

  Widget _sourceChip(String id, String label, _View view) => FocusRing(
    radius: 8,
    child: ChoiceChip(
      key: ValueKey('history-source-$id'),
      label: Text(label),
      showCheckmark: false,
      selected: view.source == id,
      onSelected: (_) => setState(() => _source = id),
    ),
  );

  Widget? _sources(_View view, {required double inset, bool scroll = false}) {
    if (view.sources.length < 2) return null;
    final chips = [
      _sourceChip('', tr('全部'), view),
      for (final site in view.sources) _sourceChip(site.id, site.name, view),
    ];
    if (scroll) {
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.fromLTRB(inset, 4, inset, 8),
        child: Row(spacing: 8, children: chips),
      );
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(inset, 4, inset, 8),
      child: Wrap(spacing: 8, runSpacing: 8, children: chips),
    );
  }

  Widget _phone(BuildContext context, _View view) {
    final selection = view.selection;
    final root = widget.root;
    final headerPrefs = widget.store.headerPreferences;
    final frosted = headerPrefs.style == HeaderStyle.frostedGradient;
    PreferredSizeWidget buildAppBar({required bool transparent}) => AppBar(
      primary: !transparent,
      backgroundColor: transparent ? Colors.transparent : null,
      surfaceTintColor: transparent ? Colors.transparent : null,
      elevation: transparent ? 0 : null,
      scrolledUnderElevation: transparent ? 0 : null,
      titleSpacing: _searching ? 0 : null,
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
      title: _searching
          ? _search(focusNode: _searchField, autofocus: true)
          : FadeSwitcher(
              duration: Motion.short,
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                key: ValueKey(selection == null),
                selection == null
                    ? tr('观看记录')
                    : tr('已选择 {0} 部', [selection.length]),
              ),
            ),
      actions: [
        if (!_searching)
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
        const SizedBox(width: 8),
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
                      _textButton(tr('完成'), _finishEditing),
                    ],
                  )
                : _searching
                ? KeyedSubtree(
                    key: const ValueKey('history-search'),
                    child: _searchHeader(),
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
      final headerHeight = root ? PageHeader.phoneHeight : kToolbarHeight;
      final headerExtent = topInset + headerHeight;
      final headerChild = root
          ? titleHeader!
          : SizedBox(
              height: kToolbarHeight,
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
              inset: 16,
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
          inset: 16,
          header: [?titleHeader, ?_activeSourceChip(view)],
        ),
      );
    }
    return Scaffold(
      appBar: root || frosted ? null : buildAppBar(transparent: false),
      body: body,
      bottomNavigationBar: selection == null
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: SizedBox(height: 48, child: _deleteButton(view)),
              ),
            ),
    );
  }

  Widget _wide(BuildContext context, _View view) => Scaffold(
    body: SafeArea(
      bottom: false,
      child: _content(
        context,
        view,
        inset: 24,
        header: [
          LayoutBuilder(
            builder: (context, constraints) => Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 24, 8),
              child: SizedBox(
                height: 48,
                child: Row(
                  spacing: 8,
                  children: [
                    ToggleIconSwitcher(
                      child: view.selection == null
                          ? widget.root
                                ? const SizedBox(key: ValueKey(false), width: 8)
                                : const BackButton(key: ValueKey(false))
                          : IconButton(
                              key: const ValueKey(true),
                              tooltip: tr('退出编辑'),
                              onPressed: _finishEditing,
                              icon: const Icon(Icons.close_rounded),
                            ),
                    ),
                    Expanded(child: _title(view, 28)),
                    _trailing(
                      view,
                      SizedBox(
                        width: (constraints.maxWidth - 400).clamp(160.0, 280.0),
                        child: _search(),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          ?_sources(view, inset: 24),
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
          Padding(
            padding: const EdgeInsets.fromLTRB(
              televisionInset,
              0,
              televisionInset,
              8,
            ),
            child: SizedBox(
              height: 48,
              child: Row(
                spacing: 12,
                children: [
                  Expanded(child: _title(view, 24)),
                  _trailing(
                    view,
                    SizedBox(
                      width: 260,
                      child: _search(focusNode: _searchField),
                    ),
                    spacing: 12,
                  ),
                ],
              ),
            ),
          ),
          ?_sources(view, inset: televisionInset),
        ],
      ),
    ),
  );

  (int, double, double) _grid(BuildContext context, double width) {
    final form = AppScope.formFactorOf(context);
    if (widget.store.historyWideLayout) {
      final (spacing, runSpacing) = switch (form) {
        FormFactor.phone => (6.0, 6.0),
        FormFactor.television => (20.0, 12.0),
        FormFactor.window => (18.0, 12.0),
        FormFactor.pad => (18.0, 10.0),
      };
      final columns = switch (form) {
        FormFactor.phone => 2,
        _ => ((width + spacing) / (220 + spacing)).floor().clamp(2, 6),
      };
      return (columns, spacing, runSpacing);
    }
    switch (form) {
      case FormFactor.phone:
        return (3, 8, 8);
      case FormFactor.television:
        return (6, 20, 24);
      case FormFactor.pad || FormFactor.window:
        final desktop = AppScope.formFactorOf(context) == FormFactor.window;
        final minimum = desktop ? 140.0 : 120.0;
        final gap = 16.0;
        final columns = ((width + gap) / (minimum + gap)).floor().clamp(1, 99);
        return (columns, gap, 8);
    }
  }

  Widget _content(
    BuildContext context,
    _View view, {
    required double inset,
    double top = 0,
    required List<Widget> header,
  }) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth - inset * 2;
      final (columns, gap, runGap) = _grid(context, width);
      final tile = (width - gap * (columns - 1)) / columns;
      final wideCovers = widget.store.historyWideLayout;
      final now = DateTime.now();
      final periods = <WatchPeriod, List<WatchEntry>>{};
      for (final entry in view.shown) {
        periods
            .putIfAbsent(WatchPeriod.of(entry.updatedAt, now), () => [])
            .add(entry);
      }
      final first = view.shown.firstOrNull;
      return CustomScrollView(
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
              SliverPadding(
                padding: EdgeInsets.fromLTRB(inset + 4, 2, inset, 2),
                sliver: SliverToBoxAdapter(
                  child: Semantics(
                    header: true,
                    child: Text(
                      period.label,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
              SliverPadding(
                padding: EdgeInsets.symmetric(horizontal: inset),
                sliver: SliverGrid.builder(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    crossAxisSpacing: gap,
                    mainAxisSpacing: runGap,
                    mainAxisExtent: ProgressPoster.extentFor(
                      context,
                      tile,
                      overlayCaption: true,
                      coverAspect: wideCovers
                          ? listCoverAspect
                          : defaultCoverAspect,
                    ),
                  ),
                  itemCount: entries.length,
                  itemBuilder: (context, index) {
                    final entry = entries[index];
                    return Focus(
                      key: ValueKey(entry.drama.id),
                      canRequestFocus: false,
                      skipTraversal: true,
                      onKeyEvent: (_, event) =>
                          wrapGridRow(index, columns, entries.length, event),
                      child: EnterOnce(
                        id: entry.drama.id,
                        played: _entered,
                        index: index,
                        child: _poster(
                          context,
                          entry,
                          tile,
                          view.selection,
                          focusNode: entry == first ? _firstPoster : null,
                        ),
                      ),
                    );
                  },
                ),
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

  Widget _poster(
    BuildContext context,
    WatchEntry entry,
    double width,
    Set<String>? selection, {
    FocusNode? focusNode,
  }) {
    final drama = entry.drama;
    final total = drama.episodes;
    final status = watchPosterProgress(entry, total);
    final long = tr('看到第 {0} 集 / 共 {1} 集', [entry.episode, total]);
    final short = tr('看到第 {0} 集', [entry.episode]);
    final caption =
        status.caption ??
        (total > 0 && _fits(context, long, width) ? long : short);
    return ProgressPoster(
      drama: drama,
      width: width,
      focusNode: focusNode,
      progress: status.progress,
      caption: caption,
      overlayCaption: status.caption ?? short,
      coverAspect: widget.store.historyWideLayout
          ? listCoverAspect
          : defaultCoverAspect,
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

  bool _fits(BuildContext context, String text, double width) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: DefaultTextStyle.of(context).style.copyWith(
          fontSize: AppScope.of(context).television ? 13 : 12,
          height: 1.3,
        ),
      ),
      textScaler: MediaQuery.textScalerOf(context),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    final fits = painter.width <= width - 4;
    painter.dispose();
    return fits;
  }
}
