import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../drama_feed.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../source_catalog.dart';
import '../../webview_bridge.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../settings/settings_page.dart';
import '../shell/app_shell.dart';
import '../theme/motion.dart';
import '../widgets/drama_grid.dart';
import '../widgets/follow_button.dart';
import '../widgets/focus_ring.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/search_field.dart';
import '../widgets/status_view.dart';

class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    required this.store,
    required this.source,
    this.query = '',
  });
  final LocalStore store;
  final SourceSite source;
  final String query;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  late final _controller = TextEditingController(text: widget.query);
  final _focus = FocusNode();
  late AppRepository _repository;
  late SourceCatalog _catalog;
  DramaFeed? _results;
  String _submitted = '';
  bool _aggregate = false;

  /// 按分组搜索：只用选中分组里的站源。
  bool _groupMode = false;
  String _groupFilter = '';
  int _searchGen = 0;
  bool _aggLoading = false;
  int _aggDone = 0;
  int _aggTotal = 0;
  List<Drama> _aggItems = const [];
  final Map<String, String> _aggErrors = {};
  String _aggSourceFilter = '';
  List<String> _suggestions = const [];
  Timer? _debounce;
  int _suggestion = 0;
  final _shownSuggestions = <Object>{};
  bool _ready = false;

  List<SourceSite> get _searchableSources {
    final list = [
      for (final site in widget.store.sources)
        if (site.onlineSearch && site.id != 'quark') site,
    ];
    if (widget.source.onlineSearch &&
        widget.source.id != 'quark' &&
        !list.any((site) => site.id == widget.source.id)) {
      list.insert(0, widget.source);
    }
    return list;
  }

  /// 全部自定义分组名，按出现顺序。
  List<String> get _groups {
    final names = <String>[];
    for (final site in widget.store.sources) {
      final name = widget.store.sourceGroupOf(site.id).trim();
      if (name.isNotEmpty && !names.contains(name)) names.add(name);
    }
    return names;
  }

  /// 当前分组里可搜索的站源。
  List<SourceSite> get _groupSources {
    if (_groupFilter.isEmpty) return _searchableSources;
    return [
      for (final site in _searchableSources)
        if (widget.store.sourceGroupOf(site.id).trim() == _groupFilter) site,
    ];
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_ready) return;
    _ready = true;
    _repository = AppScope.of(context).repository;
    _catalog = SourceCatalog(_repository, widget.source);
    if (widget.query.trim().isNotEmpty) _submit(widget.query);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _suggestion++;
    _searchGen++;
    unawaited(_repository.cancelSuggestions());
    _results?.dispose();
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _forget(String query) {
    unawaited(HapticFeedback.selectionClick());
    unawaited(widget.store.forgetSearch(query).catchError((Object _) {}));
  }

  void _submit(String text) {
    final query = text.trim();
    if (query.isEmpty) return;
    _controller.text = query;
    _focus.unfocus();
    _debounce?.cancel();
    _suggestion++;
    _searchGen++;
    unawaited(widget.store.rememberSearch(query).catchError((Object _) {}));
    _results?.dispose();
    _results = null;
    if (_aggregate || _groupMode) {
      final sources = _groupMode ? _groupSources : _searchableSources;
      setState(() {
        _submitted = query;
        _suggestions = const [];
        _aggItems = const [];
        _aggErrors.clear();
        _aggSourceFilter = '';
        _aggDone = 0;
        _aggTotal = sources.length;
        _aggLoading = sources.isNotEmpty;
      });
      if (sources.isNotEmpty) {
        unawaited(_runAggregate(query, sources, _searchGen));
      }
      return;
    }
    final results = _results = DramaFeed(
      load: (page, _) => _catalog.search(query, page: page),
    )..addListener(() => setState(() {}));
    unawaited(results.reload());
    setState(() {
      _submitted = query;
      _suggestions = const [];
      _aggLoading = false;
      _aggItems = const [];
      _aggErrors.clear();
      _aggSourceFilter = '';
      _aggDone = 0;
      _aggTotal = 0;
    });
  }

  Future<void> _runAggregate(
    String query,
    List<SourceSite> sources,
    int gen,
  ) async {
    var cursor = 0;
    final seen = <String>{};
    final workerCount = math.min(6, sources.length);
    Future<void> worker() async {
      while (cursor < sources.length) {
        if (!mounted || gen != _searchGen) return;
        final site = sources[cursor++];
        try {
          final page = await _repository.catalog(
            site.id,
            query: query,
            page: 1,
          );
          if (!mounted || gen != _searchGen) return;
          final added = <Drama>[];
          for (final item in page.items) {
            final key = '${item.source}:${item.id}';
            if (seen.add(key)) {
              added.add(item);
            }
          }
          setState(() {
            _aggDone++;
            if (added.isNotEmpty) {
              _aggItems = [..._aggItems, ...added];
            }
          });
        } catch (error) {
          if (!mounted || gen != _searchGen) return;
          setState(() {
            _aggDone++;
            _aggErrors[site.id] = '$error';
          });
        }
      }
    }

    await Future.wait([for (var i = 0; i < workerCount; i++) worker()]);
    if (!mounted || gen != _searchGen) return;
    setState(() => _aggLoading = false);
  }

  void _setGroupMode(bool enabled) {
    if (_groupMode == enabled) return;
    setState(() {
      _groupMode = enabled;
      if (!enabled) _groupFilter = '';
      if (enabled) _aggregate = false;
    });
    if (_submitted.isNotEmpty) _submit(_submitted);
  }

  void _setAggregate(bool aggregate) {
    if (_aggregate == aggregate) return;
    setState(() => _aggregate = aggregate);
    if (_submitted.isNotEmpty) {
      _submit(_submitted);
    }
  }

  void _changed(String text) {
    _debounce?.cancel();
    final query = text.trim();
    final generation = ++_suggestion;
    if (!widget.source.searchSuggestions || query.isEmpty) {
      setState(() => _suggestions = const []);
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 250), () async {
      try {
        final items = await _repository.suggestions(widget.source.id, query);
        if (mounted && generation == _suggestion) {
          setState(() => _suggestions = items);
        }
      } catch (_) {}
    });
  }

  void _open(Drama drama) => openPage<void>(
    context,
    (_) => DetailPage(store: widget.store, drama: drama),
  );

  @override
  Widget build(BuildContext context) {
    final searchable = _searchableSources;
    final canAggregate = searchable.length > 1;
    final grouped = _groupMode && _groupFilter.isNotEmpty;
    final hint = grouped
        ? '在「$_groupFilter」分组 ${_groupSources.length} 个站源中搜索'
        : _aggregate && canAggregate
        ? '在全网 ${searchable.length} 个站源中聚合搜索'
        : '在 ${widget.source.name} 中搜索';
    final field = SearchField(
      hint: hint,
      controller: _controller,
      focusNode: _focus,
      autofocus: widget.query.isEmpty,
      onChanged: _changed,
      onSubmitted: _submit,
      letterKeyboard: widget.store.televisionKeyboard,
      matches: widget.source.searchSuggestions && !_aggregate && !_groupMode
          ? (query) => _repository.suggestions(widget.source.id, query)
          : null,
    );
    final modeBar = canAggregate ? _modeBar(context, searchable.length) : null;
    if (AppScope.of(context).television) {
      return Scaffold(
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                televisionInset,
                27,
                televisionInset,
                0,
              ),
              child: field,
            ),
            if (modeBar != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  televisionInset,
                  10,
                  televisionInset,
                  0,
                ),
                child: modeBar,
              ),
            Expanded(child: FadeSwitcher(child: _body(context))),
          ],
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Padding(padding: const EdgeInsets.only(right: 16), child: field),
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: Column(
          children: [
            if (modeBar != null)
              Padding(
                padding: EdgeInsets.fromLTRB(
                  AppScope.formFactorOf(context) == FormFactor.phone ? 16 : 24,
                  6,
                  AppScope.formFactorOf(context) == FormFactor.phone ? 16 : 24,
                  2,
                ),
                child: modeBar,
              ),
            Expanded(child: FadeSwitcher(child: _body(context))),
          ],
        ),
      ),
    );
  }

  Widget _modeBar(BuildContext context, int total) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    Widget pill(String label, bool selected, VoidCallback onTap) => FocusRing(
      radius: 999,
      child: Material(
        color: selected
            ? colors.primary.withValues(alpha: 0.16)
            : colors.surfaceContainerHigh.withValues(alpha: 0.6),
        shape: StadiumBorder(
          side: BorderSide(
            color: selected
                ? colors.primary.withValues(alpha: 0.55)
                : colors.outlineVariant.withValues(alpha: 0.45),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
            child: Text(
              label,
              style: text.labelLarge?.copyWith(
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? colors.primary : colors.onSurfaceVariant,
              ),
            ),
          ),
        ),
      ),
    );

    final groups = _groups;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            pill('当前站源', !_aggregate && !_groupMode, () {
              _setGroupMode(false);
              _setAggregate(false);
            }),
            const SizedBox(width: 8),
            pill('全网聚合 ($total)', _aggregate && !_groupMode, () {
              _setGroupMode(false);
              _setAggregate(true);
            }),
            if (groups.isNotEmpty) ...[
              const SizedBox(width: 8),
              pill('按分组', _groupMode, () => _setGroupMode(true)),
            ],
          ],
        ),
        if (_groupMode && groups.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: SizedBox(
              height: 34,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: groups.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (_, index) {
                  final name = groups[index];
                  final selected = name == _groupFilter;
                  final colors = Theme.of(context).colorScheme;
                  return ChoiceChip(
                    visualDensity: VisualDensity.compact,
                    label: Text(name),
                    selected: selected,
                    selectedColor: colors.primary.withValues(alpha: 0.16),
                    onSelected: (_) {
                      setState(() => _groupFilter = name);
                      if (_submitted.isNotEmpty) _submit(_submitted);
                    },
                  );
                },
              ),
            ),
          ),
      ],
    );
  }

  Widget _body(BuildContext context) {
    final television = AppScope.of(context).television;
    if (_suggestions.isNotEmpty && _controller.text.trim() != _submitted) {
      return ListView(
        key: const ValueKey('suggest'),
        padding: television
            ? const EdgeInsets.fromLTRB(televisionInset, 8, televisionInset, 27)
            : const EdgeInsets.symmetric(vertical: 8),
        children: [
          for (final (index, item) in _suggestions.indexed)
            EnterOnce(
              key: ValueKey(index),
              id: item,
              played: _shownSuggestions,
              index: index,
              child: TileFocus(
                builder: (focusNode) => ListTile(
                  focusNode: focusNode,
                  leading: const Icon(Icons.search_rounded),
                  title: Text(item),
                  onTap: () => _submit(item),
                ),
              ),
            ),
        ],
      );
    }
    // 分组模式也走聚合结果渲染：两者共用 _aggItems
    if ((_aggregate || _groupMode) && _submitted.isNotEmpty) {
      return _aggregateBody(context);
    }
    final results = _results;
    if (results == null) {
      return KeyedSubtree(
        key: const ValueKey('recent'),
        child: _recent(context),
      );
    }
    if (results.items.isEmpty) {
      if (results.loading) {
        return StatusView.loading(key: ValueKey('loading'), title: tr('正在搜索'));
      }
      if (results.error.isNotEmpty) {
        final isChallenge =
            WebViewBridge.supported &&
            WebViewBridge.isChallengeError(results.error);
        return StatusView(
          key: const ValueKey('error'),
          title: isChallenge ? '需要完成人机验证' : '搜索失败',
          message: results.error,
          icon: isChallenge
              ? Icons.verified_user_outlined
              : Icons.cloud_off_rounded,
          action: isChallenge ? '完成人机验证' : '重试',
          onAction: () async {
            if (isChallenge) {
              final ok = await WebViewBridge.verifySource(
                _repository,
                widget.source.id,
              );
              if (!mounted) return;
              if (ok) {
                results.reload();
              }
              return;
            }
            results.reload();
          },
          secondaryAction: '网络代理',
          onSecondaryAction: () async {
            await openProxySettings(context, widget.store);
            if (mounted) results.reload();
          },
        );
      }
      return StatusView(
        key: const ValueKey('empty'),
        title: tr('没有找到「{0}」', [_submitted]),
        message: tr('换个关键词试试'),
        icon: Icons.search_off_rounded,
      );
    }
    final inset = television
        ? televisionInset
        : AppScope.formFactorOf(context) == FormFactor.phone
        ? 16.0
        : 24.0;
    return ListenableBuilder(
      key: ValueKey(('results', _submitted)),
      listenable: widget.store,
      builder: (context, _) => LayoutBuilder(
        builder: (context, constraints) => AutoLoadMore(
          feed: results,
          child: CustomScrollView(
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  inset,
                  television ? 16 : 8,
                  inset,
                  0,
                ),
                sliver: DramaSliverGrid(
                  width: constraints.maxWidth - inset * 2,
                  items: results.items,
                  watchedOf: (drama) => widget.store.watched(drama.id) != null,
                  autofocus: television,
                  onOpen: _open,
                  onMore: (drama) => quickFollow(context, widget.store, drama),
                ),
              ),
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  inset,
                  8,
                  inset,
                  television ? 27 : 16,
                ),
                sliver: SliverToBoxAdapter(child: FeedFooter(feed: results)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _aggregateBody(BuildContext context) {
    final television = AppScope.of(context).television;
    if (_aggItems.isEmpty) {
      if (_aggLoading) {
        return StatusView.loading(
          key: const ValueKey('agg-loading'),
          title: '正在全网聚合搜索（$_aggDone / $_aggTotal）',
        );
      }
      if (_aggTotal > 0 && _aggErrors.length == _aggTotal) {
        return StatusView(
          key: const ValueKey('agg-error'),
          title: '全网搜索失败',
          message: '所有可搜索站源均请求失败，请检查网络或切换当前站源后重试',
          icon: Icons.cloud_off_rounded,
          action: '重试',
          onAction: () => _submit(_submitted),
        );
      }
      return StatusView(
        key: const ValueKey('agg-empty'),
        title: '没有找到「$_submitted」',
        message: '已搜索 $_aggTotal 个站源，换个关键词试试',
        icon: Icons.search_off_rounded,
      );
    }
    final counts = <String, int>{};
    for (final item in _aggItems) {
      counts[item.source] = (counts[item.source] ?? 0) + 1;
    }
    final sourceOrder = counts.keys.toList()
      ..sort((a, b) => counts[b]!.compareTo(counts[a]!));
    final activeFilter =
        _aggSourceFilter.isNotEmpty && counts.containsKey(_aggSourceFilter)
        ? _aggSourceFilter
        : '';
    final displayed = activeFilter.isEmpty
        ? _aggItems
        : [
            for (final item in _aggItems)
              if (item.source == activeFilter) item,
          ];
    final inset = television
        ? televisionInset
        : AppScope.formFactorOf(context) == FormFactor.phone
        ? 16.0
        : 24.0;
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return LayoutBuilder(
      key: ValueKey(('agg-results', _submitted)),
      builder: (context, constraints) => CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(inset, 8, inset, 4),
              child: Row(
                children: [
                  if (_aggLoading) ...[
                    const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: Text(
                      _aggLoading
                          ? '正在搜索 $_aggDone / $_aggTotal 个站源，已找到 ${_aggItems.length} 条'
                          : '已完成 $_aggDone 个站源搜索，共找到 ${_aggItems.length} 条结果',
                      style: text.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (sourceOrder.length > 1)
            SliverToBoxAdapter(
              child: SizedBox(
                height: 44,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: EdgeInsets.symmetric(horizontal: inset, vertical: 4),
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text('全部 (${_aggItems.length})'),
                        selected: activeFilter.isEmpty,
                        onSelected: (_) =>
                            setState(() => _aggSourceFilter = ''),
                      ),
                    ),
                    for (final sourceId in sourceOrder)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text(
                            '${SourceSite.byId(sourceId).name} (${counts[sourceId]})',
                          ),
                          selected: activeFilter == sourceId,
                          onSelected: (_) =>
                              setState(() => _aggSourceFilter = sourceId),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(inset, 8, inset, television ? 27 : 20),
            sliver: DramaSliverGrid(
              width: constraints.maxWidth - inset * 2,
              items: displayed,
              autofocus: television,
              subtitleOf: (drama) {
                final siteName = SourceSite.byId(drama.source).name;
                if (drama.category.isNotEmpty) {
                  return '$siteName · ${drama.category}';
                }
                if (drama.badge.isNotEmpty) {
                  return '$siteName · ${drama.badge}';
                }
                return siteName;
              },
              onOpen: _open,
              onMore: (drama) => quickFollow(context, widget.store, drama),
            ),
          ),
        ],
      ),
    );
  }

  Widget _recent(BuildContext context) => ListenableBuilder(
    listenable: widget.store,
    builder: (context, _) {
      final recent = widget.store.recentSearches;
      return FadeSwitcher(child: _recentContent(context, recent));
    },
  );

  Widget _recentContent(BuildContext context, List<String> recent) {
    if (recent.isEmpty) {
      final total = _searchableSources.length;
      return StatusView(
        key: const ValueKey('empty'),
        title: _groupMode && _groupFilter.isNotEmpty
            ? '在「$_groupFilter」分组中搜索'
            : _aggregate && total > 1
            ? '在全网 $total 个站源中聚合搜索'
            : '在 ${widget.source.name} 中搜索',
        message: '输入剧名或关键词',
        icon: Icons.search_rounded,
      );
    }
    final theme = Theme.of(context);
    return ListView(
      key: const ValueKey('recent'),
      padding: AppScope.of(context).television
          ? const EdgeInsets.fromLTRB(televisionInset, 8, televisionInset, 27)
          : const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                tr('最近搜索'),
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            FocusRing(
              radius: 999,
              child: TextButton(
                onPressed: () => widget.store.clearRecentSearches().catchError(
                  (Object _) {},
                ),
                child: Text(tr('清空')),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        AnimatedSize(
          duration: Motion.of(context, Motion.medium),
          curve: Motion.enter,
          alignment: Alignment.topLeft,
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final query in recent)
                FocusRing(
                  radius: 8,
                  child: GestureDetector(
                    onLongPress: () => _forget(query),
                    onSecondaryTap: () => _forget(query),
                    child: ActionChip(
                      avatar: const Icon(Icons.history_rounded, size: 16),
                      label: Text(query),
                      onPressed: () => _submit(query),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
