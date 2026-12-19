import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../local_store.dart';
import 'live_library.dart';

const liveGuideRefreshInterval = Duration(hours: 12);

String liveSubscriptionId(String value) =>
    'sub-${sha256.convert(utf8.encode(value)).toString().substring(0, 16)}';

String liveGuideSourceId(String value) =>
    'guide-${sha256.convert(utf8.encode(value)).toString().substring(0, 16)}';

String _formatTime(int millis) {
  if (millis <= 0) return '从未更新';
  final time = DateTime.fromMillisecondsSinceEpoch(millis);
  String two(int value) => value.toString().padLeft(2, '0');
  return '${time.month}/${time.day} ${two(time.hour)}:${two(time.minute)}';
}

Future<void> _updateLibrary(
  LocalStore store,
  Map<String, Object?> Function(Map<String, Object?>) update,
) => store.updateLiveLibrary(update);

Future<void> refreshLiveSubscription(
  LocalStore store,
  Map<String, dynamic> subscription,
) async {
  final url = subscription['url'] is String ? subscription['url'] as String : '';
  if (url.isEmpty) throw StateError('文件导入的订阅需要重新导入文件才能更新');
  final fetched = await fetchLiveImportUri(Uri.parse(url));
  final channels = parseLivePlaylist(fetched.text, base: fetched.base);
  if (channels.isEmpty) throw const FormatException('列表中没有任何有效的 HTTP/HTTPS 频道');
  final id = subscription['id'] as String;
  final now = DateTime.now().millisecondsSinceEpoch;
  await _updateLibrary(store, (data) {
    final existing = LiveChannel.read(data['imports']);
    final kept = existing.where((channel) => channel.subscription != id);
    final merged = <String, LiveChannel>{
      for (final channel in kept) channel.key: channel,
      for (final channel in channels) channel.key: channel.withSubscription(id),
    };
    final subscriptions = readLiveSubscriptions(data['subscriptions']);
    return {
      ...data,
      'imports': [for (final channel in merged.values) channel.toJson()],
      'subscriptions': [
        for (final item in subscriptions)
          if (item['id'] == id)
            {
              ...item,
              'updatedAt': now,
              'count': channels.length,
            }
          else
            item,
      ],
    };
  });
}

Future<void> _refreshGuide(
  LocalStore store,
  Map<String, dynamic> source, {
  DateTime? now,
}) async {
  final url = source['url'] is String ? source['url'] as String : '';
  if (url.isEmpty) throw StateError('文件导入的节目单源需要重新导入文件才能更新');
  final fetched = await fetchLiveImportUri(Uri.parse(url));
  final id = source['id'] as String;
  final stamp = now ?? DateTime.now();
  final programmes = parseLiveGuide(
    fetched.text,
    now: stamp,
    source: id,
  );
  if (programmes.isEmpty) throw const FormatException('节目单没有当前或未来七天的节目');
  await _updateLibrary(store, (data) {
    final merged = mergeLiveProgrammes(
      LiveProgramme.read(data['guide']),
      id,
      programmes,
      now: stamp,
    );
    final sources = readLiveGuideSources(data['guideSources']);
    final updatedAt = stamp.millisecondsSinceEpoch;
    return {
      ...data,
      'guide': [for (final item in merged) item.toJson()],
      'guideSources': [
        for (final item in sources)
          if (item['id'] == id)
            {
              ...item,
              'updatedAt': updatedAt,
              'count': programmes.length,
            }
          else
            item,
      ],
    };
  });
}

Future<({int count, String id})> importLiveGuide(
  LocalStore store, {
  required String text,
  required String name,
  String url = '',
  String? id,
  DateTime? now,
}) async {
  final stamp = now ?? DateTime.now();
  final sourceId = id ?? liveGuideSourceId(url.isEmpty ? name : url);
  final programmes = parseLiveGuide(text, now: stamp, source: sourceId);
  if (programmes.isEmpty) {
    throw const FormatException('节目单没有当前或未来七天的节目');
  }
  await _updateLibrary(store, (data) {
    final merged = mergeLiveProgrammes(
      LiveProgramme.read(data['guide']),
      sourceId,
      programmes,
      now: stamp,
    );
    final sources = readLiveGuideSources(data['guideSources']);
    final record = {
      'id': sourceId,
      'name': name,
      if (url.isNotEmpty) 'url': url,
      'updatedAt': stamp.millisecondsSinceEpoch,
      'count': programmes.length,
    };
    final exists = sources.any((item) => item['id'] == sourceId);
    return {
      ...data,
      'guide': [for (final item in merged) item.toJson()],
      'guideSources': exists
          ? [for (final item in sources) item['id'] == sourceId ? record : item]
          : [...sources, record],
    };
  });
  return (count: programmes.length, id: sourceId);
}

Future<void> refreshStaleLiveGuides(
  LocalStore store, {
  DateTime? now,
}) async {
  final stamp = now ?? DateTime.now();
  final sources = readLiveGuideSources(store.liveLibrary['guideSources']);
  for (final source in sources) {
    final url = source['url'] is String ? source['url'] as String : '';
    if (url.isEmpty) continue;
    final updated = source['updatedAt'] is int
        ? source['updatedAt'] as int
        : 0;
    final stale =
        updated <= 0 ||
        stamp.millisecondsSinceEpoch - updated >=
            liveGuideRefreshInterval.inMilliseconds;
    if (!stale) continue;
    try {
      await _refreshGuide(store, source, now: stamp);
    } catch (_) {}
  }
}

Future<void> refreshStaleLiveSubscriptions(
  LocalStore store, {
  DateTime? now,
}) async {
  final stamp = (now ?? DateTime.now()).millisecondsSinceEpoch;
  final subscriptions = readLiveSubscriptions(
    store.liveLibrary['subscriptions'],
  );
  for (final subscription in subscriptions) {
    final url = subscription['url'] is String
        ? subscription['url'] as String
        : '';
    if (url.isEmpty || subscription['autoRefresh'] == false) continue;
    final interval = subscription['intervalHours'] is int
        ? subscription['intervalHours'] as int
        : 12;
    final updated = subscription['updatedAt'] is int
        ? subscription['updatedAt'] as int
        : 0;
    if (updated > 0 && stamp - updated < interval * 3600000) continue;
    try {
      await refreshLiveSubscription(store, subscription);
    } catch (_) {}
  }
}

Future<String?> exportLivePlaylistFile(
  List<LiveChannel> channels,
  String fileName,
) async {
  final content = buildLivePlaylist(channels);
  final saved = await FilePicker.saveFile(
    fileName: fileName,
    bytes: Uint8List.fromList(utf8.encode(content)),
    mimeType: 'audio/x-mpegurl',
  );
  return saved == null ? null : '已导出 ${channels.length} 个频道';
}

Future<void> showLiveImportManager(
  BuildContext context, {
  required LocalStore store,
  VoidCallback? onChanged,
}) => showDialog<void>(
  context: context,
  builder: (_) => _LiveImportManager(store: store, onChanged: onChanged),
);

class _LiveImportManager extends StatelessWidget {
  const _LiveImportManager({required this.store, this.onChanged});

  final LocalStore store;
  final VoidCallback? onChanged;

  Future<void> _message(BuildContext context, String text) async {
    if (!context.mounted) return;
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _refresh(
    BuildContext context,
    Map<String, dynamic> subscription,
  ) async {
    try {
      await refreshLiveSubscription(store, subscription);
      onChanged?.call();
      if (context.mounted) await _message(context, '订阅已刷新');
    } catch (error) {
      if (context.mounted) {
        await _message(context, error is StateError ? error.message : '刷新失败：$error');
      }
    }
  }

  Future<void> _rename(
    BuildContext context,
    Map<String, dynamic> subscription,
  ) async {
    final controller = TextEditingController(
      text: subscription['name'] as String? ?? '',
    );
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('重命名导入源'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: '名称'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name == null || name.isEmpty) return;
    final id = subscription['id'];
    await _updateLibrary(store, (data) => {
      ...data,
      'subscriptions': [
        for (final item in readLiveSubscriptions(data['subscriptions']))
          if (item['id'] == id) {...item, 'name': name} else item,
      ],
    });
    onChanged?.call();
  }

  Future<void> _delete(
    BuildContext context,
    Map<String, dynamic> subscription,
  ) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除导入源？'),
        content: Text('会移除「${subscription['name']}」下的所有导入频道，收藏与历史记录保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (accepted != true) return;
    final id = subscription['id'];
    await _updateLibrary(store, (data) => {
      ...data,
      'subscriptions': [
        for (final item in readLiveSubscriptions(data['subscriptions']))
          if (item['id'] != id) item,
      ],
      'imports': [
        for (final channel in LiveChannel.read(data['imports']))
          if (channel.subscription != id) channel.toJson(),
      ],
    });
    onChanged?.call();
  }

  Future<void> _toggleAuto(
    BuildContext context,
    Map<String, dynamic> subscription,
  ) async {
    final id = subscription['id'];
    final enabled = subscription['autoRefresh'] == false;
    await _updateLibrary(store, (data) => {
      ...data,
      'subscriptions': [
        for (final item in readLiveSubscriptions(data['subscriptions']))
          if (item['id'] == id)
            {
              ...item,
              'autoRefresh': enabled,
              if (item['intervalHours'] is! int) 'intervalHours': 12,
            }
          else
            item,
      ],
    });
    onChanged?.call();
  }

  Future<void> _exportAll(BuildContext context) async {
    try {
      final channels = LiveChannel.read(store.liveLibrary['imports']);
      if (channels.isEmpty) {
        await _message(context, '还没有可导出的导入频道');
        return;
      }
      final message = await exportLivePlaylistFile(channels, 'shijie-channels.m3u');
      if (context.mounted) await _message(context, message ?? '已取消导出');
    } catch (error) {
      if (context.mounted) await _message(context, '导出失败：$error');
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      final subscriptions = readLiveSubscriptions(
        store.liveLibrary['subscriptions'],
      );
      return AlertDialog(
        title: const Text('导入源管理'),
        content: SizedBox(
          width: 520,
          child: subscriptions.isEmpty
              ? const Text('还没有导入源。可从右上角菜单导入 M3U 文件或链接。')
              : ListView(
                  shrinkWrap: true,
                  children: [
                    for (final subscription in subscriptions)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          subscription['name'] as String? ?? '未命名',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          '${subscription['count'] ?? 0} 个频道 · ${subscription['autoRefresh'] == false ? '手动更新' : '每 ${subscription['intervalHours'] is int ? subscription['intervalHours'] : 12} 小时自动更新'}'
                          ' · ${_formatTime(subscription['updatedAt'] is int ? subscription['updatedAt'] as int : 0)}'
                          '${(subscription['url'] as String? ?? '').isNotEmpty ? '\n${subscription['url']}' : ''}',
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if ((subscription['url'] as String? ?? '').isNotEmpty)
                              IconButton(
                                tooltip: subscription['autoRefresh'] == false
                                    ? '开启自动更新'
                                    : '关闭自动更新',
                                onPressed: () => _toggleAuto(context, subscription),
                                icon: Icon(
                                  subscription['autoRefresh'] == false
                                      ? Icons.sync_disabled_rounded
                                      : Icons.sync_rounded,
                                ),
                              ),
                            if ((subscription['url'] as String? ?? '').isNotEmpty)
                              IconButton(
                                tooltip: '刷新订阅',
                                onPressed: () => _refresh(context, subscription),
                                icon: const Icon(Icons.refresh_rounded),
                              ),
                            IconButton(
                              tooltip: '管理频道',
                              onPressed: () => showDialog<void>(
                                context: context,
                                builder: (_) => _LiveChannelsManager(
                                  store: store,
                                  subscription: subscription,
                                  onChanged: onChanged,
                                ),
                              ),
                              icon: const Icon(Icons.tv_rounded),
                            ),
                            IconButton(
                              tooltip: '重命名',
                              onPressed: () => _rename(context, subscription),
                              icon: const Icon(Icons.edit_outlined),
                            ),
                            IconButton(
                              tooltip: '删除导入源',
                              onPressed: () => _delete(context, subscription),
                              icon: const Icon(Icons.delete_outline),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => _exportAll(context),
            child: const Text('导出全部 M3U'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      );
    },
  );
}

class _LiveChannelsManager extends StatefulWidget {
  const _LiveChannelsManager({
    required this.store,
    required this.subscription,
    this.onChanged,
  });

  final LocalStore store;
  final Map<String, dynamic> subscription;
  final VoidCallback? onChanged;

  @override
  State<_LiveChannelsManager> createState() => _LiveChannelsManagerState();
}

class _LiveChannelsManagerState extends State<_LiveChannelsManager> {
  late final String _id = widget.subscription['id'] as String;
  late List<LiveChannel> _channels;
  final _selected = <String>{};

  @override
  void initState() {
    super.initState();
    _channels = [
      for (final channel in LiveChannel.read(
        widget.store.liveLibrary['imports'],
      ))
        if (channel.subscription == _id) channel,
    ];
  }

  Future<void> _persist() async {
    await _updateLibrary(widget.store, (data) {
      final all = <String, LiveChannel>{
        for (final channel in LiveChannel.read(data['imports']))
          if (channel.subscription != _id) channel.key: channel,
        for (final channel in _channels)
          channel.key: channel.withSubscription(_id),
      };
      return {
        ...data,
        'imports': [for (final channel in all.values) channel.toJson()],
        'subscriptions': [
          for (final item in readLiveSubscriptions(data['subscriptions']))
            if (item['id'] == _id)
              {...item, 'count': _channels.length}
            else
              item,
        ],
      };
    });
    widget.onChanged?.call();
  }

  Future<void> _edit(int index) async {
    final channel = _channels[index];
    final name = TextEditingController(text: channel.room.name);
    final group = TextEditingController(text: channel.group);
    final url = TextEditingController(text: channel.url);
    final guideId = TextEditingController(text: channel.guideId);
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('编辑频道'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: name,
                  decoration: const InputDecoration(labelText: '频道名称'),
                ),
                TextField(
                  controller: group,
                  decoration: const InputDecoration(labelText: '分组'),
                ),
                TextField(
                  controller: url,
                  decoration: const InputDecoration(labelText: '播放地址'),
                ),
                TextField(
                  controller: guideId,
                  decoration: const InputDecoration(labelText: '节目单 ID'),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (saved == true) {
      final nextUrl = url.text.trim();
      if (nextUrl.isEmpty || liveHttpUri(nextUrl) == null) {
        if (mounted) {
          ScaffoldMessenger.maybeOf(
            context,
          )?.showSnackBar(const SnackBar(content: Text('播放地址需要以 http:// 或 https:// 开头')));
        }
      } else {
        setState(() {
          _channels[index] = channel.edited(
            name: name.text.trim().isEmpty ? channel.room.name : name.text.trim(),
            group: group.text.trim(),
            url: nextUrl,
            guideId: guideId.text.trim(),
          );
        });
        await _persist();
      }
    }
    name.dispose();
    group.dispose();
    url.dispose();
    guideId.dispose();
  }

  Future<void> _deleteSelected() async {
    if (_selected.isEmpty) return;
    setState(() {
      _channels.removeWhere(
        (channel) => _selected.contains('${channel.key}|${channel.url}'),
      );
      _selected.clear();
    });
    await _persist();
  }

  Future<void> _export() async {
    if (_channels.isEmpty) return;
    try {
      final message = await exportLivePlaylistFile(
        _channels,
        '${(widget.subscription['name'] as String? ?? 'channels').replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')}.m3u',
      );
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text(message ?? '已取消导出')));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text('导出失败：$error')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text('${widget.subscription['name']} · 频道管理'),
      content: SizedBox(
        width: 560,
        height: 500,
        child: Column(
          children: [
            Expanded(
              child: _channels.isEmpty
                  ? const Center(child: Text('这个导入源没有频道'))
                  : ReorderableListView.builder(
                      buildDefaultDragHandles: false,
                      itemCount: _channels.length,
                      onReorderItem: (oldIndex, newIndex) async {
                        setState(() {
                          final channel = _channels.removeAt(oldIndex);
                          _channels.insert(newIndex, channel);
                        });
                        await _persist();
                      },
                      itemBuilder: (context, index) {
                        final channel = _channels[index];
                        final token = '${channel.key}|${channel.url}';
                        return ListTile(
                          key: ValueKey('$token|$index'),
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Checkbox(
                            value: _selected.contains(token),
                            onChanged: (value) {
                              setState(() {
                                if (value == true) {
                                  _selected.add(token);
                                } else {
                                  _selected.remove(token);
                                }
                              });
                            },
                          ),
                          title: Text(
                            channel.room.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            [channel.group, channel.url]
                                .where((item) => item.isNotEmpty)
                                .join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: '编辑频道',
                                onPressed: () => _edit(index),
                                icon: const Icon(Icons.edit_outlined, size: 20),
                              ),
                              ReorderableDragStartListener(
                                index: index,
                                child: Padding(
                                  padding: const EdgeInsets.all(8),
                                  child: Icon(
                                    Icons.drag_handle_rounded,
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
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
          onPressed: _selected.isEmpty ? null : _deleteSelected,
          child: Text('删除所选 (${_selected.length})'),
        ),
        TextButton(
          onPressed: _channels.isEmpty ? null : _export,
          child: const Text('导出 M3U'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

Future<void> showLiveGuideManager(
  BuildContext context, {
  required LocalStore store,
  VoidCallback? onChanged,
}) => showDialog<void>(
  context: context,
  builder: (_) => _LiveGuideManager(store: store, onChanged: onChanged),
);

class _LiveGuideManager extends StatelessWidget {
  const _LiveGuideManager({required this.store, this.onChanged});

  final LocalStore store;
  final VoidCallback? onChanged;

  Future<void> _refresh(
    BuildContext context,
    Map<String, dynamic> source,
  ) async {
    try {
      await _refreshGuide(store, source);
      onChanged?.call();
      if (context.mounted) {
        ScaffoldMessenger.maybeOf(
          context,
        )?.showSnackBar(const SnackBar(content: Text('节目单已刷新')));
      }
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text(
              error is StateError ? error.message : '刷新失败：$error',
            ),
          ),
        );
      }
    }
  }

  Future<void> _rename(
    BuildContext context,
    Map<String, dynamic> source,
  ) async {
    final controller = TextEditingController(
      text: source['name'] as String? ?? '',
    );
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('重命名节目单源'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: '名称'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name == null || name.isEmpty) return;
    final id = source['id'];
    await _updateLibrary(store, (data) => {
      ...data,
      'guideSources': [
        for (final item in readLiveGuideSources(data['guideSources']))
          if (item['id'] == id) {...item, 'name': name} else item,
      ],
    });
    onChanged?.call();
  }

  Future<void> _delete(
    BuildContext context,
    Map<String, dynamic> source,
  ) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除节目单源？'),
        content: Text('会移除「${source['name']}」提供的节目单，不影响其他来源。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (accepted != true) return;
    final id = source['id'];
    await _updateLibrary(store, (data) => {
      ...data,
      'guideSources': [
        for (final item in readLiveGuideSources(data['guideSources']))
          if (item['id'] != id) item,
      ],
      'guide': [
        for (final item in LiveProgramme.read(data['guide']))
          if (item.source != id) item.toJson(),
      ],
    });
    onChanged?.call();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      final sources = readLiveGuideSources(store.liveLibrary['guideSources']);
      return AlertDialog(
        title: const Text('节目单源管理'),
        content: SizedBox(
          width: 520,
          child: sources.isEmpty
              ? const Text('还没有节目单源。可从右上角菜单导入 XMLTV 文件或链接。')
              : ListView(
                  shrinkWrap: true,
                  children: [
                    for (final source in sources)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          source['name'] as String? ?? '未命名',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          '${source['count'] ?? 0} 条节目 · ${_formatTime(source['updatedAt'] is int ? source['updatedAt'] as int : 0)}'
                          '${(source['url'] as String? ?? '').isNotEmpty ? '\n${source['url']}' : ''}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if ((source['url'] as String? ?? '').isNotEmpty)
                              IconButton(
                                tooltip: '刷新节目单',
                                onPressed: () => _refresh(context, source),
                                icon: const Icon(Icons.refresh_rounded),
                              ),
                            IconButton(
                              tooltip: '重命名',
                              onPressed: () => _rename(context, source),
                              icon: const Icon(Icons.edit_outlined),
                            ),
                            IconButton(
                              tooltip: '删除节目单源',
                              onPressed: () => _delete(context, source),
                              icon: const Icon(Icons.delete_outline),
                            ),
                          ],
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
    },
  );
}
