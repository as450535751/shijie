import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../drama_feed.dart';
import '../../explore_caption.dart';
import '../../explore_layout.dart';
import '../../explore_feed.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../webview_bridge.dart';
import '../app_scope.dart';
import '../cover_blur.dart';
import '../history/history_page.dart';
import '../shell/app_shell.dart';
import '../shell/navigation_dock.dart';
import '../theme/motion.dart';
import '../theme/operation_skin.dart';
import '../detail/detail_page.dart';
import '../widgets/bar_button.dart';
import '../widgets/category_tabs.dart';
import '../widgets/category_tree_picker.dart';
import '../widgets/choice_panel.dart';
import '../widgets/cover_image.dart';
import '../widgets/drama_grid.dart';
import '../widgets/drama_tile.dart';
import '../widgets/focus_ring.dart';
import '../widgets/follow_button.dart';
import '../widgets/group_card.dart';
import '../widgets/isle_shelf.dart';
import '../widgets/library_layout.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/page_header.dart';
import '../widgets/pull_refresh.dart';
import '../widgets/source_bar.dart';
import '../widgets/status_view.dart';
import 'discovery_playback.dart';
import 'explore_hero.dart';
import 'explore_jump_geometry.dart';
import 'explore_jump_panel.dart';
import 'source_actions.dart';

const _layoutChoiceGrid = ChoiceGrid(
  phone: 2,
  wide: 2,
  television: 2,
  wideWidth: 400,
  televisionWidth: 420,
);
const _autoTitleLinesChoice = -1;

class ExplorePage extends StatefulWidget {
  const ExplorePage({super.key, required this.store});
  final LocalStore store;

  @override
  State<ExplorePage> createState() => ExplorePageState();
}

class ExplorePageState extends State<ExplorePage> {
  ExploreFeed? _explore;
  final _scroll = ScrollController();
  final _search = TextEditingController();
  final _searchKey = GlobalKey();
  final _sourceBarKey = GlobalKey();
  final _toolbarKey = GlobalKey();
  final _recommendationKey = GlobalKey();
  final _refreshKey = GlobalKey<PullRefreshState>();
  final _pages = <String, _CategoryPageState>{};
  final _viewports = <(String?, String), _ExploreViewport>{};
  Object? _jumpToken;
  String? _viewportSource;
  PageController? _pager;
  String? _pagerSource;
  int? _pagerTarget;
  bool _paged = false;
  bool _dragging = false;
  String _shown = '';
  ({String sourceId, String categoryId, Drama drama})? _recommendation;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _explore ??= ExploreFeed(AppScope.of(context).repository, widget.store);
  }

  @override
  void dispose() {
    _explore?.dispose();
    _pager?.dispose();
    _scroll.dispose();
    _search.dispose();
    super.dispose();
  }

  ScrollController? get _activeScroll =>
      _paged ? _pages[_explore?.tab.id]?.scroll : _scroll;

  GlobalKey<PullRefreshState>? get _activeRefresh =>
      _paged ? _pages[_explore?.tab.id]?.refresh : _refreshKey;

  _ExploreViewport? get _activeViewport =>
      _viewports[(_explore?.source?.id, _explore?.tab.id ?? '')];

  void _clearJumpPosition() {
    final view = _activeViewport;
    if (view == null || !view.centered) return;
    setState(() {
      view.splitId = null;
      view.centered = false;
      view.anchorId = null;
      view.jumpToCenter = true;
    });
  }

  Future<void> refresh() async {
    final scroll = _activeScroll;
    _clearJumpPosition();
    if (scroll != null && scroll.hasClients) scroll.jumpTo(0);
    await _explore?.refresh();
  }

  void reselect() {
    final scroll = _activeScroll;
    if (scroll == null || !scroll.hasClients) return;
    if (_activeViewport?.centered == true) {
      _clearJumpPosition();
      return;
    }
    if (scroll.offset <= 0) {
      unawaited(_activeRefresh?.currentState?.show());
      return;
    }
    unawaited(
      scroll.animateTo(
        0,
        duration: Motion.of(context, Motion.long),
        curve: Motion.enter,
      ),
    );
  }

  void _selectTab(String id) {
    if (id != _explore!.tab.id) {
      _explore!.select(id);
      return;
    }
    if (_activeViewport?.centered == true) {
      _clearJumpPosition();
      return;
    }
    final scroll = _activeScroll;
    if (scroll == null || !scroll.hasClients || scroll.offset <= 0) return;
    unawaited(
      scroll.animateTo(
        0,
        duration: Motion.of(context, Motion.long),
        curve: Motion.enter,
      ),
    );
  }

  Future<void> _open(
    Drama drama,
    CatalogCategory tab, {
    bool autoplay = false,
  }) async {
    final explore = _explore!;
    final source = explore.source;
    if (source == null ||
        !widget.store.canBrowse ||
        !widget.store.allowsSource(drama.source)) {
      return;
    }
    if (_recommendation != null) setState(() => _recommendation = null);
    final origin = DiscoveryPlaybackOrigin(
      sourceId: source.id,
      category: tab,
      feed: explore.feedOf(tab),
      store: widget.store,
    );
    final opener = AppScope.of(context).television
        ? FocusManager.instance.primaryFocus
        : null;
    final epoch = widget.store.profileEpoch;
    final completion = await openPage<DiscoveryPlaybackExit>(
      context,
      (_) => DetailPage(
        store: widget.store,
        drama: drama,
        autoplay: autoplay,
        discoveryOrigin: origin,
      ),
    );
    if (!mounted ||
        epoch != widget.store.profileEpoch ||
        !widget.store.canBrowse ||
        !widget.store.allowsSource(drama.source) ||
        explore.source?.id != origin.sourceId) {
      return;
    }
    if (completion == null) {
      if (opener == null) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            epoch == widget.store.profileEpoch &&
            explore.source?.id == origin.sourceId &&
            ModalRoute.isCurrentOf(context) == true &&
            opener.context?.mounted == true &&
            opener.canRequestFocus) {
          revealFocus(opener);
        }
      });
      return;
    }
    explore.select(origin.category.id);
    if (completion.recommendation case final next?) {
      unawaited(_open(next, origin.category, autoplay: true));
      return;
    }
    final next = await origin.recommend(drama, completion.completed);
    if (next == null) return;
    if (!mounted ||
        explore.source?.id != origin.sourceId ||
        explore.tab.id != origin.category.id ||
        ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    setState(() {
      _recommendation = (
        sourceId: origin.sourceId,
        categoryId: origin.category.id,
        drama: next,
      );
    });
  }

  String _tabLabel(CatalogCategory tab) => switch ((tab.id, tab.name)) {
    (final id, '全部') when id == CatalogCategory.all.id => tr('全部'),
    (final id, '推荐') when id == recommendTab.id => tr('推荐'),
    _ => tab.label,
  };

  Future<void> _pickCategory(BuildContext anchor) async {
    final explore = _explore!;
    final source = explore.source?.id;
    final tree = explore.categoryTree;
    if (tree == null) return;
    final tabs = explore.tabs;
    final selected = explore.tab.id;
    ScrollChromeLock.acquire();
    try {
      final value = await showChoicePanel<String>(
        context: anchor,
        library: true,
        title: tr('全部分类'),
        options: [
          for (final tab in explore.panelCategories)
            ChoiceOption(tab.id, _tabLabel(tab)),
        ],
        selected: selected,
        grid: ChoiceGrid.categories,
        compact: true,
        body: (context) => CategoryTreePicker(
          tree: tree,
          roots: tabs,
          selected: selected,
          labelOf: _tabLabel,
          onSelected: (id) => Navigator.pop(context, id),
        ),
      );
      if (mounted && value != null && explore.source?.id == source) {
        _selectTab(value);
      }
    } finally {
      ScrollChromeLock.release();
    }
  }

  void _searchSubmitted(SourceSite source, String query) {
    if (query.trim().isEmpty) return;
    _search.clear();
    openSearch(context, widget.store, source, query: query);
  }

  void _resetScroll(ExploreFeed explore, {required bool deferred}) {
    final source = '${explore.source?.id}|';
    final shown = '$source${explore.tab.id}';
    if (shown == _shown) return;
    final switched = _shown.startsWith(source);
    _shown = shown;
    if (deferred && switched) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => _toTop());
  }

  @override
  Widget build(BuildContext context) =>
      LibraryLayout(context: context, child: _page());

  Widget _page() => ListenableBuilder(
    listenable: Listenable.merge([_explore!, widget.store]),
    builder: (context, _) {
      final explore = _explore!;
      final source = explore.source;
      if (_viewportSource != source?.id) {
        _viewportSource = source?.id;
        _viewports.clear();
        _recommendation = null;
      }
      final form = AppScope.formFactorOf(context);
      final theme = Theme.of(context);
      final isle = OperationSkin.isIsle(theme);
      final television = form == FormFactor.television;
      final desktop = form == FormFactor.window;
      _paged = _swipes(form);
      if (!_paged) _resetScroll(explore, deferred: false);
      if (source == null) {
        return Scaffold(
          body: SafeArea(
            bottom: false,
            child: Column(
              children: [
                if (!television) PageHeader(title: tr('发现'), discovery: true),
                Expanded(
                  child: SourceSite.values.isEmpty
                      ? StatusView(
                          title: tr('还没有安装站源'),
                          message: widget.store.profile.admin
                              ? tr('站源以模块的形式提供，请在 我的 › 模块 安装。')
                              : tr('请联系管理员安装站源模块。'),
                          icon: Icons.extension_off_rounded,
                        )
                      : StatusView(
                          title: tr('暂无可用点播站源'),
                          message: widget.store.profile.admin
                              ? null
                              : tr('请联系管理员开放站源权限。'),
                          icon: Icons.public_off_rounded,
                          action: widget.store.profile.admin
                              ? tr('管理站源')
                              : null,
                          onAction: widget.store.profile.admin
                              ? () => pickSource(context, widget.store)
                              : null,
                        ),
                ),
              ],
            ),
          ),
        );
      }
      final inset = LibraryLayout.inset(context);
      final toolbar = Padding(
        key: _toolbarKey,
        padding: EdgeInsets.only(
          left: switch (form) {
            FormFactor.phone => 0,
            FormFactor.television => inset,
            _ => inset - LibraryLayout.tabPadding(context),
          },
          right: form == FormFactor.phone ? 0 : inset,
        ),
        child: Row(
          children: [
            Expanded(
              child: CategoryTabs<String>(
                options: [
                  for (final tab in explore.tabs)
                    ChoiceOption(tab.id, _tabLabel(tab)),
                ],
                selected: explore.rootIdOf(explore.tab),
                pager: _paged ? _pagerFor(explore) : null,
                onSelected: _selectTab,
                onShowAll: _pickCategory,
                forceShowAll: explore.hierarchical,
              ),
            ),
          ],
        ),
      );
      return Scaffold(
        body: SafeArea(
          bottom: false,
          child: Column(
            children: [
              if (!television)
                HideOnScroll(
                  alignment: Alignment.bottomCenter,
                  child: SourceBar(
                    key: _sourceBarKey,
                    source: tr(source.name),
                    searchController: _search,
                    searchKey: _searchKey,
                    recentSearches: widget.store.recentSearches,
                    onForgetSearch: (query) => widget.store
                        .forgetSearch(query)
                        .catchError((Object _) {}),
                    onSwitchSource: (anchor) =>
                        pickSource(anchor, widget.store),
                    onOpenSearch: () =>
                        openSearch(context, widget.store, source),
                    onSearchSubmitted: (query) =>
                        _searchSubmitted(source, query),
                    afterSearch: [
                      if (widget.store.blurCoversButton)
                        if (CoverBlurScope.of(context) case final blur?)
                          BarButton(
                            icon: blur.mode != CoverBlur.off
                                ? (isle
                                      ? Icons.visibility_off_outlined
                                      : Icons.visibility_off_rounded)
                                : (isle
                                      ? Icons.visibility_outlined
                                      : Icons.visibility_rounded),
                            tooltip: blur.mode != CoverBlur.off
                                ? tr('显示封面')
                                : tr('模糊封面'),
                            onPressed: blur.onToggle,
                          ),
                    ],
                    actions: [
                      Builder(
                        builder: (anchor) {
                          final layout = widget.store.exploreLayout(source.id);
                          return BarButton(
                            icon: _layoutIcon(layout, isle: isle),
                            flipIcon: layout == ExploreLayout.listRight,
                            tooltip: tr('布局：{0}', [tr(layout.label)]),
                            onPressed: () => _pickLayout(anchor),
                          );
                        },
                      ),
                      if (desktop)
                        BarButton(
                          icon: Icons.refresh_rounded,
                          tooltip: tr('刷新'),
                          onPressed: explore.refresh,
                        ),
                    ],
                  ),
                ),
              toolbar,
              if (_recommendation
                  case (
                    sourceId: final sourceId,
                    categoryId: final categoryId,
                    drama: final drama,
                  )
                  when sourceId == source.id &&
                      categoryId == explore.tab.id &&
                      widget
                          .store
                          .playbackPreferences
                          .recommendOnDiscoveryCompletion &&
                      widget.store.allowsSource(drama.source))
                Padding(
                  key: _recommendationKey,
                  padding: EdgeInsets.symmetric(horizontal: inset, vertical: 4),
                  child: DiscoveryRecommendationButton(
                    drama: drama,
                    onPressed: () => _open(drama, explore.tab, autoplay: true),
                  ),
                ),
              Expanded(
                child: _paged
                    ? _pagerView(explore, inset)
                    : _content(
                        explore,
                        explore.tab,
                        explore.feed!,
                        inset,
                        television,
                        _scroll,
                        _refreshKey,
                      ),
              ),
            ],
          ),
        ),
      );
    },
  );

  bool _swipes(FormFactor form) =>
      form == FormFactor.phone || form == FormFactor.pad;

  PageController _pagerFor(ExploreFeed explore) {
    final source = explore.source?.id;
    final pager = _pager;
    if (pager != null && source == _pagerSource) return pager;
    if (pager != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => pager.dispose());
    }
    _pagerSource = source;
    _pagerTarget = null;
    _dragging = false;
    final index = explore.tabs.indexWhere(
      (tab) => tab.id == explore.rootIdOf(explore.tab),
    );
    return _pager = PageController(initialPage: math.max(index, 0));
  }

  Widget _pagerView(ExploreFeed explore, double inset) {
    final pager = _pagerFor(explore);
    final pages = explore.tabs;
    final selected = explore.tab;
    final index = pages.indexWhere(
      (tab) => tab.id == explore.rootIdOf(selected),
    );
    if (index >= 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _follow(index));
    }
    return NotificationListener<ScrollNotification>(
      onNotification: _pageScrolled,
      child: PageView.builder(
        key: ValueKey(explore.source?.id),
        controller: pager,
        itemCount: pages.length,
        itemBuilder: (context, pageIndex) {
          final tab = pageIndex == index ? selected : pages[pageIndex];
          return _CategoryPage(
            key: ValueKey(tab.id),
            id: tab.id,
            pages: _pages,
            builder: (context, page) {
              final feed = explore.feedOf(tab);
              return _content(
                explore,
                tab,
                feed,
                inset,
                false,
                page.scroll,
                page.refresh,
              );
            },
          );
        },
      ),
    );
  }

  bool _pageScrolled(ScrollNotification notification) {
    if (notification.depth != 0 ||
        notification.metrics.axis != Axis.horizontal) {
      return false;
    }
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _dragging = true;
      _pagerTarget = null;
    } else if (notification is ScrollEndNotification && _dragging) {
      _dragging = false;
      final explore = _explore!;
      final page = _pager?.page?.round();
      final pages = explore.tabs;
      if (page != null && page >= 0 && page < pages.length) {
        final id = pages[page].id;
        if (id != explore.rootIdOf(explore.tab)) explore.select(id);
      }
    }
    return false;
  }

  void _follow(int index) {
    final pager = _pager;
    if (!mounted || pager == null || !pager.hasClients || _dragging) return;
    final page = pager.page;
    if (page == null || _pagerTarget == index) return;
    if ((page - index).abs() < .01) return;
    final from = page.round();
    if ((index - from).abs() > 1) {
      pager.jumpToPage(index > from ? index - 1 : index + 1);
    }
    _pagerTarget = index;
    unawaited(
      pager
          .animateToPage(
            index,
            duration: Motion.of(context, Motion.long),
            curve: Motion.standard,
          )
          .whenComplete(() {
            if (_pagerTarget == index) _pagerTarget = null;
          }),
    );
  }

  void _toTop() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  Widget _content(
    ExploreFeed explore,
    CatalogCategory tab,
    DramaFeed feed,
    double inset,
    bool television,
    ScrollController scroll,
    GlobalKey<PullRefreshState> refreshKey,
  ) {
    if (feed.items.isEmpty) {
      return _status(feed, inset);
    }
    final items = explore.itemsIn(tab);
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    return _grid(
      explore,
      tab,
      feed,
      items,
      inset,
      television,
      desktop,
      scroll,
      refreshKey,
    );
  }

  Widget _status(DramaFeed feed, double inset, {double? top}) {
    if (feed.loadingMore) {
      return StatusView.loading(title: tr('正在加载'));
    }
    if (feed.loading) {
      final store = widget.store;
      final source = _explore?.source?.id ?? '';
      final layout = store.exploreLayout(source);
      final hasTitleOptions = layout.columnsKey != null;
      return DramaGridSkeleton(
        key: const ValueKey('loading'),
        layout: layout,
        padding: EdgeInsets.fromLTRB(
          inset,
          top ?? LibraryLayout.gridTop(context),
          inset,
          0,
        ),
        showSubtitle:
            !hasTitleOptions || !store.hideExploreGridSubtitle(source),
        columns: hasTitleOptions ? store.exploreLayoutColumns(layout) : 0,
        titleLines: hasTitleOptions
            ? store.exploreTitleLines(source, layout) ?? 1
            : 1,
      );
    }
    if (feed.error.isNotEmpty) {
      final source = _explore?.source?.id;
      final challenge =
          source != null &&
          WebViewBridge.supported &&
          WebViewBridge.isChallengeError(feed.failure, feed.error);
      return StatusView(
        key: const ValueKey('error'),
        title: challenge ? tr('需要完成人机验证') : tr('暂时无法加载'),
        message: feed.error,
        icon: challenge
            ? Icons.verified_user_outlined
            : Icons.cloud_off_rounded,
        action: challenge ? tr('完成人机验证') : tr('重试'),
        onAction: () async {
          if (challenge &&
              !await WebViewBridge.verifySource(
                AppScope.of(context).repository,
                source,
                origin: feed.failure?.origin ?? '',
              )) {
            return;
          }
          if (mounted) await feed.reload(force: true);
        },
      );
    }
    return StatusView(
      key: const ValueKey('empty'),
      title: tr('这里还没有剧'),
      message: tr(feed.canLoadMore ? '本页没有可显示的剧集' : '换一个分类看看'),
      icon: Icons.inbox_outlined,
      action: tr(feed.canLoadMore ? '加载更多' : '刷新'),
      onAction: feed.canLoadMore
          ? feed.loadMore
          : () => feed.reload(force: true),
    );
  }

  static IconData _layoutIcon(ExploreLayout layout, {required bool isle}) =>
      switch (layout) {
        ExploreLayout.grid =>
          isle ? Icons.grid_view_outlined : Icons.grid_view_rounded,
        ExploreLayout.wideGrid =>
          isle ? Icons.view_module_outlined : Icons.view_module_rounded,
        ExploreLayout.list =>
          isle ? Icons.view_agenda_outlined : Icons.view_agenda_rounded,
        ExploreLayout.listLeft => Icons.article_outlined,
        ExploreLayout.wideListLeft ||
        ExploreLayout.listRight => Icons.view_list_outlined,
        ExploreLayout.textOnly => Icons.subject_rounded,
        ExploreLayout.waterfall =>
          isle ? Icons.view_quilt_outlined : Icons.view_quilt_rounded,
      };

  Future<void> _pickLayout(BuildContext context) async {
    final store = widget.store;
    final source = _explore?.source?.id;
    if (source == null) return;
    final current = store.exploreLayout(source);
    final columns = store.exploreLayoutColumns(current);
    final titleLines = store.exploreTitleLines(source, current);
    final hidden = store.hideExploreGridSubtitle(source);
    final togglesSubtitle =
        current == ExploreLayout.grid ||
        current == ExploreLayout.wideGrid ||
        current == ExploreLayout.waterfall;
    final jump = _jumpInfo();
    final chosen = await showChoicePanel<ExploreLayout>(
      library: true,
      context: context,
      title: tr('发现页布局'),
      showCount: false,
      headerTrailing: jump == null
          ? null
          : FocusRing(
              radius: 999,
              child: TextButton.icon(
                onPressed: _jumpToken != null || _explore?.jumping == true
                    ? null
                    : () {
                        Navigator.pop(context);
                        unawaited(_openJumpPanel());
                      },
                icon: const Icon(Icons.find_in_page_outlined),
                label: Text(tr('第 {0} 页', [jump.page])),
              ),
            ),
      options: [
        for (final layout in ExploreLayout.values)
          ChoiceOption(layout, tr(layout.label)),
      ],
      selected: current,
      grid: _layoutChoiceGrid,
      actions: [
        if (current.columnsKey != null)
          (
            label: tr('列数：{0}', [_columnLabel(columns)]),
            icon: Icons.view_column_outlined,
            onPressed: () => unawaited(_pickColumns(context, current)),
          ),
        if (togglesSubtitle)
          (
            label: hidden ? tr('显示副标题') : tr('隐藏副标题'),
            icon: hidden
                ? Icons.visibility_outlined
                : Icons.visibility_off_outlined,
            onPressed: () => unawaited(_toggleGridSubtitle(source, !hidden)),
          ),
        if (togglesSubtitle)
          (
            label: tr('标题：{0}', [_titleLinesLabel(titleLines)]),
            icon: Icons.format_line_spacing_rounded,
            onPressed: () =>
                unawaited(_pickTitleLines(context, source, current)),
          ),
      ],
    );
    if (chosen == null || chosen == current || !mounted) return;
    await store.setExploreLayout(source, chosen);
    if (mounted) setState(() {});
  }

  Future<void> _toggleGridSubtitle(String source, bool hidden) async {
    await widget.store.setHideExploreGridSubtitle(source, hidden);
    if (mounted) setState(() {});
  }

  String _columnLabel(int value) =>
      value == 0 ? tr('自动') : tr('{0} 列', [value]);

  String _titleLinesLabel(int? value) =>
      value == null ? tr('自动') : tr('{0}行', [value]);

  /// 「自动」时按当前列表的标题长度推断行数，最多 3 行。
  int _autoGridTitleLines(
    BuildContext context,
    List<Drama> items,
    double width,
    ExploreLayout layout,
    int chosenColumns,
  ) {
    if (items.isEmpty) return 1;
    final delegate = dramaGridDelegate(
      context,
      width,
      columns: chosenColumns,
      showSubtitle: !widget.store.hideExploreGridSubtitle(
        _explore?.source?.id ?? '',
      ),
      wideCovers: layout == ExploreLayout.wideGrid,
      titleLines: 1,
    );
    final count = delegate.crossAxisCount;
    final tile = (width - delegate.crossAxisSpacing * (count - 1)) / count - 4;
    final fontSize = DramaTile.titleStyle(context).fontSize!;
    final unit = MediaQuery.textScalerOf(context).scale(fontSize);
    final perLine = (tile / unit).floor().clamp(1, 80);
    var longest = 0;
    for (final drama in items.take(30)) {
      if (drama.title.length > longest) longest = drama.title.length;
    }
    return (longest / perLine).ceil().clamp(1, ExploreLayout.maxAutoTitleLines);
  }

  int _resolvedGridTitleLines(
    BuildContext context,
    List<Drama> items,
    double width,
    ExploreLayout layout,
  ) {
    final configured = widget.store.exploreTitleLines(
      _explore?.source?.id ?? '',
      layout,
    );
    return configured ??
        _autoGridTitleLines(
          context,
          items,
          width,
          layout,
          widget.store.exploreLayoutColumns(layout),
        );
  }

  Future<void> _pickTitleLines(
    BuildContext context,
    String source,
    ExploreLayout layout,
  ) async {
    if (!context.mounted) return;
    final store = widget.store;
    final current = store.exploreTitleLines(source, layout);
    final picked = await showChoicePanel<int>(
      library: true,
      context: context,
      title: tr('{0}标题行数', [tr(layout.label)]),
      options: [
        ChoiceOption(_autoTitleLinesChoice, _titleLinesLabel(null)),
        ChoiceOption(0, tr('隐藏')),
        for (var n = 1; n <= ExploreLayout.maxManualTitleLines; n++)
          ChoiceOption(n, _titleLinesLabel(n)),
      ],
      selected: current ?? _autoTitleLinesChoice,
      grid: ChoiceGrid.sources,
    );
    if (picked == null || !mounted) return;
    final lines = picked == _autoTitleLinesChoice ? null : picked;
    if (lines == current) return;
    await store.setExploreTitleLines(source, layout, lines);
    if (mounted) setState(() {});
  }

  Future<void> _pickColumns(BuildContext context, ExploreLayout layout) async {
    if (!context.mounted) return;
    final store = widget.store;
    final current = store.exploreLayoutColumns(layout);
    final picked = await showChoicePanel<int>(
      library: true,
      context: context,
      title: tr('{0}列数', [tr(layout.label)]),
      options: [
        ChoiceOption(0, _columnLabel(0)),
        for (var n = 2; n <= math.max(6, current); n++)
          ChoiceOption(n, _columnLabel(n)),
      ],
      selected: current,
      grid: ChoiceGrid.sources,
    );
    if (picked == null || picked == current || !mounted) return;
    await store.setExploreColumns(layout, picked);
    if (mounted) setState(() {});
  }

  Future<void> _openJumpPanel() async {
    final explore = _explore!;
    final info = _jumpInfo();
    if (info == null || _jumpToken != null || explore.jumping) return;
    final (
      page: page,
      capacity: capacity,
      remote: remote,
      total: total,
      tab: tab,
      source: source,
      feed: feed,
      view: view,
    ) = info;
    final token = Object();
    bool current() =>
        mounted &&
        identical(_jumpToken, token) &&
        explore.source?.id == source &&
        explore.tab.id == tab.id &&
        identical(explore.feed, feed);

    setState(() => _jumpToken = token);
    ScrollChromeLock.acquire();
    try {
      final target = await showDialog<int>(
        context: context,
        barrierDismissible: false,
        builder: (context) => LibraryLayout(
          context: context,
          child: ExploreJumpPanel(
            television: AppScope.of(context).television,
            sourcePages: remote,
            currentPage: page,
            capacity: capacity,
            totalPages: total,
            pageCount: total ?? 999,
            jump: (page, cancelled, progress) => explore.jumpToPage(
              page,
              pageSize: capacity,
              sourcePages: remote,
              cancelled: () => cancelled() || !current(),
              onProgress: progress,
            ),
          ),
        ),
      );
      if (!current() || target == null) return;
      final updated = explore.itemsIn(tab);
      if (target < 0 || target >= updated.length) return;
      setState(() => view.centerOn(updated[target].id));
    } finally {
      ScrollChromeLock.release();
      if (mounted && identical(_jumpToken, token)) {
        setState(() => _jumpToken = null);
      }
    }
  }

  ({
    int page,
    int capacity,
    bool remote,
    int? total,
    CatalogCategory tab,
    String source,
    DramaFeed feed,
    _ExploreViewport view,
  })?
  _jumpInfo() {
    final explore = _explore;
    final feed = explore?.feed;
    final view = _activeViewport;
    if (explore == null || feed == null || view == null) return null;
    final viewport = view.viewportKey.currentContext;
    if (viewport == null) return null;
    final tab = explore.tab;
    final items = explore.itemsIn(tab);
    if (items.isEmpty) return null;
    final rendered = view.read(_itemIndexes(items));
    final index = rendered.visibleIndex ?? 0;
    final form = AppScope.formFactorOf(context);
    final capacity = view.capacity(
      viewport,
      rendered,
      items,
      index,
      _screenHeight(form, view.height),
      (drama) => widget.store.watched(drama.id) != null,
    );
    final remote = feed.canJumpToSourcePage;
    final page = remote ? feed.sourcePageAt(index) : index ~/ capacity + 1;
    final total = remote
        ? feed.sourceTotalPages
        : !feed.hasMore &&
              !feed.loading &&
              !feed.loadingMore &&
              feed.error.isEmpty
        ? (items.length - 1) ~/ capacity + 1
        : null;
    return (
      page: page,
      capacity: capacity,
      remote: remote,
      total: total,
      tab: tab,
      source: explore.source!.id,
      feed: feed,
      view: view,
    );
  }

  double _screenHeight(FormFactor form, double height) {
    if (form != FormFactor.phone) return height;
    final window = View.of(context);
    final safe = window.viewPadding;
    final safeHeight = (safe.top + safe.bottom) / window.devicePixelRatio;
    final dockHeight =
        context.getInheritedWidgetOfExactType<ShellBars>() == null
        ? 0.0
        : NavigationDock.extentOf(
            context,
            style: widget.store.dockPreferences.style,
          );
    return MediaQuery.sizeOf(context).height -
        safeHeight -
        _heightOf(_sourceBarKey) -
        _heightOf(_toolbarKey) -
        _heightOf(_recommendationKey) -
        dockHeight -
        LibraryLayout.gridTop(context);
  }

  Widget _collectionSliver({
    required ExploreFeed explore,
    required CatalogCategory tab,
    required List<Drama> items,
    required double width,
    required bool autofocus,
    required int gridTitleLines,
  }) {
    final store = widget.store;
    int? rankOf(Drama drama) => explore.rankIn(tab, drama);
    bool watchedOf(Drama drama) => store.watched(drama.id) != null;
    void onMore(Drama drama) => quickFollow(context, store, drama);
    final showScore = tab.id != recommendTab.id;
    final layout = store.exploreLayout(explore.source?.id ?? '');

    return FollowCoverScope(
      isFollowing: (drama) => store.isFavorite(drama.id),
      child: switch (layout) {
        ExploreLayout.list => DramaSliverList(
          width: width,
          items: items,
          rankOf: rankOf,
          watchedOf: watchedOf,
          autofocus: autofocus,
          showScore: showScore,
          exploreBlur: true,
          captionOf: exploreCaption,
          onOpen: (drama) => _open(drama, tab),
          onMore: onMore,
        ),
        ExploreLayout.listLeft => DramaSliverListLeft(
          width: width,
          items: items,
          rankOf: rankOf,
          watchedOf: watchedOf,
          autofocus: autofocus,
          showScore: showScore,
          exploreBlur: true,
          captionOf: exploreCaption,
          onOpen: (drama) => _open(drama, tab),
          onMore: onMore,
        ),
        ExploreLayout.wideListLeft ||
        ExploreLayout.listRight => DramaSliverWideSideList(
          width: width,
          items: items,
          coverOnLeft: layout == ExploreLayout.wideListLeft,
          rankOf: rankOf,
          watchedOf: watchedOf,
          autofocus: autofocus,
          showScore: showScore,
          exploreBlur: true,
          captionOf: exploreCaption,
          onOpen: (drama) => _open(drama, tab),
          onMore: onMore,
        ),
        ExploreLayout.textOnly => DramaSliverTextOnly(
          width: width,
          items: items,
          rankOf: rankOf,
          watchedOf: watchedOf,
          autofocus: autofocus,
          showScore: showScore,
          exploreBlur: true,
          captionOf: exploreCaption,
          onOpen: (drama) => _open(drama, tab),
          onMore: onMore,
        ),
        ExploreLayout.waterfall => DramaSliverWaterfall(
          width: width,
          items: items,
          rankOf: rankOf,
          watchedOf: watchedOf,
          autofocus: autofocus,
          showScore: showScore,
          exploreBlur: true,
          captionOf: exploreCaption,
          showSubtitle: !store.hideExploreGridSubtitle(
            explore.source?.id ?? '',
          ),
          columns: store.exploreLayoutColumns(layout),
          titleLines: store.exploreTitleLines(explore.source?.id ?? '', layout),
          onOpen: (drama) => _open(drama, tab),
          onMore: onMore,
        ),
        ExploreLayout.grid || ExploreLayout.wideGrid => DramaSliverGrid(
          width: width,
          items: items,
          rankOf: rankOf,
          watchedOf: watchedOf,
          autofocus: autofocus,
          showScore: showScore,
          exploreBlur: true,
          captionOf: exploreCaption,
          showSubtitle: !store.hideExploreGridSubtitle(
            explore.source?.id ?? '',
          ),
          columns: store.exploreLayoutColumns(layout),
          wideCovers: layout == ExploreLayout.wideGrid,
          titleLines: gridTitleLines,
          animateAutoColumns: true,
          onOpen: (drama) => _open(drama, tab),
          onMore: onMore,
        ),
      },
    );
  }

  Widget _grid(
    ExploreFeed explore,
    CatalogCategory tab,
    DramaFeed feed,
    List<Drama> items,
    double inset,
    bool television,
    bool desktop,
    ScrollController controller,
    GlobalKey<PullRefreshState> refreshKey,
  ) {
    final highlights = explore.highlightsIn(tab);
    final hero = _hero(explore, tab, highlights, television: television);
    final heroSection = hero == null
        ? const SizedBox(key: ValueKey('none'), width: double.infinity)
        : Padding(
            key: hero.key,
            padding: EdgeInsets.fromLTRB(inset, 12, inset, 0),
            child: hero,
          );
    final view = _viewports.putIfAbsent((
      explore.source?.id,
      tab.id,
    ), _ExploreViewport.new);
    final layout = widget.store.exploreLayout(explore.source?.id ?? '');
    final chosenColumns = widget.store.exploreLayoutColumns(layout);
    final subtitle = !widget.store.hideExploreGridSubtitle(
      explore.source?.id ?? '',
    );
    final titleLines = widget.store.exploreTitleLines(
      explore.source?.id ?? '',
      layout,
    );
    late final indexes = _itemIndexes(items);
    return view.buildViewport(
      inset: inset,
      topPadding: LibraryLayout.gridTop(context),
      builder: (context, resizing) {
        final width = view.width;
        final isGrid =
            layout == ExploreLayout.grid || layout == ExploreLayout.wideGrid;
        final gridTitleLines = isGrid
            ? _resolvedGridTitleLines(context, items, width, layout)
            : 1;
        final form = AppScope.formFactorOf(context);
        final scaler = MediaQuery.textScalerOf(context);
        final grid = isGrid
            ? dramaGridDelegate(
                context,
                width,
                columns: chosenColumns,
                showSubtitle: subtitle,
                wideCovers: layout == ExploreLayout.wideGrid,
                titleLines: gridTitleLines,
              )
            : null;
        final desktopGrid = desktop && grid != null;
        final geometry = (
          layout,
          form,
          OperationSkin.isPictorial(Theme.of(context)),
          DramaTile.captionGap(context),
          desktopGrid
              ? (grid.crossAxisCount, gridTitleLines)
              : (width, MediaQuery.sizeOf(context)),
          scaler,
          chosenColumns,
          subtitle,
          titleLines,
        );
        final topPadding = LibraryLayout.gridTop(context);
        final geometryChanged = view.geometry != geometry;
        final position = controller.positions.singleOrNull;
        final atTop =
            !view.centered &&
            (position == null || !position.hasPixels || position.pixels <= 0);
        if (view.anchorId case final String id
            when geometryChanged && !view.jumpToCenter && !atTop) {
          view.centerOn(id);
        }
        view
          ..geometry = geometry
          ..layout = layout
          ..columns = chosenColumns
          ..subtitle = subtitle
          ..titleLines = titleLines
          ..grid = grid;
        final splitIndex = view.centered ? indexes[view.splitId] ?? -1 : -1;
        final centered = view.centered && splitIndex >= 0;
        final columns = grid?.crossAxisCount ?? 1;
        final start = centered ? splitIndex - splitIndex % columns : 0;
        final autofocus =
            television && highlights.isEmpty && ShellForeground.of(context);
        Widget collection(
          GlobalKey key,
          List<Drama> slice, {
          bool focus = false,
        }) => Builder(
          key: key,
          builder: (_) => _collectionSliver(
            explore: explore,
            tab: tab,
            items: slice,
            width: width,
            autofocus: focus,
            gridTitleLines: gridTitleLines,
          ),
        );
        final scroll = CustomScrollView(
          key: view.viewportKey,
          controller: controller,
          center: centered ? view.centerKey : null,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverToBoxAdapter(
              child: television
                  ? heroSection
                  : AnimatedSize(
                      key: ValueKey(tab.id),
                      duration: Motion.of(context, Motion.long),
                      curve: Motion.enter,
                      alignment: Alignment.topCenter,
                      clipBehavior: Clip.none,
                      child: FadeSwitcher(
                        alignment: Alignment.topCenter,
                        child: heroSection,
                      ),
                    ),
            ),
            if (centered)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(inset, topPadding, inset, 0),
                sliver: collection(
                  view.beforeKey,
                  view.previousItems(items, start, columns),
                ),
              ),
            SliverPadding(
              key: view.centerKey,
              padding: EdgeInsets.fromLTRB(
                inset,
                centered ? 0 : topPadding,
                inset,
                0,
              ),
              sliver: collection(
                view.afterKey,
                centered ? items.sublist(start) : items,
                focus: autofocus && !centered,
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                inset,
                8,
                inset,
                television ? 27 : 16 + ShellBars.bottomInsetOf(context),
              ),
              sliver: SliverToBoxAdapter(child: FeedFooter(feed: feed)),
            ),
          ],
        );
        void rememberPosition() {
          if (view.capturePending) return;
          view.capturePending = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            view.capturePending = false;
            if (!mounted ||
                view.viewportKey.currentContext == null ||
                !controller.hasClients) {
              return;
            }
            if (view.jumpToCenter) {
              view.jumpToCenter = false;
              final centeredPosition = controller.position;
              if (centeredPosition.pixels != 0) {
                controller.jumpTo(0);
                rememberPosition();
                return;
              }
            }
            final visible = view.read(indexes).visibleIndex;
            view.anchorId = visible == null ? null : items[visible].id;
          });
        }

        if (!desktopGrid || !resizing || geometryChanged) rememberPosition();
        return Stack(
          children: [
            AutoLoadMore(
              feed: feed,
              paused: _jumpToken != null || explore.jumping,
              child: NotificationListener<ScrollNotification>(
                onNotification: (notification) {
                  if (notification.depth == 0 &&
                      notification is ScrollUpdateNotification) {
                    rememberPosition();
                  }
                  return false;
                },
                child: television
                    ? scroll
                    : PullRefresh(
                        key: refreshKey,
                        onRefresh: explore.refresh,
                        child: scroll,
                      ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: IgnorePointer(
                child: ExcludeSemantics(
                  excluding: !feed.loading,
                  child: AnimatedOpacity(
                    opacity: feed.loading ? 1 : 0,
                    duration: Motion.of(context, Motion.medium),
                    curve: Motion.standard,
                    child: TickerMode(
                      enabled: feed.loading,
                      child: const LinearProgressIndicator(minHeight: 2),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget? _hero(
    ExploreFeed explore,
    CatalogCategory tab,
    List<Drama> highlights, {
    required bool television,
  }) {
    final recent = explore.recentIn(tab);
    final theme = Theme.of(context);
    final pictorial = OperationSkin.isPictorial(theme);
    final showCollection = OperationSkin.isIsle(theme) || pictorial;
    if (highlights.isEmpty && recent.isEmpty && !showCollection) return null;
    final title = tab.id == recommendTab.id
        ? tr('正在热播')
        : tr('{0}精选', [_tabLabel(tab)]);
    void play(Drama drama) => _open(drama, tab, autoplay: true);
    void detail(Drama drama) => _open(drama, tab);
    Widget heading({
      required String title,
      String? action,
      VoidCallback? onTap,
    }) => pictorial
        ? SectionHeader(
            title: title,
            padding: const EdgeInsets.only(top: 12),
            action: onTap == null ? null : action ?? tr('全部'),
            onAction: onTap,
          )
        : IsleSectionHeader(title: title, action: action, onTap: onTap);

    return FollowCoverScope(
      key: ValueKey((explore.source?.id, tab.id)),
      isFollowing: (drama) => widget.store.isFavorite(drama.id),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (highlights.isNotEmpty)
            ExploreHighlights(
              items: highlights,
              onPlay: play,
              onDetail: detail,
            ),
          if (recent.isNotEmpty) ...[
            heading(
              title: tr('继续观看'),
              onTap: television
                  ? null
                  : () => openPage<void>(
                      context,
                      (_) => HistoryPage(store: widget.store),
                    ),
            ),
            IsleRecentRow(
              entries: recent,
              discovery: true,
              onPlay: play,
              onDetail: detail,
            ),
          ],
          if (showCollection)
            heading(
              title: title,
              action: tr('查看全部'),
              onTap: () => _openCollection(explore, tab, title),
            ),
        ],
      ),
    );
  }

  void _openCollection(ExploreFeed explore, CatalogCategory tab, String title) {
    final store = widget.store;
    final source = explore.source?.id;
    if (source == null || !store.canBrowse || !store.allowsSource(source)) {
      return;
    }
    final epoch = store.profileEpoch;
    final feed = explore.feedOf(tab);
    openPage<void>(
      context,
      (context) => Scaffold(
        appBar: AppBar(title: Text(title)),
        body: LibraryLayout(
          context: context,
          child: SafeArea(
            child: ListenableBuilder(
              listenable: explore,
              builder: (context, _) {
                if (!mounted ||
                    epoch != store.profileEpoch ||
                    !store.canBrowse ||
                    source != explore.source?.id ||
                    !store.allowsSource(source)) {
                  return const SizedBox.shrink();
                }
                final inset = LibraryLayout.inset(context);
                if (feed.items.isEmpty) return _status(feed, inset, top: 12);
                final items = explore.itemsIn(tab);
                final layout = store.exploreLayout(source);
                return LayoutBuilder(
                  builder: (context, constraints) {
                    final width = math.max(
                      1.0,
                      constraints.maxWidth - 2 * inset,
                    );
                    return AutoLoadMore(
                      feed: feed,
                      child: CustomScrollView(
                        slivers: [
                          SliverPadding(
                            padding: EdgeInsets.fromLTRB(inset, 12, inset, 0),
                            sliver: _collectionSliver(
                              explore: explore,
                              tab: tab,
                              items: items,
                              width: width,
                              gridTitleLines: _resolvedGridTitleLines(
                                context,
                                items,
                                width,
                                layout,
                              ),
                              autofocus: AppScope.of(context).television,
                            ),
                          ),
                          SliverToBoxAdapter(child: FeedFooter(feed: feed)),
                        ],
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

double _heightOf(GlobalKey key) {
  final box = key.currentContext?.findRenderObject();
  return box is RenderBox && box.hasSize ? box.size.height : 0;
}

Map<String, int> _itemIndexes(List<Drama> items) => {
  for (var i = 0; i < items.length; i++) items[i].id: i,
};

class _ExploreViewport {
  final viewportKey = GlobalKey();
  final centerKey = GlobalKey();
  final beforeKey = GlobalKey();
  final afterKey = GlobalKey();
  Object? geometry;
  String? anchorId;
  String? splitId;
  bool centered = false;
  bool jumpToCenter = false;
  bool capturePending = false;
  double height = 0;
  double width = 0;
  int columns = 0;
  bool subtitle = true;
  int? titleLines;
  ExploreLayout layout = ExploreLayout.grid;
  SliverGridDelegateWithFixedCrossAxisCount? grid;

  void centerOn(String id) {
    centered = true;
    splitId = id;
    anchorId = id;
    jumpToCenter = true;
  }

  ExploreRenderedItems read(Map<String, int> indexes) =>
      ExploreRenderedItems.read(viewportKey, [beforeKey, afterKey], indexes);

  Widget buildViewport({
    required double inset,
    required double topPadding,
    required Widget Function(BuildContext, bool resizing) builder,
  }) {
    Widget? content;
    return LayoutBuilder(
      builder: (context, constraints) {
        final nextWidth = math.max(1.0, constraints.maxWidth - inset * 2);
        final nextHeight = constraints.maxHeight - topPadding;
        final resizing = width != nextWidth || height != nextHeight;
        if (content == null || width != nextWidth) {
          content = Builder(builder: (context) => builder(context, resizing));
        }
        width = nextWidth;
        height = nextHeight;
        return content!;
      },
    );
  }

  int capacity(
    BuildContext context,
    ExploreRenderedItems rendered,
    List<Drama> items,
    int index,
    double screenHeight,
    bool Function(Drama) watchedOf,
  ) {
    final extent = math.max(1.0, screenHeight);
    if (grid case final delegate?) {
      return exploreGridPageCapacity(
        extent,
        delegate.crossAxisCount,
        delegate.mainAxisExtent! + delegate.mainAxisSpacing,
      );
    }
    if (layout == ExploreLayout.waterfall) {
      final end = math.min(items.length, index + 64);
      return DramaSliverWaterfall.capacityFor(
        context,
        width,
        columns,
        extent,
        items.sublist(index, end),
        subtitle,
        titleLines,
        exploreCaption,
        watchedOf,
      );
    }
    return exploreListPageCapacity(extent, rendered.rowStarts);
  }

  List<Drama> previousItems(List<Drama> items, int count, int columns) => [
    for (var start = count - columns; start >= 0; start -= columns)
      ...items.getRange(start, start + columns),
  ];
}

class _CategoryPage extends StatefulWidget {
  const _CategoryPage({
    super.key,
    required this.id,
    required this.pages,
    required this.builder,
  });
  final String id;
  final Map<String, _CategoryPageState> pages;
  final Widget Function(BuildContext context, _CategoryPageState page) builder;

  @override
  State<_CategoryPage> createState() => _CategoryPageState();
}

class _CategoryPageState extends State<_CategoryPage> {
  final scroll = ScrollController();
  final refresh = GlobalKey<PullRefreshState>();

  @override
  void initState() {
    super.initState();
    widget.pages[widget.id] = this;
  }

  @override
  void dispose() {
    if (identical(widget.pages[widget.id], this)) {
      widget.pages.remove(widget.id);
    }
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, this);
}
