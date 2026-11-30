import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';

import 'package:flutter/material.dart';

import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../shell/app_shell.dart';
import '../widgets/focus_ring.dart';
import '../widgets/status_view.dart';
import 'live_library.dart';
import 'live_player_page.dart';

enum _LiveSection { channels, favorites, history }

enum _LiveAction { playlistFile, playlistUrl, guideFile, guideUrl }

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
  String _error = '';
  int _generation = 0;
  bool _ready = false;
  bool _importing = false;
  _LiveSection _section = _LiveSection.channels;
  String _query = '';
  final _search = TextEditingController();
  final _seenChannels = <String, LiveChannel>{};

  List<LiveChannel> _list(String key) =>
      LiveChannel.read(widget.store.liveLibrary[key]);

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_ready) return;
    _ready = true;
    _repository = AppScope.of(context).repository;
    _sources = [
      for (final site in SourceSite.allValues)
        if (site.live &&
            SourceSite.isAvailable(site.id) &&
            widget.store.sourceEnabled(site.id))
          site,
    ];
    if (_sources.isEmpty) {
      _source = importedLiveSource;
      _loading = false;
      return;
    }
    _source = _sources.first.id;
    unawaited(_load());
  }

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final categories = await _repository.liveCategories(_source);
      if (!mounted || generation != _generation) return;
      final category = categories.isEmpty ? '' : categories.first.id;
      final rooms = await _repository.liveRooms(_source, category);
      if (!mounted || generation != _generation) return;
      _rememberRooms(rooms);
      setState(() {
        _categories = categories;
        _category = category;
        _rooms = rooms;
        _loading = false;
      });
    } catch (failure) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _error = '$failure';
      });
    }
  }

  Future<void> _loadRooms() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final rooms = await _repository.liveRooms(_source, _category);
      if (!mounted || generation != _generation) return;
      _rememberRooms(rooms);
      setState(() {
        _rooms = rooms;
        _loading = false;
      });
    } catch (failure) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _error = '$failure';
      });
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
    if (id == _source) return;
    setState(() {
      _source = id;
      _categories = const [];
      _category = '';
      _rooms = const [];
    });
    if (id == importedLiveSource) {
      _generation++;
      setState(() {
        _loading = false;
        _error = '';
      });
    } else {
      unawaited(_load());
    }
  }

  void _selectCategory(String id) {
    if (id == _category) return;
    setState(() => _category = id);
    unawaited(_loadRooms());
  }

  void _retry() {
    if (_categories.isEmpty) {
      unawaited(_load());
    } else {
      unawaited(_loadRooms());
    }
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

  void _openRoom(LiveChannel channel) {
    final epoch = widget.store.profileEpoch;
    openPage<void>(
      context,
      (_) => LivePlayerPage(
        store: widget.store,
        source: channel.source,
        sourceName: channel.sourceName,
        room: channel.room,
        directMedia: channel.url.isEmpty
            ? null
            : LiveMedia(url: channel.url, headers: channel.headers),
        onStarted: () => unawaited(
          _changeLibrary(
            epoch,
            'history',
            (items) => [
              channel.toJson(),
              ...LiveChannel.read(items)
                  .where((item) => item.key != channel.key)
                  .take(99)
                  .map((item) => item.toJson()),
            ],
          ),
        ),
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
    if (_importing) return;
    final guide =
        action == _LiveAction.guideFile || action == _LiveAction.guideUrl;
    final remote =
        action == _LiveAction.playlistUrl || action == _LiveAction.guideUrl;
    final epoch = widget.store.profileEpoch;
    setState(() => _importing = true);
    try {
      Uri? base;
      final List<int> bytes;
      if (remote) {
        base = await _promptUrl();
        if (base == null || !mounted) return;
        final client = HttpClient()
          ..connectionTimeout = const Duration(seconds: 12);
        try {
          final request = await client
              .getUrl(base)
              .timeout(const Duration(seconds: 15));
          final response = await request.close().timeout(
            const Duration(seconds: 15),
          );
          if (response.statusCode != 200) {
            throw HttpException('HTTP ${response.statusCode}');
          }
          for (final redirect in response.redirects) {
            base = base!.resolveUri(redirect.location);
          }
          bytes = await readLiveImport(
            response,
          ).timeout(const Duration(seconds: 30));
        } finally {
          client.close(force: true);
        }
      } else {
        base = null;
        final file = await FilePicker.pickFile(
          type: FileType.custom,
          allowedExtensions: guide ? ['xml', 'xmltv', 'gz'] : ['m3u', 'm3u8'],
        );
        if (file == null || !mounted) return;
        final length = await file.length();
        if (length == null || length > liveImportLimit) {
          throw const FormatException('文件超出大小限制');
        }
        bytes = await file.readAsBytes();
        if (bytes.length > liveImportLimit) {
          throw const FormatException('文件超出大小限制');
        }
      }
      if (!mounted || epoch != widget.store.profileEpoch) return;
      final text = decodeLiveImport(bytes);
      if (guide) {
        final programmes = parseLiveGuide(text, now: DateTime.now());
        if (programmes.isEmpty) {
          _message('节目单没有当前或未来七天的节目');
          return;
        }
        await widget.store.updateLiveLibrary(
          (data) => {
            ...data,
            'guide': programmes.map((item) => item.toJson()).toList(),
          },
        );
        if (mounted) _message('已导入 ${programmes.length} 条节目');
      } else {
        final channels = parseLivePlaylist(text, base: base);
        if (channels.isEmpty) {
          _message('列表中没有可用的 HTTP 或 HTTPS 频道');
          return;
        }
        await widget.store.updateLiveLibrary(
          (data) => {
            ...data,
            'imports': {
              for (final item in LiveChannel.read(data['imports']))
                item.key: item.toJson(),
              for (final item in channels) item.key: item.toJson(),
            }.values.toList(),
          },
        );
        if (!mounted) return;
        setState(() {
          _section = _LiveSection.channels;
          _query = '';
          _search.clear();
        });
        _selectSource(importedLiveSource);
        _message('已读取 ${channels.length} 个频道');
      }
    } catch (_) {
      if (mounted) {
        _message(guide ? '节目单导入失败，请检查 XMLTV 格式' : '播放列表导入失败，请检查链接或文件');
      }
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  void _message(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  @override
  Widget build(BuildContext context) {
    final form = AppScope.formFactorOf(context);
    final inset = form == FormFactor.phone ? 12.0 : 24.0;
    return Scaffold(
      appBar: AppBar(
        title: const Text('直播'),
        actions: [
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
              _chipsRow(inset, [
                _chip(
                  '频道',
                  _section == _LiveSection.channels,
                  () => setState(() => _section = _LiveSection.channels),
                ),
                _chip(
                  '收藏',
                  _section == _LiveSection.favorites,
                  () => setState(() => _section = _LiveSection.favorites),
                ),
                _chip(
                  '历史',
                  _section == _LiveSection.history,
                  () => setState(() => _section = _LiveSection.history),
                ),
              ]),
              Padding(
                padding: EdgeInsets.fromLTRB(inset, 4, inset, 4),
                child: TextField(
                  controller: _search,
                  onChanged: (value) =>
                      setState(() => _query = value.trim().toLowerCase()),
                  decoration: InputDecoration(
                    hintText: '搜索频道或分组',
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: _search.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: '清除搜索',
                            onPressed: () => setState(() {
                              _search.clear();
                              _query = '';
                            }),
                            icon: const Icon(Icons.close_rounded),
                          ),
                    isDense: true,
                  ),
                ),
              ),
              if (_section == _LiveSection.channels && _query.isEmpty) ...[
                _chipsRow(inset, [
                  for (final site in _sources)
                    _chip(
                      site.name,
                      site.id == _source,
                      () => _selectSource(site.id),
                    ),
                  _chip(
                    '导入频道',
                    _source == importedLiveSource,
                    () => _selectSource(importedLiveSource),
                  ),
                ]),
                if (_categories.isNotEmpty || _source == importedLiveSource)
                  _chipsRow(inset, [
                    if (_source == importedLiveSource) ...[
                      _chip(
                        '全部',
                        _category.isEmpty,
                        () => setState(() => _category = ''),
                      ),
                      for (final group
                          in _list('imports')
                              .map((item) => item.group)
                              .where((group) => group.isNotEmpty)
                              .toSet())
                        _chip(
                          group,
                          _category == group,
                          () => setState(() => _category = group),
                        ),
                    ] else
                      for (final category in _categories)
                        _chip(
                          category.name,
                          category.id == _category,
                          () => _selectCategory(category.id),
                        ),
                  ]),
              ],
              Expanded(child: _body(inset)),
            ],
          ),
        ),
      ),
    );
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
    padding: EdgeInsets.fromLTRB(inset, 8, inset, 4),
    child: Row(spacing: 8, children: chips),
  );

  Widget _body(double inset) {
    final imported = _list('imports');
    final favorites = _list('favorites');
    final favoriteKeys = favorites.map((item) => item.key).toSet();
    final history = _list('history');
    if (_section == _LiveSection.channels &&
        _query.isEmpty &&
        _source != importedLiveSource) {
      if (_loading) return const StatusView.loading(title: '正在加载频道');
      if (_error.isNotEmpty) {
        return StatusView(
          title: '暂时无法加载',
          message: _error,
          icon: Icons.cloud_off_rounded,
          action: '重试',
          onAction: _retry,
        );
      }
    }

    final channels = switch (_section) {
      _LiveSection.favorites => favorites,
      _LiveSection.history => history,
      _LiveSection.channels when _query.isNotEmpty => {
        ..._seenChannels,
        for (final channel in [...favorites, ...history, ...imported])
          channel.key: channel,
      }.values,
      _LiveSection.channels when _source == importedLiveSource =>
        imported.where(
          (channel) => _category.isEmpty || channel.group == _category,
        ),
      _LiveSection.channels => _rooms.map(_channel),
    };
    final visible = channels
        .where(
          (channel) => [
            channel.room.name,
            channel.group,
            channel.sourceName,
          ].any((value) => value.toLowerCase().contains(_query)),
        )
        .toList();
    if (visible.isEmpty) {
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
    return ListView.separated(
      padding: EdgeInsets.fromLTRB(inset, 4, inset, 16),
      itemCount: visible.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final channel = visible[index];
        final programmes =
            guide[channel.guideId.isEmpty
                ? channel.room.id
                : channel.guideId] ??
            const [];
        final playing = programmes
            .where((entry) => !entry.start.isAfter(now))
            .firstOrNull;
        final favorite = favoriteKeys.contains(channel.key);
        return ListTile(
          leading: liveHttpUri(channel.room.logo) == null
              ? const Icon(Icons.live_tv_outlined)
              : ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: Image.network(
                    channel.room.logo,
                    width: 44,
                    height: 34,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) =>
                        const Icon(Icons.live_tv_outlined),
                  ),
                ),
          title: Text(
            channel.room.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(
            playing?.title ??
                (channel.group.isEmpty
                    ? channel.sourceName
                    : '${channel.sourceName} · ${channel.group}'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          onTap: () => _openRoom(channel),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (channel.guideId.isNotEmpty || programmes.isNotEmpty)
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
              if (_section == _LiveSection.history ||
                  channel.source == importedLiveSource)
                PopupMenuButton<String>(
                  tooltip: '管理频道',
                  onSelected: (key) => unawaited(
                    _changeLibrary(
                      widget.store.profileEpoch,
                      key,
                      (items) => [
                        for (final item in LiveChannel.read(items))
                          if (item.key != channel.key) item.toJson(),
                      ],
                    ),
                  ),
                  itemBuilder: (_) => [
                    if (_section == _LiveSection.history)
                      const PopupMenuItem(
                        value: 'history',
                        child: Text('从历史移除'),
                      ),
                    if (channel.source == importedLiveSource)
                      const PopupMenuItem(
                        value: 'imports',
                        child: Text('从导入频道移除'),
                      ),
                  ],
                ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _showGuide(
    LiveChannel channel,
    List<LiveProgramme> programmes,
  ) => showDialog<void>(
    context: context,
    builder: (context) {
      final local = MaterialLocalizations.of(context);
      return AlertDialog(
        title: Text('${channel.room.name} · 节目单'),
        content: SizedBox(
          width: 400,
          child: programmes.isEmpty
              ? const Text('没有匹配的节目。请检查 M3U 的 tvg-id 和 XMLTV 频道 ID。')
              : ListView.builder(
                  shrinkWrap: true,
                  itemCount: programmes.length,
                  itemBuilder: (_, index) {
                    final entry = programmes[index];
                    return ListTile(
                      title: Text(entry.title),
                      subtitle: Text(
                        '${local.formatShortDate(entry.start)} '
                        '${local.formatTimeOfDay(TimeOfDay.fromDateTime(entry.start))}'
                        '–${local.formatTimeOfDay(TimeOfDay.fromDateTime(entry.stop))}',
                      ),
                    );
                  },
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      );
    },
  );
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
