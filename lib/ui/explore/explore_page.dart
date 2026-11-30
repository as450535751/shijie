import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../drama_feed.dart';
import '../../explore_layout.dart';
import '../../explore_feed.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../cover_blur.dart';
import '../shell/app_shell.dart';
import '../theme/motion.dart';
import '../detail/detail_page.dart';
import '../live/live_page.dart';
import '../widgets/bar_button.dart';
import '../widgets/category_tabs.dart';
import '../widgets/choice_panel.dart';
import '../widgets/cover_image.dart';
import '../widgets/drama_grid.dart';
import '../widgets/focus_ring.dart';
import '../widgets/follow_button.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/page_header.dart';
import '../widgets/pull_refresh.dart';
import '../widgets/source_bar.dart';
import '../widgets/status_view.dart';
import 'explore_hero.dart';
import 'source_actions.dart';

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
  final _tabsKey = GlobalKey();
  final _refreshKey = GlobalKey<PullRefreshState>();
  final _pages = <String, _CategoryPageState>{};
  PageController? _pager;
  String? _pagerSource;
  int? _pagerTarget;
  bool _paged = false;
  bool _dragging = false;
  String _shown = '';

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

  Future<void> refresh() async {
    final scroll = _activeScroll;
    if (scroll != null && scroll.hasClients) scroll.jumpTo(0);
    await _explore?.refresh();
  }

  void reselect() {
    final scroll = _activeScroll;
    if (scroll == null || !scroll.hasClients) return;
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

  void _open(Drama drama, {bool autoplay = false}) => openPage<void>(
    context,
    (_) => DetailPage(store: widget.store, drama: drama, autoplay: autoplay),
  );

  void _openLive() =>
      openPage<void>(context, (_) => LivePage(store: widget.store));

  static bool _liveAvailable(LocalStore store) => SourceSite.allValues.any(
    (site) =>
        site.live &&
        SourceSite.isAvailable(site.id) &&
        store.sourceEnabled(site.id),
  );

  String _tabLabel(CatalogCategory tab) =>
      tab.id == CatalogCategory.all.id || tab.id == recommendTab.id
      ? tr(tab.name)
      : tab.name;

  Future<void> _pickCategory(BuildContext anchor) async {
    final explore = _explore!;
    final value = await showChoicePanel<String>(
      context: anchor,
      title: tr('全部分类'),
      options: [
        for (final tab in explore.tabs)
          ChoiceOption(tab.id, _tabLabel(tab), group: tab.group),
      ],
      selected: explore.tab.id,
      grid: ChoiceGrid.categories,
    );
    if (value != null) explore.select(value);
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
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_explore!, widget.store]),
    builder: (context, _) {
      final explore = _explore!;
      final source = explore.source;
      final form = AppScope.formFactorOf(context);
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
                if (!television) PageHeader(title: tr('发现')),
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
                          title: '暂无可用站源',
                          message: widget.store.profile.admin
                              ? null
                              : '请联系管理员开放站源权限。',
                          icon: Icons.public_off_rounded,
                          action: widget.store.profile.admin ? '管理站源' : null,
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
      final inset = switch (form) {
        FormFactor.phone => 12.0,
        FormFactor.pad || FormFactor.window => 24.0,
        FormFactor.television => televisionInset,
      };
      final tabs = Padding(
        padding: EdgeInsets.symmetric(
          horizontal: form == FormFactor.phone ? 0 : inset,
        ),
        child: CategoryTabs<String>(
          key: _tabsKey,
          options: [
            for (final tab in explore.tabs)
              ChoiceOption(tab.id, _tabLabel(tab)),
          ],
          selected: explore.tab.id,
          pager: _paged ? _pagerFor(explore) : null,
          onSelected: _selectTab,
          onShowAll: _pickCategory,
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
                    source: source.name,
                    searchController: _search,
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
                    leading: [
                      if (widget.store.blurCoversButton)
                        if (CoverBlurScope.of(context) case final blur?)
                          BarButton(
                            icon: blur.mode != CoverBlur.off
                                ? Icons.visibility_off_rounded
                                : Icons.visibility_rounded,
                            tooltip: blur.mode != CoverBlur.off
                                ? tr('显示封面')
                                : tr('模糊封面'),
                            onPressed: blur.onToggle,
                          ),
                    ],
                    actions: [
                      BarButton(
                        icon: _layoutIcon(
                          widget.store.exploreLayout(source.id),
                        ),
                        flipIcon:
                            widget.store.exploreLayout(source.id) ==
                            ExploreLayout.listRight,
                        tooltip:
                            '布局：${widget.store.exploreLayout(source.id).label}',
                        onPressed: () => _pickLayout(context),
                      ),
                      if (desktop)
                        BarButton(
                          icon: Icons.refresh_rounded,
                          tooltip: tr('刷新'),
                          onPressed: explore.refresh,
                        ),
                      if (_liveAvailable(widget.store))
                        FocusRing(
                          radius: 999,
                          child: ActionChip(
                            avatar: const Icon(Icons.live_tv_rounded, size: 18),
                            label: const Text('直播'),
                            visualDensity: VisualDensity.compact,
                            onPressed: _openLive,
                          ),
                        ),
                    ],
                  ),
                ),
              if (!television || explore.feed!.items.isEmpty) tabs,
              Expanded(
                child: _paged
                    ? _pagerView(explore, inset, tabs)
                    : _content(
                        explore,
                        explore.tab,
                        explore.feed!,
                        inset,
                        television,
                        tabs,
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
    final index = explore.tabs.indexWhere((tab) => tab.id == explore.tab.id);
    return _pager = PageController(initialPage: math.max(index, 0));
  }

  Widget _pagerView(ExploreFeed explore, double inset, Widget tabs) {
    final pager = _pagerFor(explore);
    final pages = explore.tabs;
    final index = pages.indexWhere((tab) => tab.id == explore.tab.id);
    if (index >= 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _follow(index));
    }
    return NotificationListener<ScrollNotification>(
      onNotification: _pageScrolled,
      child: PageView.builder(
        key: ValueKey(explore.source?.id),
        controller: pager,
        itemCount: pages.length,
        itemBuilder: (context, index) {
          final tab = pages[index];
          return _CategoryPage(
            key: ValueKey(tab.id),
            id: tab.id,
            pages: _pages,
            builder: (context, page) {
              final feed = explore.feedOf(tab);
              final warm = page.warm ??= feed.items.isNotEmpty;
              return _content(
                explore,
                tab,
                feed,
                inset,
                false,
                tabs,
                page.scroll,
                page.refresh,
                fade: !warm,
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
        explore.select(pages[page].id);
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
    Widget tabs,
    ScrollController scroll,
    GlobalKey<PullRefreshState> refreshKey, {
    bool fade = true,
  }) {
    final hero = _hero(explore, tab);
    final items = explore.itemsIn(tab);
    if (feed.items.isEmpty) {
      return FadeSwitcher(child: _status(feed, inset));
    }
    final phone = AppScope.formFactorOf(context) == FormFactor.phone;
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    return FadeIn(
      enabled: fade,
      child: _grid(
        explore,
        tab,
        feed,
        hero,
        items,
        inset,
        television,
        tabs,
        phone,
        desktop,
        scroll,
        refreshKey,
      ),
    );
  }

  Widget _status(DramaFeed feed, double inset) {
    if (feed.loading) {
      final desktop = AppScope.formFactorOf(context) == FormFactor.window;
      return DramaGridSkeleton(
        key: const ValueKey('loading'),
        padding: EdgeInsets.fromLTRB(inset, desktop ? 20 : 12, inset, 0),
      );
    }
    if (feed.error.isNotEmpty) {
      return StatusView(
        key: const ValueKey('error'),
        title: tr('暂时无法加载'),
        message: feed.error,
        icon: Icons.cloud_off_rounded,
        action: tr('重试'),
        onAction: () => feed.reload(force: true),
      );
    }
    return StatusView(
      key: const ValueKey('empty'),
      title: tr('这里还没有剧'),
      message: tr('换一个分类看看'),
      icon: Icons.inbox_outlined,
      action: tr('刷新'),
      onAction: () => feed.reload(force: true),
    );
  }

  static IconData _layoutIcon(ExploreLayout layout) => switch (layout) {
    ExploreLayout.grid => Icons.grid_view_rounded,
    ExploreLayout.list => Icons.view_agenda_rounded,
    ExploreLayout.listLeft => Icons.article_outlined,
    ExploreLayout.listRight => Icons.view_list_outlined,
    ExploreLayout.textOnly => Icons.subject_rounded,
    ExploreLayout.waterfall => Icons.view_quilt_rounded,
  };

  /// 选布局；选完可再调列数。
  Future<void> _pickLayout(BuildContext context) async {
    final store = widget.store;
    final source = _explore?.source?.id;
    if (source == null) return;
    final chosen = await showChoicePanel<ExploreLayout>(
      context: context,
      title: '发现页布局',
      options: [
        for (final layout in ExploreLayout.values)
          ChoiceOption(layout, layout.label),
      ],
      selected: store.exploreLayout(source),
      grid: ChoiceGrid.sources,
    );
    if (chosen == null || !mounted) return;
    if (chosen != store.exploreLayout(source)) {
      await store.setExploreLayout(source, chosen);
      if (mounted) setState(() {});
    }
    if (!chosen.adjustable || !mounted) return;
    await _pickColumns(this.context, chosen);
  }

  /// 调列数。网格与瀑布流各自独立保存。
  Future<void> _pickColumns(BuildContext context, ExploreLayout layout) async {
    final store = widget.store;
    final key = layout == ExploreLayout.grid
        ? 'exploreColumns'
        : 'waterfallColumns';
    final current = layout == ExploreLayout.grid
        ? store.exploreColumns
        : store.waterfallColumns;
    final picked = await showChoicePanel<int>(
      context: context,
      title: '${layout.label}列数',
      options: [
        ChoiceOption(0, '自动'),
        for (var n = 2; n <= 6; n++) ChoiceOption(n, '$n 列'),
      ],
      selected: current,
      grid: ChoiceGrid.categories,
    );
    if (picked == null || !mounted) return;
    await store.setExploreColumns(key, picked);
    if (mounted) setState(() {});
  }

  /// 按用户选择的布局渲染列表。
  ///
  /// 三种布局的取舍：
  /// - 网格：封面 2:3，标题截断，密度最高
  /// - 列表：封面 16:9 铺满，标题完整，适合宽图站点
  /// - 瀑布流：封面 3:4，标题 1-3 行，兼顾密度与完整性
  Widget _collectionSliver({
    required ExploreFeed explore,
    required CatalogCategory tab,
    required List<Drama> items,
    required double width,
    required bool autofocus,
  }) {
    final store = widget.store;
    int? rankOf(Drama drama) => explore.rankIn(tab, drama);
    bool watchedOf(Drama drama) => store.watched(drama.id) != null;
    String subtitleOf(Drama drama) => drama.category;
    void onMore(Drama drama) => quickFollow(context, store, drama);
    final showScore = tab.id != recommendTab.id;

    return FollowCoverScope(
      isFollowing: (drama) => store.isFavorite(drama.id),
      child: switch (store.exploreLayout(explore.source?.id ?? '')) {
        ExploreLayout.list => DramaSliverList(
          width: width,
          items: items,
          rankOf: rankOf,
          watchedOf: watchedOf,
          autofocus: autofocus,
          showScore: showScore,
          exploreBlur: true,
          subtitleOf: subtitleOf,
          onOpen: _open,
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
          subtitleOf: subtitleOf,
          onOpen: _open,
          onMore: onMore,
        ),
        ExploreLayout.listRight => DramaSliverListRight(
          width: width,
          items: items,
          rankOf: rankOf,
          watchedOf: watchedOf,
          autofocus: autofocus,
          showScore: showScore,
          exploreBlur: true,
          subtitleOf: subtitleOf,
          onOpen: _open,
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
          subtitleOf: subtitleOf,
          onOpen: _open,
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
          subtitleOf: subtitleOf,
          columns: store.waterfallColumns,
          onOpen: _open,
          onMore: onMore,
        ),
        ExploreLayout.grid => DramaSliverGrid(
          width: width,
          items: items,
          rankOf: rankOf,
          watchedOf: watchedOf,
          autofocus: autofocus,
          showScore: showScore,
          exploreBlur: true,
          subtitleOf: subtitleOf,
          columns: store.exploreColumns,
          onOpen: _open,
          onMore: onMore,
        ),
      },
    );
  }

  Widget _grid(
    ExploreFeed explore,
    CatalogCategory tab,
    DramaFeed feed,
    Widget? hero,
    List<Drama> items,
    double inset,
    bool television,
    Widget tabs,
    bool phone,
    bool desktop,
    ScrollController controller,
    GlobalKey<PullRefreshState> refreshKey,
  ) {
    final heroSection = hero == null
        ? const SizedBox(key: ValueKey('none'), width: double.infinity)
        : Padding(
            key: hero.key,
            padding: EdgeInsets.fromLTRB(inset, phone ? 8 : 16, inset, 0),
            child: hero,
          );
    return LayoutBuilder(
      builder: (context, constraints) {
        final scroll = CustomScrollView(
          controller: controller,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            if (television)
              SliverPadding(
                padding: const EdgeInsets.only(top: 8),
                sliver: SliverToBoxAdapter(child: tabs),
              ),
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
            SliverPadding(
              padding: EdgeInsets.fromLTRB(inset, desktop ? 16 : 8, inset, 0),
              sliver: _collectionSliver(
                explore: explore,
                tab: tab,
                items: items,
                width: constraints.maxWidth - inset * 2,
                autofocus:
                    television && hero == null && ShellForeground.of(context),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                inset,
                8,
                inset,
                television ? 27 : 16,
              ),
              sliver: SliverToBoxAdapter(child: FeedFooter(feed: feed)),
            ),
          ],
        );
        return Stack(
          children: [
            AutoLoadMore(
              feed: feed,
              child: television
                  ? scroll
                  : PullRefresh(
                      key: refreshKey,
                      onRefresh: explore.refresh,
                      child: scroll,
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

  Widget? _hero(ExploreFeed explore, CatalogCategory tab) {
    if (explore.resumeIn(tab) case final entry?) {
      final drama = entry.drama;
      final total = drama.episodes;
      final next = entry.finished && entry.episode < total
          ? entry.episode + 1
          : entry.episode;
      return FollowCoverScope(
        isFollowing: (drama) => widget.store.isFavorite(drama.id),
        child: ExploreHero(
          key: ValueKey(('resume', drama.id)),
          drama: drama,
          kicker: '继续观看',
          meta: total > 0
              ? '看到第 ${entry.episode} 集 · 共 $total 集'
              : '看到第 ${entry.episode} 集',
          progress: total > 0 ? entry.episode / total : null,
          action: '继续第 $next 集',
          onPlay: () => _open(drama, autoplay: true),
          onDetail: () => _open(drama),
        ),
      );
    }
    if (explore.featuredIn(tab) case final drama?) {
      return FollowCoverScope(
        isFollowing: (drama) => widget.store.isFavorite(drama.id),
        child: ExploreHero(
          key: ValueKey(('featured', drama.id)),
          drama: drama,
          kicker: '今日推荐',
          meta: [
            if (drama.category.isNotEmpty) drama.category,
            if (drama.episodes > 0) '共 ${drama.episodes} 集',
          ].join(' · '),
          action: '立即观看',
          onPlay: () => _open(drama, autoplay: true),
          onDetail: () => _open(drama),
        ),
      );
    }
    return null;
  }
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
  bool? warm;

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
