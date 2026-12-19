import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../explore/custom_action_sheet.dart';
import '../shell/app_shell.dart';
import '../widgets/choice_panel.dart';
import '../widgets/focus_ring.dart';
import '../widgets/status_view.dart';
import 'live_library.dart';
import 'live_manager.dart';
import 'live_player_page.dart';

enum _LiveSection { channels, favorites, history }

enum _LiveAction {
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
  String get _mode => _query.isNotEmpty
      ? (_anchorSearch ? 'anchors' : '')
      : (_category == _recommendedCategory ? 'recommended' : '');
  static const _recommendedCategory = '\u0000recommended';
  static const _lastSourceKey = 'lastSource';
  String get _sourceName =>
      _remoteSource ? SourceSite.byId(_source).name : '导入频道';

  @override
  void initState() {
    super.initState();
    widget.store.addListener(_storeChanged);
    _scroll.addListener(() {
      if (_scroll.position.extentAfter < 350) unawaited(_loadMore());
    });
  }

  final _seenChannels = <String, LiveChannel>{};

  List<LiveChannel> _list(String key) =>
      LiveChannel.read(widget.store.liveLibrary[key]);

  @override
  void dispose() {
    widget.store.removeListener(_storeChanged);
    _searchDelay?.cancel();
    _scroll.dispose();
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_ready) return;
    _ready = true;
    _repository = AppScope.of(context).repository;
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
    unawaited(_refreshStaleGuides());
  }

  List<SourceSite> _availableSources() => [
      for (final site in SourceSite.allValues)
        if (site.live &&
            SourceSite.isAvailable(site.id) &&
            widget.store.allowsSource(site.id))
          site,
    ];

  Future<void> _refreshStaleGuides() async {
    try {
      await refreshStaleLiveGuides(widget.store);
      await refreshStaleLiveSubscriptions(widget.store);
      if (mounted) setState(() {});
    } catch (_) {}
  }

  void _storeChanged() {
    if (!mounted || !_ready) return;
    final next = _availableSources();
    final currentIds = _sources.map((site) => site.id).toList();
    final nextIds = next.map((site) => site.id).toList();
    final changed =
        currentIds.length != nextIds.length ||
        [
          for (var i = 0; i < currentIds.length; i++)
            if (currentIds[i] != nextIds[i]) i,
        ].isNotEmpty;
    if (!changed) {
      if (next.any((site) => site.id == _source)) return;
    }
    if (!mounted) return;
    final nextSource =
        _source == importedLiveSource || next.any((site) => site.id == _source)
        ? _source
        : next.firstOrNull?.id ?? importedLiveSource;
    setState(() => _sources = next);
    if (nextSource != _source) _selectSource(nextSource);
  }

  void _saveSource(String id) => unawaited(
    _changeLibrary(widget.store.profileEpoch, _lastSourceKey, (_) => id),
  );

  bool get _browsing => _section == _LiveSection.channels && _query.isEmpty;

  Future<void> _loadCategories() async {
    final generation = ++_sourceGeneration;
    final source = _source;
    setState(() {
      _loadingCategories = true;
      _categoryError = '';
    });
    try {
      final categories = await _repository.liveCategories(source);
      if (!mounted || generation != _sourceGeneration) return;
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
      if (!mounted || generation != _sourceGeneration) return;
      setState(() {
        _loadingCategories = false;
        _categoryError = liveErrorMessage(failure, '无法加载直播分类');
      });
    }
    if (_browsing) {
      _searchDelay?.cancel();
      await _loadRooms();
    }
  }

  Future<void> _detectRecommendations(String source, int generation) async {
    try {
      final page = await _repository.liveDirectory(source, mode: 'recommended');
      if (mounted && generation == _sourceGeneration) {
        setState(() {
          _hasRecommendations = page.supported;
          _capabilityErrors.remove('推荐');
        });
      }
    } catch (error) {
      if (mounted && generation == _sourceGeneration) {
        setState(
          () => _capabilityErrors['推荐'] = liveErrorMessage(error, '无法加载推荐'),
        );
      }
    }
  }

  Future<void> _detectAnchors(
    String source,
    String query,
    int generation,
  ) async {
    try {
      final page = await _repository.liveDirectory(
        source,
        query: query,
        mode: 'anchors',
      );
      if (mounted && generation == _generation) {
        setState(() {
          _hasAnchorSearch = page.supported;
          _capabilityErrors.remove('主播搜索');
        });
      }
    } catch (error) {
      if (mounted && generation == _generation) {
        setState(
          () => _capabilityErrors['主播搜索'] = liveErrorMessage(error, '暂时无法搜索主播'),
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
      if (!mounted || generation != _generation) return;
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
      if (!mounted || generation != _generation) return;
      final message = liveErrorMessage(failure, '无法加载直播频道');
      setState(() {
        _loading = false;
        _refreshing = false;
        if (!keepVisible) _error = message;
      });
      if (keepVisible) _message(message);
    }
  }

  Future<void> _loadMore() async {
    if (!_hasMore ||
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
      if (!mounted || generation != _generation) return;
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
      if (mounted && generation == _generation) _message('下一页加载失败，请重试');
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loadingMore = false);
      }
    }
  }

  void _setQuery(String value) {
    final query = value.trim();
    if (query == _query) return;
    _searchDelay?.cancel();
    setState(() {
      _query = query;
      _capabilityErrors.remove('主播搜索');
      if (query.isEmpty) _anchorSearch = false;
      if (_remoteSource && _section == _LiveSection.channels) {
        _resetDirectory();
      }
    });
    if (_remoteSource && _section == _LiveSection.channels) {
      if (query.isEmpty) {
        unawaited(_loadRooms());
      } else {
        _searchDelay = Timer(const Duration(milliseconds: 350), _loadRooms);
      }
    }
  }

  void _selectSearchMode(bool anchors) {
    if (anchors == _anchorSearch) return;
    _searchDelay?.cancel();
    setState(() => _anchorSearch = anchors);
    unawaited(_loadRooms());
  }

  void _resetDirectory() {
    _generation++;
    _rooms = const [];
    _loading = _remoteSource;
    _refreshing = false;
    _remoteSearch = false;
    _error = '';
    _resetPagination();
  }

  void _selectSection(_LiveSection section) {
    if (section == _section) return;
    _searchDelay?.cancel();
    setState(() {
      _section = section;
      _resetDirectory();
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
    _saveSource(id);
    if (id == _source) {
      _selectSection(_LiveSection.channels);
      return;
    }
    _searchDelay?.cancel();
    _sourceGeneration++;
    setState(() {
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
    if (widget.store.profileEpoch != epoch || widget.store.locked) return;
    try {
      await widget.store.updateLiveLibrary(
        (data) => {...data, key: update(data[key])},
      );
    } catch (_) {
      if (mounted) _message('无法保存直播资料，请重试');
    }
  }

  Future<void> _recordChannelStarted(LiveChannel channel) async {
    if (widget.store.locked) return;
    try {
      await widget.store.updateLiveLibrary((data) {
        final history = LiveChannel.read(data['history']);
        return {
          ...data,
          'lastChannel': channel.toJson(),
          'history': [
            channel.toJson(),
            ...history
                .where((item) => item.key != channel.key)
                .take(99)
                .map((item) => item.toJson()),
          ],
        };
      });
    } catch (_) {
      if (mounted) _message('无法保存直播资料，请重试');
    }
  }

  Future<void> _openRoom(
    LiveChannel channel, {
    List<LiveChannel>? playlist,
  }) async {
    final epoch = widget.store.profileEpoch;
    String? statusWarning;
    if (channel.source != importedLiveSource) {
      if (!widget.store.allowsSource(channel.source)) return;
      bool? status;
      try {
        status = await _repository
            .liveStatus(channel.source, channel.room.id)
            .timeout(const Duration(seconds: 2));
      } catch (error) {
        statusWarning = '开播状态待确认 · ${liveErrorMessage(error, '状态查询失败')}';
      }
      if (!mounted ||
          epoch != widget.store.profileEpoch ||
          !widget.store.allowsSource(channel.source)) {
        return;
      }
      if (status == false ||
          (statusWarning == null &&
              status == null &&
              channel.room.liveStatus == false)) {
        _message('该主播当前未开播');
        return;
      }
    }
    openPage<void>(
      context,
      (_) => LivePlayerPage(
        store: widget.store,
        source: channel.source,
        sourceName: channel.sourceName,
        room: channel.room,
        statusWarning: statusWarning,
        channels: playlist ?? [channel],
        directMedia: channel.url.isEmpty
            ? null
            : LiveMedia(url: channel.url, headers: channel.headers),
        onChannelStarted: (next) =>
            unawaited(_recordChannelStarted(next)),
      ),
    );
  }

  void _toggleFavorite(LiveChannel channel) {
    unawaited(
      _changeLibrary(widget.store.profileEpoch, 'favorites', (items) {
        final saved = LiveChannel.read(items);
        return [
          if (!saved.any((item) => item.key == channel.key)) channel.toJson(),
          for (final item in saved)
            if (item.key != channel.key) item.toJson(),
        ];
      }),
    );
  }

  Future<Uri?> _promptUrl() =>
      showDialog<Uri>(context: context, builder: (_) => const _LiveUrlDialog());

  Future<void> _import(_LiveAction action) async {
    if (action == _LiveAction.manageImports) {
      await showLiveImportManager(
        context,
        store: widget.store,
        onChanged: () {
          if (mounted) setState(() {});
        },
      );
      return;
    }
    if (action == _LiveAction.manageGuide) {
      await showLiveGuideManager(
        context,
        store: widget.store,
        onChanged: () {
          if (mounted) setState(() {});
        },
      );
      return;
    }
    if (action == _LiveAction.exportImports) {
      try {
        final channels = LiveChannel.read(widget.store.liveLibrary['imports']);
        if (channels.isEmpty) {
          _message('还没有可导出的导入频道');
          return;
        }
        final message = await exportLivePlaylistFile(
          channels,
          'shijie-channels.m3u',
        );
        if (mounted) _message(message ?? '已取消导出');
      } catch (error) {
        if (mounted) _message('导出失败：$error');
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
        if (sourceUri == null || !mounted) return;
        final fetched = await fetchLiveImportUri(sourceUri);
        base = fetched.base;
        text = fetched.text;
      } else {
        base = null;
        final file = await FilePicker.pickFile(
          type: FileType.custom,
          allowedExtensions: guide ? ['xml', 'xmltv', 'gz'] : ['m3u', 'm3u8'],
        );
        if (file == null || !mounted) return;
        fileName = file.name;
        final length = await file.length();
        if (length == null || length > liveImportLimit) {
          throw const FormatException('文件超出大小限制');
        }
        final bytes = await file.readAsBytes();
        if (bytes.length > liveImportLimit) {
          throw const FormatException('文件超出大小限制');
        }
        text = decodeLiveImport(bytes);
      }
      if (!mounted || epoch != widget.store.profileEpoch) return;
      if (guide) {
        final id = remote
            ? liveGuideSourceId(sourceUri.toString())
            : 'guide-file-${now.microsecondsSinceEpoch}';
        final name = remote
            ? (sourceUri!.host.isNotEmpty ? sourceUri.host : sourceUri.toString())
            : fileName;
        final result = await importLiveGuide(
          widget.store,
          text: text,
          name: name,
          url: remote ? sourceUri.toString() : '',
          id: id,
          now: now,
        );
        if (mounted) {
          setState(() {});
          _message('已导入 ${result.count} 条节目');
        }
      } else {
        final channels = parseLivePlaylist(text, base: base);
        if (channels.isEmpty) {
          _message('列表中没有可用的 HTTP 或 HTTPS 频道');
          return;
        }
        final id = remote
            ? liveSubscriptionId(sourceUri.toString())
            : 'sub-file-${now.microsecondsSinceEpoch}';
        final name = remote
            ? (sourceUri!.host.isNotEmpty ? sourceUri.host : sourceUri.toString())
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
        if (!mounted) return;
        setState(() {
          _section = _LiveSection.channels;
          _query = '';
          _search.clear();
        });
        _selectSource(importedLiveSource);
        _message('已读取 ${channels.length} 个频道');
      }
    } catch (error) {
      if (mounted) {
        _message(
          guide
              ? '节目单导入失败：${error is FormatException ? error.message : error}'
              : '播放列表导入失败：${error is FormatException ? error.message : error}',
        );
      }
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _pickDefaultQuality() async {
    final current = widget.store.liveLibrary['qualityPreference'];
    final selected = current is String ? current : 'auto';
    final picked = await showChoicePanel<String>(
      context: context,
      title: tr('默认清晰度'),
      grid: ChoiceGrid.sources,
      options: const [
        ChoiceOption<String>('auto', '自动（站源默认）'),
        ChoiceOption<String>('highest', '最高可用'),
        ChoiceOption<String>('lowest', '最低可用'),
      ],
      selected: selected,
    );
    if (picked == null || !mounted) return;
    await widget.store.updateLiveLibrary(
      (data) => {...data, 'qualityPreference': picked},
    );
  }

  void _message(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _openSourceSheet() async {
    final site = _sources.where((item) => item.id == _source).firstOrNull;
    if (site == null) return;
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheet) {
        final theme = Theme.of(sheet);
        final colors = theme.colorScheme;
        final capabilities = [
          '直播',
          if (site.account) '账号登录',
          if (site.hasCustomAction) site.customActionLabel,
          if (_hasRecommendations) '推荐',
          if (_hasAnchorSearch) '主播搜索',
        ];
        return SafeArea(
          child: Container(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
            decoration: BoxDecoration(
              color: colors.surfaceContainerHigh,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(22),
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  site.name,
                  style: theme.textTheme.titleMedium?.copyWith(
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
                  '已探测能力',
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
                        visualDensity: VisualDensity.compact,
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  '清晰度、弹幕、超级留言与录制支持情况会在播放页按实际取流结果显示。',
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
                      label: const Text('账号登录 / 管理'),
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
        );
      },
    );
    if (!mounted || action == null) return;
    if (action == 'account') {
      await CustomActionSheet.show(
        context,
        source: site.id,
        title: '${site.name} · 登录',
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

  @override
  Widget build(BuildContext context) {
    final form = AppScope.formFactorOf(context);
    final desktop = form == FormFactor.window;
    final inset = form == FormFactor.phone ? 12.0 : 24.0;
    final sections = [
      _chip(
        '频道',
        _section == _LiveSection.channels,
        () => _selectSection(_LiveSection.channels),
      ),
      _chip(
        '收藏',
        _section == _LiveSection.favorites,
        () => _selectSection(_LiveSection.favorites),
      ),
      _chip(
        '历史',
        _section == _LiveSection.history,
        () => _selectSection(_LiveSection.history),
      ),
    ];
    return Scaffold(
      appBar: AppBar(
        centerTitle: false,
        title: _sources.isEmpty
            ? Text(_sourceName)
            : PopupMenuButton<String>(
                tooltip: '选择直播站源',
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
                          Text(site.name),
                          if (site.account || site.hasCustomAction)
                            Text(
                              [
                                if (site.account) '支持账号登录',
                                if (site.hasCustomAction) site.customActionLabel,
                              ].join(' · '),
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.onSurfaceVariant,
                                  ),
                            ),
                        ],
                      ),
                    ),
                  const PopupMenuItem(
                    value: importedLiveSource,
                    child: Text('导入频道'),
                  ),
                ],
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        _sourceName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const Icon(Icons.expand_more_rounded, size: 20),
                  ],
                ),
              ),
        actions: [
          if (_section == _LiveSection.channels) ...[
            if (_capabilityErrors.isNotEmpty)
              IconButton(
                tooltip: '重试直播功能探测',
                icon: const Icon(Icons.info_outline),
                onPressed: () {
                  _message(
                    _capabilityErrors.entries
                        .map((entry) => '${entry.key} · ${entry.value}')
                        .join('\n'),
                  );
                  if (_capabilityErrors.containsKey('推荐')) {
                    unawaited(
                      _detectRecommendations(_source, _sourceGeneration),
                    );
                  }
                  if (_query.isNotEmpty &&
                      _capabilityErrors.containsKey('主播搜索')) {
                    unawaited(_detectAnchors(_source, _query, _generation));
                  }
                },
              ),
          ],
          if (_remoteSource)
            IconButton(
              tooltip: '直播站源与账号',
              icon: const Icon(Icons.manage_accounts_outlined),
              onPressed: _openSourceSheet,
            ),
          PopupMenuButton<_LiveAction>(
            enabled: !_importing,
            tooltip: '导入频道或节目单',
            icon: const Icon(Icons.playlist_add_rounded),
            onSelected: _import,
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: _LiveAction.playlistFile,
                child: Text('导入 M3U 文件'),
              ),
              PopupMenuItem(
                value: _LiveAction.playlistUrl,
                child: Text('导入 M3U 链接'),
              ),
              PopupMenuItem(
                value: _LiveAction.guideFile,
                child: Text('导入 XMLTV 节目单文件'),
              ),
              PopupMenuItem(
                value: _LiveAction.guideUrl,
                child: Text('导入 XMLTV 节目单链接'),
              ),
              PopupMenuDivider(),
              PopupMenuItem(
                value: _LiveAction.manageImports,
                child: Text('管理导入源'),
              ),
              PopupMenuItem(
                value: _LiveAction.exportImports,
                child: Text('导出 M3U'),
              ),
              PopupMenuItem(
                value: _LiveAction.manageGuide,
                child: Text('节目单源管理'),
              ),
              PopupMenuItem(
                value: _LiveAction.defaultQuality,
                child: Text('默认清晰度'),
              ),
            ],
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: widget.store,
        builder: (context, _) => SafeArea(
          top: false,
          child: Column(
            children: [
              if (_importing) const LinearProgressIndicator(),
              if (desktop && _searchVisible) _searchBar(inset),
              if (desktop)
                _directoryBar(inset, sections: sections)
              else if (_searchVisible)
                _searchBar(inset)
              else
                _mobileHeader(inset, sections),
              if (_section == _LiveSection.channels &&
                  _query.isNotEmpty &&
                  _hasAnchorSearch)
                _chipsRow(inset, [
                  _chip('频道', !_anchorSearch, () => _selectSearchMode(false)),
                  _chip('主播', _anchorSearch, () => _selectSearchMode(true)),
                ]),
              if (!desktop && _section == _LiveSection.channels)
                _directoryBar(inset),
              if (_section == _LiveSection.channels && _refreshing)
                const LinearProgressIndicator(),
              Expanded(child: _body(inset)),
            ],
          ),
        ),
      ),
    );
  }

  void _openSearch() {
    setState(() => _searchVisible = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _searchVisible) _searchFocus.requestFocus();
    });
  }

  void _closeSearch() {
    _search.clear();
    _setQuery('');
    if (mounted) setState(() => _searchVisible = false);
  }

  Widget _mobileHeader(double inset, List<Widget> sections) => Padding(
    padding: EdgeInsets.fromLTRB(inset, 4, inset - 4, 4),
    child: Row(
      children: [
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(spacing: 8, children: sections),
          ),
        ),
        const SizedBox(width: 4),
        IconButton(
          tooltip: '搜索直播',
          icon: const Icon(Icons.search_rounded),
          onPressed: _openSearch,
        ),
      ],
    ),
  );

  Widget _searchBar(double inset) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(inset, 6, inset - 4, 6),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _search,
              focusNode: _searchFocus,
              onChanged: _setQuery,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: '搜索频道或分组',
                prefixIcon: const Icon(Icons.search_rounded),
                suffixIcon: _search.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: '清除搜索',
                        onPressed: () {
                          _search.clear();
                          _setQuery('');
                        },
                        icon: const Icon(Icons.close_rounded),
                      ),
                isDense: true,
                filled: true,
                fillColor: colors.surfaceContainerHighest.withValues(
                  alpha: .55,
                ),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(999),
                  borderSide: BorderSide.none,
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(999),
                  borderSide: BorderSide.none,
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(999),
                  borderSide: BorderSide(color: colors.primary, width: 1.2),
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          Tooltip(
            message: '关闭频道搜索',
            child: TextButton(
              onPressed: _closeSearch,
              child: const Text('取消'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _directoryBar(double inset, {List<Widget>? sections}) {
    final desktop = sections != null;
    final refresh = _refreshing || (_loadingCategories && _browsing)
        ? null
        : _refresh;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: inset),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minHeight: desktop ? kMinInteractiveDimension : 0,
        ),
        child: LayoutBuilder(
          builder: (context, constraints) => Row(
            children: [
              if (sections != null)
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: constraints.maxWidth / 2,
                  ),
                  child: _chipsRow(0, sections),
                ),
              if (_section == _LiveSection.channels) ...[
                if (desktop) const SizedBox(width: 8),
                Expanded(
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: _query.isEmpty
                        ? _categoryButton(desktop: desktop)
                        : null,
                  ),
                ),
                IconButton(
                  isSelected: _liveOnly,
                  tooltip: _liveOnly ? '显示全部频道' : '只看在播',
                  onPressed: () => setState(() => _liveOnly = !_liveOnly),
                  icon: const Icon(Icons.filter_alt_outlined),
                  selectedIcon: const Icon(Icons.filter_alt),
                ),
                if (_remoteSource)
                  if (desktop)
                    Tooltip(
                      message: '刷新直播频道',
                      child: TextButton.icon(
                        onPressed: refresh,
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text('刷新'),
                      ),
                    )
                  else
                    IconButton(
                      tooltip: '刷新直播频道',
                      onPressed: refresh,
                      icon: const Icon(Icons.refresh_rounded),
                  ),
              ],
              if (desktop &&
                  !_searchVisible &&
                  _section != _LiveSection.channels)
                const Spacer(),
              if (desktop && !_searchVisible)
                IconButton(
                  tooltip: '搜索直播',
                  icon: const Icon(Icons.search_rounded),
                  onPressed: _openSearch,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _categoryButton({required bool desktop}) {
    if (_remoteSource && !_categoriesReady) return const SizedBox.shrink();
    final categories = _remoteSource
        ? [
            if (_hasRecommendations || _category == _recommendedCategory)
              const LiveCategory(id: _recommendedCategory, name: '推荐'),
            ..._categories,
          ]
        : [
            const LiveCategory(id: '', name: '全部频道'),
            for (final group
                in _list('imports')
                    .map((channel) => channel.group)
                    .where((group) => group.isNotEmpty)
                    .toSet())
              LiveCategory(id: group, name: group),
          ];
    if (categories.isEmpty) return const SizedBox.shrink();
    final path = _categoryPath(categories, _category);
    final label = path.isEmpty
        ? (_remoteSource ? '分类' : '全部频道')
        : path.map((item) => item.name).join(' / ');
    return Builder(
      builder: (anchor) => Tooltip(
        message: '选择直播分类',
        child: TextButton(
          onPressed: () => _openCategoryPanel(
            anchor,
            categories,
            desktop && path.lastOrNull?.children.isNotEmpty == true
                ? path
                : path.take(path.isEmpty ? 0 : path.length - 1).toList(),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.category_outlined, size: 18),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const Icon(Icons.expand_more_rounded, size: 16),
            ],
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
      title: '直播分类',
      grid: ChoiceGrid.categories,
      compact: true,
      options: [
        for (final item in _selectableCategories(categories))
          ChoiceOption(item.id, item.name),
      ],
      selected: _category,
      body: (_) => _LiveCategoryPanel(
        categories: categories,
        selected: _category,
        initialPath: initialPath,
        iconFor: (category) => liveHttpUri(category.icon) == null
            ? null
            : ClipOval(
                child: _LiveImage(
                  repository: _repository,
                  source: source,
                  kind: 'icon',
                  url: category.icon,
                  width: 24,
                  height: 24,
                  placeholder: const SizedBox.shrink(),
                ),
              ),
      ),
    );
    if (!mounted || id == null || generation != _sourceGeneration) return;
    _selectCategory(id);
  }

  Widget _chip(String label, bool selected, VoidCallback onPressed) =>
      FocusRing(
        radius: 8,
        child: ChoiceChip(
          label: Text(label),
          selected: selected,
          showCheckmark: false,
          visualDensity: VisualDensity.compact,
          onSelected: (_) => onPressed(),
        ),
      );

  Widget _chipsRow(double inset, List<Widget> chips) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    padding: EdgeInsets.symmetric(horizontal: inset),
    child: Row(spacing: 8, children: chips),
  );

  Widget _body(double inset) {
    final imported = _list('imports');
    final favorites = _list('favorites');
    final favoriteKeys = favorites.map((item) => item.key).toSet();
    final history = _list('history');
    final remote = _section == _LiveSection.channels && _remoteSource;
    final paging = remote && _hasMore;
    if (remote) {
      final awaitingCategory = _browsing && !_categoriesReady;
      final error = awaitingCategory ? _categoryError : _error;
      if (error.isNotEmpty) {
        return StatusView(
          title: '暂时无法加载',
          message: error,
          icon: Icons.cloud_off_rounded,
          action: '重试',
          onAction: _refresh,
        );
      }
      if (awaitingCategory || _loading) {
        return StatusView.loading(
          title: awaitingCategory ? '正在加载直播分类' : '正在加载频道',
        );
      }
    }
    final importGroup = imported.any((channel) => channel.group == _category)
        ? _category
        : '';

    final channels = switch (_section) {
      _LiveSection.favorites => favorites,
      _LiveSection.history => history,
      _LiveSection.channels when _query.isNotEmpty && !_remoteSearch => {
        ..._seenChannels,
        for (final channel in [...favorites, ...history, ...imported])
          channel.key: channel,
      }.values,
      _LiveSection.channels when _source == importedLiveSource =>
        imported.where(
          (channel) => importGroup.isEmpty || channel.group == importGroup,
        ),
      _LiveSection.channels => _rooms.map(_channel),
    };
    final visible = channels
        .where(
          (channel) =>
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
                  ].any(
                    (value) =>
                        value.toLowerCase().contains(_query.toLowerCase()),
                  )),
        )
        .toList();
    if (visible.isEmpty && !paging) {
      return StatusView(
        title: _query.isNotEmpty
            ? '没有匹配的频道'
            : switch (_section) {
                _LiveSection.channels => '这里还没有直播频道',
                _LiveSection.favorites => '还没有收藏的直播',
                _LiveSection.history => '还没有直播观看历史',
              },
        icon: Icons.live_tv_outlined,
        action:
            _query.isEmpty &&
                _section == _LiveSection.channels &&
                _source == importedLiveSource
            ? '导入 M3U'
            : null,
        onAction:
            _query.isEmpty &&
                _section == _LiveSection.channels &&
                _source == importedLiveSource
            ? () => _import(_LiveAction.playlistFile)
            : null,
      );
    }

    final now = DateTime.now();
    final guide = <String, List<LiveProgramme>>{};
    for (final entry in LiveProgramme.read(widget.store.liveLibrary['guide'])) {
      if (entry.stop.isAfter(now)) (guide[entry.channel] ??= []).add(entry);
    }
    for (final items in guide.values) {
      items.sort((a, b) => a.start.compareTo(b.start));
    }
    LiveChannel? resume;
    if (_section == _LiveSection.channels && _query.isEmpty) {
      final raw = widget.store.liveLibrary['lastChannel'];
      final saved = LiveChannel.read([
        if (raw is Map) Map<String, dynamic>.from(raw),
      ]).firstOrNull;
      if (saved != null &&
          (saved.source == importedLiveSource ||
              widget.store.allowsSource(saved.source))) {
        resume = saved;
      }
    }
    final offsets = resume == null ? 0 : 1;
    final list = ListView.separated(
      padding: EdgeInsets.fromLTRB(inset, 4, inset, 16),
      controller: _scroll,
      physics: remote ? const AlwaysScrollableScrollPhysics() : null,
      itemCount: offsets + visible.length + (paging ? 1 : 0),
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, index) {
        if (index < offsets) {
          final channel = resume!;
          return InkWell(
            onTap: () => _openRoom(
              channel,
              playlist: [
                if (!visible.any((item) => item.key == channel.key)) channel,
                ...visible,
              ],
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Row(
                children: [
                  const Icon(Icons.history_rounded, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '继续上次 · ${channel.room.name}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const Icon(Icons.chevron_right_rounded),
                ],
              ),
            ),
          );
        }
        final position = index - offsets;
        if (position == visible.length) {
          return Center(
            child: _loadingMore
                ? const Padding(
                    padding: EdgeInsets.all(12),
                    child: CircularProgressIndicator(),
                  )
                : TextButton(onPressed: _loadMore, child: const Text('加载更多')),
          );
        }
        final channel = visible[position];
        final room = channel.room;
        final programmes =
            guide[channel.guideId.isEmpty
                ? channel.room.id
                : channel.guideId] ??
            const [];
        final playing = programmes
            .where(
              (entry) => !entry.start.isAfter(now) && entry.stop.isAfter(now),
            )
            .firstOrNull;
        final next = programmes
            .where((entry) => entry.start.isAfter(now))
            .firstOrNull;
        final span = playing == null
            ? 0
            : playing.stop.difference(playing.start).inMilliseconds;
        final progress = playing == null || span <= 0
            ? null
            : (now.difference(playing.start).inMilliseconds / span).clamp(
                0.0,
                1.0,
              );
        final nextText = next == null ? null : '下一档：${next.title}';
        final favorite = favoriteKeys.contains(channel.key);
        final title = channel.room.name;
        final subtitle =
            playing?.title ??
            [
              if (room.nick.isNotEmpty) room.nick else channel.sourceName,
              if (room.area.isNotEmpty)
                room.area
              else if (channel.group.isNotEmpty)
                channel.group,
              if (room.watching > 0)
                '${room.watching} 人观看'
              else if (room.popularity > 0)
                '热度 ${room.popularity}',
              if (room.liveStatus case final status?) status ? '在播' : '未开播',
            ].join(' · ');
        final hasGuide = channel.guideId.isNotEmpty || programmes.isNotEmpty;
        final canRemoveFromHistory = _section == _LiveSection.history;
        final canRemoveImport = channel.source == importedLiveSource;
        final hasMenu = canRemoveFromHistory || canRemoveImport;
        return _LiveChannelRow(
          repository: _repository,
          source: channel.source,
          image: room.image,
          imageKind: room.cover.isNotEmpty
              ? 'live'
              : room.logo.isNotEmpty
              ? 'icon'
              : 'avatar',
          title: title,
          subtitle: subtitle,
          nextText: nextText,
          progress: progress,
          onOpen: () => _openRoom(channel, playlist: visible),
          actions: [
            if (hasGuide && !hasMenu)
              IconButton(
                tooltip: '节目单',
                icon: const Icon(Icons.calendar_today_outlined),
                onPressed: () => _showGuide(channel, programmes),
              ),
            IconButton(
              icon: Icon(
                favorite ? Icons.star_rounded : Icons.star_border_rounded,
              ),
              tooltip: favorite ? '取消收藏' : '收藏频道',
              onPressed: () => _toggleFavorite(channel),
            ),
            if (hasMenu)
              PopupMenuButton<String>(
                tooltip: '管理频道',
                onSelected: (key) {
                  if (key == 'guide') {
                    unawaited(_showGuide(channel, programmes));
                    return;
                  }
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
                  if (hasGuide)
                    const PopupMenuItem(value: 'guide', child: Text('节目单')),
                  if (canRemoveFromHistory)
                    const PopupMenuItem(value: 'history', child: Text('从历史移除')),
                  if (canRemoveImport)
                    const PopupMenuItem(
                      value: 'imports',
                      child: Text('从导入频道移除'),
                    ),
                ],
              ),
          ],
        );
      },
    );
    return remote ? RefreshIndicator(onRefresh: _refresh, child: list) : list;
  }

  Future<void> _showGuide(
    LiveChannel channel,
    List<LiveProgramme> programmes,
  ) => showDialog<void>(
    context: context,
    builder: (_) => _LiveGuideDialog(channel: channel, programmes: programmes),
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
    final colors = Theme.of(context).colorScheme;
    return PopScope<String>(
      canPop: parent == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (parent != null) ...[
            Row(
              children: [
                IconButton(
                  tooltip: '返回上一级',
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
            ),
            if (parent.id.isNotEmpty) _tile(parent, wholeCategory: true),
            Divider(height: 8, color: colors.outlineVariant),
          ],
          Flexible(
            child: ListView.builder(
              key: ObjectKey(parent),
              primary: false,
              shrinkWrap: true,
              padding: EdgeInsets.zero,
              itemCount: items.length,
              itemBuilder: (context, index) => _tile(items[index]),
            ),
          ),
        ],
      ),
    );
  }

  Widget _tile(LiveCategory item, {bool wholeCategory = false}) {
    final branch = !wholeCategory && item.children.isNotEmpty;
    final selected = branch
        ? _categoryPath([item], widget.selected).isNotEmpty
        : item.id == widget.selected;
    final colors = Theme.of(context).colorScheme;
    return FocusRing(
      radius: 8,
      child: ListTile(
        dense: true,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        selected: selected,
        selectedTileColor: colors.secondaryContainer,
        selectedColor: colors.onSecondaryContainer,
        leading: widget.iconFor(item),
        title: Text(wholeCategory ? '全部${item.name}' : item.name),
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

class _LiveImage extends StatefulWidget {
  _LiveImage({
    required this.repository,
    required this.source,
    required this.kind,
    required this.url,
    required this.placeholder,
    this.width,
    this.height,
    this.cacheWidth,
    this.excludeFromSemantics = false,
  }) : transform = SourceSite.byId(source).imageTransform;

  final AppRepository repository;
  final String source;
  final String kind;
  final String url;
  final Widget placeholder;
  final double? width;
  final double? height;
  final int? cacheWidth;
  final bool excludeFromSemantics;
  final bool transform;

  @override
  State<_LiveImage> createState() => _LiveImageState();
}

class _LiveImageState extends State<_LiveImage> {
  Future<String>? _path;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(_LiveImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.transform != widget.transform ||
        oldWidget.repository != widget.repository ||
        oldWidget.source != widget.source ||
        oldWidget.kind != widget.kind ||
        oldWidget.url != widget.url) {
      _load();
    }
  }

  void _load() {
    _path = widget.transform
        ? widget.repository.liveImage(widget.source, widget.kind, widget.url)
        : null;
  }

  Widget _networkImage() => Image.network(
    widget.url,
    width: widget.width,
    height: widget.height,
    fit: BoxFit.cover,
    cacheWidth: widget.cacheWidth,
    excludeFromSemantics: widget.excludeFromSemantics,
    errorBuilder: (_, _, _) => widget.placeholder,
  );

  @override
  Widget build(BuildContext context) {
    if (_path == null) return _networkImage();
    return FutureBuilder<String>(
      future: _path,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done ||
            !snapshot.hasData) {
          return widget.placeholder;
        }
        final path = snapshot.data!;
        if (path.isEmpty) return _networkImage();
        return Image.file(
          File(path),
          width: widget.width,
          height: widget.height,
          fit: BoxFit.cover,
          excludeFromSemantics: widget.excludeFromSemantics,
          errorBuilder: (_, _, _) => widget.placeholder,
        );
      },
    );
  }
}

class _LiveGuideDialog extends StatefulWidget {
  const _LiveGuideDialog({required this.channel, required this.programmes});

  final LiveChannel channel;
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
    String dayLabel(DateTime day) {
      final diff = day.difference(today).inDays;
      if (diff == 0) return '今天';
      if (diff == 1) return '明天';
      if (diff == 2) return '后天';
      return '${day.month}/${day.day}';
    }

    return AlertDialog(
      title: Text('${widget.channel.room.name} · 节目单'),
      content: SizedBox(
        width: 480,
        height: 520,
        child: widget.programmes.isEmpty
            ? const Text('没有匹配的节目。请检查 M3U 的 tvg-id 和 XMLTV 频道 ID。')
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      spacing: 6,
                      children: [
                        for (final day in days)
                          ChoiceChip(
                            label: Text(dayLabel(day)),
                            selected: selected == day,
                            onSelected: (_) => setState(() => _day = day),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: items.isEmpty
                        ? const Center(child: Text('当天没有节目'))
                        : ListView.builder(
                            itemCount: items.length,
                            itemBuilder: (context, index) {
                              final entry = items[index];
                              final live =
                                  !entry.start.isAfter(now) &&
                                  entry.stop.isAfter(now);
                              return ListTile(
                                selected: live,
                                selectedTileColor: colors.primaryContainer,
                                selectedColor: colors.onPrimaryContainer,
                                leading: live
                                    ? Icon(
                                        Icons.play_circle_fill_rounded,
                                        color: colors.primary,
                                      )
                                    : null,
                                title: Text(
                                  '${live ? '正在播放 · ' : ''}${entry.title}',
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
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

class _LiveChannelRow extends StatelessWidget {
  const _LiveChannelRow({
    required this.repository,
    required this.source,
    required this.image,
    required this.imageKind,
    required this.title,
    required this.subtitle,
    required this.onOpen,
    required this.actions,
    this.nextText,
    this.progress,
  });

  final AppRepository repository;
  final String source;
  final String image;
  final String imageKind;
  final String title;
  final String subtitle;
  final VoidCallback onOpen;
  final List<Widget> actions;
  final String? nextText;
  final double? progress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final placeholder = ColoredBox(
      color: colors.surfaceContainerHighest,
      child: Center(
        child: Icon(Icons.live_tv_outlined, color: colors.onSurfaceVariant),
      ),
    );
    final uri = liveHttpUri(image);
    return LayoutBuilder(
      builder: (context, constraints) {
        final coverWidth = (constraints.maxWidth * .30)
            .clamp(72.0, 176.0)
            .toDouble();
        return InkWell(
          onTap: onOpen,
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 7),
            child: Row(
              children: [
                SizedBox(
                  width: coverWidth,
                  height: coverWidth * 9 / 16,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: uri == null
                        ? placeholder
                        : _LiveImage(
                            repository: repository,
                            source: source,
                            kind: imageKind,
                            url: uri.toString(),
                            cacheWidth:
                                (coverWidth *
                                        MediaQuery.devicePixelRatioOf(context))
                                    .ceil(),
                            excludeFromSemantics: true,
                            placeholder: placeholder,
                          ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: theme.textTheme.titleSmall,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (subtitle.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(
                          subtitle,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                      if (nextText case final text?) ...[
                        const SizedBox(height: 2),
                        Text(
                          text,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                            fontSize: 11,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                      if (progress case final value?) ...[
                        const SizedBox(height: 4),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(2),
                          child: LinearProgressIndicator(
                            value: value,
                            minHeight: 3,
                            backgroundColor: colors.surfaceContainerHighest,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                ...actions,
              ],
            ),
          ),
        );
      },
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
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('从链接导入'),
    content: TextField(
      autofocus: true,
      keyboardType: TextInputType.url,
      decoration: const InputDecoration(hintText: 'https://'),
      onChanged: (text) => setState(() => _uri = liveHttpUri(text.trim())),
      onSubmitted: (_) {
        if (_uri != null) Navigator.pop(context, _uri);
      },
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: _uri == null ? null : () => Navigator.pop(context, _uri),
        child: const Text('导入'),
      ),
    ],
  );
}
