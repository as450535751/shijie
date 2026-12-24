import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../follow_list.dart';
import '../../follow_updater.dart';
import '../../header_preferences.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../source_modules.dart';
import '../../watch_history.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../settings/settings_rows.dart';
import '../shell/app_shell.dart';
import '../widgets/choice_panel.dart';
import '../widgets/drama_grid.dart';
import '../widgets/drama_tile.dart';
import '../widgets/focus_ring.dart';
import '../widgets/frosted_header.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/page_header.dart';
import '../widgets/pull_refresh.dart';
import '../widgets/search_field.dart';
import '../widgets/status_view.dart';

typedef _View = ({
  List<Drama> follows,
  List<SourceSite> sources,
  String source,
  List<Drama> shown,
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
  final _searchField = FocusNode();
  final _refreshButton = FocusNode();
  final _entered = <Object>{};
  var _source = '';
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
    ?_refreshButtonFor(view),
  ];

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

  Future<void> _refresh(String source) {
    final active = _refreshing;
    if (active != null) return active;
    final updater = widget.updater;
    if (updater == null || !updater.supportsRefresh) return Future.value();
    final task = _runRefresh(updater, source);
    _refreshing = task;
    return task.whenComplete(() {
      if (identical(_refreshing, task)) _refreshing = null;
    });
  }

  Future<void> _runRefresh(FollowUpdater updater, String source) async {
    final result = await updater.refresh(
      source: source.isEmpty ? null : source,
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
    final colors = Theme.of(context).colorScheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('取消追剧 {0} 部？', [ids.length])),
        content: Text(tr('观看记录会保留。')),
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
              child: Text(tr('取消追剧')),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await saveSetting(context, () => widget.store.removeFavorites(ids));
    if (!mounted) return;
    setState(() => _selection = null);
    _keepFocus(widget.entryFocus);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      widget.store,
      _query,
      if (widget.updater != null) widget.updater!,
    ]),
    builder: (context, _) {
      final follows = widget.store.favorites;
      final sources = followedSources(follows);
      final source = sources.any((site) => site.id == _source) ? _source : '';
      final shown = [
        for (final drama in follows)
          if ((source.isEmpty || drama.source == source) &&
              matchesFollowTitle(drama, _query.text))
            drama,
      ];
      final view = (
        follows: follows,
        sources: sources,
        source: source,
        shown: shown,
        selection: _selection?.intersection({
          for (final drama in shown) drama.id,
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

  Set<String> _ids(_View view) => {for (final drama in view.shown) drama.id};

  Widget _search({FocusNode? focusNode, bool autofocus = false}) => SearchField(
    hint: tr('搜索追剧'),
    controller: _query,
    focusNode: focusNode,
    autofocus: autofocus,
    onSubmitted: (_) {},
    letterKeyboard: widget.store.televisionKeyboard,
    matches: (query) async => {
      for (final drama in widget.store.favorites)
        if (matchesFollowTitle(drama, query)) drama.title,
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

  bool _hasRefreshTargets(_View view) => view.source.isEmpty
      ? view.follows.isNotEmpty
      : view.follows.any((drama) => drama.source == view.source);

  Widget? _refreshButtonFor(_View view) {
    final updater = widget.updater;
    if (updater == null || !updater.supportsRefresh) return null;
    if (updater.manualRefreshing) {
      final total = updater.manualTotal;
      final label = total > 0
          ? tr('检查中 {0}/{1}', [updater.manualCompleted, total])
          : tr('检查中');
      return FocusRing(
        radius: 20,
        child: IconButton(
          focusNode: _refreshButton,
          tooltip: label,
          onPressed: updater.cancelRefresh,
          icon: const SizedBox.square(
            dimension: 14,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    return FocusRing(
      radius: 20,
      child: IconButton(
        focusNode: _refreshButton,
        tooltip: tr('刷新'),
        onPressed: _hasRefreshTargets(view)
            ? () => _refresh(view.source)
            : null,
        icon: const Icon(Icons.refresh_rounded),
      ),
    );
  }

  Widget _selectAll(_View view) {
    final all = _ids(view);
    final everything = view.selection!.length == all.length;
    return _textButton(
      everything ? tr('取消全选') : tr('全选'),
      () => setState(() => _selection = everything ? {} : all),
    );
  }

  Widget _unfollowButton(_View view) {
    final colors = Theme.of(context).colorScheme;
    final selection = view.selection!;
    return FocusRing(
      radius: 20,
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

  List<Widget> _editActions(_View view) => [
    _selectAll(view),
    _unfollowButton(view),
    _textButton(tr('完成'), _finishEditing),
  ];

  Widget _title(String text, double size) => Semantics(
    header: true,
    child: Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: size, fontWeight: FontWeight.w800),
    ),
  );

  Widget _sourceChip(String id, String label, _View view) => FocusRing(
    radius: 8,
    child: ChoiceChip(
      key: ValueKey('follow-source-$id'),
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
    final headerPrefs = widget.store.headerPreferences;
    final frosted = headerPrefs.style == HeaderStyle.frostedGradient;
    final titleHeader = FadeSwitcher(
      child: selection != null
          ? PageHeader(
              key: const ValueKey('follow-selection'),
              title: tr('已选择 {0} 部', [selection.length]),
              actions: [
                _selectAll(view),
                _textButton(tr('完成'), _finishEditing),
              ],
            )
          : _searching
          ? KeyedSubtree(
              key: const ValueKey('follow-search'),
              child: _searchHeader(),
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
      final headerExtent = topInset + PageHeader.phoneHeight;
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
              pullEdgeOffset: headerExtent,
              header: [?_activeSourceChip(view)],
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
          inset: 16,
          header: [titleHeader, ?_activeSourceChip(view)],
        ),
      );
    }
    return Scaffold(
      body: body,
      bottomNavigationBar: selection == null
          ? null
          : Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: SizedBox(height: 48, child: _unfollowButton(view)),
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
                child: FadeSwitcher(
                  child: view.selection == null
                      ? Padding(
                          key: const ValueKey(false),
                          padding: const EdgeInsets.only(left: 12),
                          child: Row(
                            spacing: 8,
                            children: [
                              Expanded(child: _title(tr('追剧'), 28)),
                              SizedBox(
                                width: (constraints.maxWidth - 460).clamp(
                                  140.0,
                                  280.0,
                                ),
                                child: _search(),
                              ),
                              ?_refreshButtonFor(view),
                            ],
                          ),
                        )
                      : Row(
                          key: const ValueKey(true),
                          spacing: 8,
                          children: [
                            IconButton(
                              tooltip: tr('退出编辑'),
                              onPressed: _finishEditing,
                              icon: const Icon(Icons.close_rounded),
                            ),
                            Expanded(
                              child: _title(
                                tr('已选择 {0} 部', [view.selection!.length]),
                                28,
                              ),
                            ),
                            ..._editActions(view),
                          ],
                        ),
                ),
              ),
            ),
          ),
          ?_sources(view, inset: 24),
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
            if (view.follows.isNotEmpty || view.selection != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  televisionInset,
                  0,
                  televisionInset,
                  8,
                ),
                child: SizedBox(
                  height: 48,
                  child: FadeSwitcher(
                    child: Row(
                      key: ValueKey(view.selection == null),
                      spacing: 12,
                      children: view.selection == null
                          ? [
                              SizedBox(
                                width: 260,
                                child: _search(
                                  focusNode: view.shown.isEmpty
                                      ? widget.entryFocus
                                      : null,
                                ),
                              ),
                              const Spacer(),
                              ?_refreshButtonFor(view),
                            ]
                          : [
                              Expanded(
                                child: _title(
                                  tr('已选择 {0} 部', [view.selection!.length]),
                                  24,
                                ),
                              ),
                              ..._editActions(view),
                            ],
                    ),
                  ),
                ),
              ),
            ?_sources(view, inset: televisionInset),
          ],
        ),
      ),
    ),
  );

  (int, double, double) _grid(BuildContext context, double width) {
    switch (AppScope.formFactorOf(context)) {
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
    double pullEdgeOffset = 0,
    required List<Widget> header,
  }) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth - inset * 2;
      final (columns, gap, runGap) = _grid(context, width);
      final tile = (width - gap * (columns - 1)) / columns;
      final updated = [
        for (final drama in view.shown)
          if (widget.store.following(drama.id)?.hasUpdates ?? false) drama,
      ];
      final rest = [
        for (final drama in view.shown)
          if (!updated.contains(drama)) drama,
      ];
      final sections = <(String?, List<Drama>)>[
        if (updated.isNotEmpty) (tr('有更新'), updated),
        if (rest.isNotEmpty) (updated.isEmpty ? null : tr('其他追剧'), rest),
      ];
      final first = view.shown.isEmpty
          ? null
          : (updated.firstOrNull ?? rest.first);
      final pullable =
          !AppScope.of(context).television &&
          view.selection == null &&
          widget.updater?.supportsRefresh == true &&
          _hasRefreshTargets(view);
      final scroll = CustomScrollView(
        physics: pullable ? const AlwaysScrollableScrollPhysics() : null,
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
                  key: ValueKey(view.follows.isEmpty),
                  title: view.follows.isEmpty ? tr('还没有追剧') : tr('没有匹配的追剧'),
                  message: view.follows.isEmpty
                      ? missingSourceHint(
                              widget.store.missingSourceRecords().follows,
                              tr('部追剧'),
                            ) ??
                            (widget.store.canBrowse
                                ? null
                                : tr('当前用户已关闭发现与搜索，可由管理员在剧集详情页「为其他用户追剧」添加。'))
                      : null,
                  icon: view.follows.isEmpty
                      ? Icons.bookmark_border_rounded
                      : Icons.search_off_rounded,
                ),
              ),
            )
          else
            for (final (label, dramas) in sections) ...[
              if (label != null)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(inset + 4, 2, inset, 2),
                  sliver: SliverToBoxAdapter(
                    child: Semantics(
                      header: true,
                      child: Text.rich(
                        TextSpan(
                          text: label,
                          children: [
                            TextSpan(
                              text: '  ${dramas.length}',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                                color: Theme.of(
                                  context,
                                ).colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ),
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  inset,
                  label == null ? 4 : 0,
                  inset,
                  0,
                ),
                sliver: SliverGrid.builder(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    crossAxisSpacing: gap,
                    mainAxisSpacing: runGap,
                    mainAxisExtent: ProgressPoster.extentFor(
                      context,
                      tile,
                      overlayCaption: true,
                    ),
                  ),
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
                          tile,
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
              onRefresh: () => _refresh(view.source),
              child: scroll,
            )
          : scroll;
    },
  );

  Widget _poster(
    BuildContext context,
    Drama drama,
    double width,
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
      final long = tr('看到第 {0} 集 / 共 {1} 集', [watch.episode, total]);
      caption =
          status?.caption ??
          (total > 0 && _fits(context, long, width)
              ? long
              : tr('看到第 {0} 集', [watch.episode]));
      overlayCaption = status?.caption ?? tr('看到第 {0} 集', [watch.episode]);
    }
    return ProgressPoster(
      drama: drama,
      width: width,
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
