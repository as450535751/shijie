import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../catalog_sort.dart';
import '../../drama_details.dart';
import '../../episode_routes.dart';
import '../../local_profiles.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../playback_session.dart';
import '../../webview_bridge.dart';
import '../../header_preferences.dart';
import '../../watch_history.dart';
import '../app_scope.dart';
import '../downloads/download_picker_page.dart';
import '../explore/discovery_playback.dart';
import '../player/docked_playback_bar.dart';
import '../player/playback_handle.dart';
import '../player/playback_page.dart';
import '../player/player_surface.dart' show PlaybackProgressBuilder;
import '../search/search_page.dart';
import '../shell/app_shell.dart';
import '../widgets/choice_panel.dart';
import '../widgets/cover_aspect_cache.dart';
import '../widgets/cover_backdrop.dart';
import '../widgets/cover_image.dart';
import '../widgets/episode_layout_button.dart';
import '../widgets/focus_ring.dart';
import '../widgets/follow_button.dart';
import '../widgets/frosted_header.dart';
import '../widgets/group_card.dart';
import '../theme/app_theme.dart';
import '../theme/isle_theme.dart';
import '../theme/motion.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/pull_refresh.dart';
import '../widgets/status_view.dart';
import 'comment_panel.dart';
import 'detail_access.dart';
import 'isle_episode_controls.dart';
import 'season_strip.dart';
import 'source_switch_sheet.dart';
import 'television_detail.dart';

class _Metrics {
  const _Metrics({
    required this.cover,
    required this.coverRadius,
    required this.title,
    required this.meta,
    required this.tag,
    required this.note,
    required this.body,
    required this.bodyHeight,
    required this.button,
    required this.buttonText,
    required this.buttonIcon,
    required this.section,
    required this.summary,
    required this.chip,
    required this.chipRadius,
    required this.chipText,
    required this.chipPadding,
    required this.cell,
    required this.cellRadius,
    required this.cellText,
    required this.cellGap,
    this.columns = 0,
    this.cellWidth = 0,
    this.follow = 40,
  });
  final Size cover;
  final double coverRadius;
  final double title;
  final double meta;
  final double tag;
  final double note;
  final double body;
  final double bodyHeight;
  final double button;
  final double buttonText;
  final double buttonIcon;
  final double section;
  final double summary;
  final double chip;
  final double chipRadius;
  final double chipText;
  final double chipPadding;
  final double cell;
  final double cellRadius;
  final double cellText;
  final double cellGap;
  final int columns;
  final double cellWidth;
  final double follow;

  _Metrics forTheme(BuildContext context) {
    final theme = Theme.of(context);
    final pictorial = OperationSkin.isPictorial(theme);
    if (!pictorial && !OperationSkin.isIsle(theme)) return this;
    final radius = pictorial
        ? PictorialTheme.controlRadius
        : IsleTheme.thumbnailRadius;
    return _Metrics(
      cover: columns > 0 ? const Size(108, 162) : const Size(132, 198),
      coverRadius: pictorial
          ? PictorialTheme.posterRadius
          : IsleTheme.thumbnailRadius,
      title: pictorial && columns > 0 ? 23 : 28,
      meta: 14,
      tag: 13,
      note: 13,
      body: 16,
      bodyHeight: 1.5,
      button: 50,
      buttonText: 16,
      buttonIcon: 24,
      section: 21,
      summary: 13,
      chip: episodeChoiceHeight(context),
      chipRadius: radius,
      chipText: 14,
      chipPadding: 10,
      cell: isleEpisodeHeight(context, twoLines: false),
      cellRadius: radius,
      cellText: 16,
      cellGap: pictorial ? PictorialTheme.posterGap : 9,
      cellWidth: math.max(
        columns > 0 ? 60.0 : cellWidth,
        MediaQuery.textScalerOf(context).scale(16) * 3 + 12,
      ),
      follow: 44,
    );
  }

  int columnsFor(double width) => columns > 0
      ? columns
      : math.max(4, ((width + cellGap) / (cellWidth + cellGap)).floor());
}

const _phone = _Metrics(
  cover: Size(120, 180),
  coverRadius: 12,
  title: 22,
  meta: 13,
  tag: 12,
  note: 12,
  body: 14,
  bodyHeight: 1.6,
  button: 52,
  buttonText: 16,
  buttonIcon: 24,
  section: 17,
  summary: 13,
  chip: 32,
  chipRadius: 8,
  chipText: 13,
  chipPadding: 14,
  cell: 54,
  cellRadius: 12,
  cellText: 16,
  cellGap: 10,
  columns: 5,
);

const _desktop = _Metrics(
  cover: Size(160, 240),
  coverRadius: 14,
  title: 28,
  meta: 14,
  tag: 12,
  note: 13,
  body: 14,
  bodyHeight: 1.7,
  button: 48,
  buttonText: 15,
  buttonIcon: 22,
  section: 18,
  summary: 13,
  chip: 32,
  chipRadius: 8,
  chipText: 13,
  chipPadding: 14,
  cell: 52,
  cellRadius: 12,
  cellText: 16,
  cellGap: 10,
  cellWidth: 72,
);

const _pad = _Metrics(
  cover: Size(150, 225),
  coverRadius: 14,
  title: 24,
  meta: 14,
  tag: 13,
  note: 13,
  body: 15,
  bodyHeight: 1.6,
  button: 56,
  buttonText: 16,
  buttonIcon: 24,
  section: 18,
  summary: 13,
  chip: 40,
  chipRadius: 10,
  chipText: 14,
  chipPadding: 16,
  cell: 56,
  cellRadius: 12,
  cellText: 17,
  cellGap: 12,
  cellWidth: 76,
  follow: 44,
);

class DetailPage extends StatefulWidget {
  const DetailPage({
    super.key,
    required this.store,
    required this.drama,
    this.autoplay = false,
    this.initialDetail,
    this.initialEpisode,
    this.initialResume,
    this.discoveryOrigin,
  });
  final LocalStore store;
  final Drama drama;
  final bool autoplay;
  final DramaDetail? initialDetail;
  final int? initialEpisode;
  final DetailResume? initialResume;
  final DiscoveryPlaybackOrigin? discoveryOrigin;

  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage> {
  DramaDetails? _details;
  PlaybackHandle? _handle;
  bool _watching = false;
  var _currentEpisode = GlobalKey();
  String _keyedDrama = '';
  late bool _expanded = widget.store.introExpanded;
  late bool _commentsCollapsed = widget.store.commentsCollapsed;
  final _played = <Object>{};
  final _groupKeys = <GlobalKey>[];
  PageController? _groupPager;
  String? _groupPagerDrama;
  String? _groupPagerRoute;
  int? _groupTarget;
  bool _groupDragging = false;
  bool _episodesSingleColumn = false;
  final _groupScroll = ScrollController();
  final _infoScroll = ScrollController(keepScrollOffset: false);
  final _episodesScroll = ScrollController(keepScrollOffset: false);
  final _gridKey = GlobalKey();
  final _commentsKey = GlobalKey();
  final _seasonKey = GlobalKey();
  ({Size size, bool wide, bool split, bool isle, bool pictorial, double text})?
  _layout;
  ({double info, double? grid, int columns, double row})? _scrollMemory;
  bool _restorePosition = false;
  int _columns = 1;
  double _rowHeight = 1;
  final _titleKey = GlobalKey();
  final _headerBarVisible = ValueNotifier<bool>(false);
  bool _headerSyncScheduled = false;
  double _toolbarHeight = kToolbarHeight;
  final _televisionDetail = GlobalKey<TelevisionDetailState>();
  bool _entered = false;
  PlaybackHandle? _watched;
  late final bool _direct =
      !AppScope.of(context).television &&
      widget.store.playbackPreferences.directPlay;
  late bool _autoplayPending = widget.autoplay || _direct;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_details != null) return;
    _details = DramaDetails(
      AppScope.of(context).repository,
      widget.store,
      widget.drama,
      initialDetail: widget.initialDetail,
      initialEpisode: widget.initialEpisode,
      initialResume: widget.initialResume,
    )..addListener(_detailsChanged);
    if (!_details!.loading) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _detailsChanged();
      });
    }
  }

  @override
  void dispose() {
    _handle?.dispose();
    _details?.dispose();
    _groupPager?.dispose();
    _groupScroll.dispose();
    _infoScroll.dispose();
    _episodesScroll.dispose();
    _headerBarVisible.dispose();
    super.dispose();
  }

  bool get _canDownload =>
      AppScope.of(context).repository.supportsDownloads &&
      widget.store.canDownload;

  bool get _ready => !_details!.loading && _details!.episodes.isNotEmpty;
  bool get _isle => OperationSkin.isIsle(Theme.of(context));
  bool get _pictorial => OperationSkin.isPictorial(Theme.of(context));

  PlaybackSession? _docked(DramaDetails details) {
    final session = AppScope.of(context).backgroundPlayback?.session;
    if (session == null ||
        !session.usable ||
        session.detail.drama.id != details.drama.id ||
        session.detail.episodes.length != details.episodes.length ||
        session.index < 0 ||
        session.index >= details.episodes.length) {
      return null;
    }
    final episode = details.episodes[session.index];
    return identical(session.episode, episode) ||
            (episode.id.isNotEmpty && session.episode.id == episode.id)
        ? session
        : null;
  }

  int? _current(DramaDetails details) =>
      (_isle ? _docked(details)?.index : null) ?? details.currentGlobalIndex;

  Future<void> _refresh() async {
    final details = _details!;
    await details.load();
    if (!mounted || details.error == null || details.episodes.isEmpty) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(details.error!)));
  }

  Future<void> _search(DramaDetails details) => openTitleSearch(
    context,
    widget.store,
    details.drama,
    resume: details.searchResume,
  );

  DramaDetail get _detail {
    final details = _details!;
    return DramaDetail(
      details.drama,
      details.episodes,
      warning: details.warning,
      seasons: details.seasons,
    );
  }

  PlaybackHandle _open(
    int index, {
    required double position,
    bool autoplay = true,
  }) => PlaybackHandle(
    repository: AppScope.of(context).repository,
    store: widget.store,
    detail: _detail,
    index: index,
    position: position,
    autoplay: autoplay,
    preopen: widget.store.playbackPreferences.preopens(
      television: AppScope.of(context).television,
    ),
    television: AppScope.of(context).television,
  );

  void _detailsChanged() {
    final seasons = _details!.seasons;
    _handle?.session.syncSeasons(seasons);
    _watched?.session.syncSeasons(seasons);
    _preopen();
    unawaited(_autoplay());
  }

  Future<void> _autoplay() async {
    final details = _details!;
    if (!_autoplayPending || !mounted || details.loading) return;
    _autoplayPending = false;
    if (!_ready || !details.allowed || !details.canAutoplay) return;
    if (_direct) await _awaitVideoSize();
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    final watched = await _play(details.resumeIndex, resume: true);
    if (_direct &&
        watched &&
        mounted &&
        ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop(context);
    }
  }

  Future<void> _awaitVideoSize() async {
    final session = _handle?.session;
    if (session == null) return;
    final known = Completer<void>();
    void check() {
      if ((session.aspectKnown || session.audio || session.error != null) &&
          !known.isCompleted) {
        known.complete();
      }
    }

    session.addListener(check);
    check();
    try {
      await known.future.timeout(const Duration(seconds: 3), onTimeout: () {});
    } finally {
      session.removeListener(check);
    }
  }

  void _preopen() {
    final details = _details!;
    if (_handle != null ||
        _watching ||
        !mounted ||
        !_ready ||
        !details.allowed ||
        (AppScope.of(context).backgroundPlayback?.matchesDrama(
              details.drama.id,
              episodeCount: details.episodes.length,
            ) ??
            false)) {
      return;
    }
    final index = details.resumeIndex;
    _handle = _open(
      index,
      position: details.resumePositionAt(index),
      autoplay: false,
    );
    // 预开播放器只省掉了建播放器的时间；地址解析仍要等用户点播放。
    // 这里把首集地址提前取好，点击时直接开播。
    _handle?.session.warmEpisode(index);
  }

  Future<bool> _play(int index, {bool resume = false}) async {
    final details = _details!;
    if (!details.allowed || index < 0 || index >= details.episodes.length) {
      return false;
    }
    final episode = details.episodes[index];
    if (episode.vip &&
        SourceSite.byId(details.drama.source).vipPrompt &&
        await showDialog<bool>(
              context: context,
              builder: (_) => DetailAccess(
                store: widget.store,
                allowed: () => mounted && details.allowed,
                builder: (context) => AlertDialog(
                  title: Text(tr('这是一集 VIP 内容')),
                  content: Text(tr('站源可能只提供试看或限制播放。')),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: Text(tr('取消')),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: Text(tr('尝试播放')),
                    ),
                  ],
                ),
              ),
            ) !=
            true) {
      return false;
    }
    if (!mounted ||
        !details.allowed ||
        index >= details.episodes.length ||
        !identical(episode, details.episodes[index])) {
      return false;
    }
    final position = details.resumePositionAt(index, useHistory: resume);
    details.consumeInitialEpisode(playedIndex: index);
    final background = AppScope.of(context).backgroundPlayback;
    final docked = background?.takeMatching(
      details.drama.id,
      episodeCount: details.episodes.length,
      index: index,
      episodeNumber: episode.number,
    );
    final PlaybackHandle handle;
    if (docked != null) {
      _handle?.dispose();
      _handle = null;
      handle = docked;
      handle.session.syncSeasons(details.seasons);
      if (index != handle.session.index || !resume) {
        handle.session.start(index, position: position);
      } else if (handle.session.paused) {
        handle.session.setPlaying(true);
      }
    } else {
      background?.stop();
      handle = _handle ?? _open(index, position: position);
      _handle = null;
      handle.session.syncSeasons(details.seasons);
      handle.session.start(index, position: position);
    }
    _watching = true;
    _watched = handle;
    final origin = widget.discoveryOrigin;
    final route = MaterialPageRoute<DiscoveryPlaybackExit>(
      builder: (_) {
        final player = PlaybackPage(store: widget.store, handle: handle);
        if (origin == null) return player;
        return DiscoveryCompletionView(
          origin: origin,
          original: widget.drama,
          session: handle.session,
          child: player,
        );
      },
    );
    final completion = await Navigator.of(
      context,
      rootNavigator: true,
    ).push(route);
    final playedDetail = handle.session.detail;
    final playedIndex = handle.session.index;
    await handle.session.flushProgressOnExit();
    _watching = false;
    _watched = null;
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) {
      return true;
    }
    if (completion != null) {
      Navigator.pop<DiscoveryPlaybackExit>(context, completion);
      return true;
    }
    final played = playedDetail.drama.id;
    if (played != details.drama.id) {
      final season = details.seasons
          .where((season) => season.drama.id == played)
          .firstOrNull;
      if (season != null) await details.selectSeason(season);
      if (!mounted) return true;
    }
    if (AppScope.of(context).television) {
      _focusWatched(details, playedDetail, playedIndex);
    }
    return true;
  }

  void _focusWatched(DramaDetails details, DramaDetail played, int index) {
    if (index < 0 || index >= played.episodes.length) return;
    final episode = played.episodes[index];
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !details.allowed ||
          details.drama.id != played.drama.id ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      final episodes = details.episodes;
      final target =
          index < episodes.length &&
              (identical(episodes[index], episode) ||
                  episode.id.isNotEmpty && episodes[index].id == episode.id)
          ? index
          : episode.id.isEmpty
          ? -1
          : episodes.indexWhere((item) => item.id == episode.id);
      if (target >= 0) _televisionDetail.currentState?.focusEpisode(target);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _download() {
    if (!_details!.allowed || !_canDownload || !_ready) return;
    final detail = _detail;
    final routeName = _details!.routeName;
    openPage<void>(
      context,
      (_) => DownloadPickerPage(
        store: widget.store,
        detail: detail,
        initialRouteName: routeName,
      ),
    );
  }

  void _manageOtherFollows(Drama drama) => showDialog<void>(
    context: context,
    builder: (_) => DetailAccess(
      store: widget.store,
      allowed: () =>
          mounted && _details!.allowed && widget.store.canManageOtherFollows,
      builder: (_) => _OtherFollowsDialog(store: widget.store, drama: drama),
    ),
  );

  void _locate(int index) {
    final details = _details!;
    if (!details.allowed) return;
    final route = details.routes
        .where((route) => route.entries.any((entry) => entry.index == index))
        .firstOrNull;
    if (route != null) details.selectRoute(route.name);
    final local = details.routeEntries.indexWhere(
      (entry) => entry.index == index,
    );
    if (local < 0) return;
    final group = local ~/ episodeGroupSize;
    details.selectGroup(group);
    final pager = _groupPager;
    if (pager != null &&
        pager.positions.length == 1 &&
        _groupPagerDrama == details.drama.id &&
        _groupPagerRoute == details.routeName) {
      _groupTarget = null;
      pager.jumpToPage(group);
    }
    _revealGroupChip(group);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _currentEpisode.currentContext;
      if (target == null || !target.mounted) return;
      final box = target.findRenderObject();
      final position = Scrollable.maybeOf(
        target,
        axis: Axis.vertical,
      )?.position;
      if (box == null || position == null) return;
      unawaited(
        position.ensureVisible(
          box,
          alignment: 0.3,
          duration: Motion.of(target, const Duration(milliseconds: 180)),
          curve: Curves.easeOut,
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _details!,
    builder: (context, _) {
      final details = _details!;
      _renewKeys(details.drama.id);
      if (!details.allowed) {
        return Scaffold(
          appBar: AppBar(),
          body: StatusView(
            title: tr('当前用户无权访问'),
            message: tr('请返回剧库后重新选择。'),
            icon: Icons.lock_outline_rounded,
          ),
        );
      }
      final form = AppScope.formFactorOf(context);
      if (form == FormFactor.television) return _televisionPage(details);
      if (form == FormFactor.phone || MediaQuery.sizeOf(context).width < 840) {
        return _phonePage(details);
      }
      return _widePage(details, desktop: form == FormFactor.window);
    },
  );

  PreferredSizeWidget _appBar(DramaDetails details, double height) {
    final colors = Theme.of(context).colorScheme;
    final prefs = widget.store.headerPreferences;
    final isle =
        _isle &&
        (height != kToolbarHeight ||
            (CoverAspectCache.of(details.drama.id) ?? 0) < 1.2);
    final solid = _pictorial || isle;
    final frosted = prefs.style == HeaderStyle.frostedGradient;
    final titleStyle = Theme.of(
      context,
    ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600);
    return AppBar(
      toolbarHeight: height,
      foregroundColor: solid ? colors.primary : null,
      forceMaterialTransparency: frosted,
      backgroundColor: frosted
          ? Colors.transparent
          : solid
          ? colors.surface
          : WidgetStateColor.resolveWith(
              (states) => states.contains(WidgetState.scrolledUnder)
                  ? colors.surfaceContainer
                  : Colors.transparent,
            ),
      flexibleSpace: frosted
          ? ValueListenableBuilder<bool>(
              valueListenable: _headerBarVisible,
              builder: (context, visible, child) => IgnorePointer(
                child: AnimatedOpacity(
                  opacity: solid || visible ? 1 : 0,
                  duration: const Duration(milliseconds: 160),
                  child: child,
                ),
              ),
              child: FrostedPageHeader(
                opacity: prefs.opacity,
                child: const SizedBox.expand(),
              ),
            )
          : null,
      title: ValueListenableBuilder<bool>(
        valueListenable: _headerBarVisible,
        builder: (context, visible, child) => AnimatedOpacity(
          opacity: visible ? 1 : 0,
          duration: Motion.of(context, const Duration(milliseconds: 160)),
          child: child,
        ),
        child: Text(
          details.drama.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: titleStyle,
        ),
      ),
      actions: [
        IconButton(
          tooltip: tr('搜索'),
          onPressed: () => _search(details),
          icon: const Icon(Icons.search_rounded),
        ),
        IconButton(
          tooltip: tr('更新剧集信息'),
          onPressed: details.loading ? null : _refresh,
          icon: const Icon(Icons.refresh_rounded),
        ),
        const SizedBox(width: 4),
      ],
    );
  }

  bool _onScrollNotification(ScrollNotification notification) {
    if (notification.metrics.axis == Axis.vertical) _scheduleHeaderSync();
    return false;
  }

  void _arrange({required bool wide, required bool split}) {
    final layout = (
      size: MediaQuery.sizeOf(context),
      wide: wide,
      split: split,
      isle: _isle,
      pictorial: _pictorial,
      text: MediaQuery.textScalerOf(context).scale(16),
    );
    if (_layout != layout && _scrollMemory != null) _restorePosition = true;
    _layout = layout;
    _scheduleHeaderSync();
  }

  void _syncPosition() {
    if (_infoScroll.positions.length != 1) return;
    final split = _layout?.split ?? false;
    final grid = split ? _episodesScroll : _infoScroll;
    if (grid.positions.length != 1) return;
    final box = _gridKey.currentContext?.findRenderObject();
    final top = MediaQuery.paddingOf(context).top + _toolbarHeight;
    final start = box is RenderBox && box.hasSize && box.attached
        ? grid.offset + box.localToGlobal(Offset.zero).dy - top
        : null;
    void restore(ScrollController controller, double offset) {
      final position = controller.position;
      final target = offset.clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if ((target - position.pixels).abs() > .5) controller.jumpTo(target);
    }

    final previous = _scrollMemory;
    if (_restorePosition && previous != null) {
      _restorePosition = false;
      if (split || previous.grid == null || start == null) {
        restore(_infoScroll, previous.info);
      }
      if (start != null && previous.grid != null) {
        final offset = previous.grid!;
        final rows = math.max(0, offset / previous.row);
        final first = rows.floor() * previous.columns;
        final delta = offset < 0
            ? offset
            : (first ~/ _columns + rows - rows.floor()) * _rowHeight;
        restore(grid, start + delta);
      }
    }
    final inGrid =
        start != null && grid.offset > 0 && grid.offset >= start - 120;
    _scrollMemory = (
      info: !split && inGrid ? previous?.info ?? 0 : _infoScroll.offset,
      grid: inGrid || (split && grid.offset > 0 && start != null)
          ? grid.offset - start
          : null,
      columns: _columns,
      row: _rowHeight,
    );
  }

  void _scheduleHeaderSync() {
    if (_headerSyncScheduled) return;
    _headerSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _headerSyncScheduled = false;
      if (mounted) _syncHeaderBar();
    });
  }

  void _syncHeaderBar() {
    _syncPosition();
    final box = _titleKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !box.attached) return;
    final barBottom = MediaQuery.paddingOf(context).top + _toolbarHeight;
    final covered =
        box.localToGlobal(Offset.zero).dy + box.size.height <= barBottom + 2;
    if (_headerBarVisible.value != covered) _headerBarVisible.value = covered;
  }

  Widget _withBackdrop(Drama drama, Widget child) {
    final theme = Theme.of(context);
    if (OperationSkin.isIsle(theme) || OperationSkin.isPictorial(theme)) {
      return child;
    }
    final background = theme.scaffoldBackgroundColor;
    return Stack(
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height,
                ),
                child: CoverBackdrop(
                  drama: drama,
                  sigma: 36,
                  opacity: theme.brightness == Brightness.dark ? 0.55 : 0.45,
                  overlay: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: const [0, .32, .68, .9],
                    colors: [
                      background.withValues(alpha: 0),
                      background.withValues(alpha: .25),
                      background.withValues(alpha: .75),
                      background,
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }

  Widget _enter(int index, Widget child) => EnterOnce(
    id: 'section-$index',
    played: _played,
    index: index,
    child: child,
  );

  Widget _phonePage(DramaDetails details) {
    final isle = _isle;
    final pictorial = _pictorial;
    final m = _phone.forTheme(context);
    final gutter = pictorial
        ? PictorialTheme.pageInset
        : isle
        ? IsleTheme.pageInset
        : 20.0;
    final padding = MediaQuery.paddingOf(context);
    final top = padding.top + kToolbarHeight;
    _toolbarHeight = kToolbarHeight;
    _arrange(wide: false, split: false);
    final left = padding.left;
    final right = padding.right;
    final drama = details.drama;
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: PreferredSize(
        preferredSize: const Size.fromHeight(kToolbarHeight),
        child: _coverAware(drama, (_) => _appBar(details, kToolbarHeight)),
      ),
      body: NotificationListener<ScrollNotification>(
        onNotification: _onScrollNotification,
        child: PullRefresh(
          edgeOffset: top,
          onRefresh: _refresh,
          child: CustomScrollView(
            controller: _infoScroll,
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverToBoxAdapter(
                child: _coverAware(
                  drama,
                  (wide) => wide
                      ? _phoneWideHeader(details, m, left: left, right: right)
                      : isle
                      ? Padding(
                          padding: EdgeInsets.fromLTRB(
                            gutter + left,
                            top + 6,
                            gutter + right,
                            0,
                          ),
                          child: _isleInfo(
                            details,
                            m,
                            wideCover: wide,
                            inlineActions: false,
                          ),
                        )
                      : _phonePortraitHeader(
                          details,
                          m,
                          left: left,
                          right: right,
                          top: top,
                        ),
                ),
              ),
              if (SourceSite.byId(drama.source).comments)
                SliverToBoxAdapter(
                  child: Padding(
                    key: _commentsKey,
                    padding: EdgeInsets.fromLTRB(
                      gutter + left,
                      16,
                      gutter + right,
                      0,
                    ),
                    child: _commentsCollapsed
                        ? _expandCommentsCard(m)
                        : CommentPanel(
                            key: ValueKey('comments-${drama.id}'),
                            drama: drama,
                            repository: AppScope.of(context).repository,
                            sectionSize: m.section,
                            bodySize: m.body,
                            summarySize: m.summary,
                            onCollapse: _collapseComments,
                          ),
                  ),
                ),
              if (details.seasons.isNotEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      (isle || pictorial ? gutter : 16) + left,
                      14,
                      (isle || pictorial ? gutter : 16) + right,
                      4,
                    ),
                    child: _seasonRow(details, m),
                  ),
                ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(left, 8, right, 24),
                  child: FadeSwitcher(
                    key: ValueKey(drama.id),
                    alignment: Alignment.topCenter,
                    child: details.episodes.isEmpty
                        ? Padding(
                            key: ValueKey(
                              details.loading ? 'loading' : 'error',
                            ),
                            padding: EdgeInsets.symmetric(horizontal: gutter),
                            child: details.loading
                                ? _episodeSkeleton(m, headerHeight: 48, gap: 12)
                                : _episodeError(details, false),
                          )
                        : KeyedSubtree(
                            key: const ValueKey('episodes'),
                            child: _episodeSection(details, m, gutter: gutter),
                          ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          DockedPlaybackBar(store: widget.store),
          if (isle || pictorial)
            Divider(
              height: 1,
              thickness: 1 / MediaQuery.devicePixelRatioOf(context),
              color: Theme.of(context).colorScheme.outlineVariant,
            ),
          Material(
            color: Theme.of(context).colorScheme.surfaceContainerLow,
            child: SafeArea(
              top: false,
              child: Padding(
                padding: isle || pictorial
                    ? EdgeInsets.fromLTRB(gutter, 10, gutter, 12)
                    : const EdgeInsets.fromLTRB(16, 10, 16, 16),
                child: isle
                    ? _mainActions(details, m, wide: false)
                    : Row(
                        spacing: 12,
                        children: [
                          if (_canDownload)
                            FocusRing(
                              radius: pictorial
                                  ? PictorialTheme.controlRadius
                                  : m.button / 2,
                              child: IconButton.filledTonal(
                                tooltip: tr('下载选集'),
                                onPressed: _ready ? _download : null,
                                style: IconButton.styleFrom(
                                  minimumSize: Size.square(m.button),
                                ),
                                icon: const Icon(Icons.download_rounded),
                              ),
                            ),
                          Expanded(child: _playButton(details, m)),
                        ],
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _isleInfo(
    DramaDetails details,
    _Metrics m, {
    required bool wideCover,
    required bool inlineActions,
  }) {
    final drama = details.drama;
    final colors = Theme.of(context).colorScheme;
    final canSearch = details.allowed && widget.store.canBrowse;
    final scale = MediaQuery.textScalerOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (wideCover) ...[
          if (inlineActions) _wideHero(drama),
          _headline(details, m, titleKey: _titleKey, showCategory: false),
          if (_infoRow(drama, m) case final row?)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: _enter(1, row),
            ),
        ] else ...[
          LayoutBuilder(
            builder: (context, limits) {
              final width = math.min(m.cover.width, limits.maxWidth * .36);
              final textWidth = limits.maxWidth - width - 14;
              return Row(
                spacing: 14,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: width,
                    height: width * 1.5,
                    child: DramaCover(drama: drama, radius: m.coverRadius),
                  ),
                  Expanded(
                    child: _headline(
                      details,
                      m,
                      spacing: 6,
                      titleKey: _titleKey,
                      compact: textWidth < scale.scale(28) * 6,
                    ),
                  ),
                ],
              );
            },
          ),
          if (_stats(drama, m) case final stats?)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: _enter(1, stats),
            ),
        ],
        if (inlineActions)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: _mainActions(details, m, wide: true),
          ),
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 6,
            children: [
              if (canSearch)
                TextButton.icon(
                  onPressed: () => showSourceSwitchSheet(
                    context,
                    store: widget.store,
                    drama: drama,
                  ),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                  ),
                  icon: const Icon(Icons.swap_horiz_rounded, size: 20),
                  label: Text(tr('换源')),
                ),
              if (widget.store.canManageOtherFollows)
                IconButton(
                  tooltip: tr('为其他用户追剧'),
                  onPressed: () => _manageOtherFollows(drama),
                  color: colors.primary,
                  style: IsleTheme.iconOverlay(context),
                  icon: const Icon(Icons.group_add_outlined, size: 22),
                ),
              for (final tag in _tagValues(drama).take(12))
                if (canSearch)
                  Tooltip(
                    message: tr('搜索标签「{0}」', [tag]),
                    child: TextButton(
                      style: TextButton.styleFrom(
                        foregroundColor: colors.onSurfaceVariant,
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        textStyle: TextStyle(fontSize: m.tag),
                      ),
                      onPressed: () => _searchTag(drama, tag),
                      child: Text(
                        tag,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  )
                else
                  Text(
                    tag,
                    style: TextStyle(
                      fontSize: m.tag,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
            ],
          ),
        ),
        _synopsis(details, m, top: 8),
        if (details.warning.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: _warning(details.warning, m),
          ),
      ],
    );
  }

  double _labelWidth(String label, double size) {
    final painter = TextPainter(
      text: TextSpan(
        text: label,
        style: AppTheme.cjkTextStyle.copyWith(
          fontSize: size,
          fontWeight: FontWeight.w700,
        ),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final width = painter.width.ceilToDouble();
    painter.dispose();
    return width;
  }

  Widget _mainActions(DramaDetails details, _Metrics m, {required bool wide}) {
    final colors = Theme.of(context).colorScheme;
    final follow = details.drama.source != linkSourceId;
    final download = _canDownload;
    final count = (follow ? 1 : 0) + (download ? 1 : 0);
    final play = _playButton(details, m);
    if (count == 0) return play;
    const gap = 10.0;
    const radius = BorderRadius.all(Radius.circular(IsleTheme.thumbnailRadius));
    return LayoutBuilder(
      builder: (context, limits) {
        final room = limits.maxWidth;
        final playWidth =
            _labelWidth(_playLabel(details), m.buttonText) + m.buttonIcon + 36;
        final wrap = playWidth + count * (m.button + gap) > room;
        final labels =
            wide &&
            (wrap ? 0 : playWidth + gap) +
                    (follow ? _labelWidth(tr('已追剧'), 15) + 66 : 0) +
                    (download ? _labelWidth(tr('下载选集'), 15) + 64 : 0) +
                    gap * (count - 1) <=
                room;
        final secondary = [
          if (follow)
            if (labels)
              FollowPill(
                store: widget.store,
                drama: details.drama,
                height: m.button,
              )
            else
              Material(
                color: colors.secondaryContainer,
                borderRadius: radius,
                child: FollowIcon(
                  store: widget.store,
                  drama: details.drama,
                  color: colors.onSecondaryContainer,
                  activeColor: colors.onSecondaryContainer,
                  extent: m.button,
                ),
              ),
          if (download)
            if (labels)
              _downloadButton(m)
            else
              IconButton.filledTonal(
                tooltip: tr('下载选集'),
                onPressed: _ready ? _download : null,
                style: IconButton.styleFrom(
                  fixedSize: Size.square(m.button),
                  shape: const RoundedRectangleBorder(borderRadius: radius),
                ),
                icon: const Icon(Icons.file_download_outlined),
              ),
        ];
        if (wrap) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: gap,
            children: [
              play,
              Wrap(
                spacing: gap,
                runSpacing: gap,
                alignment: WrapAlignment.end,
                children: secondary,
              ),
            ],
          );
        }
        return Row(
          spacing: gap,
          children: [
            Expanded(child: play),
            ...secondary,
          ],
        );
      },
    );
  }

  Widget _phonePortraitHeader(
    DramaDetails details,
    _Metrics m, {
    required double left,
    required double right,
    required double top,
  }) {
    final drama = details.drama;
    final inset = _pictorial ? PictorialTheme.pageInset : 20.0;
    return _withBackdrop(
      drama,
      Padding(
        padding: EdgeInsets.fromLTRB(inset + left, top + 4, inset + right, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 16,
              children: [
                if (_pictorial)
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: math.min(
                        m.cover.width,
                        math.max(
                              0,
                              MediaQuery.sizeOf(context).width -
                                  left -
                                  right -
                                  inset * 2,
                            ) *
                            .36,
                      ),
                    ),
                    child: AspectRatio(
                      aspectRatio: 2 / 3,
                      child: _cover(drama, m),
                    ),
                  )
                else
                  _cover(drama, m),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: _followingHeadline(details, m, 6),
                  ),
                ),
              ],
            ),
            if (_stats(drama, m) case final stats?)
              Padding(
                padding: const EdgeInsets.only(top: 14),
                child: _enter(1, stats),
              ),
            if (_tags(drama, m) case final tags?)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: _enter(2, tags),
              ),
            _synopsis(details, m, top: 12),
            if (details.warning.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: _warning(details.warning, m),
              ),
          ],
        ),
      ),
    );
  }

  Widget _phoneWideHeader(
    DramaDetails details,
    _Metrics m, {
    required double left,
    required double right,
  }) {
    final drama = details.drama;
    final inset = _pictorial ? PictorialTheme.pageInset : 20.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_pictorial)
          Padding(
            padding: EdgeInsets.fromLTRB(
              inset + left,
              MediaQuery.paddingOf(context).top + kToolbarHeight + 4,
              inset + right,
              8,
            ),
            child: _wideHero(drama),
          )
        else
          _wideHero(drama),
        Padding(
          padding: EdgeInsets.fromLTRB(inset + left, 4, inset + right, 0),
          child: _isle
              ? _isleInfo(details, m, wideCover: true, inlineActions: false)
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _headline(
                      details,
                      m,
                      titleKey: _titleKey,
                      showCategory: false,
                      trailing: [
                        if (_infoRow(drama, m) case final row?)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: _enter(1, row),
                          ),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: _followActions(details, m),
                    ),
                    if (_tags(drama, m) case final tags?)
                      Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: _enter(2, tags),
                      ),
                    _synopsis(details, m, top: 12),
                    if (details.warning.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: _warning(details.warning, m),
                      ),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _coverAware(Drama drama, Widget Function(bool wide) builder) =>
      CoverAspectBuilder(
        dramaIds: [drama.id],
        builder: (context) =>
            builder((CoverAspectCache.of(drama.id) ?? 0) >= 1.2),
      );

  Widget _wideHero(Drama drama) {
    final aspect = CoverAspectCache.of(drama.id) ?? 1.2;
    return LayoutBuilder(
      builder: (context, constraints) => SizedBox(
        height: math.min(
          constraints.maxWidth / aspect,
          MediaQuery.sizeOf(context).height * 0.62,
        ),
        width: double.infinity,
        child: _pictorial
            ? DramaCover(drama: drama, radius: PictorialTheme.posterRadius)
            : DecoratedBox(
                position: DecorationPosition.foreground,
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: [0, .38],
                    colors: [Color(0x6B000000), Colors.transparent],
                  ),
                ),
                child: ShaderMask(
                  blendMode: BlendMode.dstIn,
                  shaderCallback: (bounds) => const LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: [0, .38, .8, .94],
                    colors: [
                      Colors.white,
                      Colors.white,
                      Color(0x3DFFFFFF),
                      Color(0x00FFFFFF),
                    ],
                  ).createShader(bounds),
                  child: DramaCover(drama: drama, radius: 0),
                ),
              ),
      ),
    );
  }

  Widget _widePage(DramaDetails details, {required bool desktop}) {
    final isle = _isle;
    final base = desktop ? _desktop : _pad;
    final m = base.forTheme(context);
    final padding = MediaQuery.paddingOf(context);
    final top = padding.top + 64;
    _toolbarHeight = 64;
    final left = padding.left;
    final right = padding.right;
    final bottom = padding.bottom;
    final inset = isle
        ? 24.0
        : desktop
        ? 32.0
        : 24.0;
    final gap = isle
        ? 28.0
        : desktop
        ? 40.0
        : 32.0;
    final side = isle
        ? (MediaQuery.sizeOf(context).width * .42).clamp(340.0, 440.0)
        : desktop
        ? 420.0
        : 380.0;
    final drama = details.drama;
    final detailInfo = _coverAware(
      drama,
      (wide) => isle
          ? _isleInfo(details, m, wideCover: wide, inlineActions: true)
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (wide) ...[
                  _wideHero(drama),
                  _headline(
                    details,
                    m,
                    titleKey: _titleKey,
                    showCategory: false,
                    trailing: [
                      if (_infoRow(drama, m) case final row?)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: _enter(1, row),
                        ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: _followActions(details, m),
                  ),
                ] else
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: desktop ? 20 : 18,
                    children: [
                      _cover(drama, m),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: _followingHeadline(details, m, 4),
                        ),
                      ),
                    ],
                  ),
                if (!wide)
                  if (_stats(drama, m) case final stats?)
                    Padding(
                      padding: EdgeInsets.only(top: desktop ? 18 : 16),
                      child: _enter(1, stats),
                    ),
                if (_tags(drama, m) case final tags?)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: _enter(2, tags),
                  ),
                Padding(
                  padding: EdgeInsets.only(top: desktop ? 22 : 20),
                  child: Row(
                    spacing: 12,
                    children: [
                      Expanded(child: _playButton(details, m)),
                      if (_canDownload) _downloadButton(m),
                    ],
                  ),
                ),
                _synopsis(details, m, top: desktop ? 22 : 20),
                if (details.warning.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: _warning(details.warning, m),
                  ),
              ],
            ),
    );
    final info = _wideInfo(
      comments: SourceSite.byId(drama.source).comments,
      detail: detailInfo,
      drama: drama,
      m: m,
    );
    final headerHeight = desktop ? 44.0 : 48.0;
    final episodeList = details.episodes.isEmpty
        ? details.loading
              ? KeyedSubtree(
                  key: const ValueKey('loading'),
                  child: _episodeSkeleton(
                    m,
                    headerHeight: headerHeight,
                    gap: 14,
                  ),
                )
              : _episodeError(details, false)
        : KeyedSubtree(
            key: const ValueKey('episodes'),
            child: _episodeSection(details, m, desktop: desktop),
          );
    final episodes = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (details.seasons.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _seasonRow(details, m),
          ),
        FadeSwitcher(
          key: ValueKey(drama.id),
          alignment: Alignment.topCenter,
          child: episodeList,
        ),
      ],
    );
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: _appBar(details, 64),
      body: NotificationListener<ScrollNotification>(
        onNotification: _onScrollNotification,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final split =
                constraints.maxWidth - left - right - inset * 2 >=
                side + gap + (isle ? 340 : 480);
            _arrange(wide: true, split: split);
            if (!split) {
              return SingleChildScrollView(
                controller: _infoScroll,
                child: _withBackdrop(
                  drama,
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      inset + left,
                      top + 4,
                      inset + right,
                      40 + bottom,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: gap,
                      children: [info, episodes],
                    ),
                  ),
                ),
              );
            }
            return _withBackdrop(
              drama,
              Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: side + inset + left,
                    child: SingleChildScrollView(
                      controller: _infoScroll,
                      padding: EdgeInsets.fromLTRB(
                        inset + left,
                        top + 4,
                        0,
                        40 + bottom,
                      ),
                      child: info,
                    ),
                  ),
                  SizedBox(width: gap),
                  Expanded(
                    child: SingleChildScrollView(
                      controller: _episodesScroll,
                      padding: EdgeInsets.fromLTRB(
                        0,
                        top + 4,
                        inset + right,
                        40 + bottom,
                      ),
                      child: episodes,
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _televisionPage(DramaDetails details) {
    if (_ready && !_entered) {
      _entered = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _televisionDetail.currentState?.focusPlay();
      });
    }
    return Scaffold(
      body: TelevisionDetail(
        key: _televisionDetail,
        details: details,
        downloadDetail: _ready && _canDownload ? _detail : null,
        store: widget.store,
        status: _episodeStatus(details, autofocus: true),
        onResume: _ready
            ? () => _play(details.resumeIndex, resume: true)
            : null,
        onEpisode: _play,
        onSeason: (season) => unawaited(_selectSeason(season)),
        onSearch: () => _search(details),
        onDescription: () => showDialog<void>(
          context: context,
          builder: (_) => _DescriptionDialog(drama: details.drama),
        ),
        onOtherFollows: widget.store.canManageOtherFollows
            ? () => _manageOtherFollows(details.drama)
            : null,
      ),
    );
  }

  Widget _cover(Drama drama, _Metrics m) => DecoratedBox(
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(m.coverRadius),
      boxShadow: _pictorial
          ? null
          : const [
              BoxShadow(
                color: Color(0x4D000000),
                blurRadius: 26,
                offset: Offset(0, 10),
              ),
            ],
    ),
    child: SizedBox.fromSize(
      size: m.cover,
      child: DramaCover(drama: drama, radius: m.coverRadius),
    ),
  );

  Widget _headline(
    DramaDetails details,
    _Metrics m, {
    double spacing = 8,
    List<Widget> trailing = const [],
    Key? titleKey,
    bool showCategory = true,
    bool compact = false,
  }) {
    final drama = details.drama;
    TextStyle sub(double size) => TextStyle(
      fontSize: size,
      height: 1.5,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    final meta = [
      SourceSite.byId(drama.source).name,
      if (drama.episodes > 0) tr('共 {0} 集', [drama.episodes]),
      if (drama.releaseStatus.isNotEmpty && drama.releaseStatus != 'unknown')
        drama.releaseLabel,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: spacing,
      children: [
        Text(
          drama.title,
          key: titleKey,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: compact ? 23 : m.title,
            fontWeight: FontWeight.w800,
            height: 1.3,
          ),
        ),
        Text(meta.join(' · '), style: sub(m.meta)),
        if (drama.score.isNotEmpty)
          Text(tr('评分 {0}', [drama.score]), style: sub(m.meta)),
        if (showCategory && drama.category.isNotEmpty)
          Text(drama.category, style: sub(m.meta)),
        if (drama.source == 'huangdou')
          Text(
            drama.vipStatus == null
                ? tr('VIP 状态待补齐')
                : drama.vip
                ? tr('VIP 内容')
                : tr('免费内容'),
            style: sub(m.tag),
          ),
        ...trailing,
      ],
    );
  }

  Widget _followingHeadline(DramaDetails details, _Metrics m, double top) =>
      ConstrainedBox(
        constraints: BoxConstraints(minHeight: m.cover.height - top),
        child: IntrinsicHeight(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _headline(details, m, titleKey: _titleKey),
              const Spacer(),
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: _followActions(details, m),
              ),
            ],
          ),
        ),
      );

  Widget _followActions(DramaDetails details, _Metrics m) => Wrap(
    spacing: 8,
    runSpacing: 8,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      FollowPill(store: widget.store, drama: details.drama, height: m.follow),
      if (widget.store.canBrowse)
        FocusRing(
          radius: _pictorial ? PictorialTheme.controlRadius : m.follow / 2,
          child: IconButton.filledTonal(
            tooltip: tr('换源'),
            onPressed: () => showSourceSwitchSheet(
              context,
              store: widget.store,
              drama: details.drama,
            ),
            style: IconButton.styleFrom(
              minimumSize: Size.square(m.follow),
              fixedSize: Size.square(m.follow),
            ),
            icon: Icon(Icons.swap_horiz_rounded, size: m.follow * 0.48),
          ),
        ),
      if (widget.store.canManageOtherFollows)
        FocusRing(
          radius: _pictorial ? PictorialTheme.controlRadius : m.follow / 2,
          child: IconButton.filledTonal(
            tooltip: tr('为其他用户追剧'),
            onPressed: () => _manageOtherFollows(details.drama),
            style: IconButton.styleFrom(
              minimumSize: Size.square(m.follow),
              fixedSize: Size.square(m.follow),
            ),
            icon: Icon(Icons.group_add_outlined, size: m.follow * 0.48),
          ),
        ),
    ],
  );

  Widget? _stats(Drama drama, _Metrics m) {
    final stats = [
      if (drama.onlineDate.isNotEmpty) tr('{0} 上线', [drama.onlineDate]),
      if (drama.views.isNotEmpty && drama.views != '0')
        tr('播放 {0}', [drama.views]),
    ];
    if (stats.isEmpty) return null;
    return Text(
      stats.join(' · '),
      style: TextStyle(
        fontSize: m.note,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    );
  }

  Widget? _infoRow(Drama drama, _Metrics m) {
    final parts = [
      if (drama.category.isNotEmpty) drama.category,
      if (drama.onlineDate.isNotEmpty) tr('{0} 上线', [drama.onlineDate]),
      if (drama.views.isNotEmpty && drama.views != '0')
        tr('播放 {0}', [drama.views]),
    ];
    if (parts.isEmpty) return null;
    return Text(
      parts.join(' · '),
      style: TextStyle(
        fontSize: m.note,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    );
  }

  Set<String> _tagValues(Drama drama) => {
    for (final value in drama.tags)
      if (normalizedSearchText(value).isNotEmpty) value.trim(),
  };

  Widget? _tags(Drama drama, _Metrics m) {
    final tags = _tagValues(drama);
    if (tags.isEmpty) return null;
    final canSearch = _details?.allowed == true && widget.store.canBrowse;
    final colors = Theme.of(context).colorScheme;
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final tag in tags.take(12))
          Tooltip(
            message: canSearch ? tr('搜索标签「{0}」', [tag]) : '',
            child: Material(
              color: colors.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(6),
              child: InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: canSearch ? () => _searchTag(drama, tag) : null,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4,
                  ),
                  child: Text(tag, style: TextStyle(fontSize: m.tag)),
                ),
              ),
            ),
          ),
      ],
    );
  }

  void _searchTag(Drama drama, String tag) {
    if (_details?.allowed != true || !widget.store.canBrowse) return;
    unawaited(
      openPage<void>(
        context,
        (_) => SearchPage(
          store: widget.store,
          source: SourceSite.byId(drama.source),
          query: tag,
          tag: tag,
          seed: drama,
        ),
      ),
    );
  }

  Widget _skeletonBlock(double? height, double radius, {double? width}) =>
      SizedBox(
        height: height,
        width: width,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(radius),
          ),
        ),
      );

  Widget _synopsis(DramaDetails details, _Metrics m, {required double top}) {
    final drama = details.drama;
    Widget inset(String key, Widget child) => Padding(
      key: ValueKey(key),
      padding: EdgeInsets.only(top: top),
      child: child,
    );
    return FadeSwitcher(
      key: ValueKey(drama.id),
      alignment: Alignment.topLeft,
      child: drama.description.isNotEmpty
          ? inset('synopsis', _description(drama, m))
          : details.loading && details.episodes.isEmpty
          ? inset(
              'synopsis-loading',
              ExcludeSemantics(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final fraction in [1.0, .9, .64])
                      SizedBox(
                        height:
                            MediaQuery.textScalerOf(context).scale(m.body) *
                            m.bodyHeight,
                        child: FractionallySizedBox(
                          alignment: Alignment.centerLeft,
                          widthFactor: fraction,
                          heightFactor: .54,
                          child: _skeletonBlock(null, 4),
                        ),
                      ),
                  ],
                ),
              ),
            )
          : inset('synopsis-empty', const SizedBox.shrink()),
    );
  }

  Widget _description(Drama drama, _Metrics m) {
    final colors = Theme.of(context).colorScheme;
    final style = AppTheme.cjkTextStyle.copyWith(
      fontSize: m.body,
      height: m.bodyHeight,
      color: colors.onSurfaceVariant,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final overflows = _exceeds(
          drama.description,
          style,
          3,
          constraints.maxWidth,
        );
        final label = Text(_expanded ? tr('收起简介') : tr('展开简介'));
        void toggle() {
          setState(() => _expanded = !_expanded);
          unawaited(
            widget.store.setIntroExpanded(_expanded).catchError((Object _) {}),
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AnimatedSize(
              duration: Motion.of(context, Motion.long),
              curve: Motion.standard,
              alignment: Alignment.topCenter,
              child: Text(
                drama.description,
                maxLines: _expanded ? null : 3,
                overflow: _expanded ? null : TextOverflow.ellipsis,
                style: style,
              ),
            ),
            if (overflows)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: toggle,
                  child: FadeSwitcher(
                    duration: Motion.short,
                    child: KeyedSubtree(key: ValueKey(_expanded), child: label),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  bool _exceeds(String text, TextStyle style, int maxLines, double width) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      maxLines: maxLines,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout(maxWidth: width);
    final exceeds = painter.didExceedMaxLines;
    painter.dispose();
    return exceeds;
  }

  void _collapseComments() {
    setState(() => _commentsCollapsed = true);
    unawaited(
      widget.store.setCommentsCollapsed(true).catchError((Object _) {}),
    );
  }

  void _expandComments() {
    setState(() => _commentsCollapsed = false);
    unawaited(
      widget.store.setCommentsCollapsed(false).catchError((Object _) {}),
    );
  }

  Widget _expandCommentsCard(_Metrics m) {
    final theme = Theme.of(context);
    return GroupCard(
      children: [
        SizedBox(
          width: double.infinity,
          child: TextButton.icon(
            onPressed: _expandComments,
            icon: const Icon(Icons.chat_bubble_outline_rounded, size: 18),
            label: Text(tr('展开评论'), style: TextStyle(fontSize: m.section)),
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 12),
              foregroundColor: theme.colorScheme.primary,
              overlayColor: IsleTheme.overlayInk(theme),
            ),
          ),
        ),
      ],
    );
  }

  Widget _warning(String text, _Metrics m) {
    final color = Theme.of(context).colorScheme.error;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 6,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(
            Icons.error_outline_rounded,
            size: m.note + 3,
            color: color,
          ),
        ),
        Expanded(
          child: Text(
            text,
            style: TextStyle(fontSize: m.note, height: 1.5, color: color),
          ),
        ),
      ],
    );
  }

  String _playLabel(DramaDetails details) =>
      details.hasResume && details.episodes.isNotEmpty
      ? tr('继续播放 · 第 {0} 集', [details.episodes[details.resumeIndex].number])
      : tr('立即播放');

  Widget _playButton(DramaDetails details, _Metrics m) {
    final colors = Theme.of(context).colorScheme;
    final isle = _isle;
    final foreground = isle ? colors.onPrimaryFixed : colors.onPrimary;
    final label = _playLabel(details);
    final entry = details.watch;
    final episodes = details.drama.episodes > 0
        ? details.drama.episodes
        : details.episodes.length;
    final fraction = entry == null
        ? 0.0
        : watchPosterProgress(entry, episodes).progress;
    final button = FilledButton.icon(
      key: const ValueKey('detail-play'),
      onPressed: _ready ? () => _play(details.resumeIndex, resume: true) : null,
      style: FilledButton.styleFrom(
        minimumSize: Size(0, m.button),
        backgroundColor: isle ? colors.primaryFixed : null,
        foregroundColor: isle ? colors.onPrimaryFixed : null,
        padding: isle ? const EdgeInsets.symmetric(horizontal: 12) : null,
        iconSize: m.buttonIcon,
        textStyle: TextStyle(
          fontSize: m.buttonText,
          fontWeight: FontWeight.w700,
        ),
      ),
      icon: const Icon(Icons.play_arrow_rounded),
      label: FadeSwitcher(
        child: Text(
          label,
          key: ValueKey(label),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );
    return FocusRing(
      radius: _pictorial
          ? PictorialTheme.controlRadius
          : isle
          ? IsleTheme.groupRadius
          : m.button / 2,
      child: fraction <= 0 || !_ready
          ? button
          : Stack(
              fit: StackFit.passthrough,
              children: [
                button,
                Positioned(
                  left: m.button * .5,
                  right: m.button * .5,
                  bottom: m.button * .16,
                  height: 3,
                  child: IgnorePointer(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(2),
                      child: ColoredBox(
                        color: foreground.withValues(alpha: .28),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: FractionallySizedBox(
                            widthFactor: fraction,
                            heightFactor: 1,
                            child: ColoredBox(color: foreground),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _downloadButton(_Metrics m) => FocusRing(
    radius: _pictorial
        ? PictorialTheme.controlRadius
        : _isle
        ? IsleTheme.thumbnailRadius
        : m.button / 2,
    child: FilledButton.tonalIcon(
      onPressed: _ready ? _download : null,
      style: FilledButton.styleFrom(
        minimumSize: Size(0, m.button),
        padding: _isle || _pictorial
            ? const EdgeInsets.symmetric(horizontal: 12)
            : null,
        iconSize: m.buttonIcon - 2,
        textStyle: TextStyle(
          fontSize: m.buttonText - 1,
          fontWeight: FontWeight.w600,
        ),
      ),
      icon: Icon(_isle ? Icons.file_download_outlined : Icons.download_rounded),
      label: Text(
        tr('下载选集'),
        maxLines: _pictorial ? 1 : null,
        overflow: _pictorial ? TextOverflow.ellipsis : null,
      ),
    ),
  );

  Widget _episodeSkeleton(
    _Metrics m, {
    required double headerHeight,
    required double gap,
  }) => Semantics(
    label: tr('正在加载'),
    child: LayoutBuilder(
      builder: (context, limits) {
        final columns = _episodesSingleColumn
            ? 1
            : m.columnsFor(limits.maxWidth);
        final extent = math.max(
          m.cell,
          MediaQuery.textScalerOf(context).scale(m.cellText) + 24,
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(minHeight: headerHeight),
              child: Row(
                spacing: 8,
                children: [
                  Flexible(
                    child: Text(
                      tr('选集'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: m.section,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  _skeletonBlock(m.summary * .7, 4, width: 52),
                  _skeletonBlock(20, 5, width: 20),
                  const SizedBox(width: 4),
                ],
              ),
            ),
            SizedBox(height: gap),
            for (var row = 0; row < 2; row++) ...[
              if (row != 0) SizedBox(height: m.cellGap),
              Row(
                spacing: m.cellGap,
                children: [
                  for (var column = 0; column < columns; column++)
                    Expanded(child: _skeletonBlock(extent, m.cellRadius)),
                ],
              ),
            ],
          ],
        );
      },
    ),
  );

  Widget _episodeStatus(DramaDetails details, {bool autofocus = false}) =>
      FadeSwitcher(
        child: details.loading
            ? StatusView.loading(key: ValueKey('loading'))
            : _episodeError(details, autofocus),
      );

  Widget _episodeError(DramaDetails details, bool autofocus) {
    final challenge =
        WebViewBridge.supported &&
        WebViewBridge.isChallengeError(details.failure, details.error ?? '');
    final unavailable = details.errorCode == 'source_unavailable';
    return StatusView(
      key: const ValueKey('error'),
      title: challenge
          ? tr('需要完成人机验证')
          : unavailable
          ? tr('剧集已下架或不存在')
          : details.error != null
          ? tr('剧集信息暂时不可用')
          : tr('暂时没有可播放的集数'),
      message: unavailable
          ? tr('该剧集可能已被下架或删除。')
          : details.error ?? tr('可以更新剧集信息后重试。'),
      icon: challenge
          ? Icons.verified_user_outlined
          : Icons.error_outline_rounded,
      action: unavailable
          ? null
          : challenge
          ? tr('完成人机验证')
          : tr('重试'),
      onAction: unavailable
          ? null
          : () async {
              if (challenge &&
                  !await WebViewBridge.verifySource(
                    details.repository,
                    details.drama.source,
                    origin: details.failure?.origin ?? '',
                  )) {
                return;
              }
              if (mounted) await details.load();
            },
      secondaryAction: tr('去其它源找这部剧'),
      onSecondaryAction: () => _search(details),
      autofocus: autofocus,
    );
  }

  Widget _episodeSection(
    DramaDetails details,
    _Metrics m, {
    double gutter = 0,
    bool desktop = false,
  }) {
    final isle = _isle;
    final wide = gutter == 0;
    final background = AppScope.of(context).backgroundPlayback;
    Widget content() {
      final count = details.groupCount;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            margin: EdgeInsets.only(left: gutter, right: wide ? 0 : 8),
            decoration: _pictorial
                ? BoxDecoration(
                    border: Border(
                      top: BorderSide(
                        color: Theme.of(context).colorScheme.outlineVariant,
                      ),
                    ),
                  )
                : null,
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: desktop ? 44 : 48),
              child: _episodeHeader(details, m),
            ),
          ),
          if (details.routes.length > 1) _routeRow(details, m, gutter),
          if (count > 1)
            if (wide)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: _wideGroupBar(details, m),
              )
            else if (isle)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: IsleEpisodeRanges(
                  count: count,
                  selected: details.group,
                  label: details.groupLabel,
                  inset: gutter,
                  onPick: details.selectGroup,
                ),
              )
            else
              SizedBox(
                height: m.chip + 2,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: EdgeInsets.fromLTRB(gutter, 2, gutter, 0),
                  itemCount: count,
                  separatorBuilder: (_, _) => const SizedBox(width: 8),
                  itemBuilder: (context, group) =>
                      _groupChip(details, m, group),
                ),
              ),
          Padding(
            key: _gridKey,
            padding: EdgeInsets.only(top: wide ? 14 : 12),
            child: desktop
                ? _grid(details, m)
                : _swipeGroups(details, m, gutter: gutter),
          ),
        ],
      );
    }

    if (!isle || background == null) return content();
    return ListenableBuilder(
      listenable: background,
      builder: (_, _) => content(),
    );
  }

  Widget _episodeTitle(DramaDetails details, _Metrics m) {
    final current = _current(details);
    final title = TextStyle(fontSize: m.section, fontWeight: FontWeight.w700);
    final summary = [
      tr('{0} 集', [
        _isle ? details.routeEntries.length : details.episodes.length,
      ]),
      if (current != null) tr('当前第 {0} 集', [details.episodes[current].number]),
    ].join(' · ');
    return LayoutBuilder(
      builder: (context, limits) => Row(
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: math.max(0, limits.maxWidth - 8),
            ),
            child: Text(
              tr('选集'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: _pictorial ? PictorialTheme.heading(title) : title,
            ),
          ),
          if (limits.maxWidth >= 8) const SizedBox(width: 8),
          Flexible(
            child: Text(
              summary,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: m.summary,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _episodeHeader(DramaDetails details, _Metrics m) {
    final current = _current(details);
    final locate = tr('定位当前');
    final layout = EpisodeLayoutButton(
      singleColumn: _episodesSingleColumn,
      onPressed: () => setState(() {
        _episodesSingleColumn = !_episodesSingleColumn;
      }),
    );
    return LayoutBuilder(
      builder: (context, limits) {
        final width = limits.maxWidth;
        final adaptive = _isle || _pictorial;
        final fullLabel = !adaptive || width >= _labelWidth(locate, 14) + 240;
        final actions = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (current != null)
              if (fullLabel)
                TextButton(
                  onPressed: () => _locate(current),
                  child: Text(locate),
                )
              else
                IconButton(
                  tooltip: locate,
                  color: Theme.of(context).colorScheme.primary,
                  style: _isle ? IsleTheme.iconOverlay(context) : null,
                  onPressed: () => _locate(current),
                  icon: const Icon(Icons.my_location_outlined),
                ),
            layout,
          ],
        );
        final title = _episodeTitle(details, m);
        if (adaptive && width < _labelWidth(tr('选集'), m.section) + 156) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              title,
              Align(alignment: Alignment.centerRight, child: actions),
            ],
          );
        }
        return Row(
          children: [
            Expanded(child: title),
            actions,
          ],
        );
      },
    );
  }

  Widget _routeRow(DramaDetails details, _Metrics m, double gutter) {
    final routes = details.routes;
    final current = details.routeName;
    final colors = Theme.of(context).colorScheme;
    if (_isle) {
      final session = _docked(details);
      return IsleEpisodeRoutes(
        routes: routes,
        selected: current,
        playing: session != null && !session.paused && session.error == null
            ? session.index
            : null,
        showCounts: true,
        inset: gutter,
        onPick: details.selectRoute,
      );
    }
    return SizedBox(
      height: m.chip + 6,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: _pictorial
            ? EdgeInsets.fromLTRB(gutter, 6, gutter, 0)
            : const EdgeInsets.fromLTRB(20, 6, 20, 0),
        itemCount: routes.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (_, index) {
          final route = routes[index];
          final selected = route.name == current;
          return ChoiceChip(
            visualDensity: VisualDensity.compact,
            label: Text(
              '${route.name} ${route.entries.length}',
              style: TextStyle(
                fontSize: m.chipText - 1,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
            selected: selected,
            selectedColor: _pictorial
                ? colors.primaryContainer
                : colors.primary.withValues(alpha: 0.16),
            onSelected: (_) => details.selectRoute(route.name),
          );
        },
      ),
    );
  }

  Widget _seasonRow(DramaDetails details, _Metrics m) => SeasonStrip(
    key: _seasonKey,
    seasons: details.seasons,
    current: details.drama.id,
    store: widget.store,
    metaSize: m.meta,
    tagSize: m.tag,
    sectionSize: m.section,
    currentStatus: tr('正在浏览'),
    collapsed: AppScope.formFactorOf(context) == FormFactor.window,
    onSelected: (season) => unawaited(_selectSeason(season)),
  );

  Widget _wideInfo({
    required bool comments,
    required Widget detail,
    required Drama drama,
    required _Metrics m,
  }) {
    if (!comments) return detail;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        detail,
        Padding(
          key: _commentsKey,
          padding: const EdgeInsets.only(top: 16),
          child: _commentsCollapsed
              ? _expandCommentsCard(m)
              : CommentPanel(
                  key: ValueKey('comments-${drama.id}'),
                  drama: drama,
                  repository: AppScope.of(context).repository,
                  sectionSize: m.section,
                  bodySize: m.body,
                  summarySize: m.summary,
                  onCollapse: _collapseComments,
                ),
        ),
      ],
    );
  }

  Future<void> _selectSeason(DramaSeason season) async {
    final details = _details!;
    if (!details.allowed ||
        !widget.store.allowsSource(season.drama.source) ||
        season.drama.id == details.drama.id) {
      return;
    }
    _handle?.dispose();
    _handle = null;
    await details.selectSeason(season);
  }

  Widget _wideGroupBar(DramaDetails details, _Metrics m) {
    final count = details.groupCount;
    if (count <= 8) {
      return Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (var group = 0; group < count; group++)
            if (_isle)
              IsleEpisodeChoice(
                label: details.groupLabel(group),
                selected: group == details.group,
                onPressed: () => details.selectGroup(group),
              )
            else
              _groupChip(details, m, group),
        ],
      );
    }
    return Row(
      spacing: 8,
      children: [
        Expanded(
          child: _isle
              ? IsleEpisodeRanges(
                  count: count,
                  selected: details.group,
                  label: details.groupLabel,
                  onPick: details.selectGroup,
                )
              : SizedBox(
                  height: m.chip + 2,
                  child: ListView.separated(
                    controller: _groupScroll,
                    scrollDirection: Axis.horizontal,
                    itemCount: count,
                    separatorBuilder: (_, _) => const SizedBox(width: 8),
                    itemBuilder: (context, group) =>
                        _groupChip(details, m, group),
                  ),
                ),
        ),
        Builder(
          builder: (anchor) => FocusRing(
            radius: m.chipRadius,
            child: OutlinedButton.icon(
              onPressed: () => unawaited(_openGroupPicker(anchor, details)),
              style: OutlinedButton.styleFrom(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(m.chipRadius),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 10),
                minimumSize: Size(0, m.chip),
                foregroundColor: Theme.of(context).colorScheme.onSurfaceVariant,
                side: BorderSide(
                  color: Theme.of(context).colorScheme.outlineVariant,
                ),
                textStyle: TextStyle(fontSize: m.chipText),
              ),
              icon: const Icon(Icons.apps_rounded, size: 16),
              label: Text(tr('全部')),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _openGroupPicker(
    BuildContext anchor,
    DramaDetails details,
  ) async {
    final entries = details.routeEntries;
    final count = details.groupCount;
    final picked = await showChoicePanel<int>(
      context: anchor,
      title: tr('选集分段'),
      selected: details.group,
      grid: ChoiceGrid.categories,
      headerTrailing: DetailAccess(
        store: widget.store,
        allowed: () => mounted && details.allowed,
        builder: (_) => const SizedBox.shrink(),
      ),
      options: [
        for (var group = 0; group < count; group++)
          ChoiceOption(group, details.groupLabel(group)),
      ],
    );
    if (!mounted ||
        !details.allowed ||
        picked == null ||
        !identical(entries, details.routeEntries)) {
      return;
    }
    _swipeTo(details, picked);
  }

  Widget _groupChip(DramaDetails details, _Metrics m, int group) => _GroupChip(
    key: _groupKey(group),
    label: details.groupLabel(group),
    selected: group == details.group,
    metrics: m,
    onPressed: () => details.selectGroup(group),
  );

  PageController _groupPagerFor(DramaDetails details) {
    final drama = details.drama.id;
    final pager = _groupPager;
    if (pager != null &&
        drama == _groupPagerDrama &&
        details.routeName == _groupPagerRoute &&
        (pager.hasClients || pager.initialPage == details.group)) {
      return pager;
    }
    if (pager != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => pager.dispose());
    }
    _groupPagerDrama = drama;
    _groupPagerRoute = details.routeName;
    _groupTarget = null;
    _groupDragging = false;
    return _groupPager = PageController(
      initialPage: details.group,
      keepPage: false,
    );
  }

  Widget _swipeGroups(DramaDetails details, _Metrics m, {double gutter = 0}) {
    final pager = _groupPagerFor(details);
    final group = details.group;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_groupPager == pager && details.group == group) _followGroup(group);
    });
    final extent = _cellExtent(details, m);
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = _columnsFor(
          details,
          m,
          constraints.maxWidth - gutter * 2,
        );
        _columns = columns;
        _rowHeight = extent + m.cellGap;
        double heightOf(int group) {
          final rows = (details.episodesIn(group).length / columns).ceil();
          return rows * extent + math.max(0, rows - 1) * m.cellGap;
        }

        return NotificationListener<ScrollNotification>(
          onNotification: (notification) =>
              _groupScrolled(notification, details),
          child: AnimatedBuilder(
            animation: pager,
            builder: (context, child) {
              final page =
                  pager.hasClients &&
                      pager.positions.length == 1 &&
                      pager.position.hasContentDimensions
                  ? pager.page ?? group.toDouble()
                  : group.toDouble();
              final last = details.groupCount - 1;
              if (last < 0) return const SizedBox.shrink();
              final low = page.floor().clamp(0, last);
              final high = (low + 1).clamp(0, last);
              return SizedBox(
                height: lerpDouble(
                  heightOf(low),
                  heightOf(high),
                  (page - low).clamp(0.0, 1.0),
                ),
                child: child,
              );
            },
            child: PageView.builder(
              key: ValueKey((details.drama.id, details.routeName)),
              controller: pager,
              itemCount: details.groupCount,
              itemBuilder: (context, group) => OverflowBox(
                alignment: Alignment.topCenter,
                maxHeight: double.infinity,
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: gutter),
                  child: _groupRows(details, m, group, columns, extent),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  bool _groupScrolled(ScrollNotification notification, DramaDetails details) {
    if (notification.depth != 0 ||
        notification.metrics.axis != Axis.horizontal) {
      return false;
    }
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _groupDragging = true;
      _groupTarget = null;
    } else if (notification is ScrollEndNotification && _groupDragging) {
      _groupDragging = false;
      final page = _groupPager?.page?.round();
      if (page != null && page != details.group) _swipeTo(details, page);
    }
    return false;
  }

  void _followGroup(int group) {
    final pager = _groupPager;
    if (!mounted ||
        pager == null ||
        pager.positions.length != 1 ||
        _groupDragging) {
      return;
    }
    final page = pager.page;
    if (page == null || _groupTarget == group) return;
    if ((page - group).abs() < .01) return;
    if (Motion.reduced(context)) {
      pager.jumpToPage(group);
      return;
    }
    final from = page.round();
    if ((group - from).abs() > 1) {
      pager.jumpToPage(group > from ? group - 1 : group + 1);
    }
    _groupTarget = group;
    unawaited(
      pager
          .animateToPage(
            group,
            duration: Motion.of(context, Motion.long),
            curve: Motion.standard,
          )
          .whenComplete(() {
            if (_groupTarget == group) _groupTarget = null;
          }),
    );
  }

  void _renewKeys(String drama) {
    if (drama == _keyedDrama) return;
    _keyedDrama = drama;
    _currentEpisode = GlobalKey();
    _groupKeys.clear();
    _scrollMemory = null;
    _restorePosition = false;
  }

  GlobalKey _groupKey(int group) {
    while (_groupKeys.length <= group) {
      _groupKeys.add(GlobalKey());
    }
    return _groupKeys[group];
  }

  void _swipeTo(DramaDetails details, int group) {
    details.selectGroup(group);
    _revealGroupChip(group);
  }

  void _revealGroupChip(int group) {
    if (_isle) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final chip = _groupKey(group).currentContext;
      if (chip == null || !chip.mounted) return;
      final position = Scrollable.maybeOf(
        chip,
        axis: Axis.horizontal,
      )?.position;
      final box = chip.findRenderObject();
      if (position == null || box == null) return;
      unawaited(
        position.ensureVisible(
          box,
          alignment: .5,
          duration: Motion.of(chip, Motion.medium),
          curve: Motion.standard,
        ),
      );
    });
  }

  bool _hasNamedEpisodes(DramaDetails details) => details.routeEntries.any(
    (entry) => _episodesSingleColumn
        ? isDescriptiveEpisodeLabel(entry.label, entry.episode.number)
        : episodeNeedsWideCell(entry.label, entry.episode.number),
  );

  int _columnsFor(DramaDetails details, _Metrics m, double width) {
    if (_episodesSingleColumn) return 1;
    if (_isle || _pictorial) {
      final minWidth = _hasNamedEpisodes(details) ? 164.0 : m.cellWidth;
      return math.max(
        1,
        ((width + m.cellGap) / (minWidth + m.cellGap)).floor(),
      );
    }
    if (!_hasNamedEpisodes(details)) return m.columnsFor(width);
    return math.max(1, ((width + m.cellGap) / (280 + m.cellGap)).floor());
  }

  double _cellExtent(DramaDetails details, _Metrics m) {
    final named = _hasNamedEpisodes(details);
    if (_isle || _pictorial) {
      return isleEpisodeHeight(
        context,
        twoLines: named && !_episodesSingleColumn,
      );
    }
    final base = named && m.columns == 0 ? 44.0 : m.cell;
    final text = named && m.columns == 0 ? 14.0 : m.cellText;
    return math.max(base, MediaQuery.textScalerOf(context).scale(text) + 24);
  }

  Widget _grid(DramaDetails details, _Metrics m) {
    final extent = _cellExtent(details, m);
    return LayoutBuilder(
      builder: (context, constraints) {
        _columns = _columnsFor(details, m, constraints.maxWidth);
        _rowHeight = extent + m.cellGap;
        return _groupRows(details, m, details.group, _columns, extent);
      },
    );
  }

  Widget _groupRows(
    DramaDetails details,
    _Metrics m,
    int group,
    int columns,
    double extent,
  ) {
    final isle = _isle;
    final adaptive = isle || _pictorial;
    final session = isle ? _docked(details) : null;
    final current = session == null
        ? details.currentIndex
        : details.routeEntries.indexWhere(
            (entry) => entry.index == session.index,
          );
    final watch = details.watch;
    final start = group * episodeGroupSize;
    final entries = details.routeEntries
        .skip(start)
        .take(episodeGroupSize)
        .toList();
    Widget cell(int offset) {
      final index = start + offset;
      final entry = entries[offset];
      final episode = entry.episode;
      final key = index == current
          ? _currentEpisode
          : ValueKey('episode-${entry.index}');
      if (adaptive) {
        Widget tile(double? progress) => IsleEpisodeTile(
          label: episodePanelLabel(
            entry.label,
            episode.number,
            singleColumn: _episodesSingleColumn,
          ),
          fullLabel: episodePanelLabel(
            entry.label,
            episode.number,
            singleColumn: true,
          ),
          singleColumn: _episodesSingleColumn,
          twoLines:
              !_episodesSingleColumn &&
              episodeNeedsWideCell(entry.label, episode.number),
          vip: episode.vip,
          current: index == current,
          playing:
              index == current &&
              session != null &&
              !session.paused &&
              session.error == null,
          progress: progress,
          watched: current != null && index < current,
          onPressed: () => _play(entry.index),
        );
        if (index == current && session != null) {
          return PlaybackProgressBuilder(
            key: key,
            player: session.player,
            listenBuffer: false,
            minInterval: const Duration(seconds: 1),
            builder: (context) {
              final state = session.player.state;
              final duration = state.duration.inMilliseconds;
              return tile(
                duration > 0 ? state.position.inMilliseconds / duration : null,
              );
            },
          );
        }
        final progress = index == current && watch != null && watch.duration > 0
            ? watch.position / watch.duration
            : null;
        return KeyedSubtree(key: key, child: tile(progress));
      }
      return _EpisodeCell(
        key: key,
        episode: episode,
        label: entry.label,
        singleColumn: _episodesSingleColumn,
        metrics: m,
        current: index == current,
        watched: current != null && index < current,
        onPressed: () => _play(entry.index),
      );
    }

    return Column(
      spacing: m.cellGap,
      children: [
        for (var row = 0; row < entries.length; row += columns)
          SizedBox(
            height: extent,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: m.cellGap,
              children: [
                for (var offset = row; offset < row + columns; offset++)
                  Expanded(
                    child: offset < entries.length
                        ? cell(offset)
                        : const SizedBox.shrink(),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

class _GroupChip extends StatelessWidget {
  const _GroupChip({
    super.key,
    required this.label,
    required this.selected,
    required this.metrics,
    required this.onPressed,
  });
  final String label;
  final bool selected;
  final _Metrics metrics;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final pictorial = OperationSkin.isPictorial(theme);
    final m = metrics;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(m.chipRadius),
    );
    final padding = EdgeInsets.symmetric(horizontal: m.chipPadding);
    final size = Size(0, m.chip);
    return FocusRing(
      radius: m.chipRadius,
      child: selected
          ? FilledButton.tonal(
              onPressed: onPressed,
              style: FilledButton.styleFrom(
                shape: shape,
                backgroundColor: pictorial ? colors.primaryContainer : null,
                foregroundColor: pictorial ? colors.onPrimaryContainer : null,
                side: pictorial
                    ? BorderSide(color: colors.primary, width: 1.5)
                    : null,
                padding: padding,
                minimumSize: size,
                textStyle: TextStyle(
                  fontSize: m.chipText,
                  fontWeight: FontWeight.w600,
                ),
              ),
              child: Text(label),
            )
          : OutlinedButton(
              onPressed: onPressed,
              style: OutlinedButton.styleFrom(
                shape: shape,
                padding: padding,
                minimumSize: size,
                foregroundColor: colors.onSurfaceVariant,
                side: BorderSide(color: colors.outlineVariant),
                textStyle: TextStyle(fontSize: m.chipText),
              ),
              child: Text(label),
            ),
    );
  }
}

class _EpisodeCell extends StatelessWidget {
  const _EpisodeCell({
    super.key,
    required this.episode,
    required this.label,
    required this.singleColumn,
    required this.metrics,
    required this.current,
    required this.watched,
    required this.onPressed,
  });
  final Episode episode;
  final String label;
  final bool singleColumn;
  final _Metrics metrics;
  final bool current;
  final bool watched;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final radius = BorderRadius.circular(metrics.cellRadius);
    final named = isDescriptiveEpisodeLabel(label, episode.number);
    final displayLabel = episodePanelLabel(
      label,
      episode.number,
      singleColumn: singleColumn,
    );
    final style = TextStyle(
      fontSize: named && metrics.columns == 0 ? 14 : metrics.cellText,
      fontWeight: current
          ? FontWeight.w800
          : watched
          ? FontWeight.w400
          : FontWeight.w600,
      color: current
          ? colors.onPrimaryContainer
          : watched
          ? colors.onSurfaceVariant
          : colors.onSurface,
    );
    return FocusRing(
      radius: metrics.cellRadius,
      child: Semantics(
        button: true,
        label: [
          episodePanelLabel(label, episode.number, singleColumn: true),
          if (episode.vip) 'VIP',
        ].join(tr('，')),
        excludeSemantics: true,
        child: Material(
          color: current ? colors.primaryContainer : colors.surfaceContainer,
          borderRadius: radius,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (named || singleColumn)
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      14,
                      0,
                      episode.vip ? 36 : 14,
                      0,
                    ),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        displayLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: style,
                      ),
                    ),
                  )
                else
                  Center(child: Text(displayLabel, style: style)),
                if (episode.vip)
                  Positioned(
                    right: 5,
                    top: 4,
                    child: Text(
                      'VIP',
                      style: TextStyle(
                        fontSize: metrics.cellText - 7,
                        fontWeight: FontWeight.w800,
                        color: dark ? vipGold : const Color(0xFFB08200),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DescriptionDialog extends StatefulWidget {
  const _DescriptionDialog({required this.drama});
  final Drama drama;

  @override
  State<_DescriptionDialog> createState() => _DescriptionDialogState();
}

class _DescriptionDialogState extends State<_DescriptionDialog> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(KeyEvent event) {
    final step = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowUp => -120.0,
      LogicalKeyboardKey.arrowDown => 120.0,
      _ => null,
    };
    if (event is KeyUpEvent || step == null) return KeyEventResult.ignored;
    if (_scroll.hasClients) {
      final position = _scroll.position;
      _scroll.animateTo(
        (position.pixels + step).clamp(0, position.maxScrollExtent),
        duration: const Duration(milliseconds: 150),
        curve: Curves.easeOut,
      );
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: (_, event) => _onKey(event),
    child: AlertDialog(
      title: Text(widget.drama.title),
      content: SizedBox(
        width: math.min(560.0, MediaQuery.sizeOf(context).width - 48),
        child: SingleChildScrollView(
          controller: _scroll,
          child: Text(
            widget.drama.description,
            style: const TextStyle(fontSize: 16, height: 1.7),
          ),
        ),
      ),
      actions: [
        FocusRing(
          radius: 20,
          child: TextButton(
            autofocus: true,
            onPressed: () => Navigator.of(context).pop(),
            child: Text(MaterialLocalizations.of(context).closeButtonLabel),
          ),
        ),
      ],
    ),
  );
}

class _OtherFollowsDialog extends StatefulWidget {
  const _OtherFollowsDialog({required this.store, required this.drama});
  final LocalStore store;
  final Drama drama;

  @override
  State<_OtherFollowsDialog> createState() => _OtherFollowsDialogState();
}

class _OtherFollowsDialogState extends State<_OtherFollowsDialog> {
  Set<String>? _followed;
  final _busy = <String>{};
  String? _error;
  late final int _epoch = widget.store.profileEpoch;

  bool get _allowed =>
      _epoch == widget.store.profileEpoch &&
      widget.store.canManageOtherFollows &&
      widget.store.allowsSource(widget.drama.source);

  bool _canAdd(LocalProfile profile) =>
      profile.allows(widget.drama.source) &&
      SourceSite.isAvailable(widget.drama.source) &&
      widget.store.sourceEnabled(widget.drama.source);

  List<LocalProfile> get _others => [
    for (final profile in widget.store.profiles)
      if (!profile.admin) profile,
  ];

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    if (!_allowed) return;
    try {
      final followed = await widget.store.profilesFollowing(widget.drama.id);
      if (mounted) setState(() => _followed = followed);
    } catch (failure) {
      if (mounted) {
        setState(() {
          _followed = {};
          _error = failure is StateError ? failure.message : '$failure';
        });
      }
    }
  }

  Future<void> _toggle(LocalProfile profile, bool next) async {
    if (!_allowed || _busy.contains(profile.id)) return;
    final target = _others.where((item) => item.id == profile.id).firstOrNull;
    if (target == null || (next && !_canAdd(target))) return;
    setState(() {
      _busy.add(profile.id);
      _error = null;
      if (next) {
        _followed!.add(profile.id);
      } else {
        _followed!.remove(profile.id);
      }
    });
    try {
      await widget.store.setFavoriteForProfile(
        profile.id,
        widget.drama,
        following: next,
      );
    } catch (failure) {
      if (!mounted) return;
      setState(() {
        if (next) {
          _followed!.remove(profile.id);
        } else {
          _followed!.add(profile.id);
        }
        _error = failure is StateError ? failure.message : '$failure';
      });
    } finally {
      if (mounted) setState(() => _busy.remove(profile.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final followed = _followed;
    final others = _others;
    final firstEnabled = others.indexWhere(
      (profile) =>
          (followed?.contains(profile.id) ?? false) || _canAdd(profile),
    );
    return AlertDialog(
      title: Text(tr('为其他用户追剧')),
      content: SizedBox(
        width: 420,
        child: followed == null
            ? const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Center(
                  heightFactor: 1,
                  child: SizedBox.square(
                    dimension: 24,
                    child: CircularProgressIndicator(strokeWidth: 2.5),
                  ),
                ),
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 360),
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (final (index, profile) in others.indexed)
                          Builder(
                            builder: (context) {
                              final checked = followed.contains(profile.id);
                              final allowed = _canAdd(profile);
                              final enabled =
                                  (checked || allowed) &&
                                  !_busy.contains(profile.id);
                              final subtitle = !allowed
                                  ? tr('未开放此站源')
                                  : !profile.browse
                                  ? tr('仅看追剧')
                                  : null;
                              return TileFocus(
                                builder: (focusNode) => ListTile(
                                  focusNode: focusNode,
                                  autofocus: index == firstEnabled,
                                  enabled: enabled,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  title: Text(
                                    profile.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  subtitle: subtitle == null
                                      ? null
                                      : Text(subtitle),
                                  trailing: ExcludeFocus(
                                    child: Checkbox(
                                      value: checked,
                                      onChanged: enabled
                                          ? (value) =>
                                                _toggle(profile, value ?? false)
                                          : null,
                                    ),
                                  ),
                                  onTap: enabled
                                      ? () => _toggle(profile, !checked)
                                      : null,
                                ),
                              );
                            },
                          ),
                      ],
                    ),
                  ),
                  if (_error case final error?)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(
                        error,
                        style: TextStyle(fontSize: 13, color: colors.error),
                      ),
                    ),
                ],
              ),
      ),
      actions: [
        FocusRing(
          radius: 20,
          child: FilledButton(
            autofocus: followed != null && firstEnabled < 0,
            onPressed: () => Navigator.of(context).pop(),
            child: Text(tr('完成')),
          ),
        ),
      ],
    );
  }
}
