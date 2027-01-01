import 'dart:async';

import 'package:flutter/material.dart';

import '../../../app_language.dart';
import '../../../core_bridge.dart';
import '../../../models.dart';
import '../live_library.dart';

enum LiveSearchSourceStatus { idle, loading, ready, unsupported, failed }

class LiveSearchSource {
  const LiveSearchSource({
    required this.id,
    required this.name,
    this.supportsSearch = true,
  });

  final String id;
  final String name;
  final bool supportsSearch;

  factory LiveSearchSource.fromSite(
    SourceSite site, {
    required bool allowed,
    bool? supportsSearch,
  }) => LiveSearchSource(
    id: site.id,
    name: site.name,
    supportsSearch: allowed && (supportsSearch ?? site.live),
  );

  static List<LiveSearchSource> fromSites(
    Iterable<SourceSite> sites, {
    required bool Function(String source) allowsSource,
    bool Function(SourceSite site)? supportsSearch,
  }) => [
    for (final site in sites)
      if (site.live &&
          site.available &&
          SourceSite.isAvailable(site.id) &&
          allowsSource(site.id) &&
          (supportsSearch?.call(site) ?? true))
        LiveSearchSource(id: site.id, name: site.name, supportsSearch: true),
  ];
}

class LiveSearchScope {
  const LiveSearchScope.allSources() : sourceId = null;

  const LiveSearchScope.source(this.sourceId);

  final String? sourceId;

  bool get isAllSources => sourceId == null;
}

class LiveSearchResult {
  const LiveSearchResult({
    required this.channel,
    required this.sourceName,
    this.local = false,
  });

  final LiveChannel channel;
  final String sourceName;
  final bool local;

  String get key => channel.key;
  LiveRoom get room => channel.room;
}

class LiveSearchSelection {
  const LiveSearchSelection({
    required this.channel,
    required this.sourceName,
    required this.switchableChannels,
  });

  final LiveChannel channel;
  final String sourceName;
  final List<LiveChannel> switchableChannels;
}

class LiveSearchSourceState {
  const LiveSearchSourceState({
    required this.source,
    this.status = LiveSearchSourceStatus.idle,
    this.results = const [],
    this.page = 0,
    this.cursor = '',
    this.hasMore = false,
    this.error = '',
  });

  final LiveSearchSource source;
  final LiveSearchSourceStatus status;
  final List<LiveSearchResult> results;
  final int page;
  final String cursor;
  final bool hasMore;
  final String error;

  bool get loading => status == LiveSearchSourceStatus.loading;
  bool get hasError =>
      status == LiveSearchSourceStatus.failed ||
      status == LiveSearchSourceStatus.unsupported;
}

class LiveSearchState {
  const LiveSearchState({
    this.query = '',
    this.scope = const LiveSearchScope.allSources(),
    this.liveOnly = false,
    this.loading = false,
    this.localResults = const [],
    this.sources = const {},
    this.error = '',
  });

  final String query;
  final LiveSearchScope scope;
  final bool liveOnly;
  final bool loading;
  final List<LiveSearchResult> localResults;
  final Map<String, LiveSearchSourceState> sources;
  final String error;

  Iterable<LiveSearchResult> get results sync* {
    yield* localResults;
    for (final source in sources.values) {
      yield* source.results;
    }
  }

  bool get hasResults => results.isNotEmpty;
}

typedef LiveSearchSourceProvider = Iterable<LiveSearchSource> Function();
typedef LiveSearchLocalProvider = Iterable<LiveChannel> Function();
typedef LiveSearchAllowsSource = bool Function(String source);
typedef LiveSearchCanSearch = bool Function();
typedef LiveSearchProfileEpoch = int Function();

class LiveSearchController extends ChangeNotifier {
  factory LiveSearchController({
    required AppRepository repository,
    required LiveSearchSourceProvider sources,
    required LiveSearchLocalProvider localChannels,
    required LiveSearchAllowsSource allowsSource,
    required LiveSearchProfileEpoch profileEpoch,
    required LiveSearchCanSearch canSearch,
    Duration debounce = const Duration(milliseconds: 350),
    int maxConcurrent = 3,
  }) => LiveSearchController._(
    repository,
    sources,
    localChannels,
    allowsSource,
    profileEpoch,
    canSearch,
    debounce,
    _boundedConcurrency(maxConcurrent),
  );

  LiveSearchController._(
    this._repository,
    this._sources,
    this._localChannels,
    this._allowsSource,
    this._profileEpoch,
    this._canSearch,
    this._debounce,
    this._maxConcurrent,
  );

  static int _boundedConcurrency(int value) => value < 1
      ? 1
      : value > 8
      ? 8
      : value;

  final AppRepository _repository;
  final LiveSearchSourceProvider _sources;
  final LiveSearchLocalProvider _localChannels;
  final LiveSearchAllowsSource _allowsSource;
  final LiveSearchProfileEpoch _profileEpoch;
  final LiveSearchCanSearch _canSearch;
  final Duration _debounce;
  final int _maxConcurrent;
  final _runs = <String, _LiveSearchRun>{};
  final _slotWaiters = <_LiveSearchSlotWaiter>[];
  Timer? _timer;
  LiveSearchState _state = const LiveSearchState();
  String _query = '';
  LiveSearchScope _scope = const LiveSearchScope.allSources();
  bool _liveOnly = false;
  int _generation = 0;
  int? _searchEpoch;
  int _activeRequests = 0;
  bool _disposed = false;

  LiveSearchState get state => _state;

  void setQuery(String value) {
    final query = value.trim();
    if (query == _query) return;
    _query = query;
    _timer?.cancel();
    _invalidate();
    _emit(LiveSearchState(query: query, scope: _scope, liveOnly: _liveOnly));
    if (query.isEmpty) return;
    _timer = Timer(_debounce, () => unawaited(searchNow()));
  }

  void setScope(LiveSearchScope scope) {
    if (scope.sourceId == _scope.sourceId) return;
    _scope = scope;
    _timer?.cancel();
    _invalidate();
    _emit(LiveSearchState(query: _query, scope: scope, liveOnly: _liveOnly));
    if (_query.isNotEmpty) {
      _timer = Timer(_debounce, () => unawaited(searchNow()));
    }
  }

  void setLiveOnly(bool value) {
    if (value == _liveOnly) return;
    _liveOnly = value;
    _timer?.cancel();
    _invalidate();
    _emit(LiveSearchState(query: _query, scope: _scope, liveOnly: value));
    if (_query.isNotEmpty) {
      _timer = Timer(_debounce, () => unawaited(searchNow()));
    }
  }

  Future<void> searchNow() async {
    if (_disposed) return;
    _timer?.cancel();
    final query = _query;
    final generation = ++_generation;
    final epoch = _profileEpoch();
    _searchEpoch = epoch;
    _runs.clear();
    if (query.isEmpty) {
      _emit(LiveSearchState(query: query, scope: _scope, liveOnly: _liveOnly));
      return;
    }
    if (!_canSearch()) {
      _emit(
        LiveSearchState(
          query: query,
          scope: _scope,
          liveOnly: _liveOnly,
          error: tr('当前环境不支持搜索'),
        ),
      );
      return;
    }

    final localResults = _findLocal(query, _scope, _liveOnly);
    final sourceList = _eligibleSources(_scope);
    for (final source in sourceList) {
      _runs[source.id] = _LiveSearchRun(source);
    }
    _emit(
      LiveSearchState(
        query: query,
        scope: _scope,
        liveOnly: _liveOnly,
        loading: sourceList.isNotEmpty,
        localResults: localResults,
        sources: _snapshotSources(),
      ),
    );
    if (sourceList.isEmpty) {
      _emit(
        LiveSearchState(
          query: query,
          scope: _scope,
          liveOnly: _liveOnly,
          localResults: localResults,
          sources: _snapshotSources(),
        ),
      );
      return;
    }

    final queue = List<_LiveSearchRun>.of(_runs.values);
    final workerCount = _maxConcurrent < queue.length
        ? _maxConcurrent
        : queue.length;
    await Future.wait([
      for (var index = 0; index < workerCount; index++)
        _runWorker(queue, generation, epoch, query),
    ]);
    if (!_isCurrent(generation, epoch)) return;
    _emit(
      LiveSearchState(
        query: query,
        scope: _scope,
        liveOnly: _liveOnly,
        localResults: localResults,
        sources: _snapshotSources(),
      ),
    );
  }

  Future<void> retry(String sourceId) async {
    if (_disposed || _query.isEmpty || !_canSearch()) return;
    final epoch = _searchEpoch;
    if (epoch == null || epoch != _profileEpoch()) return;
    final source = _eligibleSources(
      _scope,
    ).where((item) => item.id == sourceId);
    final descriptor = source.firstOrNull;
    if (descriptor == null) return;
    final run = _runs[sourceId] ?? _LiveSearchRun(descriptor);
    run.reset(descriptor);
    _runs[sourceId] = run;
    final generation = _generation;
    _emit(
      LiveSearchState(
        query: _query,
        scope: _scope,
        liveOnly: _liveOnly,
        loading: true,
        localResults: _findLocal(_query, _scope, _liveOnly),
        sources: _snapshotSources(),
      ),
    );
    await _loadPage(run, generation, epoch, _query);
    if (_isCurrent(generation, epoch)) {
      _emit(
        LiveSearchState(
          query: _query,
          scope: _scope,
          liveOnly: _liveOnly,
          localResults: _findLocal(_query, _scope, _liveOnly),
          sources: _snapshotSources(),
        ),
      );
    }
  }

  Future<void> loadMore(String sourceId) async {
    if (_disposed || _query.isEmpty) return;
    final run = _runs[sourceId];
    final epoch = _searchEpoch;
    if (run == null ||
        epoch == null ||
        epoch != _profileEpoch() ||
        !run.hasMore ||
        run.loading ||
        !_allowsSource(sourceId)) {
      return;
    }
    final generation = _generation;
    await _loadPage(run, generation, epoch, _query);
    if (_isCurrent(generation, epoch)) {
      _emit(
        LiveSearchState(
          query: _query,
          scope: _scope,
          liveOnly: _liveOnly,
          localResults: _findLocal(_query, _scope, _liveOnly),
          sources: _snapshotSources(),
        ),
      );
    }
  }

  void cancel() {
    if (_disposed) return;
    _timer?.cancel();
    _invalidate();
    _emit(LiveSearchState(query: _query, scope: _scope, liveOnly: _liveOnly));
  }

  LiveSearchSelection? select(LiveSearchResult result) {
    if (_disposed ||
        !_canSearch() ||
        _searchEpoch != _profileEpoch() ||
        !_allowedChannel(result.channel)) {
      return null;
    }
    final channels = <String, LiveChannel>{};
    for (final item in _state.results) {
      if (_allowedChannel(item.channel)) channels[item.key] = item.channel;
    }
    if (!channels.containsKey(result.key)) return null;
    final selected = channels[result.key]!;
    final selectedResult = _state.results.firstWhere(
      (item) => item.key == result.key,
    );
    return LiveSearchSelection(
      channel: selected,
      sourceName: selectedResult.sourceName,
      switchableChannels: List.unmodifiable(channels.values),
    );
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _timer?.cancel();
    _generation++;
    _runs.clear();
    super.dispose();
  }

  List<LiveSearchSource> _eligibleSources(LiveSearchScope scope) {
    final seen = <String>{};
    return [
      for (final source in _sources())
        if (source.id.isNotEmpty &&
            source.supportsSearch &&
            (scope.isAllSources || scope.sourceId == source.id) &&
            _allowsSource(source.id) &&
            seen.add(source.id))
          source,
    ];
  }

  List<LiveSearchResult> _findLocal(
    String query,
    LiveSearchScope scope,
    bool liveOnly,
  ) {
    if (!scope.isAllSources && scope.sourceId != importedLiveSource) {
      return const [];
    }
    final needle = query.toLowerCase();
    final seen = <String>{};
    return [
      for (final channel in _localChannels())
        if (channel.source == importedLiveSource &&
            _allowedChannel(channel) &&
            (!liveOnly || channel.room.liveStatus == true) &&
            [
              channel.room.name,
              channel.room.nick,
              channel.room.area,
              channel.group,
              channel.sourceName,
            ].any((value) => value.toLowerCase().contains(needle)) &&
            seen.add(channel.key))
          LiveSearchResult(
            channel: channel,
            sourceName: channel.sourceName,
            local: true,
          ),
    ];
  }

  Future<void> _runWorker(
    List<_LiveSearchRun> queue,
    int generation,
    int epoch,
    String query,
  ) async {
    while (queue.isNotEmpty && _isCurrent(generation, epoch)) {
      final run = queue.removeAt(0);
      await _loadPage(run, generation, epoch, query);
    }
  }

  Future<void> _loadPage(
    _LiveSearchRun run,
    int generation,
    int epoch,
    String query,
  ) async {
    if (!_isCurrent(generation, epoch) ||
        !_allowsSource(run.source.id) ||
        run.loading ||
        (run.page > 0 && !run.hasMore)) {
      return;
    }
    run.loading = true;
    run.status = LiveSearchSourceStatus.loading;
    _emit(
      LiveSearchState(
        query: _query,
        scope: _scope,
        liveOnly: _liveOnly,
        loading: true,
        localResults: _findLocal(_query, _scope, _liveOnly),
        sources: _snapshotSources(),
      ),
    );
    final requestPage = run.page + 1;
    final requestCursor = run.cursor;
    final acquired = await _acquireRequestSlot(generation, epoch);
    if (!acquired) return;
    try {
      final page = await _repository.liveDirectory(
        run.source.id,
        query: query,
        page: requestPage,
        cursor: requestCursor,
      );
      if (!_isCurrent(generation, epoch) || !_allowsSource(run.source.id)) {
        return;
      }
      run.loading = false;
      if (!page.supported) {
        run.status = LiveSearchSourceStatus.unsupported;
        run.hasMore = false;
        run.error = tr('此站源不支持直播搜索');
        return;
      }
      final pageKeys = [
        for (final room in page.rooms)
          if (room.id.isNotEmpty) '${run.source.id}:${room.id}',
      ];
      final signature = pageKeys.join('\u0001');
      final repeatedPage = !run.pageSignatures.add(signature);
      final nextCursor = page.nextCursor.trim();
      final repeatedCursor =
          nextCursor.isNotEmpty && !run.cursors.add(nextCursor);
      final added = <LiveSearchResult>[];
      for (final room in page.rooms) {
        final channel = LiveChannel(run.source.id, run.source.name, room);
        if (!_liveOnly || room.liveStatus == true) {
          final result = LiveSearchResult(
            channel: channel,
            sourceName: run.source.name,
          );
          if (run.resultKeys.add(result.key)) added.add(result);
        }
      }
      run.results.addAll(added);
      run.page = requestPage;
      run.cursor = nextCursor;
      run.status = LiveSearchSourceStatus.ready;
      run.error = '';
      run.hasMore =
          page.hasMore &&
          !repeatedPage &&
          !repeatedCursor &&
          page.rooms.isNotEmpty;
    } catch (error) {
      if (!_isCurrent(generation, epoch) || !_allowsSource(run.source.id)) {
        return;
      }
      run.loading = false;
      run.status = LiveSearchSourceStatus.failed;
      run.hasMore = false;
      run.error = _searchError(error);
    } finally {
      _releaseRequestSlot();
      if (_isCurrent(generation, epoch)) {
        run.loading = false;
        _emit(
          LiveSearchState(
            query: _query,
            scope: _scope,
            liveOnly: _liveOnly,
            loading: _runs.values.any((value) => value.loading),
            localResults: _findLocal(_query, _scope, _liveOnly),
            sources: _snapshotSources(),
          ),
        );
      }
    }
  }

  bool _allowedChannel(LiveChannel channel) =>
      channel.source == importedLiveSource || _allowsSource(channel.source);

  String _searchError(Object error) {
    if (error is! AppFailure ||
        RegExp(
          r'://|[\r\n]|(?:authorization|cookie|token|password|signature|api_key)\s*[:=]|bearer\s+',
          caseSensitive: false,
        ).hasMatch(error.message)) {
      return tr('搜索失败');
    }
    return String.fromCharCodes(error.message.runes.take(180));
  }

  bool _isCurrent(int generation, int epoch) {
    if (_disposed || generation != _generation) return false;
    if (epoch != _profileEpoch() || !_canSearch()) {
      _invalidateForContext();
      return false;
    }
    return true;
  }

  void _invalidateForContext() {
    _timer?.cancel();
    _generation++;
    _runs.clear();
    _emit(
      LiveSearchState(
        query: _query,
        scope: _scope,
        liveOnly: _liveOnly,
        error: tr('当前用户已变更，请重试'),
      ),
    );
  }

  void _invalidate() {
    _generation++;
    _searchEpoch = null;
    _runs.clear();
  }

  Future<bool> _acquireRequestSlot(int generation, int epoch) async {
    if (!_slotIsCurrent(generation, epoch)) return false;
    if (_activeRequests < _maxConcurrent) {
      _activeRequests++;
      return true;
    }
    final waiter = _LiveSearchSlotWaiter(generation, epoch);
    _slotWaiters.add(waiter);
    return waiter.completer.future;
  }

  void _releaseRequestSlot() {
    if (_activeRequests > 0) _activeRequests--;
    while (_slotWaiters.isNotEmpty) {
      final waiter = _slotWaiters.removeAt(0);
      if (_slotIsCurrent(waiter.generation, waiter.epoch)) {
        _activeRequests++;
        waiter.completer.complete(true);
        return;
      }
      waiter.completer.complete(false);
    }
  }

  bool _slotIsCurrent(int generation, int epoch) =>
      !_disposed &&
      generation == _generation &&
      epoch == _profileEpoch() &&
      _canSearch();

  Map<String, LiveSearchSourceState> _snapshotSources() => {
    for (final entry in _runs.entries) entry.key: entry.value.snapshot(),
  };

  void _emit(LiveSearchState state) {
    if (_disposed) return;
    _state = state;
    notifyListeners();
  }
}

class _LiveSearchRun {
  _LiveSearchRun(this.source);

  LiveSearchSource source;
  LiveSearchSourceStatus status = LiveSearchSourceStatus.idle;
  final results = <LiveSearchResult>[];
  final resultKeys = <String>{};
  final pageSignatures = <String>{};
  final cursors = <String>{};
  int page = 0;
  String cursor = '';
  bool hasMore = false;
  bool loading = false;
  String error = '';

  void reset(LiveSearchSource descriptor) {
    source = descriptor;
    status = LiveSearchSourceStatus.idle;
    results.clear();
    resultKeys.clear();
    pageSignatures.clear();
    cursors.clear();
    page = 0;
    cursor = '';
    hasMore = false;
    loading = false;
    error = '';
  }

  LiveSearchSourceState snapshot() => LiveSearchSourceState(
    source: source,
    status: status,
    results: List.unmodifiable(results),
    page: page,
    cursor: cursor,
    hasMore: hasMore,
    error: error,
  );
}

class _LiveSearchSlotWaiter {
  _LiveSearchSlotWaiter(this.generation, this.epoch);

  final int generation;
  final int epoch;
  final completer = Completer<bool>();
}

class LiveSearchScopePicker extends StatelessWidget {
  const LiveSearchScopePicker({
    super.key,
    required this.value,
    required this.sources,
    required this.onChanged,
  });

  final LiveSearchScope value;
  final List<LiveSearchSource> sources;
  final ValueChanged<LiveSearchScope> onChanged;

  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
    tooltip: tr('搜索范围'),
    initialValue: value.sourceId ?? '',
    onSelected: (id) => onChanged(
      id.isEmpty
          ? const LiveSearchScope.allSources()
          : LiveSearchScope.source(id),
    ),
    itemBuilder: (_) => [
      PopupMenuItem(value: '', child: Text(tr('全部站源'))),
      for (final source in sources)
        PopupMenuItem(value: source.id, child: Text(source.name)),
    ],
    child: Chip(
      avatar: const Icon(Icons.language_rounded, size: 18),
      label: Text(
        value.isAllSources
            ? tr('全部站源')
            : sources
                      .where((source) => source.id == value.sourceId)
                      .map((source) => source.name)
                      .firstOrNull ??
                  value.sourceId!,
      ),
    ),
  );
}

class LiveSearchResultList extends StatelessWidget {
  const LiveSearchResultList({
    super.key,
    required this.controller,
    required this.onSelected,
  });

  final LiveSearchController controller;
  final ValueChanged<LiveSearchSelection> onSelected;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller,
    builder: (context, _) {
      final state = controller.state;
      if (state.query.isEmpty) return const SizedBox.shrink();
      final children = <Widget>[];
      if (state.localResults.isNotEmpty) {
        children
          ..add(_header(context, tr('导入频道')))
          ..addAll([
            for (final result in state.localResults) _row(context, result),
          ]);
      }
      for (final source in state.sources.values) {
        children.add(_header(context, source.source.name));
        children.addAll([
          for (final result in source.results) _row(context, result),
        ]);
        if (source.status == LiveSearchSourceStatus.unsupported ||
            source.status == LiveSearchSourceStatus.failed) {
          children.add(
            ListTile(
              dense: true,
              title: Text(
                source.error,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
              trailing: TextButton(
                onPressed: () => unawaited(controller.retry(source.source.id)),
                child: Text(tr('重试')),
              ),
            ),
          );
        }
        if (source.loading && source.results.isEmpty) {
          children.add(const LinearProgressIndicator());
        } else if (source.hasMore) {
          children.add(
            TextButton(
              onPressed: source.loading
                  ? null
                  : () => unawaited(controller.loadMore(source.source.id)),
              child: Text(source.loading ? tr('加载中…') : tr('加载更多')),
            ),
          );
        }
      }
      if (children.isEmpty && !state.loading) {
        children.add(
          ListTile(
            leading: const Icon(Icons.search_off_rounded),
            title: Text(state.error.isEmpty ? tr('搜索结果') : state.error),
          ),
        );
      }
      if (state.loading && children.isEmpty) {
        children.add(const LinearProgressIndicator());
      }
      return ListView(shrinkWrap: true, primary: false, children: children);
    },
  );

  Widget _header(BuildContext context, String title) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
    child: Text(
      title,
      style: Theme.of(context).textTheme.labelLarge?.copyWith(
        color: Theme.of(context).colorScheme.primary,
      ),
    ),
  );

  Widget _row(BuildContext context, LiveSearchResult result) => ListTile(
    dense: true,
    leading: Icon(
      result.room.liveStatus == true
          ? Icons.circle
          : Icons.radio_button_unchecked,
      size: 14,
      color: result.room.liveStatus == true
          ? Theme.of(context).colorScheme.error
          : null,
    ),
    title: Text(result.room.name),
    subtitle: Text(
      [
        result.sourceName,
        if (result.room.nick.isNotEmpty) result.room.nick,
        if (result.room.area.isNotEmpty) result.room.area,
      ].join(' · '),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    ),
    onTap: () {
      final selection = controller.select(result);
      if (selection != null) onSelected(selection);
    },
  );
}
