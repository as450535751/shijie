import 'dart:async';

import 'package:file_picker/file_picker.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../explore/custom_action_sheet.dart';
import '../shell/app_shell.dart';
import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../widgets/choice_panel.dart';
import '../widgets/focus_ring.dart';
import '../widgets/status_view.dart';
import 'channels/live_channel_organization.dart';
import 'directory_integration/directory_access.dart';
import 'directory_integration/live_directory_host.dart';
import 'directory_integration/multiview_route.dart';
import 'directory_integration/recording_panel.dart';
import 'live_discovery.dart';
import 'live_image.dart';
import 'live_library.dart';
import 'live_manager.dart';
import 'live_player_page.dart';
import 'schedule/live_schedule_widgets.dart';
import 'search/live_search.dart';

enum _LiveSection { channels, favorites, history }

enum _LiveAction {
  account,
  retryFeatures,
  organize,
  schedule,
  recordings,
  multiview,
  playlistFile,
  playlistUrl,
  guideFile,
  guideUrl,
  manageImports,
  exportImports,
  manageGuide,
  defaultQuality,
}

class LivePage extends StatefulWidget {
  const LivePage({super.key, required this.store});

  final LocalStore store;

  @override
  State<LivePage> createState() => _LivePageState();
}

class _LivePageState extends State<LivePage> {
  late final AppRepository _repository;
  late final LiveDirectoryAccess _access;
  late final LiveDirectorySearch _directorySearch;
  LiveSearchState? _pendingSearch;
  bool _allSources = false;
  String? _favoriteGroup;
  int _opening = 0;
  List<SourceSite> _sources = const [];
  List<LiveCategory> _categories = const [];
  List<LiveRoom> _rooms = const [];
  String _source = '';
  String _category = '';
  bool _loading = true;
  bool _refreshing = false;
  bool _categoriesReady = false;
  bool _loadingCategories = false;
  String _categoryError = '';
  String _error = '';
  int _generation = 0;
  int _sourceGeneration = 0;
  final _categoryBySource = <String, String>{};
  bool _ready = false;
  bool _importing = false;
  bool _searchVisible = false;
  final _searchFocus = FocusNode();
  final _searchButtonFocus = FocusNode();
  final _capabilityErrors = <String, String>{};
  _LiveSection _section = _LiveSection.channels;
  String _query = '';
  final _search = TextEditingController();
  final _scroll = ScrollController(keepScrollOffset: false);
  Timer? _searchDelay;
  bool _remoteSearch = false;
  bool _loadingMore = false;
  bool _hasMore = false;
  bool _liveOnly = false;
  bool _hasRecommendations = false;
  bool _anchorSearch = false;
  bool _hasAnchorSearch = false;
  int _page = 1;
  String _cursor = '';
  final _receivedCursors = <String>{};

  bool get _remoteSource => _source != importedLiveSource;
  bool get _searchingAll =>
      _section == _LiveSection.channels && _allSources && _query.isNotEmpty;
  bool get _current => mounted && _access.current;
  String get _mode => _query.isNotEmpty
      ? (_anchorSearch ? 'anchors' : '')
      : (_category == _recommendedCategory ? 'recommended' : '');
  static const _recommendedCategory = '\u0000recommended';
  static const _lastSourceKey = 'lastSource';
  String get _sourceName =>
      _remoteSource ? SourceSite.byId(_source).name : tr('导入频道');

  @override
  void initState() {
    super.initState();
    _access = LiveDirectoryAccess(widget.store);
    widget.store.addListener(_storeChanged);
    _scroll.addListener(() {
      final position = _scroll.positions.singleOrNull;
      if (!_allSources &&
          position != null &&
          position.pixels > 0 &&
          position.extentAfter < 350) {
        unawaited(_loadMore());
      }
    });
  }

  final _seenChannels = <String, LiveChannel>{};

  List<LiveChannel> _list(String key) => _access.channels(key);

  @override
  void dispose() {
    widget.store.removeListener(_storeChanged);
    if (_ready) _directorySearch.controller.dispose();
    _searchDelay?.cancel();
    _scroll.dispose();
    _search.dispose();
    _searchFocus.dispose();
    _searchButtonFocus.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_ready) return;
    _ready = true;
    _repository = AppScope.of(context).repository;
    _directorySearch = LiveDirectorySearch(_access, _repository);
    _sources = _availableSources();
    final previous = widget.store.liveLibrary[_lastSourceKey];
    _source =
        previous is String &&
            (previous == importedLiveSource ||
                _sources.any((site) => site.id == previous))
        ? previous
        : _sources.firstOrNull?.id ?? importedLiveSource;
    if (_remoteSource) {
      unawaited(_loadCategories());
    } else {
      _loading = false;
    }
    if (_current) unawaited(_refreshStaleGuides());
  }

  List<SourceSite> _availableSources() => [
    for (final site in SourceSite.allValues)
      if (site.live &&
          SourceSite.isAvailable(site.id) &&
          _access.allowsSource(site.id))
        site,
  ];

  Future<void> _refreshStaleGuides() async {
    try {
      await _access.refreshStale(
        active: () => mounted,
        guides: refreshStaleLiveGuides,
        subscriptions: refreshStaleLiveSubscriptions,
      );
      if (_current) setState(() {});
    } catch (_) {}
  }

  void _storeChanged() {
    if (!mounted || !_ready) return;
    if (!_access.current) {
      _generation++;
      _sourceGeneration++;
      _searchDelay?.cancel();
      _directorySearch.controller.setQuery('');
      _pendingSearch = null;
      _seenChannels.clear();
      setState(() {});
      return;
    }
    final next = _availableSources();
    final currentIds = _sources.map((site) => site.id).toList();
    final nextIds = next.map((site) => site.id).toList();
    final changed =
        currentIds.length != nextIds.length ||
        [
          for (var i = 0; i < currentIds.length; i++)
            if (currentIds[i] != nextIds[i]) i,
        ].isNotEmpty;
    if (!changed) return;
    _seenChannels.removeWhere((_, channel) => !_access.allows(channel));
    final restart = _searchingAll && _access.allowsSource(_source);
    if (_searchingAll || !_access.allowsSource(_source)) {
      _clearQuery();
    }
    final nextSource =
        _source == importedLiveSource || next.any((site) => site.id == _source)
        ? _source
        : next.firstOrNull?.id ?? importedLiveSource;
    setState(() => _sources = next);
    if (nextSource != _source) _selectSource(nextSource);
    if (restart) unawaited(_loadRooms());
  }

  void _saveSource(String id) => unawaited(
    _changeLibrary(widget.store.profileEpoch, _lastSourceKey, (_) => id),
  );

  bool get _browsing => _section == _LiveSection.channels && _query.isEmpty;

  Future<void> _loadCategories() async {
    if (!_current || !_remoteSource || !_access.allowsSource(_source)) return;
    final generation = ++_sourceGeneration;
    final source = _source;
    setState(() {
      _loadingCategories = true;
      _categoryError = '';
    });
    try {
      final categories = await _repository.liveCategories(source);
      if (!_current ||
          generation != _sourceGeneration ||
          !_access.allowsSource(source)) {
        return;
      }
      final saved = _categoryBySource[source];
      setState(() {
        _categories = categories;
        _categoriesReady = true;
        _loadingCategories = false;
        _category =
            saved != null &&
                (saved == _recommendedCategory ||
                    _categoryPath(categories, saved).isNotEmpty)
            ? saved
            : _selectableCategories(categories).firstOrNull?.id ?? '';
      });
      if (_category != _recommendedCategory || !_browsing) {
        unawaited(_detectRecommendations(source, generation));
      }
    } catch (failure) {
      if (!_current ||
          generation != _sourceGeneration ||
          !_access.allowsSource(source)) {
        return;
      }
      setState(() {
        _loadingCategories = false;
        _categoryError = liveErrorMessage(failure, tr('无法加载直播分类'));
      });
    }
    if (_browsing) {
      _searchDelay?.cancel();
      await _loadRooms();
    }
  }

  Future<void> _detectRecommendations(String source, int generation) async {
    if (!_current || !_access.allowsSource(source)) return;
    try {
      final page = await _repository.liveDirectory(source, mode: 'recommended');
      if (_current &&
          generation == _sourceGeneration &&
          _access.allowsSource(source)) {
        setState(() {
          _hasRecommendations = page.supported;
          _capabilityErrors.remove('推荐');
        });
      }
    } catch (error) {
      if (_current &&
          generation == _sourceGeneration &&
          _access.allowsSource(source)) {
        setState(
          () => _capabilityErrors['推荐'] = liveErrorMessage(error, tr('无法加载推荐')),
        );
      }
    }
  }

  Future<void> _detectAnchors(
    String source,
    String query,
    int generation,
  ) async {
    if (!_current || _searchingAll || !_access.allowsSource(source)) return;
    try {
      final page = await _repository.liveDirectory(
        source,
        query: query,
        mode: 'anchors',
      );
      if (_current &&
          generation == _generation &&
          _access.allowsSource(source)) {
        setState(() {
          _hasAnchorSearch = page.supported;
          _capabilityErrors.remove('主播搜索');
        });
      }
    } catch (error) {
      if (_current &&
          generation == _generation &&
          _access.allowsSource(source)) {
        setState(
          () => _capabilityErrors['主播搜索'] = liveErrorMessage(
            error,
            tr('暂时无法搜索主播'),
          ),
        );
      }
    }
  }

  Future<LiveDirectoryPage> _requestPage(int page, String cursor) =>
      _repository.liveDirectory(
        _source,
        category: _query.isNotEmpty || _category == _recommendedCategory
            ? ''
            : _category,
        query: _query,
        mode: _mode,
        page: page,
        cursor: cursor,
      );

  Future<void> _refresh() async {
    _searchDelay?.cancel();
    if (_searchingAll) return _directorySearch.controller.searchNow();
    if (_browsing && !_categoriesReady) {
      if (!_loadingCategories) await _loadCategories();
      return;
    }
    await _loadRooms(keepVisible: _rooms.isNotEmpty);
  }

  void _resetPagination() {
    _loadingMore = false;
    _hasMore = false;
    _page = 1;
    _cursor = '';
    _receivedCursors.clear();
  }

  Future<void> _loadRooms({bool keepVisible = false}) async {
    if (!_current ||
        _searchingAll ||
        !_remoteSource ||
        !_access.allowsSource(_source) ||
        _section != _LiveSection.channels) {
      return;
    }
    if (_browsing && !_categoriesReady) return;
    final generation = ++_generation;
    setState(() {
      _loading = !keepVisible;
      _refreshing = keepVisible;
      if (keepVisible) {
        _loadingMore = false;
      } else {
        _rooms = const [];
        _resetPagination();
      }
      _error = '';
    });
    if (_query.isNotEmpty && !_anchorSearch && !_hasAnchorSearch) {
      unawaited(_detectAnchors(_source, _query, generation));
    }
    try {
      final page = await _requestPage(1, '');
      if (!_current ||
          generation != _generation ||
          !_access.allowsSource(_source)) {
        return;
      }
      if (_mode == 'recommended' && !page.supported) {
        _hasRecommendations = false;
        _selectCategory(
          _selectableCategories(_categories).firstOrNull?.id ?? '',
        );
        return;
      }
      final rooms = <String, LiveRoom>{
        for (final room in page.rooms)
          if (room.id.isNotEmpty) room.id: room,
      }.values.toList();
      _rememberRooms(rooms);
      setState(() {
        _rooms = rooms;
        if (_mode == 'recommended') {
          _hasRecommendations = true;
          _capabilityErrors.remove('推荐');
        }
        _remoteSearch = _query.isNotEmpty && page.supported;
        _resetPagination();
        _hasMore = page.hasMore;
        _cursor = page.nextCursor;
        if (_cursor.isNotEmpty) _receivedCursors.add(_cursor);
        _loading = false;
        _refreshing = false;
      });
    } catch (failure) {
      if (!_current ||
          generation != _generation ||
          !_access.allowsSource(_source)) {
        return;
      }
      final message = liveErrorMessage(failure, tr('无法加载直播频道'));
      setState(() {
        _loading = false;
        _refreshing = false;
        if (!keepVisible) _error = message;
      });
      if (keepVisible) _message(message);
    }
  }

  Future<void> _loadMore() async {
    if (!_current ||
        _searchingAll ||
        !_access.allowsSource(_source) ||
        !_hasMore ||
        _loading ||
        _refreshing ||
        _loadingMore ||
        !_remoteSource ||
        _section != _LiveSection.channels ||
        _searchDelay?.isActive == true) {
      return;
    }
    final generation = _generation;
    final pageNumber = _page + 1;
    final cursor = _cursor;
    setState(() => _loadingMore = true);
    try {
      final page = await _requestPage(pageNumber, cursor);
      if (!_current ||
          generation != _generation ||
          !_access.allowsSource(_source)) {
        return;
      }
      final seen = _rooms.map((room) => room.id).toSet();
      final next = page.rooms
          .where((room) => room.id.isNotEmpty && seen.add(room.id))
          .toList();
      _rememberRooms(next);
      setState(() {
        _rooms = [..._rooms, ...next];
        _page = pageNumber;
        _cursor = page.nextCursor;
        final freshCursor =
            page.nextCursor.isNotEmpty && _receivedCursors.add(page.nextCursor);
        _hasMore =
            page.hasMore &&
            (page.nextCursor.isEmpty ? next.isNotEmpty : freshCursor);
      });
    } catch (_) {
      if (_current && generation == _generation) _message(tr('下一页加载失败，请重试'));
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loadingMore = false);
      }
    }
  }

  void _setQuery(String value) {
    final query = value.trim();
    if (!_current || query == _query) return;
    _returnToTop();
    _opening++;
    _searchDelay?.cancel();
    setState(() {
      _query = query;
      _capabilityErrors.remove('主播搜索');
      if (query.isEmpty) _anchorSearch = false;
      if (_remoteSource && _section == _LiveSection.channels) {
        _resetDirectory();
      }
    });
    _updateSearchResults();
    if (!_searchingAll && _remoteSource && _section == _LiveSection.channels) {
      if (query.isEmpty) {
        unawaited(_loadRooms());
      } else {
        _searchDelay = Timer(const Duration(milliseconds: 350), _loadRooms);
      }
    }
  }

  void _clearQuery() {
    _searchDelay?.cancel();
    _directorySearch.controller.setQuery('');
    _pendingSearch = null;
    _search.clear();
    _query = '';
    _allSources = false;
    _anchorSearch = false;
    _capabilityErrors.remove('主播搜索');
    _resetDirectory();
  }

  void _updateSearchResults() {
    final controller = _directorySearch.controller;
    controller
      ..setLiveOnly(_liveOnly)
      ..setQuery(_searchingAll ? _query : '');
    _pendingSearch = _searchingAll ? controller.state : null;
  }

  void _setScope(LiveSearchScope scope) {
    if (!_current) return;
    final id = scope.sourceId;
    if (id != null && !_access.allowsSource(id)) return;
    if (id != null && id != _source) {
      _selectSource(id);
      return;
    }
    if (_allSources == scope.isAllSources) return;
    _returnToTop();
    _searchDelay?.cancel();
    setState(() {
      _allSources = scope.isAllSources;
      _anchorSearch = false;
      _capabilityErrors.remove('主播搜索');
      if (_query.isNotEmpty) _resetDirectory();
    });
    _updateSearchResults();
    if (!_allSources && _query.isNotEmpty) unawaited(_loadRooms());
  }

  void _searchSelected(
    LiveSearchSelection selection, {
    required bool toggleFavorite,
  }) {
    if (!_current || !_searchingAll) return;
    final result = _directorySearch.resolve(selection);
    if (result == null) {
      _message(tr('频道不可用，请检查权限或重新导入'));
      return;
    }
    if (toggleFavorite) {
      unawaited(_toggleFavorite(result.channel));
      return;
    }
    unawaited(_openRoom(result.channel, playlist: result.switchableChannels));
  }

  void _selectSearchMode(bool anchors) {
    if (anchors == _anchorSearch) return;
    _returnToTop();
    _opening++;
    _searchDelay?.cancel();
    setState(() => _anchorSearch = anchors);
    unawaited(_loadRooms());
  }

  void _resetDirectory() {
    _opening++;
    _generation++;
    _rooms = const [];
    _loading = _remoteSource;
    _refreshing = false;
    _remoteSearch = false;
    _error = '';
    _resetPagination();
  }

  void _selectSection(_LiveSection section) {
    if (!_current || section == _section) return;
    _returnToTop();
    setState(() {
      _section = section;
      _searchVisible = false;
      _clearQuery();
    });
    if (section == _LiveSection.channels && _remoteSource) {
      unawaited(_loadRooms());
    }
  }

  LiveChannel _channel(LiveRoom room) =>
      LiveChannel(_source, SourceSite.byId(_source).name, room);

  void _rememberRooms(List<LiveRoom> rooms) {
    for (final room in rooms) {
      final channel = _channel(room);
      _seenChannels[channel.key] = channel;
    }
  }

  void _selectSource(String id) {
    if (!_current || !_access.allowsSource(id)) return;
    _returnToTop();
    _saveSource(id);
    if (id == _source) {
      if (_allSources) _setScope(LiveSearchScope.source(id));
      _selectSection(_LiveSection.channels);
      return;
    }
    _searchDelay?.cancel();
    _directorySearch.controller.setQuery('');
    _pendingSearch = null;
    _sourceGeneration++;
    setState(() {
      if (_section != _LiveSection.channels) _clearQuery();
      _allSources = false;
      _capabilityErrors.clear();
      _hasRecommendations = false;
      _hasAnchorSearch = false;
      _anchorSearch = false;
      _section = _LiveSection.channels;
      _source = id;
      _categories = const [];
      _categoriesReady = false;
      _loadingCategories = false;
      _categoryError = '';
      _category = id == importedLiveSource ? _categoryBySource[id] ?? '' : '';
      _resetDirectory();
    });
    if (_remoteSource) {
      unawaited(_loadCategories());
      if (_query.isNotEmpty) unawaited(_loadRooms());
    }
  }

  void _selectCategory(String id) {
    if (id == _category) return;
    _returnToTop();
    _opening++;
    setState(() {
      _category = id;
      _categoryBySource[_source] = id;
    });
    if (_remoteSource) unawaited(_loadRooms());
  }

  Future<void> _changeLibrary(
    int epoch,
    String key,
    Object Function(Object?) update,
  ) async {
    if (!_current || widget.store.profileEpoch != epoch) return;
    try {
      await widget.store.updateLiveLibrary((data) {
        if (!_current || widget.store.profileEpoch != epoch) return data;
        return {...data, key: update(data[key])};
      });
    } catch (_) {
      if (_current) _message(tr('无法保存直播资料，请重试'));
    }
  }

  Future<void> _recordChannelStarted(LiveChannel channel) async {
    if (!_access.playable(channel)) return;
    try {
      final original = channel.source == importedLiveSource
          ? _list('imports')
                .where(
                  (item) => item.key == channel.key && item.url == channel.url,
                )
                .firstOrNull
          : null;
      await _access.remember(original ?? channel);
    } catch (_) {
      if (_current) _message(tr('无法保存直播资料，请重试'));
    }
  }

  Future<void> _openRoom(
    LiveChannel channel, {
    List<LiveChannel>? playlist,
  }) async {
    if (!_current || ModalRoute.isCurrentOf(context) != true) return;
    if (!_access.playable(channel)) {
      _message(tr('频道不可用，请检查权限或重新导入'));
      return;
    }
    final token = ++_opening;
    String? statusWarning;
    if (channel.source != importedLiveSource) {
      if (!widget.store.allowsSource(channel.source)) return;
      bool? status;
      try {
        status = await _repository
            .liveStatus(channel.source, channel.room.id)
            .timeout(const Duration(seconds: 2));
      } catch (error) {
        statusWarning = tr('开播状态待确认 · {0}', [
          liveErrorMessage(error, tr('状态查询失败')),
        ]);
      }
      if (!mounted ||
          !_access.current ||
          token != _opening ||
          !_access.playable(channel) ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      if (status == false ||
          (statusWarning == null &&
              status == null &&
              channel.room.liveStatus == false)) {
        _message(tr('该主播当前未开播'));
        return;
      }
    }
    if (!mounted) return;
    openPage<void>(
      context,
      (_) => LivePlayerPage(
        store: widget.store,
        profileEpoch: _access.epoch,
        source: channel.source,
        sourceName: channel.sourceName,
        room: channel.room,
        statusWarning: statusWarning,
        channels: (playlist ?? [channel]).where(_access.playable).toList(),
        directMedia: channel.url.isEmpty
            ? null
            : LiveMedia(url: channel.url, headers: channel.headers),
        onChannelStarted: (next) => unawaited(_recordChannelStarted(next)),
      ),
    );
  }

  Future<void> _toggleFavorite(LiveChannel channel) async {
    if (!_current || !_access.allows(channel)) return;
    try {
      final favorite = await _access.toggleFavorite(channel);
      if (!mounted ||
          !_access.current ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      ScaffoldMessenger.of(context)
        ..removeCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(favorite ? tr('已收藏频道') : tr('已取消收藏')),
            duration: const Duration(milliseconds: 1500),
          ),
        );
    } catch (_) {
      if (_current) _message(tr('无法保存直播资料，请重试'));
    }
  }

  Future<Uri?> _promptUrl() =>
      showDialog<Uri>(context: context, builder: (_) => const _LiveUrlDialog());

  Future<void> _multiview({
    LiveChannel? initial,
    Iterable<LiveChannel> visible = const [],
  }) async {
    if (!_current) return;
    _opening++;
    await showDirectoryMultiview(
      context,
      initialChannel: initial,
      channels: [
        ...visible,
        if (_searchingAll)
          for (final result in _directorySearch.controller.state.results)
            if (!result.local) result.channel,
        ..._seenChannels.values,
        ..._list('history'),
        ..._list('favorites'),
        ..._list('imports'),
      ],
    );
  }

  Future<void> _organize() async {
    if (!_current) return;
    await showLiveChannelOrganizationDialog(context, store: _access.manager);
    if (_current) setState(() {});
  }

  Future<void> _import(_LiveAction action) async {
    if (!_current) return;
    if (action == _LiveAction.account) return _openSourceSheet();
    if (action == _LiveAction.retryFeatures) {
      _retryFeatures();
      return;
    }
    if (action == _LiveAction.schedule) return showLiveSchedule(context);
    if (action == _LiveAction.recordings) {
      return showLiveRecordingCenter(context);
    }
    if (action == _LiveAction.multiview) return _multiview();
    if (action == _LiveAction.organize) return _organize();
    if (action == _LiveAction.manageImports) {
      await showLiveImportManager(
        context,
        store: _access.manager,
        onChanged: () {
          if (mounted) setState(() {});
        },
      );
      return;
    }
    if (action == _LiveAction.manageGuide) {
      await showLiveGuideManager(
        context,
        store: _access.manager,
        onChanged: () {
          if (mounted) setState(() {});
        },
      );
      return;
    }
    if (action == _LiveAction.exportImports) {
      try {
        final channels = _list('imports').where(_access.playable).toList();
        if (channels.isEmpty) {
          _message(tr('还没有可导出的导入频道'));
          return;
        }
        final message = await exportLivePlaylistFile(
          channels,
          'shijie-channels.m3u',
        );
        if (_current) _message(message ?? tr('已取消导出'));
      } catch (_) {
        if (_current) _message(tr('导出失败'));
      }
      return;
    }
    if (action == _LiveAction.defaultQuality) {
      await _pickDefaultQuality();
      return;
    }
    if (_importing) return;
    final guide =
        action == _LiveAction.guideFile || action == _LiveAction.guideUrl;
    final remote =
        action == _LiveAction.playlistUrl || action == _LiveAction.guideUrl;
    final epoch = widget.store.profileEpoch;
    final now = DateTime.now();
    setState(() => _importing = true);
    try {
      Uri? base;
      String text;
      Uri? sourceUri;
      String fileName = '';
      if (remote) {
        sourceUri = await _promptUrl();
        if (sourceUri == null || !_current) return;
        final fetched = await fetchLiveImportUri(sourceUri);
        base = fetched.base;
        text = fetched.text;
      } else {
        base = null;
        final file = await FilePicker.pickFile(
          type: FileType.custom,
          allowedExtensions: guide ? ['xml', 'xmltv', 'gz'] : ['m3u', 'm3u8'],
        );
        if (file == null || !_current) return;
        fileName = file.name;
        final length = await file.length();
        if (length == null || length > liveImportLimit) {
          throw FormatException(tr('文件超出大小限制'));
        }
        final bytes = await file.readAsBytes();
        if (bytes.length > liveImportLimit) {
          throw FormatException(tr('文件超出大小限制'));
        }
        text = decodeLiveImport(bytes);
      }
      if (!_current || epoch != widget.store.profileEpoch) return;
      if (guide) {
        final id = remote
            ? liveGuideSourceId(sourceUri.toString())
            : 'guide-file-${now.microsecondsSinceEpoch}';
        final name = remote
            ? (sourceUri!.host.isNotEmpty
                  ? sourceUri.host
                  : sourceUri.toString())
            : fileName;
        final result = await importLiveGuide(
          _access.manager,
          text: text,
          name: name,
          url: remote ? sourceUri.toString() : '',
          id: id,
          now: now,
        );
        if (_current) {
          setState(() {});
          _message(tr('已导入 {0} 条节目', [result.count]));
        }
      } else {
        final channels = parseLivePlaylist(text, base: base);
        if (channels.isEmpty) {
          _message(tr('列表中没有可用的 HTTP 或 HTTPS 频道'));
          return;
        }
        final id = remote
            ? liveSubscriptionId(sourceUri.toString())
            : 'sub-file-${now.microsecondsSinceEpoch}';
        final name = remote
            ? (sourceUri!.host.isNotEmpty
                  ? sourceUri.host
                  : sourceUri.toString())
            : fileName;
        final url = remote ? sourceUri.toString() : '';
        await widget.store.updateLiveLibrary((data) {
          final existing = LiveChannel.read(data['imports']);
          final kept = existing.where((channel) => channel.subscription != id);
          final merged = <String, LiveChannel>{
            for (final channel in kept) channel.key: channel,
            for (final channel in channels)
              channel.key: channel.withSubscription(id),
          };
          final subscriptions = readLiveSubscriptions(data['subscriptions']);
          final record = liveSubscriptionRecord(
            id: id,
            name: name,
            url: url,
            updatedAt: now.millisecondsSinceEpoch,
            count: channels.length,
          );
          final exists = subscriptions.any((item) => item['id'] == id);
          return {
            ...data,
            'imports': [for (final channel in merged.values) channel.toJson()],
            'subscriptions': exists
                ? [
                    for (final item in subscriptions)
                      if (item['id'] == id) record else item,
                  ]
                : [...subscriptions, record],
          };
        });
        if (!_current) return;
        setState(() {
          _section = _LiveSection.channels;
          _searchVisible = false;
          _clearQuery();
        });
        _selectSource(importedLiveSource);
        _message(tr('已读取 {0} 个频道', [channels.length]));
      }
    } catch (_) {
      if (_current) {
        _message(guide ? tr('节目单导入失败，请检查文件或地址') : tr('播放列表导入失败，请检查文件或地址'));
      }
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _pickDefaultQuality() async {
    final epoch = _access.epoch;
    final current = widget.store.liveLibrary['qualityPreference'];
    final selected = current is String ? current : 'auto';
    final picked = await showChoicePanel<String>(
      context: context,
      title: tr('默认清晰度'),
      grid: ChoiceGrid.sources,
      options: [
        ChoiceOption<String>('auto', tr('自动（站源默认）')),
        ChoiceOption<String>('highest', tr('最高可用')),
        ChoiceOption<String>('lowest', tr('最低可用')),
      ],
      selected: selected,
    );
    if (picked == null || !_current) return;
    await _changeLibrary(epoch, 'qualityPreference', (_) => picked);
  }

  void _message(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _openSourceSheet() async {
    final site = _sources.where((item) => item.id == _source).firstOrNull;
    if (site == null) return;
    final epoch = widget.store.profileEpoch;
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheet) {
        final theme = Theme.of(sheet);
        final colors = theme.colorScheme;
        final isle = OperationSkin.isIsle(theme);
        final capabilities = [
          tr('直播'),
          if (site.account) tr('账号登录'),
          if (site.hasCustomAction) site.customActionLabel,
          if (_hasRecommendations) tr('推荐'),
          if (_hasAnchorSearch) tr('主播搜索'),
        ];
        return SafeArea(
          child: OperationSurface(
            color: isle ? colors.surfaceContainer : colors.surfaceContainerHigh,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
              primary: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    site.name,
                    style: isle
                        ? theme.textTheme.titleLarge
                        : theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                  ),
                  if (site.description.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      site.description,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Text(
                    tr('已探测能力'),
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final item in capabilities)
                        Chip(
                          label: Text(item),
                          side: isle ? BorderSide.none : null,
                          backgroundColor: isle
                              ? colors.surfaceContainerHigh
                              : null,
                          visualDensity: VisualDensity.compact,
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    tr('清晰度、弹幕、超级留言与录制支持情况会在播放页按实际取流结果显示。'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 14),
                  if (site.account)
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: () => Navigator.pop(sheet, 'account'),
                        icon: const Icon(Icons.login_rounded, size: 18),
                        label: Text(tr('账号登录 / 管理')),
                      ),
                    ),
                  if (site.account && site.hasCustomAction)
                    const SizedBox(height: 8),
                  if (site.hasCustomAction)
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: () => Navigator.pop(sheet, 'custom'),
                        icon: const Icon(Icons.tune_rounded, size: 18),
                        label: Text(site.customActionLabel),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
    if (!mounted ||
        action == null ||
        widget.store.profileEpoch != epoch ||
        _source != site.id ||
        !widget.store.allowsSource(site.id)) {
      return;
    }
    if (action == 'account') {
      await CustomActionSheet.show(
        context,
        source: site.id,
        title: '${site.name} · ${tr('登录')}',
        account: true,
      );
    } else if (action == 'custom') {
      await CustomActionSheet.show(
        context,
        source: site.id,
        title: '${site.name} · ${site.customActionLabel}',
      );
    }
    if (mounted) setState(() {});
  }

  Widget _sourceLabel(String id, String name) {
    final theme = Theme.of(context);
    if (id != _source) return Text(name);
    return Semantics(
      selected: true,
      child: Row(
        children: [
          Expanded(
            child: Text(
              name,
              style: theme.textTheme.bodyLarge?.copyWith(
                color: theme.colorScheme.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Icon(Icons.check_rounded, size: 20, color: theme.colorScheme.primary),
        ],
      ),
    );
  }

  void _retryFeatures() {
    if (!_current || _searchingAll || _capabilityErrors.isEmpty) return;
    _message(
      _capabilityErrors.entries
          .map((entry) => '${tr(entry.key)} · ${entry.value}')
          .join('\n'),
    );
    if (_capabilityErrors.containsKey('推荐')) {
      unawaited(_detectRecommendations(_source, _sourceGeneration));
    }
    if (_query.isNotEmpty && _capabilityErrors.containsKey('主播搜索')) {
      unawaited(_detectAnchors(_source, _query, _generation));
    }
  }

  void _returnToTop() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final position = _scroll.positions.singleOrNull;
      if (position != null && position.pixels > position.minScrollExtent) {
        position.jumpTo(position.minScrollExtent);
      }
    });
  }

  void _toggleLiveOnly() {
    _returnToTop();
    _opening++;
    setState(() => _liveOnly = !_liveOnly);
    _updateSearchResults();
  }

  void _selectGroup(String? id) {
    _returnToTop();
    _opening++;
    setState(() => _favoriteGroup = id);
  }

  @override
  Widget build(BuildContext context) {
    if (!_access.current) {
      return Scaffold(body: Center(child: Text(tr('当前用户没有此操作权限'))));
    }
    return PopScope(
      canPop: !_searchVisible,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _searchVisible) _closeSearch();
      },
      child: KeyboardControls(
        handles: (event) =>
            event.logicalKey != LogicalKeyboardKey.pageUp &&
            event.logicalKey != LogicalKeyboardKey.pageDown &&
            event.logicalKey != LogicalKeyboardKey.home &&
            event.logicalKey != LogicalKeyboardKey.end,
        child: CallbackShortcuts(
          bindings: {
            if (_searchVisible)
              const SingleActivator(LogicalKeyboardKey.escape): _closeSearch,
            const SingleActivator(LogicalKeyboardKey.keyF, control: true):
                _openSearch,
            const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
                _openSearch,
          },
          child: LayoutBuilder(
            builder: (context, bounds) {
              final safe = MediaQuery.paddingOf(context);
              final width = (bounds.maxWidth - safe.horizontal).clamp(
                0.0,
                bounds.maxWidth,
              );
              final inset = LiveDiscoveryLayout.insetFor(context, width);
              return Scaffold(
                appBar: _header(width, inset),
                body: OperationBackdrop(
                  child: SafeArea(
                    top: false,
                    child: ListenableBuilder(
                      listenable: widget.store,
                      builder: (context, _) => LayoutBuilder(
                        builder: (context, bounds) {
                          final layout = LiveDiscoveryLayout(context, bounds);
                          final toolbar = _toolbar(layout);
                          final directory = _body(
                            layout,
                            layout.scrollTools ? toolbar : null,
                          );
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (bounds.maxHeight >= 2 &&
                                  (_importing ||
                                      (_section == _LiveSection.channels &&
                                          _refreshing)))
                                const LinearProgressIndicator(minHeight: 2),
                              if (!layout.scrollTools) toolbar,
                              Expanded(child: directory),
                            ],
                          );
                        },
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  AppBar _header(double width, double inset) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final colors = theme.colorScheme;
    final back = ModalRoute.of(context)?.impliesAppBarDismissal ?? false;
    final available =
        width - 2 * inset - (back || _searchVisible ? kToolbarHeight : 0);
    final font = MediaQuery.textScalerOf(context).scale(16);
    final roomy = available > 300 + 16 * font;
    final account =
        _remoteSource && !_searchVisible && available > 160 + 7 * font;
    final retry =
        _section == _LiveSection.channels &&
        _capabilityErrors.isNotEmpty &&
        !_searchingAll;
    final height = (font * 1.6 + 22).clamp(kToolbarHeight, 88.0);
    return AppBar(
      centerTitle: false,
      toolbarHeight: height,
      titleSpacing: _searchVisible || back ? 4 : 0,
      actionsPadding: EdgeInsets.only(right: (inset - 8).clamp(0.0, width)),
      titleTextStyle: OperationSkin.isPictorial(theme)
          ? theme.appBarTheme.titleTextStyle
          : (isle && roomy
                    ? theme.textTheme.headlineMedium
                    : theme.textTheme.titleLarge)
                ?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: colors.onSurface,
                ),
      actionsIconTheme: isle ? IconThemeData(color: colors.primary) : null,
      leading: _searchVisible
          ? IconButton(
              tooltip: tr('关闭频道搜索'),
              onPressed: _closeSearch,
              icon: const Icon(Icons.arrow_back_rounded),
            )
          : null,
      title: _searchVisible
          ? _searchBar()
          : Padding(
              padding: EdgeInsets.only(left: back ? 0 : inset),
              child: _sources.isEmpty
                  ? Text(
                      _sourceName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    )
                  : FocusRing(
                      radius: IsleTheme.thumbnailRadius,
                      scale: 1,
                      offset: 0,
                      child: PopupMenuButton<String>(
                        tooltip: tr('选择直播站源'),
                        initialValue: _source,
                        padding: EdgeInsets.zero,
                        onSelected: _selectSource,
                        itemBuilder: (_) => [
                          for (final site in _sources)
                            PopupMenuItem(
                              value: site.id,
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  _sourceLabel(site.id, site.name),
                                  if (site.account || site.hasCustomAction)
                                    Text(
                                      [
                                        if (site.account) tr('支持账号登录'),
                                        if (site.hasCustomAction)
                                          site.customActionLabel,
                                      ].join(' · '),
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(
                                            color: colors.onSurfaceVariant,
                                          ),
                                    ),
                                ],
                              ),
                            ),
                          PopupMenuItem(
                            value: importedLiveSource,
                            child: _sourceLabel(importedLiveSource, tr('导入频道')),
                          ),
                        ],
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            minHeight: kMinInteractiveDimension,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (roomy) ...[
                                Icon(
                                  Icons.sensors_rounded,
                                  color: colors.primary,
                                  size: 30,
                                ),
                                const SizedBox(width: 8),
                              ],
                              Flexible(
                                child: Text(
                                  _sourceName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if (available > 130)
                                const Icon(Icons.expand_more_rounded, size: 22),
                            ],
                          ),
                        ),
                      ),
                    ),
            ),
      actions: [
        if (!_searchVisible)
          if (roomy)
            Tooltip(
              message: tr('搜索直播'),
              child: TextButton.icon(
                focusNode: _searchButtonFocus,
                onPressed: _openSearch,
                icon: const Icon(Icons.search_rounded),
                label: Text(tr('搜索直播')),
              ),
            )
          else
            IconButton(
              focusNode: _searchButtonFocus,
              tooltip: tr('搜索直播'),
              onPressed: _openSearch,
              icon: const Icon(Icons.search_rounded),
            ),
        if (retry && roomy)
          IconButton(
            tooltip: tr('重试直播功能探测'),
            icon: const Icon(Icons.info_outline),
            onPressed: _retryFeatures,
          ),
        if (account)
          IconButton(
            tooltip: tr('直播站源与账号'),
            icon: const Icon(Icons.manage_accounts_outlined),
            onPressed: _openSourceSheet,
          ),
        _managementMenu(
          account: _remoteSource && !account,
          retry: retry && !roomy,
        ),
      ],
    );
  }

  Widget _managementMenu({required bool account, required bool retry}) {
    final service = LiveDirectoryHost.maybeOf(context);
    return FocusRing(
      radius: IsleTheme.thumbnailRadius,
      offset: 0,
      child: PopupMenuButton<_LiveAction>(
        enabled: !_importing,
        tooltip: tr('直播管理与导入'),
        icon: Badge(
          isLabelVisible: retry,
          child: const Icon(Icons.more_horiz_rounded),
        ),
        onSelected: _import,
        itemBuilder: (_) => [
          if (retry)
            PopupMenuItem(
              value: _LiveAction.retryFeatures,
              child: Text(tr('重试直播功能探测')),
            ),
          if (account)
            PopupMenuItem(
              value: _LiveAction.account,
              child: Text(tr('直播站源与账号')),
            ),
          PopupMenuItem(value: _LiveAction.organize, child: Text(tr('频道整理'))),
          if (service != null) ...[
            PopupMenuItem(value: _LiveAction.schedule, child: Text(tr('直播计划'))),
            if (service.canRecord)
              PopupMenuItem(
                value: _LiveAction.recordings,
                child: Text(tr('录制中心')),
              ),
            PopupMenuItem(
              value: _LiveAction.multiview,
              child: Text(tr('多画面直播')),
            ),
          ],
          const PopupMenuDivider(),
          PopupMenuItem(
            value: _LiveAction.playlistFile,
            child: Text(tr('导入 M3U 文件')),
          ),
          PopupMenuItem(
            value: _LiveAction.playlistUrl,
            child: Text(tr('导入 M3U 链接')),
          ),
          PopupMenuItem(
            value: _LiveAction.guideFile,
            child: Text(tr('导入 XMLTV 节目单文件')),
          ),
          PopupMenuItem(
            value: _LiveAction.guideUrl,
            child: Text(tr('导入 XMLTV 节目单链接')),
          ),
          const PopupMenuDivider(),
          PopupMenuItem(
            value: _LiveAction.manageImports,
            child: Text(tr('管理导入源')),
          ),
          PopupMenuItem(
            value: _LiveAction.exportImports,
            child: Text(tr('导出 M3U')),
          ),
          PopupMenuItem(
            value: _LiveAction.manageGuide,
            child: Text(tr('节目单源管理')),
          ),
          PopupMenuItem(
            value: _LiveAction.defaultQuality,
            child: Text(tr('默认清晰度')),
          ),
        ],
      ),
    );
  }

  Widget _toolbar(LiveDiscoveryLayout layout) {
    final channels = _section == _LiveSection.channels;
    final searchChannels = _searchVisible && channels;
    final anchors =
        searchChannels && !_allSources && _query.isNotEmpty && _hasAnchorSearch;
    final filters = switch (_section) {
      _LiveSection.channels => _directoryBar(),
      _LiveSection.favorites => _groupFilter(),
      _LiveSection.history => null,
    };
    final tabs = searchChannels
        ? [
            if (anchors) ...[
              _chip(
                tr('频道'),
                !_anchorSearch,
                Icons.live_tv_rounded,
                () => _selectSearchMode(false),
              ),
              _chip(
                tr('主播'),
                _anchorSearch,
                Icons.person_outline_rounded,
                () => _selectSearchMode(true),
              ),
            ],
          ]
        : [
            _chip(
              tr('频道'),
              channels,
              Icons.live_tv_rounded,
              () => _selectSection(_LiveSection.channels),
            ),
            _chip(
              tr('收藏'),
              _section == _LiveSection.favorites,
              Icons.star_outline_rounded,
              () => _selectSection(_LiveSection.favorites),
            ),
            _chip(
              tr('历史'),
              _section == _LiveSection.history,
              Icons.history_rounded,
              () => _selectSection(_LiveSection.history),
            ),
          ];
    final tabWidth = layout.tabWidth * tabs.length;
    final inline = layout.contentWidth >= tabWidth + layout.filterWidth;
    final strip = SizedBox(
      width: layout.contentWidth < tabWidth * 1.25
          ? layout.contentWidth
          : tabWidth,
      child: Row(
        spacing: 6,
        children: [for (final tab in tabs) Expanded(child: tab)],
      ),
    );
    return Padding(
      padding: EdgeInsets.fromLTRB(layout.inset, 2, layout.inset, 6),
      child: tabs.isEmpty
          ? filters
          : Flex(
              direction: inline ? Axis.horizontal : Axis.vertical,
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: inline
                  ? CrossAxisAlignment.center
                  : CrossAxisAlignment.start,
              children: [
                strip,
                if (filters != null)
                  if (inline) ...[
                    const SizedBox(width: 16),
                    Expanded(
                      child: Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: filters,
                      ),
                    ),
                  ] else
                    filters,
              ],
            ),
    );
  }

  Widget? _groupFilter() {
    final groups = _access.organization.groups;
    if (groups.isEmpty) return null;
    final group = groups.where((g) => g.id == _favoriteGroup).firstOrNull;
    return _withClearFilter(
      onClear: group == null ? null : () => _selectGroup(null),
      child: _picker(
        label: group?.name ?? tr('全部频道'),
        tooltip: tr('分组'),
        icon: Icons.folder_outlined,
        selected: group?.id ?? '',
        options: {'': tr('全部频道'), for (final g in groups) g.id: g.name},
        onChanged: (id) => _selectGroup(id.isEmpty ? null : id),
      ),
    );
  }

  void _openSearch() {
    if (!_current) return;
    _opening++;
    _returnToTop();
    setState(() => _searchVisible = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _searchVisible) _searchFocus.requestFocus();
    });
  }

  void _closeSearch() {
    if (!_searchVisible) return;
    _opening++;
    _searchFocus.unfocus();
    _search.clear();
    _setQuery('');
    setState(() {
      _searchVisible = false;
      _allSources = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_searchVisible && _searchButtonFocus.context != null) {
        _searchButtonFocus.requestFocus();
      }
    });
  }

  void _clearSearch() {
    _search.clear();
    _setQuery('');
    _searchFocus.requestFocus();
  }

  Widget _searchBar() {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    final radius = BorderRadius.circular(
      pictorial
          ? PictorialTheme.controlRadius
          : isle
          ? IsleTheme.groupRadius
          : 999,
    );
    return ValueListenableBuilder(
      valueListenable: _search,
      builder: (context, value, _) => TextField(
        controller: _search,
        focusNode: _searchFocus,
        onChanged: _setQuery,
        onSubmitted: (_) {
          if (_current &&
              (_searchDelay?.isActive == true ||
                  (_searchingAll &&
                      identical(
                        _pendingSearch,
                        _directorySearch.controller.state,
                      )))) {
            unawaited(_refresh());
          }
        },
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          hintText: switch (_section) {
            _LiveSection.channels => tr('搜索频道或分组'),
            _LiveSection.favorites => tr('搜索收藏'),
            _LiveSection.history => tr('搜索观看历史'),
          },
          hintMaxLines: 1,
          suffixIcon: value.text.isEmpty
              ? null
              : IconButton(
                  tooltip: tr('清除搜索'),
                  onPressed: _clearSearch,
                  icon: const Icon(Icons.close_rounded),
                ),
          isDense: true,
          filled: true,
          fillColor: isle || pictorial
              ? colors.surfaceContainerHigh
              : colors.surfaceContainerHighest.withValues(alpha: .55),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 10,
          ),
          border: OutlineInputBorder(
            borderRadius: radius,
            borderSide: BorderSide.none,
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: radius,
            borderSide: BorderSide.none,
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: radius,
            borderSide: BorderSide(color: colors.primary, width: 1.2),
          ),
        ),
      ),
    );
  }

  Widget _withClearFilter({
    required Widget child,
    required VoidCallback? onClear,
  }) {
    if (onClear == null) return child;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(child: child),
        IconButton(
          tooltip: tr('清除筛选'),
          onPressed: onClear,
          icon: const Icon(Icons.cancel_outlined, size: 19),
        ),
      ],
    );
  }

  Widget _picker({
    required String label,
    required String tooltip,
    required IconData icon,
    required String selected,
    required Map<String, String> options,
    required ValueChanged<String> onChanged,
  }) => FocusRing(
    radius: IsleTheme.thumbnailRadius,
    offset: 0,
    scale: 1,
    child: PopupMenuButton<String>(
      initialValue: selected,
      tooltip: tooltip,
      onSelected: onChanged,
      itemBuilder: (_) => [
        for (final entry in options.entries)
          CheckedPopupMenuItem(
            value: entry.key,
            checked: entry.key == selected,
            child: Text(entry.value),
          ),
      ],
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
        child: LiveDiscoveryPickerLabel(icon: icon, text: label),
      ),
    ),
  );

  Widget _directoryBar() {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final overlay = IsleTheme.overlayInk(theme);
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    final refresh = _refreshing || (_loadingCategories && _browsing)
        ? null
        : _refresh;
    return LayoutBuilder(
      builder: (context, bounds) {
        final font = MediaQuery.textScalerOf(context).scale(14);
        final showLabel = bounds.maxWidth >= 162 + font * 8;
        final picker = _searchVisible
            ? _picker(
                label: _allSources ? tr('全部站源') : _sourceName,
                tooltip: tr('搜索范围'),
                icon: Icons.language_rounded,
                selected: _allSources ? '' : _source,
                options: {
                  '': tr('全部站源'),
                  for (final site in _directorySearch.sources())
                    site.id: site.name,
                  importedLiveSource: tr('导入频道'),
                },
                onChanged: (id) => _setScope(
                  id.isEmpty
                      ? const LiveSearchScope.allSources()
                      : LiveSearchScope.source(id),
                ),
              )
            : _categoryButton(desktop: desktop);
        final liveLabel = _liveOnly ? tr('显示全部频道') : tr('只看在播');
        final actions = [
          if (showLabel)
            Tooltip(
              message: liveLabel,
              child: Semantics(
                toggled: _liveOnly,
                child: TextButton.icon(
                  style: TextButton.styleFrom(
                    minimumSize: const Size(48, 44),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    backgroundColor: _liveOnly ? colors.primaryContainer : null,
                    overlayColor: overlay,
                    foregroundColor: _liveOnly
                        ? colors.onPrimaryContainer
                        : colors.onSurfaceVariant,
                  ),
                  onPressed: _toggleLiveOnly,
                  icon: Icon(
                    _liveOnly ? Icons.check_rounded : Icons.sensors_rounded,
                    size: 18,
                  ),
                  label: Text(tr('仅看在播')),
                ),
              ),
            )
          else
            IconButton(
              isSelected: _liveOnly,
              tooltip: liveLabel,
              style: _liveOnly
                  ? IconButton.styleFrom(
                      foregroundColor: colors.onPrimaryContainer,
                      backgroundColor: colors.primaryContainer,
                      overlayColor: overlay,
                    )
                  : null,
              onPressed: _toggleLiveOnly,
              icon: const Icon(Icons.sensors_rounded),
              selectedIcon: const Icon(Icons.check_circle_rounded),
            ),
          if ((_remoteSource && !_allSources) || _searchingAll)
            if (desktop && bounds.maxWidth >= 180 + 13 * font)
              Tooltip(
                message: tr('刷新直播频道'),
                child: TextButton.icon(
                  onPressed: refresh,
                  icon: const Icon(Icons.refresh_rounded, size: 20),
                  label: Text(tr('刷新')),
                ),
              )
            else
              IconButton(
                tooltip: tr('刷新直播频道'),
                onPressed: refresh,
                icon: const Icon(Icons.refresh_rounded),
              ),
        ];
        if (bounds.maxWidth < 196) {
          return Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [picker, ...actions],
          );
        }
        return Row(
          children: [
            Expanded(
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: picker,
              ),
            ),
            ...actions,
          ],
        );
      },
    );
  }

  Widget _categoryButton({required bool desktop}) {
    if (_remoteSource && !_categoriesReady) return const SizedBox.shrink();
    final categories = _remoteSource
        ? [
            if (_hasRecommendations || _category == _recommendedCategory)
              LiveCategory(id: _recommendedCategory, name: tr('推荐')),
            ..._categories,
          ]
        : [
            LiveCategory(id: '', name: tr('全部频道')),
            for (final group
                in _list('imports')
                    .map((channel) => channel.group)
                    .where((group) => group.isNotEmpty)
                    .toSet())
              LiveCategory(id: group, name: group),
          ];
    if (categories.isEmpty) return const SizedBox.shrink();
    final path = _categoryPath(categories, _category);
    final defaultId = _remoteSource
        ? _selectableCategories(_categories).firstOrNull?.id
        : '';
    final label = path.isEmpty
        ? (_remoteSource ? tr('分类') : tr('全部频道'))
        : path.map((item) => item.name).join(' / ');
    return _withClearFilter(
      onClear: path.isNotEmpty && defaultId != null && defaultId != _category
          ? () => _selectCategory(defaultId)
          : null,
      child: Builder(
        builder: (anchor) => Tooltip(
          message: tr('选择直播分类'),
          child: TextButton(
            style: TextButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: const Size(48, 44),
            ),
            onPressed: () => _openCategoryPanel(
              anchor,
              categories,
              desktop && path.lastOrNull?.children.isNotEmpty == true
                  ? path
                  : path.take(path.isEmpty ? 0 : path.length - 1).toList(),
            ),
            child: LiveDiscoveryPickerLabel(
              icon: _category == _recommendedCategory
                  ? Icons.auto_awesome_rounded
                  : Icons.category_outlined,
              text: label,
              compactText: path.lastOrNull?.name,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openCategoryPanel(
    BuildContext anchor,
    List<LiveCategory> categories,
    List<LiveCategory> initialPath,
  ) async {
    final source = _source;
    final generation = _sourceGeneration;
    final id = await showChoicePanel<String>(
      context: anchor,
      title: tr('直播分类'),
      grid: ChoiceGrid.categories,
      compact: true,
      options: [
        for (final item in _selectableCategories(categories))
          ChoiceOption(item.id, item.name),
      ],
      selected: _category,
      body: (_) => KeyboardControls(
        child: _LiveCategoryPanel(
          categories: categories,
          selected: _category,
          initialPath: initialPath,
          iconFor: (category) =>
              liveHttpUri(category.icon)?.userInfo.isEmpty != true
              ? null
              : ClipOval(
                  child: LiveImage(
                    repository: _repository,
                    source: source,
                    kind: 'icon',
                    url: category.icon,
                    width: 24,
                    height: 24,
                    excludeFromSemantics: true,
                    placeholder: const SizedBox.shrink(),
                  ),
                ),
        ),
      ),
    );
    if (!_current || id == null || generation != _sourceGeneration) return;
    _selectCategory(id);
  }

  Widget _chip(
    String label,
    bool selected,
    IconData icon,
    VoidCallback onPressed,
  ) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final colors = theme.colorScheme;
    final television = AppScope.of(context).television;
    return LayoutBuilder(
      builder: (context, bounds) {
        final font = MediaQuery.textScalerOf(context).scale(14);
        final textWidth = (englishActive ? 5.2 : 2) * font + 18;
        final iconOnly = bounds.maxWidth < textWidth;
        final both = bounds.maxWidth >= textWidth + 32;
        return FocusRing(
          radius: OperationSkin.isPictorial(theme)
              ? PictorialTheme.controlRadius
              : isle
              ? IsleTheme.thumbnailRadius
              : 8,
          offset: 0,
          scale: 1,
          child: ChoiceChip(
            autofocus: television && selected && !_searchVisible,
            tooltip: iconOnly ? label : null,
            labelPadding: const EdgeInsets.symmetric(horizontal: 2),
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 7),
            label: Center(
              child: iconOnly
                  ? Icon(
                      icon,
                      semanticLabel: label,
                      size: 20,
                      color: selected
                          ? colors.onPrimaryContainer
                          : colors.onSurfaceVariant,
                    )
                  : Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (both) ...[
                          Icon(
                            icon,
                            size: 18,
                            color: selected
                                ? colors.onPrimaryContainer
                                : colors.onSurfaceVariant,
                          ),
                          const SizedBox(width: 6),
                        ],
                        Flexible(
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
            ),
            selected: selected,
            showCheckmark: false,
            side: isle
                ? BorderSide.none
                : selected && !OperationSkin.isPictorial(theme)
                ? BorderSide(color: colors.primary.withValues(alpha: .65))
                : null,
            shape: isle
                ? RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(
                      IsleTheme.thumbnailRadius,
                    ),
                  )
                : null,
            backgroundColor: isle ? colors.surfaceContainerHigh : null,
            selectedColor: colors.primaryContainer,
            labelStyle: theme.textTheme.bodyMedium?.copyWith(
              color: selected
                  ? colors.onPrimaryContainer
                  : colors.onSurfaceVariant,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            ),
            materialTapTargetSize: MaterialTapTargetSize.padded,
            visualDensity: VisualDensity.standard,
            onSelected: (_) => onPressed(),
          ),
        );
      },
    );
  }

  Widget _directoryScroll(
    LiveDiscoveryLayout layout,
    Widget? toolbar,
    List<Widget> slivers, {
    bool refresh = false,
  }) {
    final list = CustomScrollView(
      controller: _scroll,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      physics: refresh ? const AlwaysScrollableScrollPhysics() : null,
      slivers: [
        if (toolbar != null) SliverToBoxAdapter(child: toolbar),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(layout.inset, 4, layout.inset, 16),
          sliver: SliverMainAxisGroup(slivers: slivers),
        ),
      ],
    );
    return refresh ? RefreshIndicator(onRefresh: _refresh, child: list) : list;
  }

  Widget _emptyDirectory(String? group, {bool paging = false}) {
    if (_section == _LiveSection.channels && _liveOnly) {
      return StatusView(
        title: paging ? tr('当前页没有匹配结果') : tr('没有匹配的频道'),
        icon: Icons.sensors_off_rounded,
        action: tr('显示全部频道'),
        onAction: _toggleLiveOnly,
      );
    }
    if (_query.isNotEmpty) {
      return StatusView(
        title: paging ? tr('当前页没有匹配结果') : tr('没有匹配的频道'),
        icon: Icons.search_off_rounded,
        action: tr('清除搜索'),
        onAction: _clearSearch,
      );
    }
    if (_section == _LiveSection.favorites && group != null) {
      return StatusView(
        title: tr('这个分组没有频道'),
        icon: Icons.folder_open_rounded,
        action: tr('全部频道'),
        onAction: () => _selectGroup(null),
      );
    }
    if (_section != _LiveSection.channels) {
      final favorites = _section == _LiveSection.favorites;
      return StatusView(
        title: favorites ? tr('还没有收藏的直播') : tr('还没有直播观看历史'),
        message: favorites ? tr('长按收藏频道') : null,
        icon: favorites ? Icons.star_outline_rounded : Icons.history_rounded,
        action: tr('浏览频道'),
        onAction: () => _selectSection(_LiveSection.channels),
      );
    }
    if (paging) {
      return StatusView(title: tr('当前页没有匹配结果'), icon: Icons.live_tv_outlined);
    }
    if (!_remoteSource) {
      return StatusView(
        title: tr('这里还没有直播频道'),
        icon: Icons.playlist_add_rounded,
        action: tr('导入 M3U'),
        onAction: () => _import(_LiveAction.playlistFile),
        secondaryAction: tr('从链接导入'),
        onSecondaryAction: () => _import(_LiveAction.playlistUrl),
      );
    }
    return StatusView(
      title: tr('这里还没有直播频道'),
      icon: Icons.live_tv_outlined,
      action: tr('刷新'),
      onAction: _refresh,
    );
  }

  Widget _body(LiveDiscoveryLayout layout, Widget? toolbar) {
    if (!_current) return const SizedBox.shrink();
    final saved = _list('favorites');
    final favoriteKeys = saved.map((item) => item.key).toSet();
    Widget status(Widget child) => _directoryScroll(layout, toolbar, [
      SliverFillRemaining(hasScrollBody: false, child: child),
    ]);
    if (_searchingAll) {
      return _directoryScroll(layout, toolbar, [
        LiveDiscoverySearchResults(
          controller: _directorySearch.controller,
          pending: _pendingSearch,
          onSelected: _searchSelected,
          empty: _emptyDirectory(null),
          layout: layout,
          favoriteKeys: favoriteKeys,
        ),
      ], refresh: true);
    }
    if (_allSources && _searchVisible) {
      return status(
        StatusView(
          title: tr('搜索频道或分组'),
          icon: Icons.search_rounded,
          action: tr('返回'),
          onAction: _closeSearch,
        ),
      );
    }
    final service = LiveDirectoryHost.maybeOf(context);
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final imported = _list('imports');
    final importsByKey = {for (final item in imported) item.key: item};
    LiveChannel resolve(LiveChannel channel) =>
        importsByKey[channel.key] ?? channel;
    final favorites = saved.map(resolve).toList();
    final history = _list('history').map(resolve).toList();
    final organization = _access.organization;
    final group = organization.groups.any((group) => group.id == _favoriteGroup)
        ? _favoriteGroup
        : null;
    final remote = _section == _LiveSection.channels && _remoteSource;
    final paging = remote && _hasMore;
    if (remote) {
      final awaitingCategory = _browsing && !_categoriesReady;
      final error = awaitingCategory ? _categoryError : _error;
      if (error.isNotEmpty) {
        return status(
          StatusView(
            title: tr('暂时无法加载'),
            message: error,
            icon: Icons.cloud_off_rounded,
            action: tr('重试'),
            onAction: _refresh,
          ),
        );
      }
      if (awaitingCategory || _loading) {
        return status(
          StatusView.loading(
            title: awaitingCategory ? tr('正在加载直播分类') : tr('正在加载频道'),
          ),
        );
      }
    }
    final importGroup = imported.any((channel) => channel.group == _category)
        ? _category
        : '';

    final channels = switch (_section) {
      _LiveSection.favorites => LiveChannelCatalog(
        channels: favorites,
        favoriteKeys: favoriteKeys,
        organization: organization,
      ).query(groupId: group, favoritesOnly: true).map((item) => item.channel),
      _LiveSection.history => history,
      _LiveSection.channels when _query.isNotEmpty && !_remoteSearch => {
        for (final channel in [
          ..._seenChannels.values,
          ...favorites,
          ...history,
          ...imported,
        ])
          if (channel.source == _source) channel.key: channel,
      }.values,
      _LiveSection.channels when _source == importedLiveSource =>
        imported.where(
          (channel) => importGroup.isEmpty || channel.group == importGroup,
        ),
      _LiveSection.channels when _remoteSearch && !_anchorSearch => {
        for (final channel in [
          ...favorites,
          ...history,
          ..._seenChannels.values,
        ])
          if (channel.source == _source &&
              organization.aliases[channel.key]?.toLowerCase().contains(
                    _query.toLowerCase(),
                  ) ==
                  true)
            channel.key: channel,
        for (final room in _rooms) _channel(room).key: _channel(room),
      }.values,
      _LiveSection.channels => _rooms.map(_channel),
    };
    final visible = channels
        .where(
          (channel) =>
              _access.allows(channel) &&
              (!_liveOnly ||
                  _section != _LiveSection.channels ||
                  channel.room.liveStatus == true) &&
              ((remote && _remoteSearch) ||
                  [
                    channel.room.name,
                    channel.room.nick,
                    channel.room.area,
                    channel.group,
                    channel.sourceName,
                    organization.displayName(channel),
                    if (_query.isNotEmpty)
                      organization.groupNameFor(channel.key) ?? '',
                  ].any(
                    (value) =>
                        value.toLowerCase().contains(_query.toLowerCase()),
                  )),
        )
        .toList();
    final now = DateTime.now();
    final guide = <String, List<LiveProgramme>>{};
    for (final entry in LiveProgramme.read(widget.store.liveLibrary['guide'])) {
      if (entry.stop.isAfter(now)) (guide[entry.channel] ??= []).add(entry);
    }
    for (final items in guide.values) {
      items.sort((a, b) => a.start.compareTo(b.start));
    }
    LiveChannel? resume;
    if (_browsing && !_searchVisible) {
      final raw = widget.store.liveLibrary['lastChannel'];
      final saved = LiveChannel.read([
        if (raw is Map) Map<String, dynamic>.from(raw),
      ]).firstOrNull;
      if (saved != null && _access.playable(resolve(saved))) {
        resume = resolve(saved);
      }
    }
    final gallery = !_anchorSearch && layout.useCovers(visible);
    return _directoryScroll(layout, toolbar, [
      if (remote && !_remoteSearch && _query.isNotEmpty)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(
              '${tr('本地搜索')} · ${tr('{0} 个频道', [visible.length])}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
      if (resume case final channel?)
        SliverToBoxAdapter(
          child: LiveDiscoveryResume(
            title: organization.displayName(channel),
            favorite: favoriteKeys.contains(channel.key),
            onToggleFavorite: () => _toggleFavorite(channel),
            source: channel.source == importedLiveSource
                ? tr('导入频道')
                : channel.sourceName,
            onOpen: () => _openRoom(
              channel,
              playlist: [
                if (!visible.any((item) => item.key == channel.key)) channel,
                ...visible,
              ],
            ),
          ),
        ),
      if (visible.isNotEmpty)
        LiveDiscoveryGrid(
          count: visible.length,
          columns: gallery
              ? layout.coverColumnsFor(visible.length)
              : layout.listColumns,
          itemBuilder: (context, position) {
            final channel = visible[position];
            final programmes =
                guide[channel.guideId.isEmpty
                    ? channel.room.id
                    : channel.guideId] ??
                const [];
            final favorite = favoriteKeys.contains(channel.key);
            final playable = _access.playable(channel);
            final hasGuide =
                channel.guideId.isNotEmpty || programmes.isNotEmpty;
            final canRemoveFromHistory = _section == _LiveSection.history;
            final canRemoveImport = channel.source == importedLiveSource;
            final hasMenu =
                canRemoveFromHistory ||
                canRemoveImport ||
                favorite ||
                (service != null && playable);
            final guideButton = hasGuide && (!hasMenu || (isle && !gallery));
            return LiveDiscoveryCard(
              key: ValueKey(channel.key),
              repository: _repository,
              channel: channel,
              title: organization.displayName(channel),
              favorite: favorite,
              onToggleFavorite: () => _toggleFavorite(channel),
              favoriteGroup: favorite
                  ? organization.groupNameFor(channel.key)
                  : null,
              programmes: programmes,
              playable: playable,
              gallery: gallery,
              showSource: _section != _LiveSection.channels,
              onOpen: () => _openRoom(channel, playlist: visible),
              actions: [
                if (guideButton)
                  IconButton(
                    key: const ValueKey('guide'),
                    tooltip: tr('节目单'),
                    icon: const Icon(Icons.calendar_today_outlined),
                    onPressed: () => _showGuide(channel, programmes),
                  ),
                if (hasMenu)
                  PopupMenuButton<String>(
                    key: const ValueKey('menu'),
                    tooltip: tr('管理频道'),
                    icon: const Icon(Icons.more_horiz_rounded, size: 21),
                    onSelected: (key) {
                      if (!_current || !_access.allows(channel)) return;
                      if (key == 'favorite') {
                        unawaited(_toggleFavorite(channel));
                        return;
                      }
                      if (key == 'guide') {
                        unawaited(_showGuide(channel, programmes));
                        return;
                      }
                      if (key == 'watch') {
                        unawaited(showLiveWatch(context, channel));
                        return;
                      }
                      if (key == 'organize') {
                        unawaited(_organize());
                        return;
                      }
                      if (key == 'multiview') {
                        unawaited(
                          _multiview(initial: channel, visible: visible),
                        );
                        return;
                      }
                      if (key == 'record') {
                        unawaited(offerLiveRecording(context, channel));
                        return;
                      }
                      if (key != 'history' && key != 'imports') return;
                      unawaited(
                        _changeLibrary(
                          widget.store.profileEpoch,
                          key,
                          (items) => [
                            for (final item in LiveChannel.read(items))
                              if (item.key != channel.key) item.toJson(),
                          ],
                        ),
                      );
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: 'favorite',
                        child: Text(favorite ? tr('取消收藏') : tr('收藏频道')),
                      ),
                      if (hasGuide && !guideButton)
                        PopupMenuItem(value: 'guide', child: Text(tr('节目单'))),
                      if (service != null &&
                          favorite &&
                          channel.source != importedLiveSource)
                        PopupMenuItem(
                          value: 'watch',
                          child: Text(liveWatchLabel(context, channel)),
                        ),
                      if (favorite || canRemoveImport)
                        PopupMenuItem(
                          value: 'organize',
                          child: Text(tr('频道整理')),
                        ),
                      if (service != null && playable)
                        PopupMenuItem(
                          value: 'multiview',
                          child: Text(tr('多画面直播')),
                        ),
                      if (service?.canRecord == true && playable)
                        PopupMenuItem(value: 'record', child: Text(tr('录制直播'))),
                      if (canRemoveFromHistory)
                        PopupMenuItem(
                          value: 'history',
                          child: Text(tr('从历史移除')),
                        ),
                      if (canRemoveImport)
                        PopupMenuItem(
                          value: 'imports',
                          child: Text(tr('从导入频道移除')),
                        ),
                    ],
                  ),
              ],
            );
          },
        ),
      if (paging)
        SliverToBoxAdapter(
          child: Center(
            child: FocusRing(
              radius: IsleTheme.thumbnailRadius,
              child: TextButton(
                onPressed: _loadMore,
                child: Text(_loadingMore ? tr('加载中…') : tr('加载更多')),
              ),
            ),
          ),
        ),
      if (visible.isEmpty)
        SliverFillRemaining(
          hasScrollBody: false,
          child: _emptyDirectory(group, paging: paging),
        ),
    ], refresh: remote);
  }

  Future<void> _showGuide(
    LiveChannel channel,
    List<LiveProgramme> programmes,
  ) => showDialog<void>(
    context: context,
    builder: (_) => ListenableBuilder(
      listenable: _access.store,
      builder: (context, _) {
        if (!_current || !_access.allows(channel)) {
          return AlertDialog(content: Text(tr('频道不可用')));
        }
        return KeyboardControls(
          child: _LiveGuideDialog(
            channel: channel,
            title: _access.organization.displayName(channel),
            programmes: programmes,
          ),
        );
      },
    ),
  );
}

Iterable<LiveCategory> _selectableCategories(
  List<LiveCategory> categories,
) sync* {
  for (final item in categories) {
    if (item.id.isNotEmpty || item.children.isEmpty) yield item;
    yield* _selectableCategories(item.children);
  }
}

List<LiveCategory> _categoryPath(List<LiveCategory> categories, String id) {
  for (final item in categories) {
    if (item.id == id && (id.isNotEmpty || item.children.isEmpty)) {
      return [item];
    }
    final children = _categoryPath(item.children, id);
    if (children.isNotEmpty) return [item, ...children];
  }
  return const [];
}

class _LiveCategoryPanel extends StatefulWidget {
  const _LiveCategoryPanel({
    required this.categories,
    required this.selected,
    required this.initialPath,
    required this.iconFor,
  });

  final List<LiveCategory> categories;
  final String selected;
  final List<LiveCategory> initialPath;
  final Widget? Function(LiveCategory) iconFor;

  @override
  State<_LiveCategoryPanel> createState() => _LiveCategoryPanelState();
}

class _LiveCategoryPanelState extends State<_LiveCategoryPanel> {
  late List<LiveCategory> _path = widget.initialPath;

  void _back() {
    if (_path.isEmpty) return;
    setState(() => _path = _path.sublist(0, _path.length - 1));
  }

  @override
  Widget build(BuildContext context) {
    final parent = _path.lastOrNull;
    final items = parent?.children ?? widget.categories;
    final includeAll = parent != null && parent.id.isNotEmpty;
    final leading = parent == null
        ? 0
        : includeAll
        ? 2
        : 1;
    return PopScope<String>(
      canPop: parent == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: ListView.builder(
        key: ObjectKey(parent),
        primary: false,
        shrinkWrap: true,
        padding: EdgeInsets.zero,
        itemCount: items.length + leading,
        itemBuilder: (context, index) {
          if (index == 0 && parent != null) {
            return Row(
              children: [
                IconButton(
                  tooltip: tr('返回上一级'),
                  onPressed: _back,
                  icon: const Icon(Icons.arrow_back_rounded),
                ),
                Expanded(
                  child: Text(
                    _path.map((item) => item.name).join(' / '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
              ],
            );
          }
          if (includeAll && index == 1) {
            return _tile(parent, wholeCategory: true);
          }
          return _tile(
            items[index - leading],
            first: !includeAll && index == leading,
          );
        },
      ),
    );
  }

  Widget _tile(
    LiveCategory item, {
    bool wholeCategory = false,
    bool first = false,
  }) {
    final branch = !wholeCategory && item.children.isNotEmpty;
    final selected = branch
        ? _categoryPath([item], widget.selected).isNotEmpty
        : item.id == widget.selected;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    final radius = pictorial
        ? PictorialTheme.controlRadius
        : isle
        ? IsleTheme.thumbnailRadius
        : 8.0;
    return FocusRing(
      radius: radius,
      offset: -3,
      scale: 1,
      child: ListTile(
        autofocus: AppScope.of(context).television && (wholeCategory || first),
        dense: !isle && !pictorial,
        minTileHeight: pictorial
            ? PictorialTheme.touchTarget.height
            : isle
            ? IsleTheme.touchTarget.height
            : null,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radius),
        ),
        selected: selected,
        selectedTileColor: isle || pictorial
            ? colors.primaryContainer
            : colors.secondaryContainer,
        selectedColor: isle || pictorial
            ? colors.onPrimaryContainer
            : colors.onSecondaryContainer,
        leading: widget.iconFor(item),
        title: Text(
          wholeCategory ? tr('全部{0}', [item.name]) : item.name,
          style: (isle || pictorial) && selected
              ? const TextStyle(fontWeight: FontWeight.w700)
              : null,
        ),
        trailing: branch
            ? const Icon(Icons.chevron_right_rounded)
            : selected
            ? const Icon(Icons.check_rounded)
            : null,
        onTap: branch
            ? () => setState(() => _path = [..._path, item])
            : () => Navigator.pop(context, item.id),
      ),
    );
  }
}

class _LiveGuideDialog extends StatefulWidget {
  const _LiveGuideDialog({
    required this.channel,
    required this.title,
    required this.programmes,
  });

  final LiveChannel channel;
  final String title;
  final List<LiveProgramme> programmes;

  @override
  State<_LiveGuideDialog> createState() => _LiveGuideDialogState();
}

class _LiveGuideDialogState extends State<_LiveGuideDialog> {
  DateTime? _day;

  DateTime _dateOf(DateTime time) => DateTime(time.year, time.month, time.day);

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final days = {
      for (final item in widget.programmes) _dateOf(item.start),
    }.toList()..sort();
    final today = _dateOf(now);
    final selected = _day != null && days.contains(_day)
        ? _day!
        : days.contains(today)
        ? today
        : days.firstOrNull;
    final items = selected == null
        ? const <LiveProgramme>[]
        : widget.programmes
              .where((entry) => _dateOf(entry.start) == selected)
              .toList();
    final local = MaterialLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    String dayLabel(DateTime day) {
      final diff = day.difference(today).inDays;
      if (diff == 0) return tr('今天');
      if (diff == 1) return tr('明天');
      if (diff == 2) return tr('后天');
      return '${day.month}/${day.day}';
    }

    return AlertDialog(
      backgroundColor: isle ? colors.surfaceContainer : null,
      insetPadding: isle ? const EdgeInsets.all(16) : null,
      titlePadding: isle ? const EdgeInsets.fromLTRB(16, 16, 16, 0) : null,
      contentPadding: isle ? const EdgeInsets.fromLTRB(12, 12, 12, 0) : null,
      actionsPadding: isle ? const EdgeInsets.all(8) : null,
      title: Text(
        '${widget.title} · ${tr('节目单')}',
        style: isle ? theme.textTheme.titleLarge : null,
        maxLines: isle ? 1 : null,
        overflow: isle ? TextOverflow.ellipsis : null,
      ),
      content: SizedBox(
        width: 480,
        height: 520,
        child: widget.programmes.isEmpty
            ? SingleChildScrollView(
                child: Text(tr('没有匹配的节目。请检查 M3U 的 tvg-id 和 XMLTV 频道 ID。')),
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      spacing: 6,
                      children: [
                        for (final day in days)
                          FocusRing(
                            radius: IsleTheme.thumbnailRadius,
                            offset: -2,
                            scale: 1,
                            child: ChoiceChip(
                              autofocus:
                                  AppScope.of(context).television &&
                                  selected == day,
                              label: Text(dayLabel(day)),
                              selected: selected == day,
                              side: isle ? BorderSide.none : null,
                              selectedColor: isle
                                  ? colors.primaryContainer
                                  : null,
                              checkmarkColor: isle
                                  ? colors.onPrimaryContainer
                                  : null,
                              labelStyle: isle && selected == day
                                  ? theme.textTheme.bodyMedium?.copyWith(
                                      color: colors.onPrimaryContainer,
                                      fontWeight: FontWeight.w700,
                                    )
                                  : null,
                              materialTapTargetSize: isle
                                  ? MaterialTapTargetSize.padded
                                  : null,
                              visualDensity: isle
                                  ? VisualDensity.standard
                                  : null,
                              onSelected: (_) => setState(() => _day = day),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: items.isEmpty
                        ? Center(child: Text(tr('当天没有节目')))
                        : ListView.builder(
                            itemCount: items.length,
                            itemBuilder: (context, index) {
                              final entry = items[index];
                              final live =
                                  !entry.start.isAfter(now) &&
                                  entry.stop.isAfter(now);
                              return ListTile(
                                contentPadding: isle
                                    ? const EdgeInsets.symmetric(horizontal: 10)
                                    : null,
                                shape: isle
                                    ? RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(
                                          IsleTheme.groupRadius,
                                        ),
                                      )
                                    : null,
                                selected: live,
                                selectedTileColor: colors.primaryContainer,
                                selectedColor: colors.onPrimaryContainer,
                                trailing: LiveProgrammeButton(
                                  channel: widget.channel,
                                  programme: entry,
                                ),
                                leading: live
                                    ? Icon(
                                        Icons.play_circle_fill_rounded,
                                        color: colors.primary,
                                      )
                                    : null,
                                title: Text(
                                  live
                                      ? '${tr('正在播放')} · ${entry.title}'
                                      : entry.title,
                                ),
                                subtitle: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '${local.formatTimeOfDay(TimeOfDay.fromDateTime(entry.start))}'
                                      '–${local.formatTimeOfDay(TimeOfDay.fromDateTime(entry.stop))}'
                                      ' · ${local.formatShortDate(entry.start)}',
                                    ),
                                    if (entry.desc.isNotEmpty)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 4),
                                        child: Text(
                                          entry.desc,
                                          maxLines: 4,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                  ],
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(local.closeButtonLabel),
        ),
      ],
    );
  }
}

class _LiveUrlDialog extends StatefulWidget {
  const _LiveUrlDialog();

  @override
  State<_LiveUrlDialog> createState() => _LiveUrlDialogState();
}

class _LiveUrlDialogState extends State<_LiveUrlDialog> {
  Uri? _uri;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    return AlertDialog(
      backgroundColor: isle ? theme.colorScheme.surfaceContainer : null,
      insetPadding: isle ? const EdgeInsets.all(16) : null,
      scrollable: true,
      title: Text(tr('从链接导入'), style: isle ? theme.textTheme.titleLarge : null),
      content: TextField(
        autofocus: true,
        keyboardType: TextInputType.url,
        decoration: InputDecoration(
          hintText: 'https://',
          filled: isle ? true : null,
          fillColor: isle ? theme.colorScheme.surfaceContainerHigh : null,
          border: isle
              ? OutlineInputBorder(
                  borderRadius: BorderRadius.circular(
                    IsleTheme.thumbnailRadius,
                  ),
                )
              : null,
        ),
        onChanged: (text) => setState(() => _uri = liveHttpUri(text.trim())),
        onSubmitted: (_) {
          if (_uri != null) Navigator.pop(context, _uri);
        },
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('取消')),
        ),
        FilledButton(
          onPressed: _uri == null ? null : () => Navigator.pop(context, _uri),
          child: Text(isle ? tr('确认导入') : '导入'),
        ),
      ],
    );
  }
}
