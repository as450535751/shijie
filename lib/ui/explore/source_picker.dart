import 'package:flutter/material.dart';

import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../modules/module_editor.dart';
import '../modules/module_debug.dart';
import '../settings/sorani_account_view.dart';
import '../settings/settings_rows.dart';
import 'custom_action_sheet.dart';
import '../shell/app_shell.dart';
import '../widgets/choice_panel.dart';

/// 站源选择面板：按 group 分段（全部 / 内置 / 饭太硬 / 网盘），
/// 订阅源多起来以后一屏塞不下，分段 + 搜索比翻两屏快。
class SourcePicker extends StatefulWidget {
  const SourcePicker({super.key, required this.store});

  final LocalStore store;

  /// 返回选中的站源 id；取消返回 null。
  static Future<String?> show(BuildContext context, LocalStore store) async {
    // 面板里的列表会跟着手指滚，滚动通知会冒泡到 AppShell 把顶/底栏收起来。
    // 打开期间按住闸门，关掉再放开。
    ScrollChromeLock.acquire();
    try {
      return await showModalBottomSheet<String>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (_) => SourcePicker(store: store),
      );
    } finally {
      ScrollChromeLock.release();
    }
  }

  @override
  State<SourcePicker> createState() => _SourcePickerState();
}

class _SourcePickerState extends State<SourcePicker> {
  late String _bucket;
  bool _searching = false;
  final _query = TextEditingController();
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _bucket = _initialBucket();
  }

  @override
  void dispose() {
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  LocalStore get _store => widget.store;

  String _initialBucket() {
    final saved = _store.sourceGroup;
    if (saved.isEmpty) return '';
    for (final group in _groups()) {
      if (group.key == saved) return saved;
    }
    return '';
  }

  /// 只有用户明确指定的分组才算，模块 manifest 里的 group 不再自动建组，
  /// 否则装两个同站点的模块就会平白多出一个分组。
  /// 分组归属：手工指定的优先；没指定时用后端给的 group
  /// （TVBox 每条订阅一个 group，装完就在对应分组里，不用再手动归组）。
  String _groupOf(SourceSite site) {
    final manual = _store.sourceGroupOf(site.id).trim();
    if (manual.isNotEmpty) return manual;
    final backend = site.groupLabel.trim().isNotEmpty
        ? site.groupLabel.trim()
        : site.group.trim();
    if (backend.isEmpty) return '';
    return backend.length > 8 ? backend.substring(0, 8) : backend;
  }

  List<SourceSite> get _manageableSources =>
      _store.profile.admin && !_store.locked
      ? _store.permittedSources
            .where((site) => SourceSite.isAvailable(site.id))
            .toList()
      : _store.sources;

  List<_Group> _groups() {
    var total = 0;
    var ungrouped = 0;
    final counts = <String, int>{};
    final order = <String>[];
    for (final site in _manageableSources) {
      total++;
      final name = _groupOf(site);
      if (name.isEmpty) {
        ungrouped++;
        continue;
      }
      if (!counts.containsKey(name)) order.add(name);
      counts[name] = (counts[name] ?? 0) + 1;
    }
    // 自动分组（来自订阅）排在手工分组前面，保持和后端注册顺序一致。
    final manual = _store.sourceGroups;
    final auto = [
      for (final name in order)
        if (!manual.contains(name)) name,
    ];
    return [
      _Group('', '全部', total),
      if (ungrouped > 0) _Group(_ungroupedKey, '未分组', ungrouped),
      for (final name in [...auto, ...manual])
        _Group(name, name, counts[name] ?? 0),
    ];
  }

  static const _ungroupedKey = '\u0000ungrouped';

  List<SourceSite> _visible() {
    final query = _query.text.trim().toLowerCase();
    return [
      for (final site in _manageableSources)
        if (_bucket.isEmpty ||
            (_bucket == _ungroupedKey
                ? _groupOf(site).isEmpty
                : _groupOf(site) == _bucket))
          if (query.isEmpty || site.name.toLowerCase().contains(query)) site,
    ];
  }

  void _choose(String id) => Navigator.of(context).pop(id);

  /// 分组管理：新建 / 重命名 / 删除。
  Future<void> _manageGroups() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _GroupEditor(store: _store),
    );
    if (mounted) setState(() {});
  }

  void _selectBucket(String key) {
    setState(() => _bucket = key);
    _store.setSourceGroup(key).catchError((Object _) {});
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final groups = _groups();
    final items = _visible();
    final current = _store.source;
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.78,
        ),
        decoration: BoxDecoration(
          color: colors.surfaceContainerLow,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 8),
              Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: colors.onSurfaceVariant.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
                child: Row(
                  children: [
                    if (_store.profile.admin)
                      IconButton(
                        tooltip: '分组管理',
                        visualDensity: VisualDensity.compact,
                        onPressed: _manageGroups,
                        icon: const Icon(Icons.tune_rounded, size: 20),
                      )
                    else
                      const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            '选择站点',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            '长按设直连 / 代理 · 共 ${items.length} 个',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontSize: 10.5,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: _searching ? '收起搜索' : '搜索站点',
                      visualDensity: VisualDensity.compact,
                      onPressed: () {
                        setState(() {
                          _searching = !_searching;
                          if (!_searching) _query.clear();
                        });
                      },
                      icon: Icon(
                        _searching ? Icons.close_rounded : Icons.search_rounded,
                        size: 22,
                      ),
                    ),
                  ],
                ),
              ),
              if (_searching)
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 2, 14, 8),
                  child: TextField(
                    controller: _query,
                    autofocus: true,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      hintText: '搜索站源名称…',
                      prefixIcon: const Icon(Icons.search_rounded, size: 18),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
              SizedBox(
                height: 36,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  children: [
                    for (final group in groups)
                      if (group.key.isEmpty || group.count > 0)
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: ChoiceChip(
                            visualDensity: VisualDensity.compact,
                            label: Text(
                              group.key.isEmpty
                                  ? '${group.label} ${group.count}'
                                  : group.label,
                            ),
                            selected: _bucket == group.key,
                            onSelected: (_) => _selectBucket(group.key),
                          ),
                        ),
                  ],
                ),
              ),
              Flexible(
                child: items.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.all(28),
                        child: Text(
                          '没有匹配的站源',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      )
                    : GridView.builder(
                        controller: _scroll,
                        shrinkWrap: true,
                        padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
                        gridDelegate:
                            const SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: 2,
                              crossAxisSpacing: 10,
                              mainAxisSpacing: 10,
                              mainAxisExtent: 46,
                            ),
                        itemCount: items.length,
                        itemBuilder: (_, index) {
                          final site = items[index];
                          return _SourceChip(
                            site: site,
                            selected: site.id == current,
                            networkMode: _store.sourceNetworkMode(site.id),
                            enabled: _store.sourceEnabled(site.id),
                            onTap: () => _store.sourceEnabled(site.id)
                                ? _choose(site.id)
                                : _pickNetworkMode(site),
                            onPickNetwork: () => _pickNetworkMode(site),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 长按站源打开站源控制面板。
  Future<void> _pickNetworkMode(SourceSite site) async {
    final admin = _store.profile.admin && !_store.locked;
    final enabled = _store.sourceEnabled(site.id);
    final action = await showChoicePanel<String>(
      context: context,
      title: site.name,
      options: [
        if (admin && site.account) const ChoiceOption('login', '登录／账号'),
        if (admin) ChoiceOption('toggle', enabled ? '禁用' : '启用'),
        if (admin) const ChoiceOption('debug', '调试'),
        if (admin) const ChoiceOption('remove', '卸载'),
        if (admin) const ChoiceOption('edit', '编辑'),
        const ChoiceOption('network', '网络策略'),
        const ChoiceOption('group', '站点分组'),
        // 模块 manifest 里声明了 customAction 才出现这一项
        if (site.hasCustomAction)
          ChoiceOption('custom', site.customActionLabel),
      ],
      selected: null,
      grid: ChoiceGrid.sources,
    );
    if (action == null || !mounted || _store.locked) return;
    if (admin && !_store.profile.admin) return;
    if (action == 'login' && admin) {
      if (site.id == 'sorani') {
        await showDialog<void>(
          context: context,
          builder: (_) => AlertDialog(
            title: Text('${site.name} · 账号'),
            content: const SoraniAccountButton(admin: true),
          ),
        );
      } else {
        await CustomActionSheet.show(
          context,
          source: site.id,
          title: '${site.name} · 登录／账号',
          account: true,
        );
      }
      return;
    }
    if (action == 'toggle' && admin) {
      final repository = AppScope.of(context).repository;
      await saveSetting(context, () async {
        await _store.setSourceEnabled(site.id, !enabled);
        if (enabled && repository.supportsDownloads) {
          await repository.controlDownloads('pauseSource', id: site.id);
        }
      });
      if (mounted) setState(() {});
      return;
    }
    if (action == 'debug' && admin) {
      return openPage<void>(
        context,
        (_) => Scaffold(
          appBar: AppBar(title: const Text('模块调试')),
          body: ModuleDebugPage(moduleId: site.id),
        ),
      );
    }
    if (action == 'remove' && admin) return _uninstall(site);
    if (action == 'edit' && admin) return _openEditor(site);
    if (action == 'network') return _editNetwork(site);
    if (action == 'group') return _editGroup(site);
    if (action == 'custom') {
      return CustomActionSheet.show(
        context,
        source: site.id,
        title: site.customActionLabel,
      );
    }
  }

  Future<void> _uninstall(SourceSite site) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('卸载 ${site.name}？'),
        content: const Text('追剧、观看记录和已下载视频会保留，正在下载的任务会暂停。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('卸载'),
          ),
        ],
      ),
    );
    if (confirmed != true ||
        !mounted ||
        !_store.profile.admin ||
        _store.locked) {
      return;
    }
    final repository = AppScope.of(context).repository;
    await saveSetting(context, () async {
      if (repository.supportsDownloads) {
        await repository.controlDownloads('pauseSource', id: site.id);
      }
      await repository.uninstallModule(site.id);
    });
    if (mounted) setState(() {});
  }

  void _openEditor(SourceSite site) =>
      openPage<void>(context, (_) => ModuleEditorPage(moduleId: site.id));

  Future<void> _editNetwork(SourceSite site) async {
    final current = _store.sourceNetworkMode(site.id);
    final selected = await showChoicePanel<String>(
      context: context,
      title: '${site.name} · 网络策略',
      options: const [
        ChoiceOption('follow', '跟随全局'),
        ChoiceOption('direct', '强制直连'),
        ChoiceOption('proxy', '强制代理'),
      ],
      selected: current,
      grid: ChoiceGrid.sources,
    );
    if (selected == null || selected == current || !mounted) return;
    try {
      final repo = AppScope.of(context).repository;
      await repo.setSourceNetworkMode(site.id, selected);
      await _store.setSourceNetworkMode(site.id, selected);
      if (mounted) setState(() {});
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text('设置网络策略失败：$error')));
    }
  }

  Future<void> _editGroup(SourceSite site) async {
    final current = _store.sourceGroupOf(site.id);
    final groups = _store.sourceGroups;
    if (groups.isEmpty) {
      final create = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('还没有分组'),
          content: const Text('先建一个分组，才能把站源放进去。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('去新建'),
            ),
          ],
        ),
      );
      if (create == true && mounted) await _manageGroups();
      return;
    }
    final selected = await showChoicePanel<String>(
      context: context,
      title: '${site.name} · 站点分组',
      options: [
        const ChoiceOption('', '移出分组'),
        for (final name in groups) ChoiceOption(name, name),
      ],
      selected: groups.contains(current) ? current : '',
      grid: ChoiceGrid.sources,
    );
    if (selected == null || !mounted) return;
    await _store.setSourceGroupOf(site.id, selected);
    if (mounted) setState(() {});
  }
}

class _SourceChip extends StatelessWidget {
  const _SourceChip({
    required this.site,
    required this.selected,
    required this.networkMode,
    required this.enabled,
    required this.onTap,
    required this.onPickNetwork,
  });

  final SourceSite site;
  final bool selected;
  final String networkMode;
  final bool enabled;
  final VoidCallback onTap;
  final VoidCallback onPickNetwork;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final netLabel = switch (networkMode) {
      'direct' => '直连',
      'proxy' => '代理',
      _ => '',
    };
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      onLongPress: onPickNetwork,
      onSecondaryTap: onPickNetwork,
      child: Container(
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: selected
              ? colors.primary.withValues(alpha: 0.16)
              : colors.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected
                ? colors.primary.withValues(alpha: 0.7)
                : Colors.transparent,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Flexible(
              child: Text(
                enabled ? site.name : '${site.name} · 已禁用',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? colors.primary : colors.onSurface,
                ),
              ),
            ),
            if (netLabel.isNotEmpty) ...[
              const SizedBox(width: 5),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: colors.tertiary.withValues(alpha: 0.20),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  netLabel,
                  style: TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w600,
                    color: colors.tertiary,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Group {
  const _Group(this.key, this.label, this.count);
  final String key;
  final String label;
  final int count;
}

/// 分组管理：新建 / 重命名 / 删除，并显示每组站源数。
class _GroupEditor extends StatefulWidget {
  const _GroupEditor({required this.store});
  final LocalStore store;

  @override
  State<_GroupEditor> createState() => _GroupEditorState();
}

class _GroupEditorState extends State<_GroupEditor> {
  LocalStore get _store => widget.store;

  Future<void> _create() async {
    final name = await _ask(null);
    if (name == null) return;
    await _store.setSourceGroups([..._store.sourceGroups, name]);
    if (mounted) setState(() {});
  }

  Future<void> _rename(String old) async {
    final name = await _ask(old);
    if (name == null || name == old) return;
    final groups = [
      for (final item in _store.sourceGroups) item == old ? name : item,
    ];
    await _store.setSourceGroups(groups);
    // 组内站源跟着改名
    for (final site in _store.sources) {
      if (_store.sourceGroupOf(site.id) == old) {
        await _store.setSourceGroupOf(site.id, name);
      }
    }
    if (mounted) setState(() {});
  }

  /// 在一个列表里勾选站源，勾上就归到这个分组，取消就移出。
  Future<void> _assign(String name) async {
    final result = await showModalBottomSheet<Set<String>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _SourceChecklist(
        store: _store,
        groupName: name,
        sites: _store.sources,
      ),
    );
    if (result == null) return;
    for (final site in _store.sources) {
      final should = result.contains(site.id);
      final current = _store.sourceGroupOf(site.id) == name;
      if (should && !current) {
        await _store.setSourceGroupOf(site.id, name);
      } else if (!should && current) {
        await _store.setSourceGroupOf(site.id, '');
      }
    }
    if (mounted) setState(() {});
  }

  Future<void> _delete(String name) async {
    await _store.setSourceGroups([
      for (final item in _store.sourceGroups)
        if (item != name) item,
    ]);
    for (final site in _store.sources) {
      if (_store.sourceGroupOf(site.id) == name) {
        await _store.setSourceGroupOf(site.id, '');
      }
    }
    if (mounted) setState(() {});
  }

  Future<String?> _ask(String? initial) async {
    final controller = TextEditingController(text: initial ?? '');
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(initial == null ? '新建分组' : '重命名分组'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 8,
          decoration: const InputDecoration(
            labelText: '分组名称',
            counterText: '',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (value) => Navigator.of(dialogContext).pop(value.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(controller.text.trim()),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    controller.dispose();
    final name = result?.trim() ?? '';
    return name.isEmpty ? null : name;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final groups = _store.sourceGroups;
    final counts = <String, int>{};
    for (final site in _store.sources) {
      final key = _store.sourceGroupOf(site.id).trim();
      if (key.isNotEmpty) counts[key] = (counts[key] ?? 0) + 1;
    }
    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.7,
      ),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 10),
          Container(
            width: 36,
            height: 4,
            decoration: BoxDecoration(
              color: colors.outlineVariant,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '分组管理',
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                TextButton.icon(
                  onPressed: _create,
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('新建'),
                ),
              ],
            ),
          ),
          Flexible(
            child: groups.isEmpty
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
                    child: Text(
                      '还没有分组。点右上「新建」建一个，再长按站源把它放进去。',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  )
                : ListView.separated(
                    shrinkWrap: true,
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 20),
                    itemCount: groups.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 6),
                    itemBuilder: (_, index) {
                      final name = groups[index];
                      return ListTile(
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                        tileColor: colors.surfaceContainerHigh,
                        leading: Icon(
                          Icons.folder_outlined,
                          color: colors.onSurfaceVariant,
                        ),
                        title: Text(name),
                        subtitle: Text('${counts[name] ?? 0} 个站源'),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: '选择站源',
                              onPressed: () => _assign(name),
                              icon: const Icon(
                                Icons.checklist_rounded,
                                size: 20,
                              ),
                            ),
                            IconButton(
                              tooltip: '重命名',
                              onPressed: () => _rename(name),
                              icon: const Icon(Icons.edit_outlined, size: 20),
                            ),
                            IconButton(
                              tooltip: '删除',
                              onPressed: () => _delete(name),
                              icon: const Icon(Icons.delete_outline, size: 20),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

/// 给某个分组批量勾选站源。返回勾选后的 id 集合；取消返回 null。
class _SourceChecklist extends StatefulWidget {
  const _SourceChecklist({
    required this.store,
    required this.groupName,
    required this.sites,
  });
  final LocalStore store;
  final String groupName;
  final List<SourceSite> sites;

  @override
  State<_SourceChecklist> createState() => _SourceChecklistState();
}

class _SourceChecklistState extends State<_SourceChecklist> {
  late final Set<String> _picked = {
    for (final site in widget.sites)
      if (widget.store.sourceGroupOf(site.id) == widget.groupName) site.id,
  };
  var _query = '';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final keyword = _query.trim().toLowerCase();
    final visible = [
      for (final site in widget.sites)
        if (keyword.isEmpty || site.name.toLowerCase().contains(keyword)) site,
    ];
    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.8,
      ),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 10),
          Container(
            width: 36,
            height: 4,
            decoration: BoxDecoration(
              color: colors.outlineVariant,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 12, 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '归入「${widget.groupName}」',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Text('已选 ${_picked.length}'),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(_picked),
                  icon: const Icon(Icons.check_rounded),
                  tooltip: '完成',
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              decoration: const InputDecoration(
                hintText: '筛站源',
                prefixIcon: Icon(Icons.search_rounded, size: 18),
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (value) => setState(() => _query = value),
            ),
          ),
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 20),
              itemCount: visible.length,
              itemBuilder: (_, index) {
                final site = visible[index];
                final checked = _picked.contains(site.id);
                return CheckboxListTile(
                  dense: true,
                  value: checked,
                  title: Text(site.name),
                  subtitle: site.group.isEmpty
                      ? null
                      : Text(
                          '来自 ${site.groupLabel.isEmpty ? site.group : site.groupLabel}',
                        ),
                  onChanged: (value) => setState(() {
                    if (value == true) {
                      _picked.add(site.id);
                    } else {
                      _picked.remove(site.id);
                    }
                  }),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
