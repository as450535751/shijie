import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_build.dart';
import '../../app_language.dart';
import '../../download_converter.dart';
import '../../merge_queue.dart';
import '../../download_overview.dart';
import '../../follow_updater.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../webview_bridge.dart';
import '../app_scope.dart';
import '../exploration/exploration_page.dart';
import '../explore/explore_page.dart';
import '../explore/source_actions.dart';
import '../follow/follow_page.dart';
import '../history/history_page.dart';
import '../home_panel/pages/home_panel_page.dart';
import '../live/live_page.dart';
import '../link/link_parse_page.dart';
import '../mine/mine_page.dart';
import '../modules/module_install.dart';
import '../player/docked_playback_bar.dart';
import '../settings/settings_page.dart';
import '../theme/isle_theme.dart';
import '../theme/motion.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../widgets/app_logo.dart';
import '../widgets/bar_button.dart';
import '../widgets/focus_ring.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/source_bar.dart';
import 'navigation_dock.dart';

bool get _windowsSidebar => defaultTargetPlatform == TargetPlatform.windows;

enum AppTab {
  home('首页', Icons.home_outlined, Icons.home_rounded),
  explore('发现', Icons.explore_outlined, Icons.explore),
  follow('追剧', Icons.bookmark_border_rounded, Icons.bookmark_rounded),
  exploration('探索', Icons.auto_awesome_outlined, Icons.auto_awesome_rounded),
  history('历史', Icons.history_rounded, Icons.history_rounded),
  resolve('解析', Icons.link_outlined, Icons.link_rounded),
  live('直播', Icons.live_tv_rounded, Icons.live_tv_rounded),
  mine('我的', Icons.person_outline_rounded, Icons.person_rounded);

  const AppTab(this._label, this.icon, this.selectedIcon);
  final String _label;
  String get label => tr(_label);
  final IconData icon;
  final IconData selectedIcon;
}

bool appTabAvailable(
  AppTab tab,
  LocalStore store, {
  required bool television,
}) => switch (tab) {
  AppTab.home =>
    !television && store.canBrowse && store.homePanelPreferences.enabled,
  AppTab.explore => store.canBrowse,
  AppTab.exploration =>
    store.canBrowse && store.explorationPreferences.enabled && !television,
  AppTab.history => store.historyTab && !television,
  AppTab.resolve => store.parseTab && !television,
  AppTab.follow => store.followTab,
  AppTab.live => store.liveTab && !television,
  AppTab.mine => true,
};

AppTab? startupAppTab(
  LocalStore store, {
  required bool television,
  required bool coldStart,
}) {
  if (television || !store.canBrowse) return null;
  if (store.explorationPreferences.launchOnStartup &&
      store.eligibleExplorationGroup != null) {
    return AppTab.exploration;
  }
  if (!coldStart) return null;
  final panel = store.homePanelPreferences;
  if (!panel.shouldLaunch) return null;
  final sources = store.catalogSources.map((site) => site.id).toSet();
  return panel.visibleCards.any((card) => sources.contains(card.sourceId))
      ? AppTab.home
      : null;
}

List<AppTab> orderedAppTabs(
  LocalStore store,
  List<String> order, {
  required bool television,
}) {
  final available = [
    for (final tab in AppTab.values)
      if (appTabAvailable(tab, store, television: television)) tab,
  ];
  if (order.isEmpty) return available;
  final ordered = <AppTab>[
    if (available.contains(AppTab.home) && !order.contains(AppTab.home.name))
      AppTab.home,
  ];
  for (final name in order) {
    for (final tab in AppTab.values) {
      if (tab.name != name || !available.contains(tab)) continue;
      if (!ordered.contains(tab)) ordered.add(tab);
      break;
    }
  }
  for (final tab in available) {
    if (!ordered.contains(tab)) ordered.add(tab);
  }
  return ordered;
}

Future<T?> openPage<T>(BuildContext context, WidgetBuilder builder) =>
    Navigator.of(
      context,
      rootNavigator: switch (AppScope.formFactorOf(context)) {
        FormFactor.phone || FormFactor.television => true,
        FormFactor.pad || FormFactor.window => false,
      },
    ).push(MaterialPageRoute<T>(builder: builder));

class ShellForeground extends InheritedWidget {
  const ShellForeground({
    super.key,
    required this.foreground,
    this.otherTabSelected = false,
    required super.child,
  });
  final bool foreground;
  final bool otherTabSelected;

  static bool of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<ShellForeground>()
          ?.foreground ??
      true;

  static bool otherTabSelectedOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<ShellForeground>()
          ?.otherTabSelected ??
      false;

  @override
  bool updateShouldNotify(ShellForeground oldWidget) =>
      foreground != oldWidget.foreground ||
      otherTabSelected != oldWidget.otherTabSelected;
}

class ShellBars extends InheritedNotifier<ValueNotifier<bool>> {
  // 手机端底栏悬浮在内容之上，Scaffold(extendBody) 会把底栏高度注入 body 的
  // MediaQuery.padding.bottom，页面据此预留底部留白。
  static double bottomInsetOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ShellBars>() != null
      ? MediaQuery.paddingOf(context).bottom
      : 0;

  const ShellBars({super.key, required super.notifier, required super.child});

  static bool shown(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<ShellBars>()
          ?.notifier
          ?.value ??
      true;
}

/// 弹层打开期间禁止页面滚动收起顶/底栏。
///
/// 用引用计数而不是 bool：面板套面板（分组管理里再开对话框）时，
/// 先关内层不会误把外层一起解锁。
abstract final class ScrollChromeLock {
  static var _depth = 0;

  static bool get locked => _depth > 0;

  static void acquire() => _depth++;

  static void release() {
    if (_depth > 0) _depth--;
  }
}

class HideOnScroll extends StatelessWidget {
  const HideOnScroll({
    super.key,
    required this.alignment,
    required this.child,
    this.bottomInset = 0,
  });
  final Alignment alignment;
  final Widget child;
  final double bottomInset;

  @override
  Widget build(BuildContext context) {
    final active = Visibility.of(context);
    final shown = !active || ShellBars.shown(context);
    final duration = active ? Motion.of(context, Motion.medium) : Duration.zero;
    return ClipRect(
      child: AnimatedAlign(
        alignment: alignment,
        heightFactor: shown ? 1 : 0,
        duration: duration,
        curve: Motion.standard,
        child: bottomInset == 0
            ? child
            : AnimatedPadding(
                padding: EdgeInsets.only(bottom: shown ? bottomInset : 0),
                duration: duration,
                curve: Motion.standard,
                child: child,
              ),
      ),
    );
  }
}

class AppShell extends StatefulWidget {
  const AppShell({super.key, required this.store});
  final LocalStore store;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> with WidgetsBindingObserver {
  final _navigators = [
    for (final _ in AppTab.values) GlobalKey<NavigatorState>(),
  ];
  final _appearanceRoutes = <AppTab, MaterialPageRoute<void>>{};
  GlobalKey<NavigatorState>? _settingsNavigator;
  final _tabFocus = [for (final _ in AppTab.values) FocusNode()];
  final _tabScrolls = [for (final _ in AppTab.values) ScrollController()];
  final _followEntry = FocusNode();
  final _mineEntry = FocusNode();
  final _header = FocusNode();
  final _televisionTabs = GlobalKey();
  final _wideLayout = GlobalKey();
  final _explore = GlobalKey<ExplorePageState>();
  final _exploration = GlobalKey<ExplorationPageState>();
  static const _revealVelocity = 400.0;
  final _barsShown = ValueNotifier(true);
  final _scrollClock = Stopwatch()..start();
  var _scrollVelocity = VelocityTracker.withKind(PointerDeviceKind.touch);
  late var _tab = widget.store.canBrowse
      ? AppTab.explore
      : widget.store.followTab
      ? AppTab.follow
      : AppTab.mine;
  var _headerFocused = false;
  var _explorationReturnTab = AppTab.explore;
  static final _started = Expando<bool>();
  bool _startupPending = true;
  FocusNode? _lastFocus;
  Timer? _exitWindow;
  DownloadOverview? _downloads;
  DownloadConverter? _converter;
  MergeQueue? _merges;
  FollowUpdater? _followUpdater;

  NavigatorState? get _navigator =>
      (_settingsNavigator ?? _navigators[_tab.index]).currentState;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    FocusManager.instance.addListener(_followFocus);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        WebViewBridge.ensureSpiderBridge(
          AppScope.of(context).repository,
        ).catchError((Object _) {}),
      );
      unawaited(offerRestoredModules(context, widget.store));
    });
  }

  bool _tabIsAvailable(AppTab tab) => appTabAvailable(
    tab,
    widget.store,
    television: AppScope.of(context).television,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_downloads == null) {
      final overview = DownloadOverview(
        AppScope.of(context).repository,
        widget.store,
      );
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if (lifecycle != null && lifecycle != AppLifecycleState.resumed) {
        overview.setForeground(false);
      }
      _downloads = overview;
    }
    _converter ??= DownloadConverter(
      AppScope.of(context).repository,
      _downloads!,
    );
    _merges ??= MergeQueue(AppScope.of(context).repository)
      ..onFinished = _mergeFinished;
    _followUpdater ??= FollowUpdater(
      AppScope.of(context).repository,
      widget.store,
    )..start();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        _downloads?.setForeground(true);
        _followUpdater?.trigger(delay: const Duration(seconds: 3));
      case AppLifecycleState.inactive:
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        _downloads?.setForeground(false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    FocusManager.instance.removeListener(_followFocus);
    for (final node in _tabFocus) {
      node.dispose();
    }
    for (final scroll in _tabScrolls) {
      scroll.dispose();
    }
    _followEntry.dispose();
    _mineEntry.dispose();
    _header.dispose();
    _barsShown.dispose();
    _exitWindow?.cancel();
    _converter?.dispose();
    _merges?.dispose();
    _downloads?.dispose();
    _followUpdater?.dispose();
    super.dispose();
  }

  List<AppTab> get _tabs => orderedAppTabs(
    widget.store,
    widget.store.dockPreferences.order,
    television: AppScope.of(context).television,
  );

  void _select(AppTab tab) {
    _startupPending = false;
    if (tab != _tab) {
      if (tab == AppTab.exploration) _explorationReturnTab = _tab;
      if (_tab == AppTab.exploration) _exploration.currentState?.leaveTab();
    }
    _barsShown.value = true;
    setState(() {
      _settingsNavigator = null;
      _tab = tab;
    });
    if (tab == AppTab.follow) _followUpdater?.trigger();
  }

  void _leaveExploration() => _select(
    _tabIsAvailable(_explorationReturnTab)
        ? _explorationReturnTab
        : _explorationReturnTab == AppTab.home &&
              _tabIsAvailable(AppTab.explore)
        ? AppTab.explore
        : _tabs.first,
  );

  /// 弹层（站源面板、选择面板等）打开时，页面本身不该跟着滚动的通知收起顶/底栏。
  bool _scrolled(ScrollNotification notification) {
    final metrics = notification.metrics;
    if (metrics.axis != Axis.vertical || ScrollChromeLock.locked) return false;
    if (notification is ScrollStartNotification) {
      _scrollVelocity = VelocityTracker.withKind(PointerDeviceKind.touch);
    }
    if (metrics.pixels <= metrics.minScrollExtent) {
      _barsShown.value = true;
    } else if (notification is ScrollUpdateNotification &&
        !metrics.outOfRange) {
      _scrollVelocity.addPosition(
        _scrollClock.elapsed,
        Offset(0, metrics.pixels),
      );
      final delta = notification.scrollDelta ?? 0;
      if (delta > 0) {
        _barsShown.value = false;
      } else if (delta < 0 && !_barsShown.value) {
        final velocity =
            _scrollVelocity.getVelocityEstimate()?.pixelsPerSecond.dy ?? 0;
        if (-velocity >= _revealVelocity) _barsShown.value = true;
      }
    }
    return false;
  }

  Future<void> _openSidebarShortcut() async {
    final navigator = _navigator;
    if (navigator == null || widget.store.locked) return;
    if (_windowsSidebar) {
      if (_settingsNavigator != null) {
        navigator.popUntil((route) => route.isFirst);
        return;
      }
      navigator.popUntil(
        (route) =>
            route is! PopupRoute ||
            !route.barrierDismissible ||
            route.popDisposition == RoutePopDisposition.doNotPop,
      );
      setState(() => _settingsNavigator = GlobalKey<NavigatorState>());
      return;
    }
    final tab = _tab;
    final previous = _appearanceRoutes[tab];
    if (previous != null &&
        previous.navigator == navigator &&
        previous.isActive) {
      navigator.popUntil((route) => identical(route, previous));
      return;
    }
    final route = MaterialPageRoute<void>(
      builder: (_) => AppearancePage(store: widget.store),
    );
    setState(() => _appearanceRoutes[tab] = route);
    await navigator.push(route);
    if (mounted && _appearanceRoutes[tab] == route) {
      setState(() => _appearanceRoutes.remove(tab));
    }
  }

  void _tap(AppTab tab) {
    if (_settingsNavigator != null || tab != _tab) return _select(tab);
    final navigator = _navigator;
    if (tab != AppTab.home && _appearanceRoutes[tab]?.isCurrent == true) {
      navigator?.maybePop();
      return;
    }
    if (navigator != null && navigator.canPop()) {
      return navigator.popUntil((route) => route.isFirst);
    }
    if (tab == AppTab.explore) return _explore.currentState?.reselect();
    if (tab == AppTab.exploration) {
      return _exploration.currentState?.reselect();
    }
    final duration = Motion.of(context, Motion.long);
    for (final position in _tabScrolls[tab.index].positions) {
      if (!position.hasContentDimensions || !position.hasPixels) continue;
      if (position.pixels <= position.minScrollExtent) continue;
      if (duration == Duration.zero) {
        position.jumpTo(position.minScrollExtent);
        continue;
      }
      unawaited(
        position.animateTo(
          position.minScrollExtent,
          duration: duration,
          curve: Motion.enter,
        ),
      );
    }
  }

  void _mergeFinished(MergeTask task) {
    if (task.state == MergeState.cancelled) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(
          task.state == MergeState.done
              ? '「${task.fileName}」${task.message}'
              : tr('「{0}」合并失败：{1}', [task.fileName, task.message]),
        ),
      ),
    );
  }

  void _followFocus() {
    final previous = _lastFocus;
    final focused = _lastFocus = FocusManager.instance.primaryFocus;
    final index = _tabFocus.indexWhere((node) => node == focused);
    if (index < 0) return;
    if (previous?.ancestors.contains(_header) ?? false) {
      if (!OperationSkin.isIsle(Theme.of(context))) {
        _select(AppTab.values[index]);
      }
    } else if (index != _tab.index) {
      _tabFocus[_tab.index].requestFocus();
    }
  }

  Future<void> _back() async {
    final tab = _tab;
    final navigator = _navigator;
    if (navigator != null && await navigator.maybePop()) return;
    if (!mounted || tab != _tab) return;
    if (tab == AppTab.exploration) {
      final exploration = _exploration.currentState;
      if (exploration == null) {
        _leaveExploration();
      } else {
        exploration.back();
      }
      return;
    }
    final television = AppScope.of(context).television;
    final home = _tabs.first;
    if (_tab == home && (!television || _headerFocused)) {
      _armExit();
      return;
    }
    if (_tab == AppTab.explore) _explore.currentState?.refresh();
    _select(home);
    if (television) _tabFocus[home.index].requestFocus();
  }

  void _armExit() {
    const window = Duration(seconds: 2);
    setState(() {
      _exitWindow = Timer(window, () {
        if (mounted) setState(() => _exitWindow = null);
      });
    });
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(tr('再按一次返回退出应用')), duration: window),
      );
  }

  Widget _root(AppTab tab) => switch (tab) {
    AppTab.home => HomePanelPage(
      store: widget.store,
      read: () => widget.store.homePanelPreferences,
      update: widget.store.updateHomePanelPreferences,
    ),
    AppTab.explore => ExplorePage(key: _explore, store: widget.store),
    AppTab.follow => FollowPage(
      store: widget.store,
      updater: _followUpdater,
      entryFocus: _followEntry,
      onExitUp: _tabFocus[AppTab.follow.index].requestFocus,
    ),
    AppTab.history => HistoryPage(store: widget.store, root: true),
    AppTab.resolve => LinkParsePage(
      store: widget.store,
      converter: _converter!,
    ),
    AppTab.live => LivePage(store: widget.store),
    AppTab.exploration => ExplorationPage(
      key: _exploration,
      store: widget.store,
      onBack: _leaveExploration,
      onHome: () => _select(AppTab.explore),
    ),
    AppTab.mine => MinePage(
      store: widget.store,
      onFollow: _tabIsAvailable(AppTab.follow)
          ? () => _select(AppTab.follow)
          : null,
      onHistory: _tabIsAvailable(AppTab.history)
          ? () => _select(AppTab.history)
          : null,
      updater: _followUpdater,
      downloads: _downloads!,
      converter: _converter!,
      merges: _merges!,
      entryFocus: _mineEntry,
      onExitUp: _tabFocus[AppTab.mine.index].requestFocus,
    ),
  };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.store,
    builder: (context, _) => _buildShell(context),
  );

  Widget _buildShell(BuildContext context) {
    final television = AppScope.of(context).television;
    final settings = _settingsNavigator;
    final foreground =
        settings == null && (ModalRoute.isCurrentOf(context) ?? true);
    if (_startupPending && foreground && !widget.store.locked) {
      _startupPending = false;
      final coldStart = _started[widget.store] != true;
      _started[widget.store] = true;
      if (_navigator?.canPop() != true) {
        _tab =
            startupAppTab(
              widget.store,
              television: television,
              coldStart: coldStart,
            ) ??
            _tab;
      }
    }
    final tabs = _tabs;
    final home = tabs.first;
    if (!tabs.contains(_tab)) {
      _tab = switch (_tab) {
        AppTab.home when tabs.contains(AppTab.explore) => AppTab.explore,
        AppTab.exploration when tabs.contains(_explorationReturnTab) =>
          _explorationReturnTab,
        _ => home,
      };
      if (!_barsShown.value) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _barsShown.value = true;
        });
      }
    }
    final phone = AppScope.formFactorOf(context) == FormFactor.phone;
    final covered = settings != null || (_navigator?.canPop() ?? false);
    final exploring =
        settings == null &&
        _tab == AppTab.exploration &&
        widget.store.eligibleExplorationGroup != null;
    final trackScroll =
        phone &&
        !covered &&
        !exploring &&
        (_tab == AppTab.explore || widget.store.dockPreferences.autoHide);
    final pages = NotificationListener<NavigationNotification>(
      onNotification: (_) {
        setState(() {});
        return false;
      },
      child: IndexedStack(
        index: settings == null ? _tab.index : AppTab.values.length,
        children: [
          for (final tab in AppTab.values)
            if (!tabs.contains(tab))
              const SizedBox.shrink()
            else
              _TabFade(
                selected: settings == null && tab == _tab,
                child: NotificationListener<ScrollNotification>(
                  onNotification: trackScroll && tab == _tab ? _scrolled : null,
                  child: ShellForeground(
                    foreground:
                        foreground &&
                        (tab == _tab ||
                            tab != AppTab.home && tab != AppTab.exploration),
                    otherTabSelected:
                        foreground &&
                        tab != _tab &&
                        (tab == AppTab.mine ||
                            tab == AppTab.exploration && _tab != AppTab.home),
                    child: Navigator(
                      key: _navigators[tab.index],
                      routeTraversalEdgeBehavior:
                          TraversalEdgeBehavior.parentScope,
                      routeDirectionalTraversalEdgeBehavior:
                          TraversalEdgeBehavior.parentScope,
                      onGenerateInitialRoutes: (_, _) => [
                        MaterialPageRoute<void>(
                          builder: (_) => PrimaryScrollController(
                            controller: _tabScrolls[tab.index],
                            child: _root(tab),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          if (settings != null)
            Navigator(
              key: settings,
              routeTraversalEdgeBehavior: TraversalEdgeBehavior.parentScope,
              routeDirectionalTraversalEdgeBehavior:
                  TraversalEdgeBehavior.parentScope,
              onGenerateInitialRoutes: (_, _) => [
                _SidebarSettingsRoute(
                  store: widget.store,
                  onClose: () => _select(_tab),
                ),
              ],
            ),
        ],
      ),
    );
    return PopScope(
      canPop:
          _exitWindow != null &&
          _tab == home &&
          !covered &&
          (!television || _headerFocused),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: switch (AppScope.formFactorOf(context)) {
        FormFactor.phone => ShellBars(
          notifier: _barsShown,
          child: Scaffold(
            extendBody: !covered,
            body: pages,
            bottomNavigationBar: covered || exploring
                ? DockedPlaybackBar(store: widget.store, bottomInset: true)
                : _phoneBars(context, tabs),
          ),
        ),
        FormFactor.pad => exploring ? pages : _wide(pages),
        FormFactor.window => _wide(pages),
        FormFactor.television => Scaffold(
          body: SafeArea(
            child: Column(
              children: [
                if (!covered)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      televisionInset,
                      27,
                      televisionInset,
                      8,
                    ),
                    child: Focus(
                      focusNode: _header,
                      canRequestFocus: false,
                      skipTraversal: true,
                      onFocusChange: (focused) =>
                          setState(() => _headerFocused = focused),
                      onKeyEvent: (_, event) {
                        final entry = switch (_tab) {
                          AppTab.follow => _followEntry,
                          AppTab.mine => _mineEntry,
                          AppTab.home ||
                          AppTab.explore ||
                          AppTab.exploration ||
                          AppTab.history ||
                          AppTab.resolve ||
                          AppTab.live => null,
                        };
                        if (event is KeyUpEvent ||
                            event.logicalKey != LogicalKeyboardKey.arrowDown ||
                            entry?.context == null) {
                          return KeyEventResult.ignored;
                        }
                        revealFocus(entry!);
                        return KeyEventResult.handled;
                      },
                      child: _televisionHeader(),
                    ),
                  ),
                Expanded(child: pages),
              ],
            ),
          ),
        ),
      },
    );
  }

  Widget _phoneBars(BuildContext context, List<AppTab> tabs) {
    final preferences = widget.store.dockPreferences;
    final extent = NavigationDock.extentOf(context, style: preferences.style);
    return ValueListenableBuilder<bool>(
      valueListenable: preferences.autoHide
          ? _barsShown
          : const AlwaysStoppedAnimation(true),
      child: NavigationDock(
        preferences: preferences,
        frostedSkin: OperationSkin.isFrosted(Theme.of(context)),
        bottomInset: MediaQuery.viewPaddingOf(context).bottom,
        selectedIndex: tabs.indexOf(_tab),
        onSelected: (index) => _tap(tabs[index]),
        destinations: [
          for (final tab in tabs)
            NavigationDestination(
              key: ValueKey('nav-${tab.name}'),
              icon: _badged(tab, Icon(tab.icon)),
              selectedIcon: _badged(tab, Icon(tab.selectedIcon)),
              label: tab.label,
            ),
        ],
      ),
      builder: (context, shown, dock) {
        final safe = MediaQuery.paddingOf(context).bottom;
        final navigation = IgnorePointer(
          ignoring: !shown,
          child: ExcludeFocus(
            excluding: !shown,
            child: ExcludeSemantics(excluding: !shown, child: dock!),
          ),
        );
        return ClipRect(
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: shown ? 0 : 1),
            duration: Motion.of(context, Motion.medium),
            curve: Motion.standard,
            child: Padding(
              padding: EdgeInsets.only(bottom: extent + (shown ? safe : 0)),
              child: DockedPlaybackBar(
                store: widget.store,
                bottomInset: !shown,
              ),
            ),
            builder: (context, hidden, playback) => Stack(
              alignment: Alignment.bottomCenter,
              children: [
                Transform.translate(
                  offset: Offset(0, hidden * extent),
                  child: playback,
                ),
                FractionalTranslation(
                  translation: Offset(0, hidden),
                  child: TickerMode(enabled: hidden < 1, child: navigation),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _badged(AppTab tab, Widget icon) => tab == AppTab.mine
      ? _DownloadBadge(downloads: _downloads!, child: icon)
      : icon;

  Widget _televisionHeader() {
    final isle = OperationSkin.isIsle(Theme.of(context));
    final spacious =
        isle &&
        MediaQuery.sizeOf(context).width >= 900 &&
        MediaQuery.textScalerOf(context).scale(21) < 30;
    final visibleTabs = _tabs;
    final tabs = Row(
      key: _televisionTabs,
      mainAxisSize: MainAxisSize.min,
      spacing: spacious ? 14 : 6,
      children: [
        if (spacious) ...[
          const AppLogo(size: 34),
          Text(
            appName,
            style: Theme.of(
              context,
            ).textTheme.headlineMedium?.copyWith(fontSize: 26),
          ),
          const SizedBox(width: 18),
        ],
        for (final tab in visibleTabs)
          _TelevisionTab(
            key: ValueKey(tab),
            tab: tab,
            selected: tab == _tab,
            autofocus: tab == visibleTabs.first,
            focusNode: _tabFocus[tab.index],
            onTap: () => _select(tab),
          ),
      ],
    );
    final store = widget.store;
    if (!store.canBrowse || store.source.isEmpty) {
      return SizedBox(height: 48, child: tabs);
    }
    final source = SourceSite.byId(store.source);
    return SourceBar(
      source: source.name,
      televisionLeading: tabs,
      onSwitchSource: (anchor) => pickSource(anchor, store),
      onOpenSearch: () => openSearch(context, store, source),
      onSearchSubmitted: (query) =>
          openSearch(context, store, source, query: query),
    );
  }

  Widget _wide(Widget pages) {
    final roomy = MediaQuery.sizeOf(context).width >= 840;
    final expanded = roomy && widget.store.sideBarExpanded;
    return Scaffold(
      body: OperationBackdrop(
        child: Row(
          key: _wideLayout,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _SideBar(
              tabs: _tabs,
              selected: _tab,
              shortcutSelected:
                  _settingsNavigator != null ||
                  _appearanceRoutes[_tab]?.isCurrent == true,
              onShortcut: _openSidebarShortcut,
              expanded: expanded,
              badged: _badged,
              onSelect: _tap,
              onToggle: roomy
                  ? () => widget.store.setSideBarExpanded(
                      !widget.store.sideBarExpanded,
                    )
                  : null,
            ),
            Expanded(
              child: RepaintBoundary(
                child: Builder(
                  builder: (body) => MediaQuery.removePadding(
                    context: body,
                    removeLeft: true,
                    child: Column(
                      children: [
                        Expanded(child: pages),
                        DockedPlaybackBar(
                          store: widget.store,
                          bottomInset: true,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SidebarSettingsRoute extends MaterialPageRoute<void> {
  _SidebarSettingsRoute({required LocalStore store, required this.onClose})
    : super(builder: (_) => SettingsPage(store: store, fromSidebar: true));

  final VoidCallback onClose;

  @override
  void install() {
    super.install();
    addLocalHistoryEntry(LocalHistoryEntry(onRemove: onClose));
  }
}

typedef _SideMetrics = ({
  double width,
  double inset,
  double top,
  double menuGap,
  double spacing,
  double itemHeight,
  double iconSize,
  double labelSize,
  EdgeInsets labelPadding,
});

_SideMetrics _sideMetrics({required bool desktop, required bool expanded}) =>
    desktop
    ? (
        width: expanded ? 240 : 80,
        inset: 12,
        top: 12,
        menuGap: 8,
        spacing: 4,
        itemHeight: 48,
        iconSize: 22,
        labelSize: 14,
        labelPadding: const EdgeInsets.fromLTRB(17, 0, 16, 0),
      )
    : (
        width: expanded ? 232 : 88,
        inset: 16,
        top: 8,
        menuGap: 12,
        spacing: 4,
        itemHeight: 56,
        iconSize: 24,
        labelSize: 15,
        labelPadding: const EdgeInsets.fromLTRB(16, 0, 20, 0),
      );

class _TabFade extends StatelessWidget {
  const _TabFade({required this.selected, required this.child});
  final bool selected;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedOpacity(
    opacity: selected ? 1 : 0,
    duration: selected ? Motion.of(context, Motion.medium) : Duration.zero,
    curve: Motion.enter,
    child: child,
  );
}

class _SideBar extends StatefulWidget {
  const _SideBar({
    required this.tabs,
    required this.selected,
    required this.expanded,
    required this.badged,
    required this.onSelect,
    required this.shortcutSelected,
    required this.onShortcut,
    this.onToggle,
  });
  final List<AppTab> tabs;
  final AppTab selected;
  final bool expanded;
  final Widget Function(AppTab tab, Widget icon) badged;
  final ValueChanged<AppTab> onSelect;
  final bool shortcutSelected;
  final VoidCallback onShortcut;
  final VoidCallback? onToggle;

  @override
  State<_SideBar> createState() => _SideBarState();
}

class _SideBarState extends State<_SideBar> {
  final _content = GlobalKey();
  bool? _desktop;
  bool _roomy = false;

  @override
  Widget build(BuildContext context) {
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    final roomy = widget.onToggle != null;
    final animate = _desktop == desktop && _roomy == roomy;
    _desktop = desktop;
    _roomy = roomy;
    final expanded = widget.expanded;
    final onToggle = widget.onToggle;
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final showShortcut = isle || _windowsSidebar;
    final metrics = isle
        ? (
            width: expanded
                ? (MediaQuery.sizeOf(context).width * .185).clamp(188.0, 235.0)
                : 80.0,
            inset: 12.0,
            top: roomy ? 16.0 : 24.0,
            menuGap: roomy ? 8.0 : 24.0,
            spacing: 5.0,
            itemHeight: desktop ? 46.0 : 52.0,
            iconSize: 22.0,
            labelSize: 16.0,
            labelPadding: const EdgeInsets.only(left: 17, right: 12),
          )
        : _sideMetrics(desktop: desktop, expanded: expanded);
    final items = [
      for (final tab in widget.tabs)
        _SideItem(
          key: ValueKey(tab),
          tab: tab,
          selected:
              tab == widget.selected &&
              !(showShortcut && widget.shortcutSelected),
          expanded: expanded,
          metrics: metrics,
          badged: widget.badged,
          onTap: () => widget.onSelect(tab),
        ),
    ];
    final sidebar = SafeArea(
      key: _content,
      right: false,
      child: AnimatedContainer(
        key: const ValueKey('side-bar'),
        duration: animate
            ? Motion.of(context, expanded ? Motion.long : Motion.medium)
            : Duration.zero,
        curve: expanded ? Motion.enter : Motion.exit,
        width: metrics.width,
        child: showShortcut
            ? LayoutBuilder(
                builder: (context, constraints) {
                  final padding = EdgeInsets.fromLTRB(
                    metrics.inset,
                    metrics.top,
                    metrics.inset,
                    isle ? (roomy ? 18 : 22) : 12,
                  );
                  return SingleChildScrollView(
                    key: PageStorageKey(
                      isle ? 'isle-navigation-rail' : 'navigation-rail',
                    ),
                    primary: false,
                    padding: padding,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        minHeight: (constraints.maxHeight - padding.vertical)
                            .clamp(0.0, double.infinity),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _RailHeader(
                                expanded: expanded,
                                showTitle:
                                    expanded && constraints.maxWidth >= 148,
                                onToggle: onToggle,
                              ),
                              SizedBox(height: metrics.menuGap),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                spacing: metrics.spacing,
                                children: items,
                              ),
                              SizedBox(height: roomy ? 12 : 24),
                            ],
                          ),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Divider(
                                height: 1,
                                color: theme.colorScheme.outlineVariant,
                              ),
                              SizedBox(height: roomy ? 12 : 15),
                              _SideItem(
                                tab: null,
                                selected: widget.shortcutSelected,
                                expanded: expanded,
                                metrics: metrics,
                                badged: widget.badged,
                                onTap: widget.onShortcut,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                },
              )
            : SingleChildScrollView(
                key: const PageStorageKey('navigation-rail'),
                primary: false,
                padding: EdgeInsets.fromLTRB(
                  metrics.inset,
                  metrics.top,
                  metrics.inset,
                  12,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: metrics.spacing,
                  children: [
                    Padding(
                      padding: EdgeInsets.only(bottom: metrics.menuGap),
                      child: _RailHeader(
                        expanded: expanded,
                        onToggle: onToggle,
                      ),
                    ),
                    ...items,
                  ],
                ),
              ),
      ),
    );
    if (isle || OperationSkin.isPictorial(theme)) {
      return Material(
        color: theme.colorScheme.surfaceContainer,
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            border: Border(
              right: BorderSide(
                color: theme.colorScheme.outlineVariant,
                width: 0,
              ),
            ),
          ),
          child: sidebar,
        ),
      );
    }
    return OperationSkin.isFrosted(theme)
        ? FrostedSurface(
            borderRadius: _windowsSidebar
                ? BorderRadius.zero
                : const BorderRadius.horizontal(right: Radius.circular(18)),
            child: sidebar,
          )
        : Material(color: theme.colorScheme.surfaceContainer, child: sidebar);
  }
}

class _RailHeader extends StatelessWidget {
  const _RailHeader({
    required this.expanded,
    required this.onToggle,
    this.showTitle = false,
  });

  final bool expanded;
  final bool showTitle;
  final VoidCallback? onToggle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    final windows = _windowsSidebar;
    final toggle = onToggle;
    final tooltip = expanded ? tr('收起侧栏') : tr('展开侧栏');
    Widget? leading;
    if (windows && toggle != null) {
      leading = FocusRing(
        radius: pictorial
            ? PictorialTheme.controlRadius
            : isle
            ? IsleTheme.thumbnailRadius
            : 22,
        offset: 0,
        child: IconButton(
          key: const ValueKey('side-bar-toggle'),
          tooltip: tooltip,
          onPressed: toggle,
          padding: EdgeInsets.zero,
          style: IconButton.styleFrom(fixedSize: const Size.square(44)),
          icon: const AppLogo(),
        ),
      );
    } else if (windows || isle) {
      leading = const AppLogo();
    } else if (toggle != null) {
      leading = BarButton(
        icon: Icons.menu_rounded,
        tooltip: tooltip,
        onPressed: toggle,
      );
    }
    final icon = SizedBox(width: 56, child: Center(child: leading));
    if (!isle && !(pictorial && windows)) {
      return SizedBox(
        height: 48,
        child: Align(alignment: Alignment.centerLeft, child: icon),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 46,
          child: Row(
            children: [
              icon,
              if (showTitle)
                Expanded(
                  child: Text(
                    appName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: pictorial
                        ? theme.appBarTheme.titleTextStyle
                        : theme.textTheme.titleLarge?.copyWith(fontSize: 22),
                  ),
                ),
            ],
          ),
        ),
        if (!windows && toggle != null)
          Row(
            children: [
              SizedBox(
                width: 56,
                child: Center(
                  child: BarButton(
                    icon: Icons.view_sidebar_outlined,
                    tooltip: tooltip,
                    onPressed: toggle,
                  ),
                ),
              ),
              const Expanded(child: Divider()),
            ],
          ),
      ],
    );
  }
}

class _SideItem extends StatelessWidget {
  const _SideItem({
    super.key,
    required this.tab,
    required this.selected,
    required this.expanded,
    required this.metrics,
    required this.badged,
    required this.onTap,
  });
  final AppTab? tab;
  final bool selected;
  final bool expanded;
  final _SideMetrics metrics;
  final Widget Function(AppTab tab, Widget icon) badged;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    final rectangular = isle || pictorial;
    final radius = pictorial
        ? PictorialTheme.controlRadius
        : isle
        ? IsleTheme.thumbnailRadius
        : metrics.itemHeight / 2;
    final color = selected
        ? (rectangular
              ? colors.onPrimaryContainer
              : colors.onSecondaryContainer)
        : isle
        ? colors.onSurface
        : colors.onSurfaceVariant;
    final target = tab;
    final (name, label, outline, filled) = switch (target) {
      final tab? => (tab.name, tab.label, tab.icon, tab.selectedIcon),
      null when _windowsSidebar => (
        'settings',
        tr('设置'),
        Icons.settings_outlined,
        Icons.settings_rounded,
      ),
      null => (
        'appearance',
        tr('外观'),
        Icons.palette_outlined,
        Icons.palette_rounded,
      ),
    };
    final glyph = ToggleIconSwitcher(
      child: Icon(
        selected ? filled : outline,
        key: ValueKey(selected),
        color: color,
        size: metrics.iconSize,
      ),
    );
    final icon = target == null ? glyph : badged(target, glyph);
    final duration = Motion.of(context, Motion.medium);
    final item = AnimatedContainer(
      duration: duration,
      curve: Motion.standard,
      clipBehavior: Clip.antiAlias,
      decoration: ShapeDecoration(
        shape: rectangular
            ? RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(radius),
              )
            : const StadiumBorder(),
        color: !selected
            ? Colors.transparent
            : rectangular
            ? colors.primaryContainer
            : colors.secondaryContainer,
      ),
      foregroundDecoration: pictorial
          ? BoxDecoration(
              border: Border(
                left: BorderSide(
                  color: selected ? colors.primary : Colors.transparent,
                  width: 3,
                ),
              ),
            )
          : null,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          key: ValueKey('nav-$name'),
          onTap: onTap,
          child: SizedBox(
            height: metrics.itemHeight,
            child: rectangular && !expanded
                ? Align(
                    alignment: Alignment.centerLeft,
                    child: SizedBox(width: 56, child: Center(child: icon)),
                  )
                : Padding(
                    padding: EdgeInsets.only(left: metrics.labelPadding.left),
                    child: Row(
                      children: [
                        icon,
                        SizedBox(width: isle ? 14 : 12),
                        Expanded(
                          child: ExcludeSemantics(
                            excluding: !expanded,
                            child: AnimatedOpacity(
                              opacity: expanded ? 1 : 0,
                              alwaysIncludeSemantics: true,
                              duration: Motion.of(context, Motion.short),
                              curve: expanded
                                  ? const Interval(0.4, 1, curve: Motion.enter)
                                  : Motion.exit,
                              child: AnimatedDefaultTextStyle(
                                duration: duration,
                                curve: Motion.standard,
                                style: theme.textTheme.titleSmall!.copyWith(
                                  fontSize: isle ? 16 : metrics.labelSize,
                                  fontWeight: selected
                                      ? (isle
                                            ? FontWeight.w600
                                            : FontWeight.w700)
                                      : FontWeight.w500,
                                  color: color,
                                ),
                                child: Padding(
                                  padding: EdgeInsets.only(
                                    right: metrics.labelPadding.right,
                                  ),
                                  child: Text(
                                    label,
                                    maxLines: 1,
                                    softWrap: false,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
    return Semantics(
      button: true,
      label: expanded ? null : label,
      selected: selected,
      child: FocusRing(
        radius: radius,
        offset: rectangular ? -3 : 3,
        child: Tooltip(
          message: rectangular || !expanded ? label : '',
          excludeFromSemantics: true,
          child: item,
        ),
      ),
    );
  }
}

class _DownloadBadge extends StatelessWidget {
  const _DownloadBadge({required this.downloads, required this.child});
  final DownloadOverview downloads;
  final Widget child;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: downloads,
    builder: (context, child) {
      final count = downloads.active;
      return Badge(
        isLabelVisible: count > 0,
        label: ToggleIconSwitcher(
          child: Text(
            count > 99 ? '99+' : '$count',
            key: ValueKey(count > 99 ? 100 : count),
          ),
        ),
        child: child,
      );
    },
    child: child,
  );
}

class _TelevisionTab extends StatelessWidget {
  const _TelevisionTab({
    super.key,
    required this.tab,
    required this.selected,
    required this.autofocus,
    required this.focusNode,
    required this.onTap,
  });
  final AppTab tab;
  final bool selected;
  final bool autofocus;
  final FocusNode focusNode;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    final size = pictorial
        ? PictorialTheme.televisionTarget
        : isle
        ? IsleTheme.televisionTarget
        : null;
    return Semantics(
      button: true,
      selected: selected,
      child: FocusPill(
        focusNode: focusNode,
        selected: selected,
        textStyle: theme.textTheme.titleMedium?.copyWith(
          fontSize: isle
              ? 21
              : pictorial
              ? 18
              : 16,
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          color: theme.colorScheme.onSurfaceVariant,
        ),
        child: InkWell(
          key: ValueKey('nav-${tab.name}'),
          focusNode: focusNode,
          autofocus: autofocus,
          focusColor: Colors.transparent,
          onTap: onTap,
          child: Container(
            height: size?.height ?? 40,
            constraints: size == null
                ? null
                : BoxConstraints(minWidth: size.width),
            padding: const EdgeInsets.symmetric(horizontal: 18),
            alignment: Alignment.center,
            child: Text(
              tab.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      ),
    );
  }
}
