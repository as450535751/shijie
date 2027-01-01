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
import '../theme/isle_theme.dart';
import '../theme/motion.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../widgets/category_tabs.dart';
import '../widgets/choice_panel.dart';
import '../widgets/drama_grid.dart';
import '../widgets/follow_button.dart';
import '../widgets/focus_ring.dart';
import '../widgets/library_layout.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/search_field.dart';
import '../widgets/status_view.dart';
import 'library_controls.dart';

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
  final _localTitleIndex = TitleSearchIndex();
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
  late final int _profileEpoch;

  bool get _currentProfile =>
      !widget.store.locked && widget.store.profileEpoch == _profileEpoch;
  bool get _canBrowse => _currentProfile && widget.store.canBrowse;
  bool get _canSearchDownloads =>
      _currentProfile &&
      widget.store.canDownload &&
      _repository.supportsDownloads;
  bool _canSearch(String id) => _canBrowse && widget.store.allowsSource(id);
  bool get _onlineAvailable =>
      _aggregate || _groupMode ? _canBrowse : _canSearch(_source.id);

  double _inset(BuildContext context) {
    if (OperationSkin.isPictorial(Theme.of(context))) {
      return LibraryLayout.inset(context);
    }
    return switch (AppScope.formFactorOf(context)) {
      FormFactor.phone =>
        OperationSkin.isIsle(Theme.of(context)) ? IsleTheme.pageInset : 16,
      FormFactor.television => televisionInset,
      FormFactor.pad || FormFactor.window => 24,
    };
  }

  List<SourceSite> get _searchableSources {
    if (!_canBrowse) return const [];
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

  bool Function(Drama) _exactTitleMatcher() {
    final query = _submitted.toLowerCase();
    return (drama) => drama.title.toLowerCase().contains(query);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_ready) return;
    _ready = true;
    _profileEpoch = widget.store.profileEpoch;
    _repository = AppScope.of(context).repository;
    _catalog = SourceCatalog(_repository, _source);
    widget.store.addListener(_storeChanged);
    if (widget.startLocal || !_onlineAvailable) {
      unawaited(_setLocalMode());
    } else if (_tag.isNotEmpty || widget.query.trim().isNotEmpty) {
      _submit(_tag.isNotEmpty ? _tag : widget.query);
    }
  }

  void _storeChanged() {
    if (!_local && _currentProfile && !_onlineAvailable) {
      unawaited(_setLocalMode());
      return;
    }
    setState(() {});
  }

  @override
  void dispose() {
    widget.store.removeListener(_storeChanged);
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
    if (!_currentProfile) return;
    unawaited(HapticFeedback.selectionClick());
    unawaited(widget.store.forgetSearch(query).catchError((Object _) {}));
  }

  void _submit(String text) {
    final query = text.trim();
    if (!_currentProfile || query.isEmpty) return;
    if (!_local && !_onlineAvailable) {
      unawaited(_setLocalMode());
      return;
    }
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
      load: (page, _) async {
        bool active() =>
            mounted && _results == results && _canSearch(catalog.source.id);
        if (!active()) return CatalogPage(const [], page: page);
        return tag.isEmpty
            ? catalog.search(query, page: page, category: category)
            : catalog.searchTag(
                tag,
                seed: widget.seed,
                page: page,
                isCurrent: active,
              );
      },
    )..addListener(() => setState(() {}));
    _results = results;
    unawaited(results.reload());
  }

  List<CatalogCategory> get _searchCategories => [
    CatalogCategory.all,
    ..._source.searchCategories,
  ];

  String _categoryLabel(CatalogCategory tab) => tab.label;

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

  bool _adaptiveControls(ThemeData theme) =>
      OperationSkin.isIsle(theme) || OperationSkin.isPictorial(theme);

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
              label: Text(
                tr('标签：{0}', [_tag]),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              visualDensity: _adaptiveControls(Theme.of(context))
                  ? VisualDensity.standard
                  : null,
              materialTapTargetSize: _adaptiveControls(Theme.of(context))
                  ? MaterialTapTargetSize.padded
                  : null,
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
    if (!_canSearch(source) || !_aggPending.add(source)) return;
    setState(() {});
    try {
      final result = await _repository.searchCatalogPage(
        source,
        query,
        page,
        cancelled,
      );
      if (!mounted || gen != _searchGen || !_canSearch(source)) return;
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
      if (!mounted || gen != _searchGen || !_canSearch(source)) return;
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
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final pageTargets = _aggNext.keys
        .where(
          (id) =>
              _canSearch(id) &&
              (filter.isEmpty || id == filter) &&
              !_aggFailedPage.containsKey(id),
        )
        .toList();
    final failed = _aggFailedPage.keys.where(
      (id) => _canSearch(id) && (filter.isEmpty || id == filter),
    );
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      children: [
        for (final source in pageTargets)
          FilledButton.tonal(
            style: isle ? IsleTheme.tonalButton(theme.colorScheme) : null,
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
              child: Text(tr('重试 {0}', [SourceSite.byId(source).name])),
            ),
          ),
      ],
    );
  }

  void _setOnlineMode({bool aggregate = false, bool group = false}) {
    if (!_canBrowse || (!aggregate && !group && !_canSearch(_source.id))) {
      return;
    }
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
    if (!_canSearch(source.id) ||
        !_searchableSources.any((site) => site.id == source.id)) {
      return;
    }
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
    if (_local || !_currentProfile) return;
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
    if (!_canSearchDownloads) return;
    try {
      final downloads = downloadedDramas(await _repository.downloads());
      if (mounted && _local && _canSearchDownloads) {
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
    if (!_canSearch(_source.id) ||
        !_source.searchSuggestions ||
        query.isEmpty ||
        query == _tag) {
      setState(() => _suggestions = const []);
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 250), () async {
      if (!mounted ||
          _local ||
          generation != _suggestion ||
          !_canSearch(_source.id)) {
        return;
      }
      try {
        final items = await _repository.suggestions(_source.id, query);
        if (mounted && generation == _suggestion && _canSearch(_source.id)) {
          setState(() => _suggestions = items);
        }
      } catch (_) {}
    });
  }

  void _open(Drama drama) {
    if (!_currentProfile ||
        !widget.store.allowsSource(drama.source) ||
        (!_local && !_canBrowse)) {
      return;
    }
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
    if (!_currentProfile) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final pictorial = OperationSkin.isPictorial(theme);
    final adaptive = OperationSkin.isIsle(theme) || pictorial;
    final searchable = _searchableSources;
    final canAggregate = searchable.length > 1;
    final grouped = _groupMode && _groupFilter.isNotEmpty;
    final hint = _local
        ? _canSearchDownloads
              ? tr('搜索追剧、历史和已下载')
              : tr('搜索追剧和历史')
        : grouped
        ? tr('在「{0}」分组 {1} 个站源中搜索', [_groupFilter, _groupSources.length])
        : _aggregate && canAggregate
        ? tr('在全网 {0} 个站源中聚合搜索', [searchable.length])
        : tr('在 {0} 中搜索', [_source.name]);
    final field = SearchField(
      hint: hint,
      height: librarySearchHeight(context),
      controller: _controller,
      focusNode: _focus,
      autofocus: _tag.isEmpty && widget.query.isEmpty,
      onChanged: _changed,
      onSubmitted: _submit,
      letterKeyboard: widget.store.televisionKeyboard,
      matches:
          _source.searchSuggestions && !_local && !_aggregate && !_groupMode
          ? (query) async => _canSearch(_source.id) && !_local
                ? _repository.suggestions(_source.id, query)
                : <String>[]
          : null,
    );
    final colors = theme.colorScheme;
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
            foregroundColor: wide
                ? (adaptive ? colors.onPrimaryContainer : colors.primary)
                : colors.onSurfaceVariant,
            backgroundColor: wide ? colors.primaryContainer : null,
            overlayColor: IsleTheme.overlayInk(theme),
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
            foregroundColor: _exact
                ? (adaptive ? colors.onPrimaryContainer : colors.primary)
                : colors.onSurfaceVariant,
            backgroundColor: _exact ? colors.primaryContainer : null,
            overlayColor: IsleTheme.overlayInk(theme),
          ),
          onPressed: () => setState(() => _exact = !_exact),
        ),
      ],
    );
    final modeBar = _modeBar(context, searchable);
    final television = AppScope.of(context).television;
    final inset = _inset(context);
    final content = LayoutBuilder(
      builder: (context, constraints) => Column(
        children: [
          Container(
            width: double.infinity,
            constraints: BoxConstraints(
              maxHeight: math.max(
                constraints.maxHeight * .5,
                constraints.maxHeight - 128,
              ),
            ),
            decoration: adaptive
                ? BoxDecoration(
                    border: Border(
                      bottom: BorderSide(color: colors.outlineVariant),
                    ),
                  )
                : null,
            child: SingleChildScrollView(
              primary: false,
              padding: EdgeInsets.fromLTRB(
                inset,
                television ? 10 : 6,
                inset,
                adaptive ? 10 : (television ? 0 : 2),
              ),
              child: modeBar,
            ),
          ),
          Expanded(child: FadeSwitcher(child: _body(context))),
        ],
      ),
    );
    if (television) {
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
            Expanded(child: content),
          ],
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: pictorial ? LibraryLayout.toolbarHeight(context) : null,
        titleSpacing: 0,
        title: Padding(
          padding: const EdgeInsets.only(right: 8),
          child: searchBar,
        ),
      ),
      body: SafeArea(top: false, bottom: adaptive, child: content),
    );
  }

  Widget _modeBar(BuildContext context, List<SourceSite> searchable) {
    final total = searchable.length;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    final pictorial = OperationSkin.isPictorial(theme);
    final adaptive = OperationSkin.isIsle(theme) || pictorial;
    final current = !_local && !_aggregate && !_groupMode;
    final height = pictorial
        ? LibraryLayout.tabHeight(
            context,
            AppScope.of(context).television ? 18 : 16,
          )
        : librarySearchHeight(context);
    Widget pill(String label, bool selected, VoidCallback onTap) => adaptive
        ? LibraryChoice(label: label, selected: selected, onSelected: onTap)
        : FocusRing(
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
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 7,
                  ),
                  child: Text(
                    label,
                    style: text.labelLarge?.copyWith(
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: selected
                          ? colors.primary
                          : colors.onSurfaceVariant,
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
          runSpacing: adaptive ? 8 : 4,
          children: [
            if (_canBrowse && widget.chooseSource && total > 0)
              PopupMenuButton<SourceSite>(
                tooltip: tr('选择站源'),
                initialValue: current ? _source : null,
                onSelected: _chooseOnlineSource,
                itemBuilder: (context) => [
                  for (final site in searchable)
                    if (adaptive)
                      CheckedPopupMenuItem(
                        value: site,
                        checked: current && site.id == _source.id,
                        child: Text(site.name),
                      )
                    else
                      PopupMenuItem(value: site, child: Text(site.name)),
                ],
                borderRadius: adaptive
                    ? BorderRadius.circular(
                        pictorial
                            ? PictorialTheme.controlRadius
                            : IsleTheme.thumbnailRadius,
                      )
                    : null,
                child: adaptive
                    ? LibraryChoice.menu(
                        label: current ? _source.name : tr('选择站源'),
                        selected: current,
                      )
                    : Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 7,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Text(
                                current ? _source.name : tr('选择站源'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const Icon(Icons.arrow_drop_down_rounded, size: 18),
                          ],
                        ),
                      ),
              )
            else if (!widget.chooseSource && _canSearch(_source.id))
              pill(tr('当前站源'), current, _setOnlineMode),
            if (_canBrowse && total > 1)
              pill(
                tr('全网聚合 ({0})', [total]),
                !_local && _aggregate,
                () => _setOnlineMode(aggregate: true),
              ),
            if (_canBrowse && groups.isNotEmpty)
              pill(
                tr('按分组'),
                !_local && _groupMode,
                () => _setOnlineMode(group: true),
              ),
            pill(tr('本地'), _local, _setLocalMode),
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
              height: adaptive ? height : 34,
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
              height: adaptive ? _choiceHeight(context) : 34,
              child: ListView.separated(
                key: const PageStorageKey('search-groups'),
                scrollDirection: Axis.horizontal,
                itemCount: groups.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (_, index) {
                  final name = groups[index];
                  final selected = name == _groupFilter;
                  void select() {
                    setState(() => _groupFilter = name);
                    if (_submitted.isNotEmpty) _submit(_submitted);
                  }

                  if (adaptive) {
                    return LibraryChoice(
                      label: name,
                      selected: selected,
                      onSelected: select,
                    );
                  }
                  return ChoiceChip(
                    visualDensity: VisualDensity.compact,
                    label: Text(name),
                    selected: selected,
                    selectedColor: colors.primary.withValues(alpha: 0.16),
                    onSelected: (_) => select(),
                  );
                },
              ),
            ),
          ),
      ],
    );
  }

  double _choiceHeight(BuildContext context) => math.max(
    librarySearchHeight(context),
    MediaQuery.textScalerOf(context).scale(14) * 1.5 + 12,
  );

  Widget _localBody(BuildContext context) {
    final theme = Theme.of(context);
    final adaptive = _adaptiveControls(theme);
    final inset = _inset(context);
    final favorites = {
      for (final item in widget.store.favorites) item.id: item,
    };
    final history = {
      for (final item in widget.store.history) item.drama.id: item.drama,
    };
    final downloads = {
      if (_canSearchDownloads)
        for (final item in _localDownloads)
          if (widget.store.allowsSource(item.drama.source)) item.drama.id: item,
    };
    final all = {
      ...favorites,
      ...history,
      for (final item in downloads.values) item.drama.id: item.drama,
    };
    final matches = _localTitleIndex.matcher(_submitted);
    final filtered = all.values
        .where(_exact ? _exactTitleMatcher() : (item) => matches(item.title))
        .toList();
    if (filtered.isEmpty) {
      return StatusView(
        key: const ValueKey('local-empty'),
        title: _submitted.isEmpty ? tr('还没有本地记录') : tr('没有匹配的本地记录'),
        icon: adaptive && _submitted.isEmpty
            ? Icons.video_library_outlined
            : Icons.search_off_rounded,
      );
    }
    return ListView.builder(
      key: const ValueKey('local-search'),
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: filtered.length,
      itemBuilder: (context, index) {
        final drama = filtered[index];
        final downloaded = downloads[drama.id];
        final notes = [
          if (favorites.containsKey(drama.id)) tr('已追剧'),
          if (history.containsKey(drama.id)) tr('观看记录'),
          if (downloaded != null) tr('已下载 {0} 集', [downloaded.episodes.length]),
        ];
        return TileFocus(
          key: ValueKey(drama.id),
          builder: (node) => ListTile(
            focusNode: node,
            contentPadding: adaptive
                ? EdgeInsets.symmetric(horizontal: inset)
                : null,
            shape: adaptive && index > 0
                ? Border(
                    top: BorderSide(color: theme.colorScheme.outlineVariant),
                  )
                : null,
            title: Text(
              drama.title,
              style: adaptive
                  ? theme.textTheme.bodyLarge?.copyWith(
                      fontWeight: FontWeight.w600,
                    )
                  : null,
            ),
            subtitle: Text(
              [SourceSite.byId(drama.source).name, ...notes].join(' · '),
              style: adaptive ? theme.textTheme.bodySmall : null,
            ),
            leading: Icon(
              downloaded == null
                  ? Icons.video_library_outlined
                  : Icons.download_done,
              color: adaptive ? theme.colorScheme.primary : null,
            ),
            onTap: downloaded == null
                ? () => _open(drama)
                : () => _chooseDownloaded(downloaded),
            trailing: downloaded == null
                ? null
                : IconButton(
                    tooltip: tr('打开剧集详情'),
                    onPressed: () => _open(drama),
                    icon: const Icon(Icons.info_outline),
                  ),
          ),
        );
      },
    );
  }

  Future<void> _chooseDownloaded(DownloadedDrama item) async {
    if (!_canSearchDownloads || !widget.store.allowsSource(item.drama.source)) {
      return;
    }
    final index = await showDialog<int>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(item.drama.title),
        children: [
          for (final (index, job) in item.episodes.indexed)
            if (_adaptiveControls(Theme.of(context)))
              TileFocus(
                builder: (node) => ListTile(
                  focusNode: node,
                  minTileHeight: IsleTheme.televisionTarget.height,
                  title: Text(tr('第 {0} 集', [job.episode.number])),
                  onTap: () => Navigator.pop(context, index),
                ),
              )
            else
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, index),
                child: Text(tr('第 {0} 集', [job.episode.number])),
              ),
        ],
      ),
    );
    if (index != null &&
        mounted &&
        _canSearchDownloads &&
        widget.store.allowsSource(item.drama.source)) {
      await openDownloadedDramaPlayback(context, widget.store, item, index);
    }
  }

  Widget _body(BuildContext context) {
    if (_local) return _localBody(context);
    final theme = Theme.of(context);
    final adaptive = _adaptiveControls(theme);
    final inset = _inset(context);
    final television = AppScope.of(context).television;
    if (_suggestions.isNotEmpty &&
        _canSearch(_source.id) &&
        _controller.text.trim() != _submitted) {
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
                  contentPadding: adaptive && !television
                      ? EdgeInsets.symmetric(horizontal: inset)
                      : null,
                  titleTextStyle: adaptive ? theme.textTheme.bodyLarge : null,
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
        ? results.items.where(_exactTitleMatcher()).toList()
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
          title: isChallenge ? tr('需要完成人机验证') : tr('搜索失败'),
          message: results.error,
          icon: isChallenge
              ? Icons.verified_user_outlined
              : Icons.cloud_off_rounded,
          action: isChallenge ? tr('完成人机验证') : tr('重试'),
          onAction: () async {
            if (!_canSearch(_source.id) || _results != results) return;
            if (isChallenge) {
              final ok = await WebViewBridge.verifySource(
                _repository,
                _source.id,
                origin: results.failure?.origin ?? '',
              );
              if (!mounted || !_canSearch(_source.id) || _results != results) {
                return;
              }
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
          secondaryAction: tr('网络代理'),
          onSecondaryAction: () async {
            await openProxySettings(context, widget.store);
            if (mounted && _results == results && _canSearch(_source.id)) {
              results.reload();
            }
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
    return LayoutBuilder(
      key: ValueKey(('results', _submitted)),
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
    );
  }

  Widget _aggregateBody(BuildContext context) {
    final television = AppScope.of(context).television;
    final theme = Theme.of(context);
    final adaptive = _adaptiveControls(theme);
    final allowed = {for (final site in _searchableSources) site.id};
    final matches = _exactTitleMatcher();
    final items = [
      for (final item in _aggItems)
        if (allowed.contains(item.source) && (!_exact || matches(item))) item,
    ];
    if (items.isEmpty) {
      if (_aggLoading) {
        return StatusView.loading(
          key: const ValueKey('agg-loading'),
          title: tr('正在全网聚合搜索（{0} / {1}）', [_aggDone, _aggTotal]),
        );
      }
      final failed = _aggFailedPage.keys.any(allowed.contains);
      if (failed || _aggNext.keys.any(allowed.contains)) {
        return Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(!failed ? tr('当前页没有匹配结果') : tr('部分站源返回失败，可以单独重试')),
                const SizedBox(height: 12),
                _aggregateActions(''),
              ],
            ),
          ),
        );
      }
      return StatusView(
        key: const ValueKey('agg-empty'),
        title: tr('没有找到「{0}」', [_submitted]),
        message: tr('已搜索 {0} 个站源，换个关键词试试', [_aggTotal]),
        icon: Icons.search_off_rounded,
      );
    }
    final counts = <String, int>{};
    for (final item in items) {
      counts[item.source] = (counts[item.source] ?? 0) + 1;
    }
    final sourceOrder = {
      ...counts.keys,
      ..._aggNext.keys.where(allowed.contains),
      ..._aggFailedPage.keys.where(allowed.contains),
    }.toList()..sort((a, b) => (counts[b] ?? 0).compareTo(counts[a] ?? 0));
    final activeFilter = sourceOrder.contains(_aggSourceFilter)
        ? _aggSourceFilter
        : '';
    final displayed = activeFilter.isEmpty
        ? items
        : items.where((item) => item.source == activeFilter).toList();
    final inset = _inset(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    Widget sourceChip(String id, String label) {
      void select() => setState(() => _aggSourceFilter = id);
      return Padding(
        key: ValueKey(id),
        padding: const EdgeInsets.only(right: 8),
        child: adaptive
            ? LibraryChoice(
                label: label,
                selected: activeFilter == id,
                onSelected: select,
              )
            : ChoiceChip(
                label: Text(label),
                selected: activeFilter == id,
                onSelected: (_) => select(),
              ),
      );
    }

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
                          ? tr('正在搜索 {0} / {1} 个站源，已找到 {2} 条', [
                              _aggDone,
                              _aggTotal,
                              items.length,
                            ])
                          : tr('已完成 {0} 个站源搜索，共找到 {1} 条结果', [
                              _aggDone,
                              items.length,
                            ]),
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
                height: adaptive ? _choiceHeight(context) + 8 : 44,
                child: ListView(
                  key: PageStorageKey(('search-sources', _submitted)),
                  scrollDirection: Axis.horizontal,
                  padding: EdgeInsets.symmetric(horizontal: inset, vertical: 4),
                  children: [
                    sourceChip('', '${tr('全部')} (${items.length})'),
                    for (final sourceId in sourceOrder)
                      sourceChip(
                        sourceId,
                        '${SourceSite.byId(sourceId).name} (${counts[sourceId] ?? 0})',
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

  Widget _recent(BuildContext context) =>
      FadeSwitcher(child: _recentContent(context, widget.store.recentSearches));

  Widget _recentContent(BuildContext context, List<String> recent) {
    if (recent.isEmpty) {
      final total = _searchableSources.length;
      return StatusView(
        key: const ValueKey('empty'),
        title: _groupMode && _groupFilter.isNotEmpty
            ? tr('在「{0}」分组中搜索', [_groupFilter])
            : _aggregate && total > 1
            ? tr('在全网 {0} 个站源中聚合搜索', [total])
            : tr('在 {0} 中搜索', [_source.name]),
        message: tr('输入剧名或关键词'),
        icon: Icons.search_rounded,
      );
    }
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    final adaptive = isle || pictorial;
    final inset = adaptive ? _inset(context) : 16.0;
    return ListView(
      key: const ValueKey('recent'),
      padding: AppScope.of(context).television
          ? const EdgeInsets.fromLTRB(televisionInset, 8, televisionInset, 27)
          : EdgeInsets.fromLTRB(inset, 8, inset, 24),
      children: [
        Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  tr('最近搜索'),
                  style: pictorial
                      ? theme.appBarTheme.titleTextStyle
                      : isle
                      ? theme.textTheme.titleLarge
                      : theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                ),
              ),
            ),
            FocusRing(
              radius: pictorial ? PictorialTheme.controlRadius : 999,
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
            spacing: adaptive ? 8 : 6,
            runSpacing: adaptive ? 6 : 2,
            children: [
              for (final query in recent)
                FocusRing(
                  key: ValueKey(query),
                  radius: pictorial
                      ? PictorialTheme.controlRadius
                      : isle
                      ? IsleTheme.thumbnailRadius
                      : 8,
                  child: GestureDetector(
                    onLongPress: () => _forget(query),
                    onSecondaryTap: () => _forget(query),
                    child: ActionChip(
                      avatar: const Icon(Icons.history_rounded, size: 16),
                      label: Text(
                        query,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      labelPadding: const EdgeInsets.symmetric(horizontal: 4),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 0,
                      ),
                      visualDensity: adaptive
                          ? VisualDensity.standard
                          : VisualDensity.compact,
                      materialTapTargetSize: adaptive
                          ? MaterialTapTargetSize.padded
                          : MaterialTapTargetSize.shrinkWrap,
                      backgroundColor: isle
                          ? theme.colorScheme.surfaceContainerHigh
                          : null,
                      side: isle ? BorderSide.none : null,
                      shape: isle
                          ? RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(
                                IsleTheme.thumbnailRadius,
                              ),
                            )
                          : null,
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
