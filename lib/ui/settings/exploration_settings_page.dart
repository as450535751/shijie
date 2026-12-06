import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../category_tree.dart';
import '../../exploration_preferences.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../settings/settings_rows.dart';
import '../widgets/category_tree_picker.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/group_card.dart';

class ExplorationSettingsPage extends StatefulWidget {
  const ExplorationSettingsPage({super.key, required this.store});
  final LocalStore store;

  @override
  State<ExplorationSettingsPage> createState() =>
      _ExplorationSettingsPageState();
}

class _ExplorationSettingsPageState extends State<ExplorationSettingsPage> {
  Completer<void> _cancelled = Completer<void>();
  final _trees = <String, CategoryTree>{};
  final _collapsed = <String>{};
  static const _seed = '';

  LocalStore get _store => widget.store;

  @override
  void dispose() {
    if (!_cancelled.isCompleted) _cancelled.complete();
    super.dispose();
  }

  Future<void> _save(ExplorationPreferences value) async {
    await saveSetting(context, () => _store.setExplorationPreferences(value));
  }

  Future<void> _cancel() async {
    if (!_cancelled.isCompleted) {
      _cancelled.complete();
      await _cancelled.future;
    }
  }

  Future<void> _setEnabled(bool enabled) async {
    final current = _store.explorationPreferences;
    await _save(
      current.copyWith(
        enabled: enabled,
        launchOnStartup: enabled && current.launchOnStartup,
      ),
    );
    if (!enabled) await _cancel();
    if (mounted) setState(() {});
  }

  Future<void> _addSourceRule(ExplorationGroup group, SourceSite site) async {
    final next = _replaceGroup(
      group.copyWith(
        rules: [
          ...group.rules,
          ExplorationRule(
            kind: ExplorationRuleKind.source,
            sourceId: site.id,
            displayName: site.name,
          ),
        ],
      ),
    );
    await _store.updateExplorationPreferences((current) => next);
    if (mounted) setState(() {});
  }

  Future<void> _addGroupRule(ExplorationGroup group, String name) async {
    final next = _replaceGroup(
      group.copyWith(
        rules: [
          ...group.rules,
          ExplorationRule(
            kind: ExplorationRuleKind.sourceGroup,
            sourceGroupName: name,
            displayName: name,
          ),
        ],
      ),
    );
    await _store.updateExplorationPreferences((current) => next);
    if (mounted) setState(() {});
  }

  Future<void> _pickCategory(ExplorationGroup group, SourceSite site) async {
    final repository = AppScope.of(context).repository;
    if (_cancelled.isCompleted) _cancelled = Completer<void>();
    final cancelled = _cancelled.future;
    CategoryTree tree;
    final cached = _trees[site.id];
    if (cached == null) {
      try {
        tree = CategoryTree(
          await repository.explorationCategories(
            site.id,
            scope: 'explore-settings:$_seed',
            cancelled: cancelled,
          ),
        );
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(tr('分类读取失败'))));
        }
        return;
      }
      _trees[site.id] = tree;
    } else {
      tree = cached;
    }
    if (!mounted) return;
    final result = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        child: CategoryTreePicker(
          tree: tree,
          roots: tree.roots,
          selected: '',
          labelOf: (item) => item.name,
          onSelected: Navigator.of(context).pop,
        ),
      ),
    );
    if (result == null) return;
    final path = tree.pathTo(result).map((item) => item.id).toList();
    final duplicate = group.rules.any(
      (rule) =>
          rule.kind == ExplorationRuleKind.category &&
          rule.sourceId == site.id &&
          listEquals(rule.categoryIds, path),
    );
    if (duplicate) return;
    final displayName = path.map((id) => tree.byId(id)?.name ?? id).join(' / ');
    final next = _replaceGroup(
      group.copyWith(
        rules: [
          ...group.rules,
          ExplorationRule(
            kind: ExplorationRuleKind.category,
            sourceId: site.id,
            categoryIds: path,
            displayName: '${site.name} · $displayName',
          ),
        ],
      ),
    );
    await _store.updateExplorationPreferences((current) => next);
    if (mounted) setState(() {});
  }

  Widget _intro(BuildContext context) => GroupCard(
    children: [
      ListTile(
        title: Text(tr('启用探索')),
        subtitle: Text(tr('开启后在底栏新增「探索」标签，滑动换台试看站源和分类里的作品。')),
        trailing: Switch(
          value: _store.explorationPreferences.enabled,
          onChanged: (value) => _setEnabled(value),
        ),
      ),
      if (_store.explorationPreferences.enabled) ...[
        const Divider(height: 20, indent: 16, endIndent: 16),
        SwitchTile(
          title: tr('启动后进入探索'),
          subtitle: tr('应用解锁并完成启动后进入一次探索；没有可用探索组时留在发现。'),
          value: _store.explorationPreferences.launchOnStartup,
          onChanged: (value) => _store.updateExplorationPreferences(
            (current) => current.copyWith(launchOnStartup: value),
          ),
        ),
        SwitchTile(
          title: tr('进入探索前预加载'),
          subtitle: tr('应用在前台且停留在其他标签时，提前获取探索首部作品的剧集信息。'),
          value: _store.explorationPreferences.prefetchBeforeEntry,
          onChanged: (value) => _store.updateExplorationPreferences(
            (current) => current.copyWith(prefetchBeforeEntry: value),
          ),
        ),
        const Divider(height: 20, indent: 16, endIndent: 16),
        ValueTile<ExplorationOrientation>(
          title: tr('播放方向'),
          options: const {
            ExplorationOrientation.portrait: '竖屏',
            ExplorationOrientation.landscape: '横屏',
          },
          value: _store.explorationPreferences.orientation,
          onChanged: (value) => _store.updateExplorationPreferences(
            (current) => current.copyWith(orientation: value),
          ),
        ),
        const Divider(height: 20, indent: 16, endIndent: 16),
        SwitchTile(
          title: tr('跳过横屏资源'),
          subtitle: tr('竖屏模式默认开启；按视频方向过滤候选作品。'),
          value: _store.explorationPreferences.skipLandscapeInPortrait,
          onChanged: (value) => _store.updateExplorationPreferences(
            (current) => current.copyWith(skipLandscapeInPortrait: value),
          ),
        ),
        SwitchTile(
          title: tr('跳过竖屏资源'),
          subtitle: tr('横屏模式默认开启；关闭后按比例缩放。'),
          value: _store.explorationPreferences.skipPortraitInLandscape,
          onChanged: (value) => _store.updateExplorationPreferences(
            (current) => current.copyWith(skipPortraitInLandscape: value),
          ),
        ),
        const Divider(height: 20, indent: 16, endIndent: 16),
        ValueTile<int>(
          title: tr('向后预开作品数'),
          options: {
            for (final count in ExplorationPreferences.preloadCounts)
              count: '$count',
          },
          value: _store.explorationPreferences.preloadCount,
          onChanged: (value) => _store.updateExplorationPreferences(
            (current) => current.copyWith(preloadCount: value),
          ),
        ),
        ValueTile<int>(
          title: tr('首集预缓存时长'),
          options: {
            for (final seconds in ExplorationPreferences.cacheDurations)
              seconds: seconds == 0 ? tr('仅解析') : '$seconds 秒',
          },
          value: _store.explorationPreferences.cacheSeconds,
          onChanged: (value) => _store.updateExplorationPreferences(
            (current) => current.copyWith(cacheSeconds: value),
          ),
        ),
        ValueTile<ExplorationPrefetchTiming>(
          title: tr('后续作品预取时机'),
          options: const {
            ExplorationPrefetchTiming.duringPlayback: '播放时预取',
            ExplorationPrefetchTiming.afterBuffered: '缓冲完预取',
            ExplorationPrefetchTiming.onSwipe: '上滑时预取',
          },
          value: _store.explorationPreferences.prefetchTiming,
          onChanged: (value) => _store.updateExplorationPreferences(
            (current) => current.copyWith(prefetchTiming: value),
          ),
        ),
      ],
    ],
  );

  Widget _groups(BuildContext context) {
    final prefs = _store.explorationPreferences;
    if (prefs.groups.isEmpty) {
      return GroupCard(
        children: [
          ListTile(
            title: Text(tr('探索组')),
            subtitle: Text(tr('探索组决定从哪些站源和分类取片。新建后在探索页顶部切换。')),
            trailing: FilledButton(
              onPressed: () => _createGroup(),
              child: Text(tr('新建探索组')),
            ),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final group in prefs.groups) _groupCard(group),
        TextButton.icon(
          onPressed: () => _createGroup(),
          icon: const Icon(Icons.add_rounded),
          label: Text(tr('新建探索组')),
        ),
      ],
    );
  }

  Widget _groupCard(ExplorationGroup group) {
    final prefs = _store.explorationPreferences;
    final eligible = _store.eligibleExplorationGroups;
    final alive = eligible.any((item) => item.id == group.id);
    final collapsed = _collapsed.contains(group.id);
    return GroupCard(
      children: [
        ListTile(
          leading: IconButton(
            tooltip: tr('设为当前探索组'),
            onPressed: () => _store.updateExplorationPreferences(
              (current) => current.copyWith(selectedGroupId: group.id),
            ),
            icon: Icon(
              group.id == prefs.selectedGroupId
                  ? Icons.radio_button_checked
                  : Icons.radio_button_unchecked,
            ),
          ),
          title: Text(group.name),
          subtitle: Text(
            alive ? tr('{0} 条规则', [group.rules.length]) : tr('没有可用站源，待添加'),
          ),
          onTap: () => _toggleCollapsed(group),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: collapsed ? tr('展开') : tr('折叠'),
                onPressed: () => _toggleCollapsed(group),
                icon: Icon(
                  collapsed
                      ? Icons.expand_more_rounded
                      : Icons.expand_less_rounded,
                ),
              ),
              _addRuleButton(group),
              PopupMenuButton<String>(
                onSelected: (action) => _groupAction(action, group),
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'rename', child: Text('重命名')),
                  const PopupMenuItem(value: 'delete', child: Text('删除')),
                ],
              ),
            ],
          ),
        ),
        if (!collapsed)
          for (final (index, rule) in group.rules.indexed) ...[
            const Divider(height: 20, indent: 16, endIndent: 16),
            ListTile(
              dense: true,
              leading: Icon(switch (rule.kind) {
                ExplorationRuleKind.source => Icons.play_circle_outline_rounded,
                ExplorationRuleKind.sourceGroup => Icons.folder_copy_outlined,
                ExplorationRuleKind.category => Icons.category_outlined,
              }),
              title: Text(_ruleLabel(rule)),
              subtitle: Text(switch (rule.kind) {
                ExplorationRuleKind.source => tr('整站'),
                ExplorationRuleKind.sourceGroup => tr('站源分组'),
                ExplorationRuleKind.category => tr('分类'),
              }),
              trailing: IconButton(
                icon: const Icon(Icons.close_rounded),
                onPressed: () => _store.updateExplorationPreferences(
                  (current) => _replaceGroup(
                    group.copyWith(
                      rules: [
                        for (final (i, item) in group.rules.indexed)
                          if (i != index) item,
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
      ],
    );
  }

  void _toggleCollapsed(ExplorationGroup group) => setState(() {
    if (_collapsed.contains(group.id)) {
      _collapsed.remove(group.id);
    } else {
      _collapsed.add(group.id);
    }
  });

  Widget _addRuleButton(ExplorationGroup group) => PopupMenuButton<_RuleAction>(
    tooltip: tr('添加站点'),
    icon: const Icon(Icons.add_rounded),
    onSelected: (action) => _addRule(group, action),
    itemBuilder: (_) => const [
      PopupMenuItem(value: _RuleAction.category, child: Text('分类')),
      PopupMenuItem(value: _RuleAction.source, child: Text('整站')),
      PopupMenuItem(value: _RuleAction.sourceGroup, child: Text('站源分组')),
    ],
  );

  Future<void> _addRule(ExplorationGroup group, _RuleAction action) async {
    switch (action) {
      case _RuleAction.category:
        await _pickCategorySource(group);
      case _RuleAction.source:
        await _pickSource(group);
      case _RuleAction.sourceGroup:
        await _pickSourceGroup(group);
    }
  }

  String _ruleLabel(ExplorationRule rule) {
    final saved = rule.displayName;
    if (saved.isNotEmpty) return saved;
    if (rule.kind == ExplorationRuleKind.sourceGroup) {
      return rule.sourceGroupName;
    }
    final site = SourceSite.byId(rule.sourceId);
    return site.id.isEmpty ? rule.sourceId : site.name;
  }

  Future<void> _groupAction(String action, ExplorationGroup group) async {
    switch (action) {
      case 'rename':
        final name = await _askName(group.name);
        if (name == null || name == group.name) return;
        await _store.updateExplorationPreferences(
          (current) => _replaceGroup(group.copyWith(name: name)),
        );
      case 'delete':
        await _store.updateExplorationPreferences((current) {
          final groups = current.groups
              .where((item) => item.id != group.id)
              .toList();
          return current.copyWith(
            groups: groups,
            selectedGroupId: current.selectedGroupId == group.id
                ? (groups.firstOrNull?.id ?? '')
                : current.selectedGroupId,
          );
        });
    }
    if (mounted) setState(() {});
  }

  Future<void> _createGroup() async {
    final prefs = _store.explorationPreferences;
    final name = await _askName('探索组 ${prefs.groups.length + 1}');
    if (name == null) return;
    final group = ExplorationGroup(
      id: '${DateTime.now().microsecondsSinceEpoch}',
      name: name,
      rules: const [],
    );
    await _store.updateExplorationPreferences(
      (current) => current.copyWith(
        groups: [...current.groups, group],
        selectedGroupId: current.selectedGroupId.isEmpty
            ? group.id
            : current.selectedGroupId,
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _pickSource(ExplorationGroup group) async {
    final selected = {
      for (final rule in group.rules)
        if (rule.kind == ExplorationRuleKind.source) rule.sourceId,
    };
    final result = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _OptionList(
        title: tr('选择站源'),
        options: [
          for (final site in _store.catalogSources)
            if (!selected.contains(site.id)) (site.id, site.name),
        ],
      ),
    );
    if (result == null) return;
    final site = SourceSite.byId(result);
    if (site.id.isEmpty) return;
    await _addSourceRule(group, site);
  }

  Future<void> _pickSourceGroup(ExplorationGroup group) async {
    final selected = {
      for (final rule in group.rules)
        if (rule.kind == ExplorationRuleKind.sourceGroup) rule.sourceGroupName,
    };
    final options = [
      for (final name in _store.explorationSourceGroups)
        if (!selected.contains(name))
          (name, '$name（${_store.explorationSourceGroupMembers(name).length}）'),
    ];
    if (options.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(tr('当前没有可用的站源分组'))));
      return;
    }
    final result = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _OptionList(title: tr('选择站源分组'), options: options),
    );
    if (result == null) return;
    await _addGroupRule(group, result);
  }

  Future<void> _pickCategorySource(ExplorationGroup group) async {
    final result = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _OptionList(
        title: tr('选择站源'),
        options: [
          for (final site in _store.catalogSources) (site.id, site.name),
        ],
      ),
    );
    if (result == null) return;
    final site = SourceSite.byId(result);
    if (site.id.isEmpty) return;
    await _pickCategory(group, site);
  }

  Future<String?> _askName(String initial) async {
    final controller = TextEditingController(text: initial);
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(tr('探索组名称')),
        content: FormTextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: '名称'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(tr('取消')),
          ),
          FilledButton(
            onPressed: () {
              final name = controller.text.trim();
              if (name.isNotEmpty) Navigator.pop(dialogContext, name);
            },
            child: Text(tr('保存')),
          ),
        ],
      ),
    );
    controller.dispose();
    return result;
  }

  ExplorationPreferences _replaceGroup(ExplorationGroup next) {
    final current = _store.explorationPreferences;
    return current.copyWith(
      groups: [
        for (final group in current.groups) group.id == next.id ? next : group,
      ],
      selectedGroupId: current.selectedGroupId,
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(tr('探索'))),
    body: ListenableBuilder(
      listenable: _store,
      builder: (context, _) => ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          _intro(context),
          const SizedBox(height: 12),
          if (_store.explorationPreferences.enabled) _groups(context),
        ],
      ),
    ),
  );
}

enum _RuleAction { category, source, sourceGroup }

class _OptionList extends StatelessWidget {
  const _OptionList({required this.title, required this.options});
  final String title;
  final List<(String, String)> options;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: MediaQuery.sizeOf(context).height * 0.7,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 12),
          child: Text(title, style: Theme.of(context).textTheme.titleMedium),
        ),
        Expanded(
          child: ListView.builder(
            itemCount: options.length,
            itemBuilder: (context, index) => TileFocus(
              builder: (focusNode) => ListTile(
                focusNode: focusNode,
                title: Text(options[index].$2),
                onTap: () => Navigator.pop(context, options[index].$1),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}
