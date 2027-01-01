import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../catalog_sort.dart';
import '../../follow_list.dart';
import '../../follow_updater.dart';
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
import '../theme/operation_skin.dart';
import '../widgets/choice_panel.dart';
import '../widgets/drama_grid.dart';
import '../widgets/drama_tile.dart';
import '../widgets/focus_ring.dart';
import '../widgets/frosted_header.dart';
import '../widgets/library_layout.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/page_header.dart';
import '../widgets/pull_refresh.dart';
import '../widgets/search_field.dart';
import '../widgets/status_view.dart';
import 'follow_group_panel.dart';

typedef _View = ({
  List<Drama> follows,
  List<SourceSite> sources,
  String source,
  String? groupId,
  FilteredFollows filtered,
  Set<String>? selection,
});

class FollowPage extends StatefulWidget {
  const FollowPage({
    super.key,
    required this.store,
    this.updater,
    required this.entryFocus,
    required this.onExitUp,
  });
  final LocalStore store;
  final FollowUpdater? updater;
  final FocusNode entryFocus;
  final VoidCallback onExitUp;

  @override
  State<FollowPage> createState() => _FollowPageState();
}

class _FollowPageState extends State<FollowPage> {
  final _query = TextEditingController();
  final _titleIndex = TitleSearchIndex();
  final _searchField = FocusNode();
  final _refreshButton = FocusNode();
  final _entered = <Object>{};
  var _source = '';
  String? _groupId;
  var _searching = false;
  Set<String>? _selection;
  Future<void>? _refreshing;

  @override
  void dispose() {
    _query.dispose();
    _searchField.dispose();
    _refreshButton.dispose();
    super.dispose();
  }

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
    _groupButton(),
    ?_filterButton(view),
    ?_refreshButtonFor(view),
  ];

  Widget _groupButton() => Builder(
    builder: (anchor) => LibraryButtonFocus(
      child: IconButton(
        tooltip: tr('分组管理'),
        onPressed: () => showFollowGroups(anchor, widget.store),
        icon: const Icon(Icons.folder_open_rounded),
      ),
    ),
  );

  Widget? _groups(_View view, double inset) {
    final groups = widget.store.followGroups.names;
    if (groups.isEmpty || view.selection != null) return null;
    Widget chip(String? id, String name) {
      final count = view.filtered.counts[id] ?? 0;
      final label = '$name  $count';
      final active = id == view.groupId;
      void select() => setState(() => _groupId = id);
      return ConstrainedBox(
        key: ValueKey(id),
        constraints: const BoxConstraints(maxWidth: 220),
        child: LibraryChoice(
          label: label,
          selected: active,
          onSelected: select,
        ),
      );
    }

    final chips = [
      chip(null, tr('全部')),
      for (final group in groups.entries) chip(group.key, group.value),
      chip('', tr('未分组')),
    ];
    final padding = EdgeInsets.fromLTRB(inset, 4, inset, 8);
    if (AppScope.formFactorOf(context) == FormFactor.phone) {
      return SingleChildScrollView(
        key: const PageStorageKey('follow-groups'),
        scrollDirection: Axis.horizontal,
        padding: padding,
        child: Row(spacing: 8, children: chips),
      );
    }
    return Padding(
      padding: padding,
      child: Wrap(spacing: 8, runSpacing: 8, children: chips),
    );
  }

  void _keepFocus(FocusNode target) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !AppScope.of(context).television) return;
        final focused = FocusManager.instance.primaryFocus;
        if (focused != null && focused is! FocusScopeNode) return;
        if (target.context?.mounted ?? false) {
          revealFocus(target);
        } else {
          widget.onExitUp();
        }
      });

  void _finishEditing() {
    setState(() => _selection = null);
    _keepFocus(widget.entryFocus);
  }

  void _toggle(String id) => setState(() {
    final selection = {...?_selection};
    if (!selection.remove(id)) selection.add(id);
    _selection = selection;
  });

  Future<void> _refresh(_View view) {
    final active = _refreshing;
    if (active != null) return active;
    final updater = widget.updater;
    if (updater == null || !updater.supportsRefresh) return Future.value();
    final task = _runRefresh(updater, view);
    _refreshing = task;
    return task.whenComplete(() {
      if (identical(_refreshing, task)) _refreshing = null;
    });
  }

  Future<void> _runRefresh(FollowUpdater updater, _View view) async {
    final result = await updater.refresh(
      source: view.source,
      groupId: view.groupId,
    );
    if (!mounted) return;
    final String message;
    if (result.cancelled) {
      message = result.updated > 0
          ? tr('已停止，发现 {0} 部有更新', [result.updated])
          : tr('已停止检查更新');
    } else if (result.checked == 0) {
      message = tr('当前追剧无需检查更新');
    } else if (result.updated > 0) {
      message = result.failed > 0
          ? tr('发现 {0} 部有更新，{1} 部检查失败', [result.updated, result.failed])
          : tr('发现 {0} 部追剧有更新', [result.updated]);
    } else if (result.failed == result.checked) {
      message = tr('检查更新失败，请稍后再试');
    } else if (result.failed > 0) {
      message = tr('暂无更新，{0} 部检查失败', [result.failed]);
    } else {
      message = tr('已检查 {0} 部追剧，暂无更新', [result.checked]);
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _open(Drama drama) {
    if (widget.store.following(drama.id)?.hasUpdates ?? false) {
      saveSetting(context, () => widget.store.markUpdatesRead(drama.id));
    }
    openPage<void>(
      context,
      (_) => DetailPage(store: widget.store, drama: drama),
    );
  }

  Future<void> _unfollow(Set<String> ids) async {
    if (ids.isEmpty) return;
    final confirmed = await confirmLibraryRemoval(
      context: context,
      store: widget.store,
      title: tr('取消追剧 {0} 部？', [ids.length]),
      message: tr('观看记录会保留。'),
      action: tr('取消追剧'),
      count: ids.length,
      selectedEntries: () =>
          widget.store.favorites.where((item) => ids.contains(item.id)),
      onChanged: _finishEditing,
    );
    if (!confirmed || !mounted) return;
    await saveSetting(context, () => widget.store.removeFavorites(ids));
    if (!mounted) return;
    setState(() => _selection = null);
    _keepFocus(widget.entryFocus);
  }

  @override
  Widget build(BuildContext context) =>
      LibraryLayout(context: context, child: _page());

  Widget _page() => ListenableBuilder(
    listenable: Listenable.merge([widget.store, _query]),
    builder: (context, _) {
      final follows = widget.store.favorites;
      final sources = followedSources(follows);
      final source = sources.any((site) => site.id == _source) ? _source : '';
      final groups = widget.store.followGroups.names;
      final groupId =
          groups.isNotEmpty && (_groupId == '' || groups.containsKey(_groupId))
          ? _groupId
          : null;
      final filtered = filterFollows(
        follows,
        source: source,
        groupId: groupId,
        groupOf: widget.store.followGroupOf,
        matches: _titleIndex.matcher(_query.text),
      );
      final view = (
        follows: follows,
        sources: sources,
        source: source,
        groupId: groupId,
        filtered: filtered,
        selection: _selection?.intersection({
          for (final drama in filtered.shown) drama.id,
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
    for (final drama in view.filtered.shown) drama.id,
  };

  Widget _search(_View view, {FocusNode? focusNode, bool autofocus = false}) =>
      SearchField(
        hint: tr('搜索追剧'),
        height: LibraryLayout.searchHeight(context),
        controller: _query,
        focusNode: focusNode,
        autofocus: autofocus,
        onSubmitted: (_) {},
        letterKeyboard: widget.store.televisionKeyboard,
        matches: (query) async {
          final filtered = filterFollows(
            widget.store.favorites,
            source: view.source,
            groupId: view.groupId,
            groupOf: widget.store.followGroupOf,
            matches: _titleIndex.matcher(query),
          );
          return {for (final drama in filtered.shown) drama.title}.toList();
        },
      );

  String _refreshLabel(FollowUpdater updater) => updater.manualTotal > 0
      ? tr('检查中 {0}/{1}', [updater.manualCompleted, updater.manualTotal])
      : tr('检查中');

  Widget? _refreshButtonFor(_View view) {
    final updater = widget.updater;
    if (updater == null || !updater.supportsRefresh) return null;
    return ListenableBuilder(
      listenable: updater,
      builder: (context, _) => _refreshAction(context, updater, view),
    );
  }

  Widget _refreshAction(
    BuildContext context,
    FollowUpdater updater,
    _View view,
  ) {
    if (updater.manualRefreshing) {
      final theme = Theme.of(context);
      final adaptive =
          OperationSkin.isIsle(theme) || OperationSkin.isPictorial(theme);
      final total = updater.manualTotal;
      final label = _refreshLabel(updater);
      return LibraryButtonFocus(
        child: IconButton(
          focusNode: _refreshButton,
          tooltip: adaptive ? tr('{0} · 停止检查', [label]) : label,
          onPressed: updater.cancelRefresh,
          icon: SizedBox.square(
            dimension: adaptive ? 24 : 14,
            child: Stack(
              fit: StackFit.expand,
              children: [
                CircularProgressIndicator(
                  strokeWidth: 2,
                  value: adaptive && total > 0
                      ? (updater.manualCompleted / total).clamp(0.0, 1.0)
                      : null,
                  backgroundColor: adaptive
                      ? theme.colorScheme.outlineVariant
                      : null,
                ),
                if (adaptive) const Icon(Icons.stop_rounded, size: 16),
              ],
            ),
          ),
        ),
      );
    }
    return LibraryButtonFocus(
      child: IconButton(
        focusNode: _refreshButton,
        tooltip: tr('刷新'),
        onPressed: view.filtered.hasTargets ? () => _refresh(view) : null,
        icon: const Icon(Icons.refresh_rounded),
      ),
    );
  }

  Widget _selectAll(_View view) => librarySelectAll(
    context,
    ids: _ids(view),
    selected: view.selection!.length,
    onChanged: (ids) => setState(() => _selection = ids),
  );

  Widget _unfollowButton(_View view) {
    final colors = Theme.of(context).colorScheme;
    final selection = view.selection!;
    return LibraryButtonFocus(
      child: FilledButton.icon(
        style: FilledButton.styleFrom(
          backgroundColor: colors.error,
          foregroundColor: colors.onError,
        ),
        onPressed: selection.isEmpty ? null : () => _unfollow(selection),
        icon: const Icon(Icons.bookmark_remove_outlined, size: 18),
        label: Text(tr('取消追剧')),
      ),
    );
  }

  Widget _moveButton(_View view) => Builder(
    builder: (anchor) => LibraryButtonFocus(
      child: FilledButton.tonalIcon(
        onPressed: view.selection!.isEmpty
            ? null
            : () async {
                final moved = await showFollowGroups(
                  anchor,
                  widget.store,
                  selection: view.selection,
                );
                if (mounted && moved) _finishEditing();
              },
        icon: const Icon(Icons.drive_file_move_outline, size: 18),
        label: Text(tr('归入分组')),
      ),
    ),
  );

  List<Widget> _editActions(_View view) => [
    _selectAll(view),
    _moveButton(view),
    _unfollowButton(view),
    libraryTextButton(tr('完成'), _finishEditing),
  ];

  Widget? _sources(_View view, {required double inset}) => librarySources(
    context,
    keyPrefix: 'follow',
    inset: inset,
    sources: view.sources,
    source: view.source,
    onSelected: (id) => setState(() => _source = id),
  );

  Widget _phone(BuildContext context, _View view) {
    final inset = LibraryLayout.inset(context);
    final selection = view.selection;
    final headerPrefs = widget.store.headerPreferences;
    final frosted = headerPrefs.style == HeaderStyle.frostedGradient;
    final titleHeader = FadeSwitcher(
      child: selection != null
          ? PageHeader(
              key: const ValueKey('follow-selection'),
              title: tr('已选择 {0} 部', [selection.length]),
              actions: [
                _selectAll(view),
                libraryTextButton(tr('完成'), _finishEditing),
              ],
            )
          : _searching
          ? LibrarySearchHeader(
              key: const ValueKey('follow-search'),
              search: _search(view, focusNode: _searchField, autofocus: true),
              onClose: _stopSearch,
            )
          : PageHeader(
              key: const ValueKey('follow-browse'),
              title: tr('追剧'),
              actions: _phoneBrowseActions(view),
            ),
    );
    final Widget body;
    if (frosted) {
      final topInset = MediaQuery.paddingOf(context).top;
      final headerExtent = topInset + LibraryLayout.toolbarHeight(context);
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
              pullEdgeOffset: headerExtent,
              header: [?_groups(view, inset), ?_activeSourceChip(view)],
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: FrostedPageHeader(
                topInset: topInset,
                opacity: headerPrefs.opacity,
                child: titleHeader,
              ),
            ),
          ],
        ),
      );
    } else {
      body = SafeArea(
        bottom: false,
        child: _content(
          context,
          view,
          inset: inset,
          header: [
            titleHeader,
            ?_groups(view, inset),
            ?_activeSourceChip(view),
          ],
        ),
      );
    }
    return Scaffold(
      body: body,
      bottomNavigationBar: selection == null
          ? null
          : LibraryActionBar(
              actions: [_moveButton(view), _unfollowButton(view)],
            ),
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
              title: tr('追剧'),
              search: _search(view),
              actions: [_groupButton(), ?_refreshButtonFor(view)],
            ),
          ?_groups(view, inset),
          ?_sources(view, inset: inset),
        ],
      ),
    ),
  );

  Widget _television(BuildContext context, _View view) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: (_, event) {
      if (event is KeyUpEvent ||
          event.logicalKey != LogicalKeyboardKey.arrowUp) {
        return KeyEventResult.ignored;
      }
      final moved = FocusManager.instance.primaryFocus?.focusInDirection(
        TraversalDirection.up,
      );
      if (moved != true) widget.onExitUp();
      return KeyEventResult.handled;
    },
    child: Scaffold(
      body: SafeArea(
        top: false,
        child: _content(
          context,
          view,
          inset: televisionInset,
          top: 14,
          header: [
            if (view.selection != null)
              LibrarySelectionHeader(
                count: view.selection!.length,
                actions: _editActions(view),
              )
            else
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  televisionInset,
                  0,
                  televisionInset,
                  8,
                ),
                child: SizedBox(
                  height: LibraryLayout.toolbarHeight(context),
                  child: Row(
                    spacing: 12,
                    children: [
                      SizedBox(
                        width: 260,
                        child: _search(
                          view,
                          focusNode: view.filtered.shown.isEmpty
                              ? widget.entryFocus
                              : null,
                        ),
                      ),
                      const Spacer(),
                      _groupButton(),
                      ?_refreshButtonFor(view),
                    ],
                  ),
                ),
              ),
            ?_groups(view, televisionInset),
            ?_sources(view, inset: televisionInset),
          ],
        ),
      ),
    ),
  );

  Widget _content(
    BuildContext context,
    _View view, {
    required double inset,
    double top = 0,
    double pullEdgeOffset = 0,
    required List<Widget> header,
  }) => LayoutBuilder(
    builder: (context, constraints) {
      final width = (constraints.maxWidth - inset * 2).clamp(
        0.0,
        constraints.maxWidth,
      );
      final grid = progressPosterGrid(context, width, overlayCaption: true);
      final columns = grid.delegate.crossAxisCount;
      final updated = <Drama>[];
      final rest = <Drama>[];
      for (final drama in view.filtered.shown) {
        final hasUpdates =
            widget.store.following(drama.id)?.hasUpdates ?? false;
        (hasUpdates ? updated : rest).add(drama);
      }
      final sections = <(String?, List<Drama>)>[
        if (updated.isNotEmpty) (tr('有更新'), updated),
        if (rest.isNotEmpty) (updated.isEmpty ? null : tr('其他追剧'), rest),
      ];
      final first = view.filtered.shown.isEmpty
          ? null
          : (updated.firstOrNull ?? rest.first);
      final emptyGroup =
          view.follows.isNotEmpty &&
          view.groupId != null &&
          view.source.isEmpty &&
          _query.text.trim().isEmpty;
      final pullable =
          !AppScope.of(context).television &&
          view.selection == null &&
          widget.updater?.supportsRefresh == true &&
          view.filtered.hasTargets;
      final scroll = CustomScrollView(
        key: const PageStorageKey('follow-posters'),
        physics: pullable ? const AlwaysScrollableScrollPhysics() : null,
        slivers: [
          SliverPadding(
            padding: EdgeInsets.only(top: top),
            sliver: SliverList.list(
              children: [
                ...header,
                if (widget.updater case final updater?
                    when updater.supportsRefresh)
                  ListenableBuilder(
                    listenable: updater,
                    builder: (context, _) => updater.manualRefreshing
                        ? Padding(
                            padding: EdgeInsets.fromLTRB(inset, 4, inset, 8),
                            child: Text(
                              _refreshLabel(updater),
                              style: Theme.of(
                                context,
                              ).textTheme.bodySmall?.copyWith(fontSize: 13),
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
              ],
            ),
          ),
          if (view.filtered.shown.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: FadeSwitcher(
                scale: true,
                child: StatusView(
                  key: ValueKey((view.follows.isEmpty, emptyGroup)),
                  title: view.follows.isEmpty
                      ? tr('还没有追剧')
                      : emptyGroup
                      ? tr('这个分组还没有追剧')
                      : tr('没有匹配的追剧'),
                  action: emptyGroup && view.selection == null
                      ? tr('分组管理')
                      : null,
                  onAction: () => showFollowGroups(context, widget.store),
                  message: view.follows.isEmpty
                      ? missingSourceHint(
                              widget.store.missingSourceRecords().follows,
                              tr('部追剧'),
                            ) ??
                            (widget.store.canBrowse
                                ? null
                                : tr('当前用户已关闭发现与搜索，可由管理员在剧集详情页「为其他用户追剧」添加。'))
                      : null,
                  icon: emptyGroup
                      ? Icons.folder_open_rounded
                      : view.follows.isEmpty
                      ? Icons.bookmark_border_rounded
                      : Icons.search_off_rounded,
                ),
              ),
            )
          else
            for (final (label, dramas) in sections) ...[
              if (label != null)
                LibrarySectionHeader(
                  inset: inset,
                  label: label,
                  count: dramas.length,
                  divider: dramas != sections.first.$2,
                ),
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  inset,
                  label == null ? LibraryLayout.gridTop(context) : 0,
                  inset,
                  0,
                ),
                sliver: SliverGrid.builder(
                  gridDelegate: grid.delegate,
                  itemCount: dramas.length,
                  itemBuilder: (context, index) {
                    final drama = dramas[index];
                    return Focus(
                      key: ValueKey(drama.id),
                      canRequestFocus: false,
                      skipTraversal: true,
                      onKeyEvent: (_, event) =>
                          wrapGridRow(index, columns, dramas.length, event),
                      child: EnterOnce(
                        id: drama.id,
                        played: _entered,
                        index: index,
                        child: _poster(
                          context,
                          drama,
                          grid.tile,
                          grid.aspect,
                          view.selection,
                          focusNode: drama == first ? widget.entryFocus : null,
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
      return pullable
          ? PullRefresh(
              edgeOffset: pullEdgeOffset,
              onRefresh: () => _refresh(view),
              child: scroll,
            )
          : scroll;
    },
  );

  Widget _poster(
    BuildContext context,
    Drama drama,
    double width,
    double aspect,
    Set<String>? selection, {
    FocusNode? focusNode,
  }) {
    final watch = widget.store.watched(drama.id);
    final state = widget.store.following(drama.id);
    final total = drama.episodes;
    final status = watch == null ? null : watchPosterProgress(watch, total);
    final String caption;
    final String overlayCaption;
    if (watch == null) {
      caption = total > 0 ? tr('未观看 · 共 {0} 集', [total]) : tr('未观看');
      overlayCaption = total > 0 ? tr('共 {0} 集', [total]) : tr('未观看');
    } else {
      overlayCaption = status?.caption ?? tr('看到第 {0} 集', [watch.episode]);
      caption =
          status?.caption ??
          (total > 0
              ? tr('看到第 {0} 集 / 共 {1} 集', [watch.episode, total])
              : overlayCaption);
    }
    return ProgressPoster(
      drama: drama,
      width: width,
      coverAspect: aspect,
      focusNode: focusNode,
      progress: status?.progress ?? 0,
      caption: caption,
      overlayCaption: overlayCaption,
      tag: SourceSite.byId(drama.source).name,
      badge: state?.updateBadge,
      selected: selection?.contains(drama.id),
      onTap: selection == null ? () => _open(drama) : () => _toggle(drama.id),
      onMore: selection == null
          ? () => setState(() => _selection = {drama.id})
          : null,
    );
  }
}
