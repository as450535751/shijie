import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;

import '../../../app_language.dart';
import '../../../core_bridge.dart' show AppRepository;
import '../../../explore_caption.dart';
import '../../../home_panel_feed.dart';
import '../../../home_panel_preferences.dart';
import '../../../local_store.dart';
import '../../../models.dart';
import '../../app_scope.dart';
import '../../detail/detail_access.dart';
import '../../detail/detail_page.dart';
import '../../shell/app_shell.dart';
import '../../theme/operation_skin.dart';
import '../../theme/pictorial_theme.dart';
import '../../widgets/drama_grid.dart';
import '../../widgets/library_layout.dart';
import '../editor/home_card_form.dart' show HomePanelNoSources;
import '../editor/home_card_menu.dart';
import '../editor/home_panel_edits.dart';
import '../editor/home_panel_settings_page.dart';
import '../layouts/home_panel_layout.dart';
import '../layouts/home_panel_title.dart';
import '../paging/home_panel_pager.dart';
import 'home_panel_controller.dart';

part 'home_panel_all_page.dart';
part 'home_panel_section.dart';

class HomePanelPage extends StatelessWidget {
  const HomePanelPage({
    super.key,
    required this.store,
    required this.read,
    required this.update,
  });

  final LocalStore store;
  final HomePanelPreferences Function() read;
  final HomePanelUpdate update;

  @override
  Widget build(BuildContext context) {
    final scope = AppScope.of(context);
    if (scope.television) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        if (!store.canBrowse || !read().enabled) return const SizedBox.shrink();
        return _PanelRoute(
          key: ValueKey((store, store.profileEpoch, scope.repository)),
          home: this,
          repository: scope.repository,
        );
      },
    );
  }
}

class _PanelRoute extends StatefulWidget {
  const _PanelRoute({
    super.key,
    required this.home,
    required this.repository,
    this.allCard,
    this.onInvalidTarget,
  });

  final HomePanelPage home;
  final AppRepository repository;
  final HomePanelCard? allCard;
  final void Function(HomePanelCard, HomePanelResult)? onInvalidTarget;

  @override
  State<_PanelRoute> createState() => _PanelRouteState();
}

class _PanelRouteState extends State<_PanelRoute> with WidgetsBindingObserver {
  late final _store = widget.home.store;
  late final _access = HomePanelAccess(
    profileEpoch: () => _store.profileEpoch,
    canBrowse: () => _store.canBrowse,
    catalogSources: () => _store.catalogSources,
    read: widget.home.read,
  );
  late final HomePanelController _controller;
  final _writer = HomePanelWriter();
  ModalRoute<dynamic>? _route;
  bool _shellVisible = false;
  bool _pushing = false;

  bool get _visible {
    final state = WidgetsBinding.instance.lifecycleState;
    return mounted &&
        !_pushing &&
        _shellVisible &&
        _route?.isCurrent == true &&
        (state == null ||
            state == AppLifecycleState.resumed ||
            state == AppLifecycleState.inactive &&
                defaultTargetPlatform == TargetPlatform.windows);
  }

  @override
  void initState() {
    super.initState();
    _controller = switch (widget.allCard) {
      final card? => HomePanelAllController(
        _access,
        widget.repository,
        () => _visible,
        card,
        onInvalidTarget: widget.onInvalidTarget,
      ),
      null => HomePanelPreviews(_access, widget.repository, () => _visible),
    };
    _controller.addListener(_rebuild);
    _store.addListener(_changed);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    _shellVisible =
        ShellForeground.of(context) && !AppScope.of(context).television;
    _controller.sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => _changed();

  void _changed() {
    _controller.sync();
    _rebuild();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _store.removeListener(_changed);
    _controller.dispose();
    super.dispose();
  }

  Future<void> _open(Widget page, bool Function() allowed) async {
    if (!_controller.active || _writer.saving || !allowed()) return;
    final store = _store;
    _pushing = true;
    _controller.sync();
    try {
      await openPage<void>(
        context,
        (_) =>
            DetailAccess(store: store, allowed: allowed, builder: (_) => page),
      );
    } finally {
      _pushing = false;
      if (mounted) _changed();
    }
  }

  void _settings({bool add = false, HomePanelCard? edit}) {
    if (edit != null && _access.current(edit) == null) return;
    _open(
      HomePanelSettingsPage(
        store: _store,
        read: widget.home.read,
        update: widget.home.update,
        addCard: add,
        editCardId: edit?.id,
      ),
      () => _access.enabled,
    );
  }

  void _all(HomePanelCard card) {
    final previews = _controller as HomePanelPreviews;
    if (!previews.feed.canRead(card) || previews.sourceFor(card) == null) {
      return;
    }
    _open(
      _PanelRoute(
        home: widget.home,
        repository: widget.repository,
        allCard: card,
        onInvalidTarget: previews.invalidate,
      ),
      () => _access.current(card) != null,
    );
  }

  void _detail(HomePanelCard card, Drama item) {
    if (!_controller.canOpen(card, item)) return;
    _open(
      DetailPage(store: _store, drama: item),
      () => _access.source(card) != null,
    );
  }

  Future<void> _act(HomePanelCard card, _Action action) async {
    bool current() => _controller.active && _access.read().unchanged(card);
    if (_writer.saving || !current()) return;
    if (action == _Action.edit) return _settings(edit: card);
    if (action == _Action.delete) {
      final confirmed = await showDialog<bool>(
        context: context,
        useRootNavigator: false,
        builder: (_) => DetailAccess(
          store: _store,
          allowed: () => _access.enabled && _access.read().unchanged(card),
          builder: (dialog) => AlertDialog(
            scrollable: true,
            title: Text(tr('删除这张卡片？')),
            content: Text(tr('删除后无法恢复，站源和分类不受影响。')),
            actions: [
              TextButton(
                autofocus: true,
                onPressed: () => Navigator.pop(dialog, false),
                child: Text(tr('取消')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: Text(tr('删除')),
              ),
            ],
          ),
        ),
      );
      if (confirmed != true || !current()) return;
    }
    try {
      final saved = _writer.apply(
        update: widget.home.update,
        active: () => _controller.active,
        change: (prefs) {
          if (!prefs.enabled || !prefs.unchanged(card)) {
            throw HomePanelEditIssue.changed;
          }
          return switch (action) {
            _Action.hide => prefs.setCardVisible(card, false),
            _Action.delete => prefs.removeCard(card),
            _Action.up || _Action.down => moveHomePanelCard(
              prefs,
              card,
              down: action == _Action.down,
            ),
            _Action.edit => throw HomePanelEditIssue.changed,
          };
        },
      );
      _rebuild();
      await saved;
    } catch (_) {
      if (mounted && _controller.active) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(tr('保存失败，请重试。'))));
      }
    } finally {
      if (mounted) _changed();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_access.enabled) return const SizedBox.shrink();
    final controller = _controller;
    if (controller is HomePanelAllController) {
      final card = _access.current(controller.card);
      if (card == null) return const SizedBox.shrink();
      return _AllPage(
        controller: controller,
        card: card,
        onOpen: (item) => _detail(card, item),
        onEdit: () => _settings(edit: card),
      );
    }
    final theme = Theme.of(context);
    final prefs = _access.read();
    return LibraryLayout(
      context: context,
      child: Material(
        color: OperationSkin.isIsle(theme)
            ? theme.colorScheme.surfaceContainerLowest
            : theme.scaffoldBackgroundColor,
        child: OperationBackdrop(
          child: SafeArea(
            bottom: false,
            child: LayoutBuilder(
              builder: (context, box) => _homeList(context, box, prefs),
            ),
          ),
        ),
      ),
    );
  }

  Widget _homeList(
    BuildContext context,
    BoxConstraints box,
    HomePanelPreferences prefs,
  ) {
    final controller = _controller as HomePanelPreviews;
    final theme = Theme.of(context);
    final pictorial = OperationSkin.isPictorial(theme);
    final cards = prefs.visibleCards.toList();
    final hasSources = homePanelSources(_store.catalogSources).isNotEmpty;
    final enabled = controller.active && !_writer.saving;
    final full = prefs.cards.length >= HomePanelPreferences.maxCards;
    final bottom = math.max(
      ShellBars.bottomInsetOf(context),
      MediaQuery.paddingOf(context).bottom,
    );
    final margin = math.max(0.0, (box.maxWidth - 1120) / 2);
    final inset = margin + LibraryLayout.inset(context);
    Key keyFor(HomePanelCard card) => ValueKey((_access.epoch, card.id));
    final indices = {
      for (final (index, card) in cards.indexed) keyFor(card): index,
    };
    return RefreshIndicator(
      onRefresh: controller.refresh,
      child: CustomScrollView(
        key: PageStorageKey(('home-panel', _access.epoch)),
        primary: true,
        physics: const AlwaysScrollableScrollPhysics(),
        scrollCacheExtent: const ScrollCacheExtent.pixels(160),
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: margin),
              child: LibraryToolbar(
                title: Text(
                  tr('首页'),
                  style: pictorial
                      ? PictorialTheme.heading(LibraryToolbar.titleStyle)
                      : LibraryToolbar.titleStyle,
                ),
                actions: [
                  if (desktopPlatform)
                    IconButton(
                      tooltip: tr('刷新'),
                      onPressed: enabled ? controller.refresh : null,
                      icon: const Icon(Icons.refresh_rounded),
                    ),
                  IconButton(
                    color: pictorial ? theme.colorScheme.primary : null,
                    tooltip: full
                        ? tr('最多可添加 {0} 张卡片，隐藏的卡片也计入上限。', [
                            HomePanelPreferences.maxCards,
                          ])
                        : tr('添加卡片'),
                    onPressed: enabled && hasSources
                        ? () => _settings(add: true)
                        : null,
                    icon: const Icon(Icons.add_rounded),
                  ),
                  TextButton(
                    style: pictorial
                        ? TextButton.styleFrom(
                            foregroundColor: theme.colorScheme.onSurface,
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                          )
                        : null,
                    onPressed: enabled ? _settings : null,
                    child: Text(tr('管理')),
                  ),
                ],
              ),
            ),
          ),
          if (!hasSources)
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(inset, 8, inset, 20),
                child: HomePanelNoSources(store: _store, enabled: enabled),
              ),
            ),
          if (cards.isEmpty && (hasSources || prefs.cards.isNotEmpty))
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(inset, 32, inset, 24),
                child: _empty(first: prefs.cards.isEmpty, enabled: enabled),
              ),
            ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(inset, 4, inset, bottom + 12),
            sliver: SliverList.builder(
              itemCount: cards.length,
              addAutomaticKeepAlives: false,
              findChildIndexCallback: (key) => indices[key],
              itemBuilder: (_, index) {
                final card = cards[index];
                return _Section(
                  key: keyFor(card),
                  card: card,
                  controller: controller,
                  availableHeight: box.maxHeight - bottom,
                  enabled: enabled,
                  number: index + 1,
                  last: index == cards.length - 1,
                  onAll: () => _all(card),
                  onOpen: (item) => _detail(card, item),
                  onAction: (action) => _act(card, action),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _empty({required bool first, required bool enabled}) => Column(
    spacing: 16,
    children: [
      Text(
        first ? tr('选择整个模块或指定分类，再为卡片搭配布局和外观。') : tr('卡片已全部隐藏。点眼睛图标可重新显示。'),
        textAlign: TextAlign.center,
      ),
      FilledButton(
        onPressed: enabled ? () => _settings(add: first) : null,
        child: Text(first ? tr('添加第一张卡片') : tr('管理卡片')),
      ),
    ],
  );
}
