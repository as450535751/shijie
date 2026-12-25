import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../catalog_sort.dart';
import '../../core_bridge.dart';
import '../../download_collections.dart';
import '../downloads/downloaded_drama_page.dart'
    show openDownloadedDramaPlayback;
import '../../drama_details.dart';
import '../../drama_feed.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../source_catalog.dart';
import '../../webview_bridge.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../settings/settings_page.dart';
import '../settings/settings_rows.dart';
import '../shell/app_shell.dart';
import '../theme/motion.dart';
import '../widgets/category_tabs.dart';
import '../widgets/choice_panel.dart';
import '../widgets/drama_grid.dart';
import '../widgets/follow_button.dart';
import '../widgets/focus_ring.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/search_field.dart';
import '../widgets/status_view.dart';

Future<void> openTitleSearch(
  BuildContext context,
  LocalStore store,
  Drama drama, {
  bool alternateSource = true,
  DetailResume? resume,
  bool autoplay = false,
}) => openPage<void>(
  context,
  (_) => SearchPage(
    store: store,
    source: SourceSite.byId(drama.source),
    query: drama.title,
    chooseSource: true,
    startAggregate: alternateSource,
    resume: resume,
    autoplayResult: autoplay,
  ),
);

class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    required this.store,
    required this.source,
    this.query = '',
    this.tag = '',
    this.seed,
    this.startLocal = false,
    this.chooseSource = false,
    this.startAggregate = false,
    this.resume,
    this.autoplayResult = false,
  });
  final LocalStore store;
  final SourceSite source;
  final String query;
  final String tag;
  final Drama? seed;
  final bool startLocal;
  final bool chooseSource;
  final bool startAggregate;
  final DetailResume? resume;
  final bool autoplayResult;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  late final _controller = TextEditingController(
    text: widget.tag.trim().isEmpty ? widget.query : widget.tag.trim(),
  );
  final _focus = FocusNode();
  late AppRepository _repository;
  late SourceSite _source = widget.source;
  late SourceCatalog _catalog;
  DramaFeed? _results;
  String _submitted = '';
  late String _tag = widget.tag.trim();
  String _category = CatalogCategory.all.id;
  late bool _aggregate =
      widget.startAggregate || (widget.chooseSource && !_source.onlineSearch);
  bool _exact = false;
  bool _local = false;
  List<DownloadedDrama> _localDownloads = const [];

  /// 按分组搜索：只用选中分组里的站源。
  bool _groupMode = false;
  String _groupFilter = '';
  int _searchGen = 0;
  bool _aggLoading = false;
  int _aggDone = 0;
  int _aggTotal = 0;
  List<Drama> _aggItems = const [];
  final Map<String, String> _aggErrors = {};
  Completer<void>? _aggregateCancel;
  final _aggNext = <String, int>{};
  final _aggFailedPage = <String, int>{};
  final _aggPending = <String>{};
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
        widget.store.allowsSource(widget.source.id) &&
        !list.any((site) => site.id == widget.source.id)) {
      list.insert(0, widget.source);
    }
    return list;
  }

  String _groupOf(SourceSite site) {
    final custom = widget.store.sourceGroupOf(site.id).trim();
    if (custom.isNotEmpty) return custom;
    final label = site.groupLabel.trim();
    return label.isNotEmpty ? label : site.group.trim();
  }

  List<String> get _groups => _searchableSources
      .map(_groupOf)
      .where((name) => name.isNotEmpty)
      .toSet()
      .toList();

  List<SourceSite> get _groupSources => [
    for (final site in _searchableSources)
      if (_groupFilter.isEmpty || _groupOf(site) == _groupFilter) site,
  ];

  bool _containsTitle(Drama drama) =>
      drama.title.toLowerCase().contains(_submitted.toLowerCase());

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_ready) return;
    _ready = true;
    _repository = AppScope.of(context).repository;
    _catalog = SourceCatalog(_repository, _source);
    if (widget.seed case final seed?) _catalog.remember([seed]);
    if (widget.startLocal || !widget.store.canBrowse) {
      unawaited(_setLocalMode());
    } else if (_tag.isNotEmpty || widget.query.trim().isNotEmpty) {
      _submit(_tag.isNotEmpty ? _tag : widget.query);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _suggestion++;
    _searchGen++;
    unawaited(_repository.cancelSuggestions());
    _cancelAggregate();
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
    if (_tag.isNotEmpty && query != _tag) _tag = '';
    _controller.text = query;
    _focus.unfocus();
    _debounce?.cancel();
    _suggestion++;
    _searchGen++;
    _cancelAggregate();
    if (_tag.isEmpty && !widget.store.playbackPreferences.incognito) {
      unawaited(widget.store.rememberSearch(query).catchError((Object _) {}));
    }
    _results?.dispose();
    _results = null;
    if (_local) {
      setState(() => _submitted = query);
      return;
    }
    if (_aggregate || _groupMode) {
      final cancellation = _aggregateCancel = Completer<void>();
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
        unawaited(
          _runAggregate(query, sources, _searchGen, cancellation.future),
        );
      }
      return;
    }
    _loadResults(query, _category);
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

  void _loadResults(String query, String category) {
    _results?.dispose();
    final catalog = _catalog;
    final tag = _tag;
    late final DramaFeed results;
    results = DramaFeed(
      load: (page, _) => tag.isEmpty
          ? catalog.search(query, page: page, category: category)
          : catalog.searchTag(
              tag,
              page: page,
              isCurrent: () =>
                  mounted && _results == results && widget.store.canBrowse,
            ),
    )..addListener(() => setState(() {}));
    _results = results;
    unawaited(results.reload());
  }

  List<CatalogCategory> get _searchCategories => [
    CatalogCategory.all,
    ..._source.searchCategories,
  ];

  String _categoryLabel(CatalogCategory tab) =>
      tab.id == CatalogCategory.all.id ? tr(tab.name) : tab.name;

  void _selectCategory(String id) {
    if (id == _category) return;
    _category = id;
    if (_submitted.isNotEmpty && !_local && !_aggregate && !_groupMode) {
      _loadResults(_submitted, id);
    }
    setState(() {});
  }

  void _clearTag() {
    setState(() => _tag = '');
    if (_controller.text.trim().isNotEmpty) {
      _submit(_controller.text);
    } else {
      _results?.dispose();
      setState(() {
        _results = null;
        _submitted = '';
      });
    }
  }

  Widget _tagFilter(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            InputChip(
              label: Text(tr('标签：{0}', [_tag])),
              onDeleted: _clearTag,
              deleteButtonTooltipMessage: tr('移除标签筛选'),
            ),
            Text(tr('在 {0} 中查找相同标签', [_source.name])),
          ],
        ),
        if (_catalog.tagSearchLimited)
          Text(
            tr('当前显示已加载内容中的同标签剧集'),
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
      ],
    ),
  );

  void _cancelAggregate() {
    _aggregateCancel?.complete();
    _aggregateCancel = null;
    _aggNext.clear();
    _aggFailedPage.clear();
    _aggPending.clear();
  }

  Future<void> _runAggregate(
    String query,
    List<SourceSite> sources,
    int gen,
    Future<void> cancelled,
  ) async {
    var cursor = 0;
    Future<void> worker() async {
      while (mounted && gen == _searchGen && cursor < sources.length) {
        await _fetchAggregate(sources[cursor++].id, 1, query, gen, cancelled);
        if (mounted && gen == _searchGen) setState(() => _aggDone++);
      }
    }

    await Future.wait([
      for (var i = 0; i < math.min(6, sources.length); i++) worker(),
    ]);
    if (mounted && gen == _searchGen) setState(() => _aggLoading = false);
  }

  Future<void> _fetchAggregate(
    String source,
    int page,
    String query,
    int gen,
    Future<void> cancelled,
  ) async {
    if (!_aggPending.add(source)) return;
    setState(() {});
    try {
      final result = await _repository.searchCatalogPage(
        source,
        query,
        page,
        cancelled,
      );
      if (!mounted || gen != _searchGen) return;
      final seen = {for (final item in _aggItems) (item.source, item.id)};
      final added = [
        for (final item in result.items)
          if (seen.add((item.source, item.id))) item,
      ];
      setState(() {
        _aggItems = [..._aggItems, ...added];
        if (result.warning.isEmpty) {
          _aggErrors.remove(source);
          _aggFailedPage.remove(source);
        } else {
          _aggErrors[source] = result.warning;
          _aggFailedPage[source] = page;
        }
        if (result.hasMore) {
          _aggNext[source] = page + 1;
        } else {
          _aggNext.remove(source);
        }
      });
    } catch (error) {
      if (!mounted || gen != _searchGen) return;
      setState(() {
        _aggErrors[source] = '$error';
        _aggFailedPage[source] = page;
      });
    } finally {
      if (mounted && gen == _searchGen) {
        setState(() => _aggPending.remove(source));
      }
    }
  }

  void _loadAggregatePage(String source) {
    final cancellation = _aggregateCancel;
    final page = _aggFailedPage[source] ?? _aggNext[source];
    if (page != null && cancellation != null) {
      unawaited(
        _fetchAggregate(
          source,
          page,
          _submitted,
          _searchGen,
          cancellation.future,
        ),
      );
    }
  }

  Widget _aggregateActions(String filter) {
    final pageTargets = _aggNext.keys
        .where(
          (id) =>
              (filter.isEmpty || id == filter) &&
              !_aggFailedPage.containsKey(id),
        )
        .toList();
    final failed = _aggFailedPage.keys.where(
      (id) => filter.isEmpty || id == filter,
    );
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      children: [
        for (final source in pageTargets)
          FilledButton.tonal(
            onPressed: _aggPending.contains(source)
                ? null
                : () => _loadAggregatePage(source),
            child: Text(
              _aggPending.contains(source)
                  ? tr('正在加载…')
                  : filter.isNotEmpty || pageTargets.length == 1
                  ? tr('加载更多')
                  : tr('加载更多 · {0}', [SourceSite.byId(source).name]),
            ),
          ),
        for (final source in failed)
          Tooltip(
            message: _aggErrors[source] ?? '',
            child: OutlinedButton(
              onPressed: _aggPending.contains(source)
                  ? null
                  : () => _loadAggregatePage(source),
              child: Text('重试 ${SourceSite.byId(source).name}'),
            ),
          ),
      ],
    );
  }

  void _setOnlineMode({bool aggregate = false, bool group = false}) {
    if (!_local && _aggregate == aggregate && _groupMode == group) return;
    setState(() {
      _local = false;
      _aggregate = aggregate;
      _groupMode = group;
      _groupFilter = group ? (_groups.firstOrNull ?? '') : '';
      _tag = '';
    });
    if (_controller.text.trim().isNotEmpty) _submit(_controller.text);
  }

  void _chooseOnlineSource(SourceSite source) {
    if (!_local && !_aggregate && !_groupMode && _source.id == source.id) {
      return;
    }
    setState(() {
      _source = source;
      _category = CatalogCategory.all.id;
      _local = _aggregate = _groupMode = false;
      _groupFilter = '';
      _tag = '';
    });
    _catalog = SourceCatalog(_repository, _source);
    if (_controller.text.trim().isNotEmpty) _submit(_controller.text);
  }

  Future<void> _setLocalMode() async {
    if (_local) return;
    _debounce?.cancel();
    _searchGen++;
    _suggestion++;
    _cancelAggregate();
    _results?.dispose();
    _results = null;
    setState(() {
      _local = true;
      _tag = '';
      _submitted = _controller.text.trim();
      _suggestions = const [];
      _localDownloads = const [];
    });
    final epoch = widget.store.profileEpoch;
    if (!widget.store.canDownload || !_repository.supportsDownloads) return;
    try {
      final downloads = downloadedDramas(await _repository.downloads());
      if (mounted && _local && epoch == widget.store.profileEpoch) {
        setState(() => _localDownloads = downloads);
      }
    } catch (_) {
      // Favorites and history remain searchable if downloads are unavailable.
    }
  }

  void _changed(String text) {
    _debounce?.cancel();
    final query = text.trim();
    final generation = ++_suggestion;
    if (_local) {
      setState(() => _submitted = query);
      return;
    }
    if (!_source.searchSuggestions || query.isEmpty || query == _tag) {
      setState(() => _suggestions = const []);
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 250), () async {
      try {
        final items = await _repository.suggestions(_source.id, query);
        if (mounted && generation == _suggestion) {
          setState(() => _suggestions = items);
        }
      } catch (_) {}
    });
  }

  void _open(Drama drama) {
    String titleKey(String title) =>
        title.toLowerCase().replaceAll(RegExp(r'\s+'), '');
    final alternate =
        drama.source != widget.source.id &&
        titleKey(drama.title) == titleKey(widget.query);
    openPage<void>(
      context,
      (_) => DetailPage(
        store: widget.store,
        drama: drama,
        initialResume: alternate ? widget.resume : null,
        autoplay: alternate && widget.autoplayResult && !_local,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final searchable = _searchableSources;
    final canAggregate = searchable.length > 1;
    final grouped = _groupMode && _groupFilter.isNotEmpty;
    final hint = _local
        ? '搜索追剧、历史和已下载'
        : grouped
        ? '在「$_groupFilter」分组 ${_groupSources.length} 个站源中搜索'
        : _aggregate && canAggregate
        ? '在全网 ${searchable.length} 个站源中聚合搜索'
        : '在 ${_source.name} 中搜索';
    final field = SearchField(
      hint: hint,
      controller: _controller,
      focusNode: _focus,
      autofocus: _tag.isEmpty && widget.query.isEmpty,
      onChanged: _changed,
      onSubmitted: _submit,
      letterKeyboard: widget.store.televisionKeyboard,
      matches:
          _source.searchSuggestions && !_local && !_aggregate && !_groupMode
          ? (query) => _repository.suggestions(_source.id, query)
          : null,
    );
    final colors = Theme.of(context).colorScheme;
    final wide = widget.store.searchWideLayout;
    final searchBar = Row(
      spacing: 4,
      children: [
        Expanded(child: field),
        IconButton(
          tooltip: tr('宽图布局'),
          isSelected: wide,
          icon: const Icon(Icons.grid_view_rounded, size: 22),
          selectedIcon: const Icon(Icons.view_module_rounded, size: 22),
          style: IconButton.styleFrom(
            foregroundColor: wide ? colors.primary : colors.onSurfaceVariant,
            backgroundColor: wide ? colors.primaryContainer : null,
          ),
          onPressed: () async {
            final next = !widget.store.searchWideLayout;
            await saveSetting(
              context,
              () => widget.store.setSearchWideLayout(next),
            );
            if (mounted) setState(() {});
          },
        ),
        IconButton(
          tooltip: tr('精确搜索'),
          isSelected: _exact,
          icon: const Icon(Icons.filter_alt_outlined, size: 22),
          selectedIcon: const Icon(Icons.filter_alt_rounded, size: 22),
          style: IconButton.styleFrom(
            foregroundColor: _exact ? colors.primary : colors.onSurfaceVariant,
            backgroundColor: _exact ? colors.primaryContainer : null,
          ),
          onPressed: () => setState(() => _exact = !_exact),
        ),
      ],
    );
    final modeBar = _modeBar(context, searchable);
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
              child: searchBar,
            ),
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
        title: Padding(
          padding: const EdgeInsets.only(right: 8),
          child: searchBar,
        ),
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: Column(
          children: [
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

  Widget _modeBar(BuildContext context, List<SourceSite> searchable) {
    final total = searchable.length;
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
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            if (widget.store.canBrowse && widget.chooseSource && total > 0)
              PopupMenuButton<SourceSite>(
                tooltip: tr('选择站源'),
                initialValue: !_local && !_aggregate && !_groupMode
                    ? _source
                    : null,
                onSelected: _chooseOnlineSource,
                itemBuilder: (context) => [
                  for (final site in searchable)
                    PopupMenuItem(value: site, child: Text(site.name)),
                ],
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 7,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        !_local && !_aggregate && !_groupMode
                            ? _source.name
                            : tr('选择站源'),
                      ),
                      const Icon(Icons.arrow_drop_down_rounded, size: 18),
                    ],
                  ),
                ),
              )
            else if (widget.store.canBrowse && !widget.chooseSource)
              pill(
                '当前站源',
                !_local && !_aggregate && !_groupMode,
                _setOnlineMode,
              ),
            if (widget.store.canBrowse && total > 1)
              pill(
                '全网聚合 ($total)',
                !_local && _aggregate,
                () => _setOnlineMode(aggregate: true),
              ),
            if (widget.store.canBrowse && groups.isNotEmpty)
              pill(
                '按分组',
                !_local && _groupMode,
                () => _setOnlineMode(group: true),
              ),
            pill('本地', _local, _setLocalMode),
          ],
        ),
        if (!_local && !_aggregate && !_groupMode && _tag.isNotEmpty)
          _tagFilter(context)
        else if (!_local &&
            !_aggregate &&
            !_groupMode &&
            _source.searchCategories.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: SizedBox(
              height: 34,
              child: CategoryTabs<String>(
                options: [
                  for (final tab in _searchCategories)
                    ChoiceOption(tab.id, _categoryLabel(tab)),
                ],
                selected: _category,
                onSelected: _selectCategory,
              ),
            ),
          ),
        if (!_local && _groupMode && groups.isNotEmpty)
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

  Widget _localBody() => ListenableBuilder(
    key: const ValueKey('local-search'),
    listenable: widget.store,
    builder: (context, _) {
      final favorites = {
        for (final item in widget.store.favorites) item.id: item,
      };
      final history = {
        for (final item in widget.store.history) item.drama.id: item.drama,
      };
      final downloads = {
        if (widget.store.canDownload)
          for (final item in _localDownloads)
            if (widget.store.allowsSource(item.drama.source))
              item.drama.id: item,
      };
      final all = {
        ...favorites,
        ...history,
        for (final item in downloads.values) item.drama.id: item.drama,
      };
      final filtered = all.values
          .where(
            (item) => _exact
                ? _containsTitle(item)
                : matchesTitle(item.title, _submitted),
          )
          .toList();
      if (filtered.isEmpty) {
        return StatusView(
          title: _submitted.isEmpty ? '还没有本地记录' : '没有匹配的本地记录',
          icon: Icons.search_off_rounded,
        );
      }
      return ListView.builder(
        padding: const EdgeInsets.symmetric(vertical: 8),
        itemCount: filtered.length,
        itemBuilder: (context, index) {
          final drama = filtered[index];
          final downloaded = downloads[drama.id];
          final notes = [
            if (favorites.containsKey(drama.id)) '追剧',
            if (history.containsKey(drama.id)) '观看历史',
            if (downloaded != null) '已下载 ${downloaded.episodes.length} 集',
          ];
          return TileFocus(
            builder: (node) => ListTile(
              focusNode: node,
              title: Text(drama.title),
              subtitle: Text(
                [SourceSite.byId(drama.source).name, ...notes].join(' · '),
              ),
              leading: Icon(
                downloaded == null
                    ? Icons.video_library_outlined
                    : Icons.download_done,
              ),
              onTap: downloaded == null
                  ? () => _open(drama)
                  : () => _chooseDownloaded(downloaded),
              trailing: downloaded == null
                  ? null
                  : IconButton(
                      tooltip: '查看剧集详情',
                      onPressed: () => _open(drama),
                      icon: const Icon(Icons.info_outline),
                    ),
            ),
          );
        },
      );
    },
  );

  Future<void> _chooseDownloaded(DownloadedDrama item) async {
    final index = await showDialog<int>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(item.drama.title),
        children: [
          for (final (index, job) in item.episodes.indexed)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, index),
              child: Text('第 ${job.episode.number} 集'),
            ),
        ],
      ),
    );
    if (index != null &&
        mounted &&
        widget.store.canDownload &&
        widget.store.allowsSource(item.drama.source)) {
      await openDownloadedDramaPlayback(context, widget.store, item, index);
    }
  }

  Widget _body(BuildContext context) {
    if (_local) return _localBody();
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
    final items = _exact
        ? results.items.where(_containsTitle).toList()
        : results.items;
    if (items.isEmpty) {
      if (results.loading || results.loadingMore) {
        return StatusView.loading(key: ValueKey('loading'), title: tr('正在搜索'));
      }
      if (results.error.isNotEmpty) {
        final isChallenge =
            WebViewBridge.supported &&
            WebViewBridge.isChallengeError(results.failure, results.error);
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
                _source.id,
                origin: results.failure?.origin ?? '',
              );
              if (!mounted) return;
              if (ok) {
                results.reload(force: true);
              }
              return;
            }
            if (results.hasMore) {
              await results.loadMore();
            } else {
              await results.reload();
            }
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
        title: _tag.isNotEmpty
            ? results.hasMore
                  ? tr('当前页没有匹配标签的剧集')
                  : tr('没有找到标签为「{0}」的剧集', [_tag])
            : results.hasMore
            ? tr('当前页没有匹配结果')
            : tr('没有找到「{0}」', [_submitted]),
        message: _tag.isNotEmpty
            ? tr('尝试其他标签或移除标签筛选')
            : results.hasMore
            ? null
            : tr('换个关键词试试'),
        icon: Icons.search_off_rounded,
        action: results.hasMore ? tr('加载更多') : null,
        onAction: results.hasMore ? results.loadMore : null,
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
        builder: (context, constraints) {
          final manual = _tag.isNotEmpty && _catalog.tagSearchLimited;
          final grid = CustomScrollView(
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
                  items: items,
                  wideCovers: widget.store.searchWideLayout,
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
                sliver: SliverToBoxAdapter(
                  child: manual && results.canLoadMore
                      ? Center(
                          child: TextButton(
                            onPressed: results.loadMore,
                            child: Text(tr('继续查找')),
                          ),
                        )
                      : FeedFooter(feed: results),
                ),
              ),
            ],
          );
          return manual ? grid : AutoLoadMore(feed: results, child: grid);
        },
      ),
    );
  }

  Widget _aggregateBody(BuildContext context) {
    final television = AppScope.of(context).television;
    final items = _exact ? _aggItems.where(_containsTitle).toList() : _aggItems;
    if (items.isEmpty) {
      if (_aggLoading) {
        return StatusView.loading(
          key: const ValueKey('agg-loading'),
          title: '正在全网聚合搜索（$_aggDone / $_aggTotal）',
        );
      }
      if (_aggFailedPage.isNotEmpty || _aggNext.isNotEmpty) {
        return Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _aggFailedPage.isEmpty
                      ? tr('当前页没有匹配结果')
                      : tr('部分站源返回失败，可以单独重试'),
                ),
                const SizedBox(height: 12),
                _aggregateActions(''),
              ],
            ),
          ),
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
    for (final item in items) {
      counts[item.source] = (counts[item.source] ?? 0) + 1;
    }
    final sourceOrder = {
      ...counts.keys,
      ..._aggNext.keys,
      ..._aggFailedPage.keys,
    }.toList()..sort((a, b) => (counts[b] ?? 0).compareTo(counts[a] ?? 0));
    final activeFilter = sourceOrder.contains(_aggSourceFilter)
        ? _aggSourceFilter
        : '';
    final displayed = activeFilter.isEmpty
        ? items
        : items.where((item) => item.source == activeFilter).toList();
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
                          ? '正在搜索 $_aggDone / $_aggTotal 个站源，已找到 ${items.length} 条'
                          : '已完成 $_aggDone 个站源搜索，共找到 ${items.length} 条结果',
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
                        label: Text('全部 (${items.length})'),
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
                            '${SourceSite.byId(sourceId).name} (${counts[sourceId] ?? 0})',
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
              wideCovers: widget.store.searchWideLayout,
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
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(inset, 4, inset, 20),
              child: _aggregateActions(activeFilter),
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
            : '在 ${_source.name} 中搜索',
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
            spacing: 6,
            runSpacing: 2,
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
                      labelPadding: const EdgeInsets.symmetric(horizontal: 4),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 0,
                      ),
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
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
