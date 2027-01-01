import 'package:flutter/material.dart';

import '../../../app_language.dart';
import '../live_library.dart';
import '../../theme/operation_skin.dart';
import 'live_channel_organization.dart';

Future<void> showLiveChannelOrganizationManager(
  BuildContext context, {
  required List<LiveChannel> channels,
  required Set<String> favoriteKeys,
  required LiveChannelOrganization organization,
  required Future<void> Function(LiveChannelOrganization organization)
  onOrganizationChanged,
  Future<bool> Function(LiveChannelCleanupPreview preview)? onCleanup,
  LiveChannelProbe? probe,
  required Listenable owner,
  required bool Function() current,
}) => showDialog<void>(
  context: context,
  builder: (_) => ListenableBuilder(
    listenable: owner,
    builder: (context, child) => current()
        ? child!
        : AlertDialog(
            content: Text(tr('频道列表已变化，请重新检测')),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(tr('关闭')),
              ),
            ],
          ),
    child: LiveChannelOrganizationPanel(
      channels: channels,
      favoriteKeys: favoriteKeys,
      organization: organization,
      onOrganizationChanged: onOrganizationChanged,
      onCleanup: onCleanup,
      probe: probe,
    ),
  ),
);

class LiveChannelOrganizationPanel extends StatefulWidget {
  const LiveChannelOrganizationPanel({
    super.key,
    required this.channels,
    required this.favoriteKeys,
    required this.organization,
    required this.onOrganizationChanged,
    this.onCleanup,
    this.probe,
  });

  final List<LiveChannel> channels;
  final Set<String> favoriteKeys;
  final LiveChannelOrganization organization;
  final Future<void> Function(LiveChannelOrganization organization)
  onOrganizationChanged;
  final Future<bool> Function(LiveChannelCleanupPreview preview)? onCleanup;
  final LiveChannelProbe? probe;

  @override
  State<LiveChannelOrganizationPanel> createState() =>
      _LiveChannelOrganizationPanelState();
}

class _LiveChannelOrganizationPanelState
    extends State<LiveChannelOrganizationPanel> {
  late LiveChannelOrganization _organization;
  late final TextEditingController _query;
  final _selected = <String>{};
  LiveChannelCheckController? _checkController;
  bool _checking = false;
  int _completed = 0;
  int _total = 0;
  String? _groupId;

  @override
  void initState() {
    super.initState();
    _organization = widget.organization.withChannels(widget.channels);
    _query = TextEditingController();
  }

  @override
  void dispose() {
    _checkController?.cancel();
    _query.dispose();
    super.dispose();
  }

  LiveChannelCatalog get _catalog => LiveChannelCatalog(
    channels: widget.channels,
    favoriteKeys: widget.favoriteKeys,
    organization: _organization,
  );

  Future<void> _save(LiveChannelOrganization next) async {
    if (!mounted) return;
    final previous = _organization;
    setState(() => _organization = next);
    try {
      await widget.onOrganizationChanged(next);
    } catch (_) {
      if (!mounted) return;
      setState(() => _organization = previous);
      _message(tr('无法保存频道整理'));
    }
  }

  void _message(String text) {
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(text)));
  }

  Future<String?> _nameDialog({
    required String title,
    String initial = '',
  }) async {
    final controller = TextEditingController(text: initial);
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 48,
          decoration: InputDecoration(labelText: tr('名称')),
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
    return value;
  }

  Future<void> _createGroup() async {
    final name = await _nameDialog(title: tr('新建收藏分组'));
    if (name == null || name.isEmpty) return;
    final id = 'live-group-${DateTime.now().microsecondsSinceEpoch}';
    await _save(_organization.createGroup(id, name));
    if (mounted) setState(() => _groupId = id);
  }

  Future<void> _renameGroup() async {
    final id = _groupId;
    if (id == null) return;
    final group = _organization.groups.firstWhere((item) => item.id == id);
    final name = await _nameDialog(title: tr('重命名收藏分组'), initial: group.name);
    if (name == null || name.isEmpty) return;
    await _save(_organization.renameGroup(id, name));
  }

  Future<void> _dissolveGroup() async {
    final id = _groupId;
    if (id == null) return;
    final group = _organization.groups.firstWhere((item) => item.id == id);
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('解散收藏分组？')),
        content: Text(tr('解散「{0}」后，频道仍保留在收藏中。', [group.name])),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr('解散')),
          ),
        ],
      ),
    );
    if (accepted != true || !mounted) return;
    await _save(_organization.dissolveGroup(id));
    if (mounted) setState(() => _groupId = null);
  }

  Future<void> _editAlias(LiveChannel channel) async {
    final current = _organization.aliases[channel.key] ?? '';
    final value = await _nameDialog(
      title: tr('编辑频道别名'),
      initial: current.isEmpty ? channel.room.name : current,
    );
    if (value == null) return;
    if (value.trim() == channel.room.name.trim()) {
      await _save(_organization.setAlias(channel.key, ''));
    } else {
      await _save(_organization.setAlias(channel.key, value));
    }
  }

  Future<void> _runCheck(Iterable<LiveChannel> channels) async {
    if (_checking) {
      _checkController?.cancel();
      return;
    }
    final selected = [
      for (final channel in channels)
        if (channel.source == importedLiveSource) channel,
    ];
    if (selected.isEmpty) {
      _message(tr('请先选择导入频道'));
      return;
    }
    final controller = LiveChannelCheckController();
    final checker = LiveChannelAvailabilityChecker(probe: widget.probe);
    setState(() {
      _checking = true;
      _completed = 0;
      _total = selected.length;
      _checkController = controller;
    });
    try {
      final results = await checker.check(
        selected,
        controller: controller,
        onProgress: (completed, total) {
          if (!mounted) return;
          setState(() {
            _completed = completed;
            _total = total;
          });
        },
      );
      if (!mounted) return;
      await _save(_organization.withChecks(results));
    } catch (error) {
      if (mounted) {
        _message(error is StateError ? error.message : tr('检测失败，请重试'));
      }
    } finally {
      if (mounted) {
        setState(() {
          _checking = false;
          _checkController = null;
        });
      }
    }
  }

  Future<void> _retry(LiveChannel channel) async {
    setState(() => _selected.add(channel.key));
    await _runCheck([channel]);
  }

  LiveChannelCleanupPreview? get _cleanupPreview {
    final candidates = <LiveChannel>[];
    for (final channel in widget.channels) {
      if (channel.source != importedLiveSource) continue;
      final result = _organization.checks[channel.key];
      if (result == null ||
          result.status == LiveChannelCheckStatus.available ||
          result.status == LiveChannelCheckStatus.slow ||
          result.status == LiveChannelCheckStatus.cancelled) {
        continue;
      }
      candidates.add(channel);
    }
    return candidates.isEmpty
        ? null
        : LiveChannelCleanupPreview(
            channels: List.unmodifiable(candidates),
            createdAt: DateTime.now().millisecondsSinceEpoch,
          );
  }

  Future<void> _showCleanup() async {
    final preview = _cleanupPreview;
    if (preview == null) {
      _message(tr('没有可供清理的检测结果'));
      return;
    }
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('清理建议')),
        content: SizedBox(
          width: 460,
          height: 280,
          child: ListView(
            children: [
              Text(tr('以下频道只会在你确认后从导入列表移除，收藏与历史记录保留。')),
              const SizedBox(height: 12),
              for (final channel in preview.channels)
                ListTile(
                  dense: true,
                  leading: Icon(_statusIcon(_organization.checks[channel.key])),
                  title: Text(channel.room.name),
                  subtitle: Text(
                    tr(_organization.checks[channel.key]?.detail ?? '无法判断频道状态'),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr('确认移除')),
          ),
        ],
      ),
    );
    if (accepted != true || !mounted) return;
    if (widget.onCleanup == null) {
      _message(tr('当前入口不支持清理'));
      return;
    }
    if (!preview.matches(widget.channels)) {
      _message(tr('频道列表已变化，请重新检测'));
      return;
    }
    bool applied;
    try {
      applied = await widget.onCleanup!(preview);
    } catch (_) {
      if (mounted) _message(tr('无法保存频道整理'));
      return;
    }
    if (!mounted) return;
    if (applied) {
      Navigator.pop(context);
    } else {
      _message(tr('频道列表已变化，请重新检测'));
    }
  }

  Future<void> _assignGroup(LiveChannel channel, String? id) async {
    if (!widget.favoriteKeys.contains(channel.key)) {
      _message(tr('请先收藏频道，再加入收藏分组'));
      return;
    }
    await _save(_organization.assignGroup(channel.key, id));
  }

  Widget _groupTools(BuildContext context) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    return Wrap(
      spacing: 4,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final group in _organization.groups)
          ChoiceChip(
            label: Text('${group.name} ${group.channelKeys.length}'),
            selected: group.id == _groupId,
            onSelected: (_) => setState(
              () => _groupId = group.id == _groupId ? null : group.id,
            ),
            side: isle ? BorderSide.none : null,
          ),
        IconButton(
          tooltip: tr('新建收藏分组'),
          onPressed: _createGroup,
          icon: const Icon(Icons.create_new_folder_outlined),
        ),
        if (_groupId != null) ...[
          IconButton(
            tooltip: tr('上移分组'),
            onPressed: () async =>
                _save(_organization.moveGroup(_groupId!, -1)),
            icon: const Icon(Icons.arrow_upward_rounded),
          ),
          IconButton(
            tooltip: tr('下移分组'),
            onPressed: () async => _save(_organization.moveGroup(_groupId!, 1)),
            icon: const Icon(Icons.arrow_downward_rounded),
          ),
          IconButton(
            tooltip: tr('重命名收藏分组'),
            onPressed: _renameGroup,
            icon: const Icon(Icons.edit_outlined),
          ),
          IconButton(
            tooltip: tr('解散收藏分组'),
            onPressed: _dissolveGroup,
            icon: Icon(Icons.delete_outline, color: theme.colorScheme.error),
          ),
        ],
      ],
    );
  }

  Widget _row(BuildContext context, List<LiveChannelDisplay> items, int index) {
    final item = items[index];
    final theme = Theme.of(context);
    final channel = item.channel;
    final imported = channel.source == importedLiveSource;
    final favorite = widget.favoriteKeys.contains(channel.key);
    final alias = item.displayName != item.originalName;
    final result = item.check;
    final subtitle = [
      if (alias) tr('原名：{0}', [item.originalName]),
      channel.sourceName,
      if (item.groupName != null) item.groupName!,
      if (result != null) _checkSummary(result),
    ].join(' · ');
    return ListTile(
      key: ValueKey(channel.key),
      dense: !OperationSkin.isIsle(theme),
      contentPadding: EdgeInsets.zero,
      leading: imported
          ? Checkbox(
              value: _selected.contains(channel.key),
              onChanged: (_) => setState(
                () => _selected.contains(channel.key)
                    ? _selected.remove(channel.key)
                    : _selected.add(channel.key),
              ),
            )
          : Icon(
              favorite ? Icons.star_rounded : Icons.tv_outlined,
              color: favorite ? theme.colorScheme.primary : null,
            ),
      title: Text(
        item.displayName,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        subtitle.isEmpty ? channel.room.name : subtitle,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: PopupMenuButton<String>(
        tooltip: tr('频道整理'),
        onSelected: (action) async {
          if (!mounted) return;
          switch (action) {
            case 'edit':
              await _editAlias(channel);
            case 'reset':
              await _save(_organization.setAlias(channel.key, ''));
            case 'retry':
              await _retry(channel);
            case 'up' || 'down':
              final other = items[index + (action == 'up' ? -1 : 1)];
              await _save(
                _organization.swapChannels(channel.key, other.channel.key),
              );
            case 'ungroup':
              await _assignGroup(channel, null);
            default:
              if (action.startsWith('group:')) {
                await _assignGroup(channel, action.substring(6));
              }
          }
        },
        itemBuilder: (_) => [
          if (result != null && imported)
            PopupMenuItem(
              value: 'retry',
              enabled: !_checking,
              child: Text(tr('重试检测')),
            ),
          PopupMenuItem(value: 'edit', child: Text(tr('编辑频道别名'))),
          if (alias) PopupMenuItem(value: 'reset', child: Text(tr('还原频道名称'))),
          if (index > 0) PopupMenuItem(value: 'up', child: Text(tr('上移频道'))),
          if (index + 1 < items.length)
            PopupMenuItem(value: 'down', child: Text(tr('下移频道'))),
          if (favorite && _organization.groups.isNotEmpty) ...[
            const PopupMenuDivider(),
            PopupMenuItem(enabled: false, child: Text(tr('选择收藏分组'))),
            CheckedPopupMenuItem(
              value: 'ungroup',
              checked: item.groupId == null,
              child: Text(tr('不分组')),
            ),
            for (final group in _organization.groups)
              CheckedPopupMenuItem(
                value: 'group:${group.id}',
                checked: item.groupId == group.id,
                child: Text(group.name),
              ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final items = _catalog.query(text: _query.text, groupId: _groupId);
    final selected = [
      for (final channel in widget.channels)
        if (_selected.contains(channel.key) &&
            channel.source == importedLiveSource)
          channel,
    ];
    final cleanup = _cleanupPreview;
    return AlertDialog(
      backgroundColor: isle ? theme.colorScheme.surfaceContainerLowest : null,
      insetPadding: isle ? const EdgeInsets.all(12) : null,
      titlePadding: isle ? const EdgeInsets.fromLTRB(16, 16, 16, 0) : null,
      contentPadding: isle ? const EdgeInsets.fromLTRB(12, 8, 12, 0) : null,
      title: Text(tr('频道整理'), maxLines: 1, overflow: TextOverflow.ellipsis),
      content: SizedBox(
        width: 680,
        height: 590,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _groupTools(context),
            const SizedBox(height: 6),
            TextField(
              controller: _query,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: tr('搜索频道'),
                prefixIcon: const Icon(Icons.search_rounded),
                suffixIcon: _query.text.isEmpty
                    ? null
                    : IconButton(
                        onPressed: () {
                          _query.clear();
                          setState(() {});
                        },
                        icon: const Icon(Icons.clear_rounded),
                      ),
              ),
            ),
            const SizedBox(height: 6),
            if (_checking)
              LinearProgressIndicator(
                value: _total == 0 ? null : _completed / _total,
              ),
            if (_checking)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(tr('正在检测 {0}/{1}', [_completed, _total])),
              ),
            Expanded(
              child: items.isEmpty
                  ? Center(child: Text(tr('没有匹配的频道')))
                  : ListView.separated(
                      itemCount: items.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) =>
                          _row(context, items, index),
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: cleanup == null || _checking ? null : _showCleanup,
          child: Text(
            cleanup == null
                ? tr('清理建议')
                : tr('清理建议 ({0})', [cleanup.channels.length]),
          ),
        ),
        TextButton(
          onPressed: selected.isEmpty && !_checking
              ? null
              : () => _runCheck(selected),
          child: Text(_checking ? tr('取消检测') : tr('检测所选')),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(MaterialLocalizations.of(context).closeButtonLabel),
        ),
      ],
    );
  }
}

String _checkSummary(LiveChannelCheckResult result) {
  final time = result.responseMilliseconds > 0
      ? '${result.responseMilliseconds} ms'
      : '';
  final checkedAt = result.checkedAt <= 0
      ? ''
      : () {
          final value = DateTime.fromMillisecondsSinceEpoch(result.checkedAt);
          String two(int number) => number.toString().padLeft(2, '0');
          return '${value.month}/${value.day} ${two(value.hour)}:${two(value.minute)}';
        }();
  final status = switch (result.status) {
    LiveChannelCheckStatus.available => tr('可用'),
    LiveChannelCheckStatus.slow => tr('响应较慢'),
    LiveChannelCheckStatus.indeterminate => tr('无法判断'),
    LiveChannelCheckStatus.temporaryError => tr('临时错误'),
    LiveChannelCheckStatus.unauthorized => tr('无权访问'),
    LiveChannelCheckStatus.duplicate => tr('重复地址'),
    LiveChannelCheckStatus.unsupported => tr('不支持'),
    LiveChannelCheckStatus.cancelled => tr('已取消'),
  };
  return [
    status,
    if (time.isNotEmpty) time,
    if (checkedAt.isNotEmpty) tr('检测于 {0}', [checkedAt]),
    if (result.detail.isNotEmpty) tr(result.detail),
  ].join(' · ');
}

IconData _statusIcon(LiveChannelCheckResult? result) =>
    switch (result?.status) {
      LiveChannelCheckStatus.available => Icons.check_circle_outline_rounded,
      LiveChannelCheckStatus.slow => Icons.speed_rounded,
      LiveChannelCheckStatus.unauthorized => Icons.lock_outline_rounded,
      LiveChannelCheckStatus.duplicate => Icons.content_copy_rounded,
      LiveChannelCheckStatus.unsupported => Icons.block_outlined,
      LiveChannelCheckStatus.temporaryError => Icons.sync_problem_rounded,
      LiveChannelCheckStatus.cancelled => Icons.pause_circle_outline_rounded,
      _ => Icons.help_outline_rounded,
    };
