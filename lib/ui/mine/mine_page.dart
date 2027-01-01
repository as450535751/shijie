import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../download_collections.dart';
import '../../download_converter.dart';
import '../../merge_queue.dart';
import '../../download_overview.dart';
import '../../follow_updater.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../watch_history.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../downloads/downloads_page.dart';
import '../follow/follow_page.dart';
import '../history/history_page.dart';
import '../home_panel/editor/home_panel_settings_page.dart';
import '../link/link_parse_page.dart';
import '../live/live_page.dart';
import '../modules/modules_page.dart';
import '../netdisk/netdisk_page.dart';
import '../netdisk/tvbox_page.dart';
import '../shell/app_shell.dart';
import '../search/search_page.dart';
import '../settings/exploration_settings_page.dart';
import '../settings/settings_page.dart';
import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../widgets/drama_tile.dart';
import '../widgets/focus_ring.dart';
import '../widgets/page_header.dart';
import '../widgets/group_card.dart';
import '../widgets/isle_controls.dart';
import '../widgets/isle_shelf.dart';
import 'mine_entry.dart';

class MinePage extends StatelessWidget {
  const MinePage({
    super.key,
    required this.store,
    required this.downloads,
    required this.converter,
    required this.merges,
    required this.entryFocus,
    required this.onExitUp,
    this.onFollow,
    this.onHistory,
    this.updater,
  });
  static const _desktopSummaryWidth = 360.0;
  static const _desktopColumnGap = 32.0;
  static const _recentColumnMinWidth = 400.0;

  PageStorageKey<Object> get _scrollKey =>
      PageStorageKey(('mine', store.profileEpoch));

  final LocalStore store;
  final DownloadOverview downloads;
  final DownloadConverter converter;
  final MergeQueue merges;
  final FocusNode entryFocus;
  final VoidCallback onExitUp;
  final VoidCallback? onFollow;
  final VoidCallback? onHistory;
  final FollowUpdater? updater;

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: OperationSkin.isIsle(Theme.of(context))
        ? Theme.of(context).colorScheme.surfaceContainerLowest
        : null,
    body: SafeArea(
      bottom: false,
      child: ListenableBuilder(
        listenable: store,
        builder: (context, _) {
          if (store.locked) return const SizedBox.shrink();
          final theme = Theme.of(context);
          if ((OperationSkin.isIsle(theme) ||
                  OperationSkin.isPictorial(theme)) &&
              !AppScope.of(context).television) {
            return _grouped(context);
          }
          return OperationBackdrop(
            child: switch (AppScope.formFactorOf(context)) {
              FormFactor.phone => _phone(context),
              FormFactor.pad || FormFactor.window => _wide(context),
              FormFactor.television => _television(context),
            },
          );
        },
      ),
    ),
  );

  void _openLocalSearch(BuildContext context) => openPage<void>(
    context,
    (_) => SearchPage(
      store: store,
      source: SourceSite.byId(store.source),
      startLocal: true,
    ),
  );

  void _openHistory(BuildContext context) =>
      openPage<void>(context, (_) => HistoryPage(store: store));

  Future<void> _openDownloads(BuildContext context) async {
    final television = AppScope.of(context).television;
    if (television && !downloads.available) return;
    final epoch = store.profileEpoch;
    final jobs = television ? downloads.televisionJobs : const <DownloadJob>[];
    final showDownloaded =
        jobs.any((job) => job.completed) && pendingDownloads(jobs).isEmpty;
    await openPage<void>(
      context,
      (_) => DownloadsPage(
        store: store,
        downloads: downloads,
        showDownloaded: showDownloaded,
        converter: converter,
        merges: merges,
      ),
    );
    if (!television || epoch != store.profileEpoch || downloads.available) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = entryFocus.context;
      if (target != null &&
          target.mounted &&
          entryFocus.canRequestFocus &&
          ModalRoute.isCurrentOf(target) == true) {
        revealFocus(entryFocus);
      }
    });
  }

  void _openModules(BuildContext context) =>
      openPage<void>(context, (_) => ModulesPage(store: store));

  void _openSettings(BuildContext context) =>
      openPage<void>(context, (_) => SettingsPage(store: store));

  void _openExplorationSettings(BuildContext context) =>
      openPage<void>(context, (_) => ExplorationSettingsPage(store: store));

  void _openHomePanel(BuildContext context) => openPage<void>(
    context,
    (_) => HomePanelSettingsPage(
      store: store,
      read: () => store.homePanelPreferences,
      update: store.updateHomePanelPreferences,
    ),
  );

  void _openNetdisk(BuildContext context) =>
      openPage<void>(context, (_) => NetdiskPage(store: store));

  void _openTvbox(BuildContext context) =>
      openPage<void>(context, (_) => TvboxPage(store: store));

  void _openLive(BuildContext context) =>
      openPage<void>(context, (_) => LivePage(store: store));

  void _openLinkParse(BuildContext context) => openPage<void>(
    context,
    (_) => LinkParsePage(store: store, converter: converter),
  );

  bool get _liveAvailable => store.sources.any((site) => site.live);

  List<Widget> _liveAction(BuildContext context) => [
    if (_liveAvailable && !store.liveTab)
      IconButton(
        tooltip: tr('直播'),
        icon: const Icon(Icons.live_tv_rounded),
        onPressed: () => _openLive(context),
      ),
  ];

  List<Widget> _headerActions(BuildContext context) => [
    if (!store.parseTab)
      IconButton(
        tooltip: tr('解析'),
        icon: const Icon(Icons.travel_explore_rounded),
        onPressed: () => _openLinkParse(context),
      ),
    ..._liveAction(context),
  ];

  String get _profileSubtitle =>
      tr('{0} · 切换用户', [store.profile.admin ? tr('管理员') : tr('普通用户')]);

  Widget _accountCard(BuildContext context) => MineAccountCard(
    name: store.profile.name,
    subtitle: _profileSubtitle,
    onTap: () => openUsers(context, store),
  );

  void _openFollows(BuildContext context) {
    if (onFollow case final select?) return select();
    openPage<void>(
      context,
      (context) => Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  icon: const Icon(Icons.chevron_left_rounded),
                  label: Text(tr('我的')),
                  onPressed: () => Navigator.maybePop(context),
                ),
              ),
              Expanded(
                child: TileFocus(
                  builder: (node) => FollowPage(
                    store: store,
                    updater: updater,
                    entryFocus: node,
                    onExitUp: () => Navigator.maybePop(context),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _grouped(BuildContext context) {
    const minimumSplitWidth =
        _desktopSummaryWidth + _desktopColumnGap + _recentColumnMinWidth;
    final inset = IsleTheme.contentInset(context);
    final formFactor = AppScope.formFactorOf(context);
    final phone = formFactor == FormFactor.phone;
    final windowsDesktop =
        defaultTargetPlatform == TargetPlatform.windows &&
        formFactor == FormFactor.window;
    final history = store.history;
    final recent = _showRecent
        ? _groupedRecent(context, history.take(2).toList())
        : null;
    final summary = _summary(context, history.length);

    return LayoutBuilder(
      builder: (context, constraints) {
        final split =
            windowsDesktop &&
            recent != null &&
            constraints.maxWidth - 2 * inset >= minimumSplitWidth;
        return ListView(
          key: _scrollKey,
          padding: EdgeInsets.only(
            top: phone ? 4 : 22,
            bottom: 32 + ShellBars.bottomInsetOf(context),
          ),
          children: [
            Center(
              child: Container(
                constraints: BoxConstraints(
                  maxWidth: split
                      ? 1120
                      : phone
                      ? 640
                      : 720,
                ),
                padding: EdgeInsets.symmetric(horizontal: inset),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _groupedHeader(context),
                    const SizedBox(height: 12),
                    if (split)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: _desktopColumnGap,
                        children: [
                          SizedBox(width: _desktopSummaryWidth, child: summary),
                          Expanded(child: recent),
                        ],
                      )
                    else ...[
                      summary,
                      if (recent != null && history.isNotEmpty) recent,
                    ],
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _groupedHeader(BuildContext context) {
    final theme = Theme.of(context);
    final pictorial = OperationSkin.isPictorial(theme);
    return Container(
      constraints: pictorial
          ? const BoxConstraints(minHeight: 56)
          : const BoxConstraints.tightFor(height: 51),
      foregroundDecoration: pictorial
          ? BoxDecoration(
              border: Border(
                bottom: BorderSide(color: theme.colorScheme.primary, width: 2),
              ),
            )
          : null,
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                tr('我的'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: pictorial
                    ? theme.textTheme.headlineMedium
                    : theme.textTheme.headlineLarge,
              ),
            ),
          ),
          IconButtonTheme(
            data: pictorial
                ? theme.iconButtonTheme
                : IconButtonThemeData(
                    style: IconButton.styleFrom(
                      foregroundColor: theme.colorScheme.primary,
                      overlayColor: IsleTheme.overlayInk(theme),
                      minimumSize: IsleTheme.touchTarget,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: _headerActions(context),
            ),
          ),
        ],
      ),
    );
  }

  Widget _summary(BuildContext context, int historyCount) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _accountCard(context),
      IsleGroupHeading(tr('我的片库'), top: 25),
      mineGroup([
        ...mineLibraryTiles(
          onSearch: () => _openLocalSearch(context),
          onFollow: () => _openFollows(context),
          onHistory: onHistory ?? () => _openHistory(context),
          searchHint: downloads.available ? tr('追剧、历史和已下载') : tr('追剧和历史'),
          followCount: store.favorites.length,
          historyCount: historyCount,
        ),
        if (store.canDownload)
          ListenableBuilder(
            listenable: downloads,
            builder: (_, _) => SettingsTile(
              icon: Icons.download_outlined,
              iconColor: const Color(0xFF007864),
              title: tr('下载'),
              value: downloads.available
                  ? tr('{0} 集', [
                      downloads.jobs
                          .where((job) => store.allowsSource(job.drama.source))
                          .length,
                    ])
                  : null,
              onTap: () => _openDownloads(context),
            ),
          ),
      ]),
      IsleGroupHeading(tr('管理与偏好')),
      mineGroup([
        if (store.profile.admin)
          SettingsTile(
            icon: Icons.grid_view_rounded,
            iconColor: const Color(0xFF7656E8),
            title: tr('模块'),
            onTap: () => _openModules(context),
          ),
        SettingsTile(
          icon: Icons.cloud_outlined,
          iconColor: const Color(0xFF1678F6),
          title: tr('网盘'),
          onTap: () => _openNetdisk(context),
        ),
        SettingsTile(
          icon: Icons.rss_feed_rounded,
          iconColor: const Color(0xFFCB5909),
          title: tr('订阅'),
          onTap: () => _openTvbox(context),
        ),
        if (store.canBrowse)
          SettingsTile(
            icon: Icons.dashboard_outlined,
            iconColor: const Color(0xFF1678F6),
            title: tr('首页'),
            onTap: () => _openHomePanel(context),
          ),
        if (store.canBrowse)
          SettingsTile(
            icon: Icons.auto_awesome_outlined,
            iconColor: const Color(0xFF007864),
            title: tr('探索'),
            onTap: () => _openExplorationSettings(context),
          ),
        SettingsTile(
          icon: Icons.settings_outlined,
          iconColor: const Color(0xFF77798A),
          title: tr('设置'),
          onTap: () => _openSettings(context),
        ),
      ]),
    ],
  );

  Widget _groupedRecent(BuildContext context, List<WatchEntry> entries) {
    void open(Drama drama, {bool play = false}) {
      if (!store.allowsSource(drama.source)) return;
      openPage<void>(
        context,
        (_) => DetailPage(store: store, drama: drama, autoplay: play),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (OperationSkin.isPictorial(Theme.of(context)))
          SectionHeader(
            title: tr('最近观看'),
            action: tr('全部'),
            onAction: () => _openHistory(context),
            padding: const EdgeInsets.only(top: 12),
          )
        else
          IsleSectionHeader(
            title: tr('最近观看'),
            onTap: () => _openHistory(context),
          ),
        if (entries.isEmpty)
          const _EmptyHistory(height: 240)
        else
          IsleRecentRow(
            entries: entries,
            onPlay: (drama) => open(drama, play: true),
            onDetail: open,
          ),
      ],
    );
  }

  Widget _entries(BuildContext context) {
    final services = [
      ...mineServiceEntries(
        onSearch: () => _openLocalSearch(context),
        onModules: store.profile.admin ? () => _openModules(context) : null,
        onNetdisk: () => _openNetdisk(context),
        onTvbox: () => _openTvbox(context),
      ),
      if (store.canDownload)
        MineEntry(
          icon: Icons.download_rounded,
          title: tr('下载'),
          onTap: () => _openDownloads(context),
        ),
    ];
    final preferences = [
      if (store.canBrowse)
        MineEntry(
          icon: Icons.dashboard_outlined,
          title: tr('首页'),
          onTap: () => _openHomePanel(context),
        ),
      MineEntry(
        icon: Icons.explore_outlined,
        title: tr('探索'),
        onTap: () => _openExplorationSettings(context),
      ),
      MineEntry(
        icon: Icons.settings_outlined,
        title: tr('设置'),
        onTap: () => _openSettings(context),
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [...services, ...preferences],
    );
  }

  Widget _poster(
    BuildContext context,
    WatchEntry entry,
    double width, {
    FocusNode? focusNode,
  }) {
    final drama = entry.drama;
    final status = watchPosterProgress(entry, drama.episodes);
    return ProgressPoster(
      drama: drama,
      width: width,
      focusNode: focusNode,
      progress: status.progress,
      caption: status.caption ?? tr('看到第 {0} 集', [entry.episode]),
      tag: SourceSite.byId(drama.source).name,
      onTap: () => openPage<void>(
        context,
        (_) => DetailPage(store: store, drama: drama),
      ),
    );
  }

  bool get _showRecent => store.mineHistory;

  Widget _phone(BuildContext context) {
    const padding = EdgeInsets.symmetric(horizontal: 16);
    const width = 100.0;
    final history = store.history.take(20).toList();
    return ListView(
      key: _scrollKey,
      padding: EdgeInsets.only(bottom: 24 + ShellBars.bottomInsetOf(context)),
      children: [
        PageHeader(title: tr('我的'), actions: _headerActions(context)),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: _accountCard(context),
        ),
        if (_showRecent) ...[
          SectionHeader(
            title: tr('最近观看'),
            action: tr('全部'),
            onAction: () => _openHistory(context),
          ),
          const SizedBox(height: 6),
          if (history.isEmpty)
            Padding(padding: padding, child: const _EmptyHistory(height: 150))
          else
            SizedBox(
              key: const ValueKey('mine-history'),
              height: ProgressPoster.extentFor(context, width),
              child: ListView.separated(
                key: const PageStorageKey('recent-posters'),
                scrollDirection: Axis.horizontal,
                padding: padding,
                itemCount: history.length,
                separatorBuilder: (_, _) => const SizedBox(width: 10),
                itemBuilder: (context, index) =>
                    _poster(context, history[index], width),
              ),
            ),
          const SizedBox(height: 16),
        ],
        Padding(padding: padding, child: _entries(context)),
      ],
    );
  }

  Widget _wide(BuildContext context) {
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    final side = desktop ? _desktopSummaryWidth : 340.0;
    final gap = desktop ? _desktopColumnGap : 28.0;
    const sectionPadding = EdgeInsets.fromLTRB(4, 12, 0, 0);
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth - 48;
        final split = width >= side + gap + _recentColumnMinWidth;
        final summary = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 16,
          children: [_accountCard(context), _entries(context)],
        );
        final recent = _showRecent
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SectionHeader(
                    title: tr('最近观看'),
                    action: tr('全部'),
                    onAction: () => _openHistory(context),
                    padding: split
                        ? const EdgeInsets.only(left: 4)
                        : sectionPadding,
                  ),
                  const SizedBox(height: 10),
                  _historyGrid(
                    context,
                    split ? width - side - gap : width,
                    desktop: desktop,
                  ),
                ],
              )
            : const SizedBox.shrink();
        return ListView(
          key: _scrollKey,
          padding: const EdgeInsets.only(bottom: 32),
          children: [
            PageHeader(title: tr('我的'), actions: _headerActions(context)),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 0),
              child: split
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: gap,
                      children: [
                        SizedBox(width: side, child: summary),
                        Expanded(child: recent),
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 12,
                      children: [summary, recent],
                    ),
            ),
          ],
        );
      },
    );
  }

  Widget _television(BuildContext context) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    const columns = 7;
    const gap = 20.0;
    const padding = EdgeInsets.fromLTRB(
      televisionInset,
      14,
      televisionInset,
      27,
    );
    final history = store.history;
    final recent = _showRecent
        ? history.take(columns - 1).toList()
        : const <WatchEntry>[];
    final entries = [
      _TelevisionEntry(
        icon: isle ? Icons.person_outline_rounded : Icons.person_rounded,
        primary: true,
        focusNode: recent.isEmpty ? entryFocus : null,
        title: store.profile.name,
        subtitle: tr('切换用户'),
        onTap: () => openUsers(context, store),
      ),
      _TelevisionEntry(
        icon: Icons.search,
        title: tr(isle ? '搜索' : '本地搜索'),
        subtitle:
            store.canDownload &&
                AppScope.of(context).repository.supportsDownloads
            ? tr('追剧、历史和已下载')
            : tr('追剧和历史'),
        onTap: () => _openLocalSearch(context),
      ),
      if (downloads.available)
        ListenableBuilder(
          listenable: downloads,
          builder: (context, _) {
            final jobs = downloads.televisionJobs;
            final active = jobs
                .where((job) => job.active || job.converting)
                .length;
            final pending = pendingDownloads(jobs).length;
            final completed = jobs.where((job) => job.completed).length;
            return _TelevisionEntry(
              icon: Icons.download_rounded,
              title: tr('下载'),
              subtitle: active > 0
                  ? tr('{0} 集下载中', [active])
                  : pending > 0
                  ? tr('未完成 {0} 集', [pending])
                  : completed > 0
                  ? tr('已下载 {0} 集', [completed])
                  : tr('离线管理'),
              onTap: () => _openDownloads(context),
            );
          },
        ),
      if (store.profile.admin)
        _TelevisionEntry(
          icon: Icons.extension_outlined,
          title: tr('模块'),
          subtitle: tr('管理站源'),
          onTap: () => _openModules(context),
        ),
      if (!store.parseTab)
        _TelevisionEntry(
          icon: Icons.travel_explore_rounded,
          title: tr('解析'),
          subtitle: tr('播放或下载分享链接'),
          onTap: () => _openLinkParse(context),
        ),
      _TelevisionEntry(
        icon: Icons.settings_outlined,
        title: tr('设置'),
        subtitle: tr('外观与播放'),
        onTap: () => _openSettings(context),
      ),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        final content = constraints.deflate(padding);
        final width = content.maxWidth;
        final tile = (width - gap * (columns - 1)) / columns;
        final labelWidth = MediaQuery.textScalerOf(context).scale(17) * 7;
        final minimum = 2 * 14 + 48 + 10 + labelWidth;
        final entryColumns = ((width + gap) / (minimum + gap)).floor().clamp(
          1,
          entries.length,
        );
        final entryWidth = (width - gap * (entryColumns - 1)) / entryColumns;
        final page = SingleChildScrollView(
          padding: padding,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: content.maxHeight),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              spacing: 22,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 14,
                  children: [
                    if (_showRecent)
                      Semantics(
                        header: true,
                        child: Text(
                          tr('最近观看'),
                          style: pictorial
                              ? theme.appBarTheme.titleTextStyle
                              : isle
                              ? theme.textTheme.titleLarge
                              : const TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w700,
                                ),
                        ),
                      ),
                    if (_showRecent)
                      if (recent.isEmpty)
                        const _EmptyHistory(height: 200)
                      else
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          spacing: gap,
                          children: [
                            for (final (index, entry) in recent.indexed)
                              _poster(
                                context,
                                entry,
                                tile,
                                focusNode: index == 0 ? entryFocus : null,
                              ),
                            SizedBox(
                              width: tile,
                              child: _AllHistoryTile(
                                count: history.length,
                                onTap: () => _openHistory(context),
                              ),
                            ),
                          ],
                        ),
                  ],
                ),
                if (isle || pictorial || entryColumns < entries.length)
                  Wrap(
                    spacing: gap,
                    runSpacing: gap,
                    children: [
                      for (final entry in entries)
                        SizedBox(width: entryWidth, child: entry),
                    ],
                  )
                else
                  Row(
                    spacing: gap,
                    children: [
                      for (final entry in entries) Expanded(child: entry),
                    ],
                  ),
              ],
            ),
          ),
        );
        return Focus(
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
            if (moved != true) onExitUp();
            return KeyEventResult.handled;
          },
          child: page,
        );
      },
    );
  }

  Widget _historyGrid(
    BuildContext context,
    double width, {
    required bool desktop,
  }) {
    final minimum = desktop ? 140.0 : 120.0;
    final columnGap = desktop ? 18.0 : 16.0;
    final rowGap = desktop ? 22.0 : 20.0;
    final columns = ((width + columnGap) / (minimum + columnGap)).floor().clamp(
      1,
      99,
    );
    final tile = (width - columnGap * (columns - 1)) / columns;
    final history = store.history.take(columns * 2).toList();
    if (history.isEmpty) return const _EmptyHistory(height: 240);
    return Column(
      spacing: rowGap,
      children: [
        for (var start = 0; start < history.length; start += columns)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: columnGap,
            children: [
              for (var index = start; index < start + columns; index++)
                Expanded(
                  child: index < history.length
                      ? _poster(context, history[index], tile)
                      : const SizedBox.shrink(),
                ),
            ],
          ),
      ],
    );
  }
}

class _AllHistoryTile extends StatelessWidget {
  const _AllHistoryTile({required this.count, required this.onTap});
  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final pictorial = OperationSkin.isPictorial(theme);
    final radius = pictorial
        ? PictorialTheme.posterRadius
        : OperationSkin.isIsle(theme)
        ? IsleTheme.thumbnailRadius
        : 12.0;
    final content = Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: pictorial
                ? colors.primaryContainer
                : colors.secondaryContainer,
            shape: BoxShape.circle,
          ),
          child: Icon(
            Icons.chevron_right_rounded,
            color: pictorial
                ? colors.onPrimaryContainer
                : colors.onSecondaryContainer,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          tr('全部'),
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 2),
        Text(
          tr('{0} 部', [count]),
          style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
        ),
      ],
    );
    return FocusRing(
      radius: radius,
      child: OperationSurface(
        grouped: true,
        color: colors.surfaceContainer,
        borderRadius: BorderRadius.circular(radius),
        child: InkWell(
          onTap: onTap,
          child: AspectRatio(
            aspectRatio: 2 / 3,
            child: pictorial
                ? FittedBox(fit: BoxFit.scaleDown, child: content)
                : content,
          ),
        ),
      ),
    );
  }
}

class _TelevisionEntry extends StatelessWidget {
  const _TelevisionEntry({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.primary = false,
    this.focusNode,
  });
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final bool primary;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final pictorial = OperationSkin.isPictorial(theme);
    final adaptive = OperationSkin.isIsle(theme) || pictorial;
    final radius = pictorial
        ? PictorialTheme.groupRadius
        : adaptive
        ? IsleTheme.groupRadius
        : 20.0;
    return FocusRing(
      radius: radius,
      scale: 1,
      child: OperationSurface(
        grouped: true,
        color: colors.surfaceContainer,
        borderRadius: BorderRadius.circular(radius),
        child: InkWell(
          focusNode: focusNode,
          focusColor: Colors.transparent,
          onTap: onTap,
          child: ConstrainedBox(
            constraints: adaptive
                ? const BoxConstraints(minHeight: 84)
                : const BoxConstraints.tightFor(height: 84),
            child: Padding(
              padding: adaptive
                  ? const EdgeInsets.symmetric(horizontal: 14, vertical: 12)
                  : const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                spacing: adaptive ? 10 : 12,
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: primary
                          ? colors.primaryContainer
                          : adaptive
                          ? colors.surfaceContainerHigh
                          : colors.secondaryContainer,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      icon,
                      size: primary ? 26 : 24,
                      color: primary
                          ? colors.onPrimaryContainer
                          : adaptive
                          ? colors.onSurface
                          : colors.onSecondaryContainer,
                    ),
                  ),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 2,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          subtitle,
                          maxLines: adaptive ? 3 : 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _EmptyHistory extends StatelessWidget {
  const _EmptyHistory({required this.height});
  final double height;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    return Container(
      constraints: BoxConstraints(minHeight: height),
      decoration: BoxDecoration(
        color: isle || pictorial ? colors.surfaceContainer : null,
        borderRadius: BorderRadius.circular(
          pictorial
              ? PictorialTheme.groupRadius
              : isle
              ? IsleTheme.groupRadius
              : 20,
        ),
        border: isle ? null : Border.all(color: colors.outlineVariant),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: 8,
        children: [
          Icon(
            Icons.history_rounded,
            size: 32,
            color: isle || pictorial ? colors.primary : colors.onSurfaceVariant,
          ),
          Text(
            tr('还没有观看记录'),
            style: TextStyle(fontSize: 14, color: colors.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
