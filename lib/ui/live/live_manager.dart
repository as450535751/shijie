import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';
import 'channels/live_channel_organization.dart';
import 'channels/live_channel_organization_panel.dart';
import 'live_library.dart';

const liveGuideRefreshInterval = Duration(hours: 12);

String liveSubscriptionId(String value) =>
    'sub-${sha256.convert(utf8.encode(value)).toString().substring(0, 16)}';

String liveGuideSourceId(String value) =>
    'guide-${sha256.convert(utf8.encode(value)).toString().substring(0, 16)}';

String _formatTime(int millis) {
  if (millis <= 0) return tr('从未更新');
  final time = DateTime.fromMillisecondsSinceEpoch(millis);
  String two(int value) => value.toString().padLeft(2, '0');
  return '${time.month}/${time.day} ${two(time.hour)}:${two(time.minute)}';
}

Future<void> _updateLibrary(
  LocalStore store,
  Map<String, Object?> Function(Map<String, Object?>) update,
) => store.updateLiveLibrary(update);

Future<void> updateLiveChannelOrganization(
  LocalStore store,
  LiveChannelOrganization organization, {
  int? expectedEpoch,
}) async {
  final epoch = expectedEpoch ?? store.profileEpoch;
  if (store.locked || store.profileEpoch != epoch) {
    throw StateError('当前用户已变更，请重试');
  }
  await _updateLibrary(store, (data) {
    if (store.locked || store.profileEpoch != epoch) {
      throw StateError('当前用户已变更，请重试');
    }
    return {...data, liveChannelOrganizationKey: organization.toJson()};
  });
}

Future<bool> removeLiveChannelsAfterConfirmation(
  LocalStore store,
  LiveChannelCleanupPreview preview, {
  int? expectedEpoch,
}) async {
  final epoch = expectedEpoch ?? store.profileEpoch;
  if (store.locked || store.profileEpoch != epoch) return false;
  var applied = false;
  await _updateLibrary(store, (data) {
    if (store.locked || store.profileEpoch != epoch) return data;
    final current = LiveChannel.read(data['imports']);
    if (!preview.matches(current)) return data;
    final remaining = [
      for (final channel in current)
        if (!preview.keys.contains(channel.key)) channel,
    ];
    final counts = <String, int>{};
    final subscriptionIds = <String>{};
    for (final channel in remaining) {
      if (channel.subscription.isNotEmpty) {
        counts[channel.subscription] = (counts[channel.subscription] ?? 0) + 1;
      }
    }
    for (final channel in current) {
      if (channel.subscription.isNotEmpty) {
        subscriptionIds.add(channel.subscription);
      }
    }
    applied = true;
    return {
      ...data,
      'imports': [for (final channel in remaining) channel.toJson()],
      'subscriptions': [
        for (final item in readLiveSubscriptions(data['subscriptions']))
          item['id'] is String && subscriptionIds.contains(item['id'])
              ? {...item, 'count': counts[item['id'] ?? ''] ?? 0}
              : item,
      ],
    };
  });
  return applied;
}

Future<void> showLiveChannelOrganizationDialog(
  BuildContext context, {
  required LocalStore store,
  VoidCallback? onChanged,
  LiveChannelProbe? probe,
}) async {
  if (store.locked) return;
  final epoch = store.profileEpoch;
  final byKey = <String, LiveChannel>{};
  final favorites = LiveChannel.read(store.liveLibrary['favorites']);
  for (final channel in favorites) {
    if (channel.source != importedLiveSource &&
        store.allowsSource(channel.source)) {
      byKey[channel.key] = channel;
    }
  }
  final sources = byKey.values.map((item) => item.source).toSet();
  final imports = store.liveLibrary['imports'];
  for (final channel in LiveChannel.read(imports)) {
    if (channel.source == importedLiveSource) byKey[channel.key] = channel;
  }
  final channels = byKey.values.toList();
  var closed = false;
  LiveChannelCheckController? active;
  bool current() =>
      !closed &&
      context.mounted &&
      !store.locked &&
      store.profileEpoch == epoch &&
      identical(store.liveLibrary['imports'], imports) &&
      sources.every(store.allowsSource);
  void cancelIfStale() {
    if (!current()) active?.cancel();
  }

  store.addListener(cancelIfStale);
  try {
    await showLiveChannelOrganizationManager(
      context,
      owner: store,
      current: current,
      channels: channels,
      favoriteKeys: favorites.map((channel) => channel.key).toSet(),
      organization: LiveChannelOrganization.fromJson(
        store.liveLibrary[liveChannelOrganizationKey],
      ),
      probe: (channel, {required timeout, controller}) {
        active = controller;
        if (!current() ||
            channel.source != importedLiveSource ||
            !identical(byKey[channel.key], channel)) {
          controller?.cancel();
          throw StateError(tr('频道不可用'));
        }
        return (probe ?? probeLiveChannel)(
          channel,
          timeout: timeout,
          controller: controller,
        );
      },
      onOrganizationChanged: (organization) async {
        if (!current()) throw StateError(tr('频道列表已变化，请重新检测'));
        await updateLiveChannelOrganization(
          store,
          organization,
          expectedEpoch: epoch,
        );
        if (current()) onChanged?.call();
      },
      onCleanup: (preview) async {
        if (!current()) return false;
        final applied = await removeLiveChannelsAfterConfirmation(
          store,
          preview,
          expectedEpoch: epoch,
        );
        if (applied &&
            context.mounted &&
            !store.locked &&
            store.profileEpoch == epoch) {
          onChanged?.call();
        }
        return applied;
      },
    );
  } finally {
    closed = true;
    active?.cancel();
    store.removeListener(cancelIfStale);
  }
}

Future<void> refreshLiveSubscription(
  LocalStore store,
  Map<String, dynamic> subscription,
) async {
  final url = subscription['url'] is String
      ? subscription['url'] as String
      : '';
  if (url.isEmpty) throw StateError(tr('请重新导入播放列表以更新频道'));
  final fetched = await fetchLiveImportUri(Uri.parse(url));
  final channels = parseLivePlaylist(fetched.text, base: fetched.base);
  if (channels.isEmpty) {
    throw FormatException(tr('列表中没有任何有效的 HTTP/HTTPS 频道'));
  }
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
    if (!subscriptions.any(
      (item) =>
          item['id'] == id &&
          item['url'] == url &&
          item['updatedAt'] == subscription['updatedAt'],
    )) {
      throw StateError(tr('频道列表已变化，请重新检测'));
    }
    return {
      ...data,
      'imports': [for (final channel in merged.values) channel.toJson()],
      'subscriptions': [
        for (final item in subscriptions)
          if (item['id'] == id)
            {...item, 'updatedAt': now, 'count': channels.length}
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
  if (url.isEmpty) throw StateError(tr('请重新导入节目单以更新节目'));
  final fetched = await fetchLiveImportUri(Uri.parse(url));
  final id = source['id'] as String;
  final stamp = now ?? DateTime.now();
  final programmes = parseLiveGuide(fetched.text, now: stamp, source: id);
  if (programmes.isEmpty) {
    throw FormatException(tr('节目单没有当前或未来七天的节目'));
  }
  await _updateLibrary(store, (data) {
    final merged = mergeLiveProgrammes(
      LiveProgramme.read(data['guide']),
      id,
      programmes,
      now: stamp,
    );
    final sources = readLiveGuideSources(data['guideSources']);
    if (!sources.any(
      (item) =>
          item['id'] == id &&
          item['url'] == url &&
          item['updatedAt'] == source['updatedAt'],
    )) {
      throw StateError(tr('节目单已变化，请重新刷新'));
    }
    final updatedAt = stamp.millisecondsSinceEpoch;
    return {
      ...data,
      'guide': [for (final item in merged) item.toJson()],
      'guideSources': [
        for (final item in sources)
          if (item['id'] == id)
            {...item, 'updatedAt': updatedAt, 'count': programmes.length}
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
    throw FormatException(tr('节目单没有当前或未来七天的节目'));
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

Future<void> refreshStaleLiveGuides(LocalStore store, {DateTime? now}) async {
  final stamp = now ?? DateTime.now();
  final sources = readLiveGuideSources(store.liveLibrary['guideSources']);
  for (final source in sources) {
    final url = source['url'] is String ? source['url'] as String : '';
    if (url.isEmpty) continue;
    final updated = source['updatedAt'] is int ? source['updatedAt'] as int : 0;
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
  return saved == null ? null : tr('已导出 {0} 个频道', [channels.length]);
}

Future<void> showLiveImportManager(
  BuildContext context, {
  required LocalStore store,
  VoidCallback? onChanged,
}) => showDialog<void>(
  context: context,
  builder: (_) => _LiveImportManager(store: store, onChanged: onChanged),
);

AlertDialog _managerDialog(
  BuildContext context, {
  required String title,
  required Widget content,
  required List<Widget> actions,
  bool scrollable = false,
}) {
  final theme = Theme.of(context);
  final isle = OperationSkin.isIsle(theme);
  return AlertDialog(
    backgroundColor: isle ? theme.colorScheme.surfaceContainerLowest : null,
    insetPadding: isle ? const EdgeInsets.all(12) : null,
    titlePadding: isle ? const EdgeInsets.fromLTRB(16, 16, 16, 0) : null,
    contentPadding: isle ? const EdgeInsets.fromLTRB(12, 12, 12, 0) : null,
    actionsPadding: isle ? const EdgeInsets.all(8) : null,
    scrollable: scrollable,
    title: Text(
      title,
      style: isle ? theme.textTheme.titleLarge : null,
      maxLines: isle && !scrollable ? 1 : null,
      overflow: isle && !scrollable ? TextOverflow.ellipsis : null,
    ),
    content: content,
    actions: actions,
  );
}

InputDecoration _fieldDecoration(BuildContext context, String label) {
  final theme = Theme.of(context);
  if (!OperationSkin.isIsle(theme)) return InputDecoration(labelText: label);
  return InputDecoration(
    labelText: label,
    filled: true,
    fillColor: theme.colorScheme.surfaceContainer,
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(IsleTheme.thumbnailRadius),
      borderSide: BorderSide.none,
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(IsleTheme.thumbnailRadius),
      borderSide: BorderSide(color: theme.colorScheme.primary, width: 2),
    ),
  );
}

class _LiveSourceTile extends StatelessWidget {
  const _LiveSourceTile({
    required this.source,
    required this.summary,
    required this.actions,
    required this.lines,
  });

  final Map<String, dynamic> source;
  final String summary;
  final List<Widget> actions;
  final int lines;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final updated = source['updatedAt'];
    final url = source['url'] as String? ?? '';
    final title = Text(
      source['name'] as String? ?? tr('未命名'),
      maxLines: isle ? 2 : 1,
      overflow: TextOverflow.ellipsis,
      style: isle
          ? theme.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w700)
          : null,
    );
    final subtitle = Text(
      '$summary · ${_formatTime(updated is int ? updated : 0)}'
      '${url.isEmpty ? '' : '\n$url'}',
      maxLines: isle ? lines + 2 : lines,
      overflow: TextOverflow.ellipsis,
      style: isle ? theme.textTheme.bodySmall : null,
    );
    if (!isle) {
      return ListTile(
        contentPadding: EdgeInsets.zero,
        title: title,
        subtitle: subtitle,
        trailing: Row(mainAxisSize: MainAxisSize.min, children: actions),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: theme.colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(IsleTheme.groupRadius),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 6,
            children: [
              title,
              subtitle,
              const Divider(),
              Wrap(alignment: WrapAlignment.spaceBetween, children: actions),
            ],
          ),
        ),
      ),
    );
  }
}

class _LiveImportManager extends StatelessWidget {
  const _LiveImportManager({required this.store, this.onChanged});

  final LocalStore store;
  final VoidCallback? onChanged;

  Future<void> _message(BuildContext context, String text) async {
    if (!context.mounted) return;
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _refresh(
    BuildContext context,
    Map<String, dynamic> subscription,
  ) async {
    try {
      await refreshLiveSubscription(store, subscription);
      onChanged?.call();
      if (context.mounted) await _message(context, tr('订阅已刷新'));
    } catch (error) {
      if (context.mounted) {
        await _message(
          context,
          error is StateError ? error.message : tr('刷新失败，请重试'),
        );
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
      builder: (context) => _managerDialog(
        context,
        scrollable: true,
        title: tr('重命名导入源'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: _fieldDecoration(context, tr('名称')),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: Text(tr('保存')),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name == null || name.isEmpty) return;
    final id = subscription['id'];
    await _updateLibrary(
      store,
      (data) => {
        ...data,
        'subscriptions': [
          for (final item in readLiveSubscriptions(data['subscriptions']))
            if (item['id'] == id) {...item, 'name': name} else item,
        ],
      },
    );
    onChanged?.call();
  }

  Future<void> _delete(
    BuildContext context,
    Map<String, dynamic> subscription,
  ) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => _managerDialog(
        context,
        scrollable: true,
        title: tr('删除导入源？'),
        content: Text(
          tr('会移除「{0}」下的所有导入频道，收藏与历史记录保留。', [subscription['name']]),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr('删除')),
          ),
        ],
      ),
    );
    if (accepted != true) return;
    final id = subscription['id'];
    await _updateLibrary(
      store,
      (data) => {
        ...data,
        'subscriptions': [
          for (final item in readLiveSubscriptions(data['subscriptions']))
            if (item['id'] != id) item,
        ],
        'imports': [
          for (final channel in LiveChannel.read(data['imports']))
            if (channel.subscription != id) channel.toJson(),
        ],
      },
    );
    onChanged?.call();
  }

  Future<void> _toggleAuto(
    BuildContext context,
    Map<String, dynamic> subscription,
  ) async {
    final id = subscription['id'];
    final enabled = subscription['autoRefresh'] == false;
    await _updateLibrary(
      store,
      (data) => {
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
      },
    );
    onChanged?.call();
  }

  Future<void> _exportAll(BuildContext context) async {
    try {
      final channels = LiveChannel.read(store.liveLibrary['imports'])
          .where(
            (channel) =>
                channel.source == importedLiveSource &&
                liveHttpUri(channel.url)?.userInfo.isEmpty == true,
          )
          .toList();
      if (channels.isEmpty) {
        await _message(context, tr('还没有可导出的导入频道'));
        return;
      }
      final message = await exportLivePlaylistFile(
        channels,
        'shijie-channels.m3u',
      );
      if (context.mounted) await _message(context, message ?? tr('已取消导出'));
    } catch (_) {
      if (context.mounted) await _message(context, tr('导出失败'));
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      final subscriptions = readLiveSubscriptions(
        store.liveLibrary['subscriptions'],
      );
      final theme = Theme.of(context);
      final isle = OperationSkin.isIsle(theme);
      return _managerDialog(
        context,
        title: tr('导入源管理'),
        content: SizedBox(
          width: 520,
          child: subscriptions.isEmpty
              ? SingleChildScrollView(
                  child: Text(tr('还没有导入源。可从右上角菜单导入 M3U 文件或链接。')),
                )
              : ListView(
                  shrinkWrap: true,
                  children: [
                    for (final subscription in subscriptions)
                      _LiveSourceTile(
                        source: subscription,
                        lines: 3,
                        summary: [
                          tr('{0} 个频道', [subscription['count'] ?? 0]),
                          subscription['autoRefresh'] == false
                              ? tr('手动更新')
                              : tr('每 {0} 小时自动更新', [
                                  subscription['intervalHours'] is int
                                      ? subscription['intervalHours']
                                      : 12,
                                ]),
                        ].join(' · '),
                        actions: [
                          if ((subscription['url'] as String? ?? '')
                              .isNotEmpty) ...[
                            IconButton(
                              tooltip: subscription['autoRefresh'] == false
                                  ? tr('开启自动更新')
                                  : tr('关闭自动更新'),
                              isSelected: isle
                                  ? subscription['autoRefresh'] != false
                                  : null,
                              style: IsleTheme.iconOverlay(context),
                              color:
                                  isle && subscription['autoRefresh'] != false
                                  ? theme.colorScheme.primary
                                  : null,
                              onPressed: () =>
                                  _toggleAuto(context, subscription),
                              icon: Icon(
                                subscription['autoRefresh'] == false
                                    ? Icons.sync_disabled_rounded
                                    : Icons.sync_rounded,
                              ),
                            ),
                            IconButton(
                              tooltip: tr('刷新订阅'),
                              onPressed: () => _refresh(context, subscription),
                              icon: const Icon(Icons.refresh_rounded),
                            ),
                          ],
                          IconButton(
                            tooltip: tr('管理频道'),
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
                            tooltip: tr('重命名'),
                            onPressed: () => _rename(context, subscription),
                            icon: const Icon(Icons.edit_outlined),
                          ),
                          IconButton(
                            tooltip: tr('删除导入源'),
                            color: isle ? theme.colorScheme.error : null,
                            onPressed: () => _delete(context, subscription),
                            icon: const Icon(Icons.delete_outline),
                          ),
                        ],
                      ),
                  ],
                ),
        ),
        actions: [
          TextButton.icon(
            onPressed: () => showLiveChannelOrganizationDialog(
              context,
              store: store,
              onChanged: onChanged,
            ),
            icon: const Icon(Icons.account_tree_outlined),
            label: Text(tr('整理收藏')),
          ),
          TextButton(
            onPressed: () => _exportAll(context),
            child: Text(tr('导出全部 M3U')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(MaterialLocalizations.of(context).closeButtonLabel),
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
      builder: (context) => _managerDialog(
        context,
        title: tr('编辑频道'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              spacing: OperationSkin.isIsle(Theme.of(context)) ? 12 : 0,
              children: [
                TextField(
                  controller: name,
                  decoration: _fieldDecoration(context, tr('频道名称')),
                ),
                TextField(
                  controller: group,
                  decoration: _fieldDecoration(context, tr('分组')),
                ),
                TextField(
                  controller: url,
                  decoration: _fieldDecoration(context, tr('播放地址')),
                ),
                TextField(
                  controller: guideId,
                  decoration: _fieldDecoration(context, tr('节目单 ID')),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr('保存')),
          ),
        ],
      ),
    );
    if (saved == true) {
      final nextUrl = url.text.trim();
      if (liveHttpUri(nextUrl)?.userInfo.isEmpty != true) {
        if (mounted) {
          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
            SnackBar(content: Text(tr('请输入不含账号密码的 HTTP 或 HTTPS 地址'))),
          );
        }
      } else {
        setState(() {
          _channels[index] = channel.edited(
            name: name.text.trim().isEmpty
                ? channel.room.name
                : name.text.trim(),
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
    if (_channels.isEmpty || widget.store.locked) return;
    final channels = _channels
        .where(
          (channel) =>
              channel.source == importedLiveSource &&
              liveHttpUri(channel.url)?.userInfo.isEmpty == true,
        )
        .toList();
    if (channels.isEmpty) {
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text(tr('还没有可导出的导入频道'))));
      return;
    }
    try {
      final message = await exportLivePlaylistFile(
        channels,
        '${(widget.subscription['name'] as String? ?? 'channels').replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')}.m3u',
      );
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text(message ?? tr('已取消导出'))));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text(tr('导出失败'))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final compact =
        isle &&
        MediaQuery.sizeOf(context).width.clamp(0.0, 560.0) <
            100 +
                (englishActive ? 25 : 18) *
                    MediaQuery.textScalerOf(context).scale(14);
    final remove = tr('删除所选 ({0})', [_selected.length]);
    final close = MaterialLocalizations.of(context).closeButtonLabel;
    return _managerDialog(
      context,
      title: '${widget.subscription['name']} · ${tr('频道管理')}',
      content: SizedBox(
        width: 560,
        height: 500,
        child: Column(
          children: [
            Expanded(
              child: _channels.isEmpty
                  ? Center(child: Text(tr('这个导入源没有频道')))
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
                          dense: !isle,
                          selected: isle && _selected.contains(token),
                          selectedColor: isle
                              ? theme.colorScheme.onPrimaryContainer
                              : null,
                          selectedTileColor: isle
                              ? theme.colorScheme.primaryContainer
                              : null,
                          tileColor: isle
                              ? theme.colorScheme.surfaceContainer
                              : null,
                          horizontalTitleGap: isle ? 6 : null,
                          shape: isle
                              ? RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(
                                    IsleTheme.groupRadius,
                                  ),
                                )
                              : null,
                          contentPadding: EdgeInsets.zero,
                          leading: Checkbox(
                            value: _selected.contains(token),
                            semanticLabel: isle ? channel.room.name : null,
                            visualDensity: isle ? VisualDensity.standard : null,
                            materialTapTargetSize: isle
                                ? MaterialTapTargetSize.padded
                                : null,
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
                            maxLines: isle ? 2 : 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            [
                              channel.group,
                              channel.url,
                            ].where((item) => item.isNotEmpty).join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: tr('编辑频道'),
                                onPressed: () => _edit(index),
                                icon: const Icon(Icons.edit_outlined, size: 20),
                              ),
                              ReorderableDragStartListener(
                                index: index,
                                child: Padding(
                                  padding: EdgeInsets.all(isle ? 12 : 8),
                                  child: Icon(
                                    Icons.drag_handle_rounded,
                                    color: theme.colorScheme.onSurfaceVariant,
                                    semanticLabel: isle ? tr('拖动排序') : null,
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
        if (compact) ...[
          Tooltip(
            message: remove,
            child: TextButton.icon(
              onPressed: _selected.isEmpty ? null : _deleteSelected,
              style: TextButton.styleFrom(
                foregroundColor: theme.colorScheme.error,
              ),
              icon: const Icon(Icons.delete_outline),
              label: Text('${_selected.length}'),
            ),
          ),
          IconButton(
            tooltip: tr('导出 M3U'),
            onPressed: _channels.isEmpty ? null : _export,
            icon: const Icon(Icons.file_upload_outlined),
          ),
          IconButton(
            tooltip: close,
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.close_rounded),
          ),
        ] else ...[
          TextButton(
            onPressed: _selected.isEmpty ? null : _deleteSelected,
            style: isle
                ? TextButton.styleFrom(foregroundColor: theme.colorScheme.error)
                : null,
            child: Text(remove),
          ),
          TextButton(
            onPressed: _channels.isEmpty ? null : _export,
            child: Text(tr('导出 M3U')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(close),
          ),
        ],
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
        )?.showSnackBar(SnackBar(content: Text(tr('节目单已刷新'))));
      }
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text(error is StateError ? error.message : tr('刷新失败，请重试')),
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
      builder: (context) => _managerDialog(
        context,
        scrollable: true,
        title: tr('重命名节目单源'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: _fieldDecoration(context, tr('名称')),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: Text(tr('保存')),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name == null || name.isEmpty) return;
    final id = source['id'];
    await _updateLibrary(
      store,
      (data) => {
        ...data,
        'guideSources': [
          for (final item in readLiveGuideSources(data['guideSources']))
            if (item['id'] == id) {...item, 'name': name} else item,
        ],
      },
    );
    onChanged?.call();
  }

  Future<void> _delete(
    BuildContext context,
    Map<String, dynamic> source,
  ) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => _managerDialog(
        context,
        scrollable: true,
        title: tr('删除节目单源？'),
        content: Text(tr('会移除「{0}」提供的节目单，不影响其他来源。', [source['name']])),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr('删除')),
          ),
        ],
      ),
    );
    if (accepted != true) return;
    final id = source['id'];
    await _updateLibrary(
      store,
      (data) => {
        ...data,
        'guideSources': [
          for (final item in readLiveGuideSources(data['guideSources']))
            if (item['id'] != id) item,
        ],
        'guide': [
          for (final item in LiveProgramme.read(data['guide']))
            if (item.source != id) item.toJson(),
        ],
      },
    );
    onChanged?.call();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      final sources = readLiveGuideSources(store.liveLibrary['guideSources']);
      final theme = Theme.of(context);
      final isle = OperationSkin.isIsle(theme);
      return _managerDialog(
        context,
        title: tr('节目单源管理'),
        content: SizedBox(
          width: 520,
          child: sources.isEmpty
              ? SingleChildScrollView(
                  child: Text(tr('还没有节目单源。可从右上角菜单导入 XMLTV 文件或链接。')),
                )
              : ListView(
                  shrinkWrap: true,
                  children: [
                    for (final source in sources)
                      _LiveSourceTile(
                        source: source,
                        lines: 2,
                        summary: tr('{0} 条节目', [source['count'] ?? 0]),
                        actions: [
                          if ((source['url'] as String? ?? '').isNotEmpty)
                            IconButton(
                              tooltip: tr('刷新节目单'),
                              onPressed: () => _refresh(context, source),
                              icon: const Icon(Icons.refresh_rounded),
                            ),
                          IconButton(
                            tooltip: tr('重命名'),
                            onPressed: () => _rename(context, source),
                            icon: const Icon(Icons.edit_outlined),
                          ),
                          IconButton(
                            tooltip: tr('删除节目单源'),
                            color: isle ? theme.colorScheme.error : null,
                            onPressed: () => _delete(context, source),
                            icon: const Icon(Icons.delete_outline),
                          ),
                        ],
                      ),
                  ],
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(MaterialLocalizations.of(context).closeButtonLabel),
          ),
        ],
      );
    },
  );
}
