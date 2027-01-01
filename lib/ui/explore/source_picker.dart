import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../source_modules.dart';
import '../app_scope.dart';
import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../modules/module_editor.dart';
import '../modules/module_debug.dart';
import '../settings/sorani_account_view.dart';
import '../settings/settings_rows.dart';
import 'custom_action_sheet.dart';
import 'site_rotation_sheet.dart';
import '../shell/app_shell.dart';
import '../widgets/choice_panel.dart';
import '../widgets/focus_ring.dart';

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
  late final int _epoch;
  bool _searching = false;
  Map<String, ModuleHealth> _health = const {};
  final _query = TextEditingController();
  final _scroll = ScrollController();
  final _header = GlobalKey();

  @override
  void initState() {
    super.initState();
    _epoch = _store.profileEpoch;
    _bucket = _initialBucket();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _loadHealth();
    });
  }

  @override
  void dispose() {
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  LocalStore get _store => widget.store;
  bool get _current =>
      mounted && _store.profileEpoch == _epoch && _store.canBrowse;

  bool _canActOn(SourceSite site) =>
      _current && _manageableSources.any((item) => identical(item, site));

  Future<void> _loadHealth() async {
    try {
      final health = await AppScope.of(context).repository.moduleHealth([
        for (final site in _manageableSources) site.id,
      ]);
      if (mounted) setState(() => _health = health);
    } catch (_) {}
  }

  Future<void> _showHealth(SourceSite site) async {
    final repository = AppScope.of(context).repository;
    await showModuleHealth(
      context,
      name: site.name,
      initial: _health[site.id],
      probe: _store.profile.admin
          ? () async =>
                _canActOn(site) &&
                    _store.profile.admin &&
                    _store.sourceEnabled(site.id)
                ? repository.probeModule(site.id)
                : null
          : null,
    );
    if (mounted) await _loadHealth();
  }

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

  Iterable<SourceSite> get _manageableSources =>
      _store.profile.admin && !_store.locked
      ? _store.permittedSources.where(
          (site) => _store.sourceEnabled(site.id) && _store.showInCatalog(site),
        )
      : _store.catalogSources;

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
          if (query.isEmpty ||
              site.name.toLowerCase().contains(query) ||
              tr(site.name).toLowerCase().contains(query))
            site,
    ];
  }

  void _choose(SourceSite site) {
    if (_canActOn(site) && _store.allowsSource(site.id)) {
      Navigator.of(context).pop(site.id);
    }
  }

  Future<void> _manageGroups() async {
    if (!_current || !_store.profile.admin) return;
    await showSourceGroupManager(context, _store);
    if (mounted) setState(() => _bucket = _initialBucket());
  }

  void _selectBucket(String key) {
    if (!_current) return;
    setState(() => _bucket = key);
    _store.setSourceGroup(key).catchError((Object _) {});
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _store,
    builder: (context, _) =>
        _current ? _panel(context) : const SizedBox.shrink(),
  );

  Widget _panel(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    final adaptive = isle || pictorial;
    final television = AppScope.of(context).television;
    final target = television
        ? IsleTheme.televisionTarget
        : IsleTheme.touchTarget;
    final scale = MediaQuery.textScalerOf(context);
    final groups = _groups();
    final items = _visible();
    final current = _store.source;
    final radius = BorderRadius.vertical(
      top: Radius.circular(pictorial ? PictorialTheme.groupRadius : 22),
    );
    final header = Column(
      key: _header,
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
              IconButton(
                tooltip: _searching ? tr('收起搜索') : tr('搜索站点'),
                visualDensity: adaptive
                    ? VisualDensity.standard
                    : VisualDensity.compact,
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
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      tr('选择站点'),
                      maxLines: adaptive ? 1 : null,
                      overflow: adaptive ? TextOverflow.ellipsis : null,
                      style: pictorial
                          ? theme.appBarTheme.titleTextStyle
                          : isle
                          ? theme.textTheme.titleLarge
                          : theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                    ),
                    Text(
                      adaptive
                          ? tr('长按或右击站点查看更多操作 · 共 {0} 个', [items.length])
                          : tr('长按设直连 / 代理 · 共 {0} 个', [items.length]),
                      textAlign: adaptive ? TextAlign.center : null,
                      maxLines: adaptive ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontSize: adaptive ? 13 : 10.5,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              if (_store.profile.admin)
                IconButton(
                  tooltip: tr('分组管理'),
                  visualDensity: adaptive
                      ? VisualDensity.standard
                      : VisualDensity.compact,
                  onPressed: _manageGroups,
                  icon: const Icon(Icons.tune_rounded, size: 20),
                )
              else
                const SizedBox(width: 12),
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
                hintText: tr('搜索站源名称…'),
                filled: adaptive,
                fillColor: adaptive ? colors.surfaceContainerHigh : null,
                constraints: adaptive
                    ? BoxConstraints(minHeight: target.height)
                    : null,
                prefixIcon: const Icon(Icons.search_rounded, size: 18),
                border: pictorial
                    ? null
                    : OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
              ),
            ),
          ),
        SizedBox(
          height: adaptive
              ? math.max(target.height, scale.scale(14) * 1.5 + 24)
              : 36,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            children: [
              for (final group in groups)
                if (group.key.isEmpty ||
                    group.count > 0 ||
                    group.key == _bucket)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      visualDensity: adaptive
                          ? VisualDensity.standard
                          : VisualDensity.compact,
                      showCheckmark: adaptive,
                      checkmarkColor: isle ? colors.onPrimaryContainer : null,
                      selectedColor: isle ? colors.primaryContainer : null,
                      backgroundColor: isle
                          ? colors.surfaceContainerHigh
                          : null,
                      side: isle ? BorderSide.none : null,
                      labelStyle: adaptive
                          ? theme.textTheme.bodyMedium?.copyWith(
                              color: _bucket == group.key
                                  ? colors.onPrimaryContainer
                                  : colors.onSurface,
                              fontWeight: _bucket == group.key
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            )
                          : null,
                      label: Text(
                        group.key.isEmpty
                            ? '${tr(group.label)} ${group.count}'
                            : tr(group.label),
                      ),
                      selected: _bucket == group.key,
                      onSelected: (_) => _selectBucket(group.key),
                    ),
                  ),
            ],
          ),
        ),
      ],
    );
    final empty = Padding(
      padding: const EdgeInsets.all(28),
      child: Text(
        tr('没有匹配的站源'),
        textAlign: TextAlign.center,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: colors.onSurfaceVariant,
        ),
      ),
    );
    Widget chip(BuildContext context, int index) {
      final site = items[index];
      return _SourceChip(
        key: ValueKey(site.id),
        site: site,
        selected: site.id == current,
        networkMode: _store.sourceNetworkMode(site.id),
        enabled: _store.sourceEnabled(site.id),
        onTap: () => _store.sourceEnabled(site.id)
            ? _choose(site)
            : _pickNetworkMode(site),
        onPickNetwork: () => _pickNetworkMode(site),
        health: _health[site.id],
      );
    }

    const padding = EdgeInsets.fromLTRB(14, 10, 14, 14);
    final panel = SafeArea(
      top: false,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final columns =
              ((constraints.maxWidth - padding.horizontal + 8) /
                      (64 + scale.scale(14) * 5.5))
                  .floor()
                  .clamp(1, 4);
          final pin = constraints.maxHeight > scale.scale(14) * 8 + 210;
          return CustomScrollView(
            controller: _scroll,
            shrinkWrap: true,
            slivers: [
              if (pin)
                PinnedHeaderSliver(
                  child: Material(
                    color: adaptive
                        ? colors.surfaceContainer
                        : colors.surfaceContainerLow,
                    borderRadius: radius,
                    child: header,
                  ),
                )
              else
                SliverToBoxAdapter(child: header),
              if (items.isEmpty)
                SliverToBoxAdapter(child: empty)
              else
                SliverPadding(
                  padding: padding,
                  sliver: SliverGrid.builder(
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: columns,
                      crossAxisSpacing: 8,
                      mainAxisSpacing: 8,
                      mainAxisExtent: adaptive
                          ? math.max(
                              target.height,
                              16 +
                                  scale.scale(14) * 1.45 +
                                  scale.scale(13) * 1.4,
                            )
                          : math.max(46, scale.scale(13.5) * 1.5 + 12),
                    ),
                    itemCount: items.length,
                    itemBuilder: chip,
                  ),
                ),
            ],
          );
        },
      ),
    );
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.78,
        ),
        child: OperationSkin.isFrosted(theme)
            ? FrostedSurface(borderRadius: radius, child: panel)
            : Material(
                color: pictorial
                    ? colors.surfaceContainer
                    : colors.surfaceContainerLow,
                borderRadius: radius,
                clipBehavior: adaptive ? Clip.antiAlias : Clip.none,
                child: panel,
              ),
      ),
    );
  }

  /// 长按站源打开站源控制面板。
  Future<void> _pickNetworkMode(SourceSite site) async {
    if (!_canActOn(site)) return;
    final admin = _store.profile.admin && !_store.locked;
    final enabled = _store.sourceEnabled(site.id);
    final action = await showChoicePanel<String>(
      context: context,
      title: site.name,
      options: [
        if (admin && site.account) ChoiceOption('login', tr('登录')),
        if (admin) ChoiceOption('toggle', enabled ? tr('禁用') : tr('启用')),
        if (admin) ChoiceOption('edit', tr('编辑')),
        if (admin) ChoiceOption('debug', tr('调试')),
        if (admin) ChoiceOption('remove', tr('卸载')),
        ChoiceOption('group', tr('分组')),
        if (admin && site.siteRotation) ChoiceOption('site', tr('换源')),
        if (enabled) ChoiceOption('health', tr('检测')),
        ChoiceOption('network', tr('代理')),
        // 模块 manifest 里声明了 customAction 才出现这一项；
        // 管理员已开启换源授权的模块用宿主面板接管「换源」。
        if (site.hasCustomAction &&
            !(admin && site.siteRotation && site.customActionLabel == '换源'))
          ChoiceOption('custom', site.customActionLabel),
      ],
      selected: null,
      grid: ChoiceGrid.sources,
    );
    if (action == null ||
        !mounted ||
        !_canActOn(site) ||
        _store.sourceEnabled(site.id) != enabled) {
      return;
    }
    if (admin && !_store.profile.admin) return;
    if (action == 'login' && admin) {
      if (site.id == 'sorani') {
        await showDialog<void>(
          context: context,
          builder: (_) => AlertDialog(
            title: Text(tr('{0} · 账号', [site.name])),
            content: const SoraniAccountButton(admin: true),
          ),
        );
      } else {
        await CustomActionSheet.show(
          context,
          source: site.id,
          title: tr('{0} · 登录', [site.name]),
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
          appBar: AppBar(title: Text(tr('模块调试'))),
          body: ModuleDebugPage(moduleId: site.id),
        ),
      );
    }
    if (action == 'remove' && admin) return _uninstall(site);
    if (action == 'edit' && admin) return _openEditor(site);
    if (action == 'network') return _editNetwork(site);
    if (action == 'health') return _showHealth(site);
    if (action == 'group') return _editGroup(site);
    if (action == 'site') {
      await SiteRotationSheet.show(context, site);
      if (mounted) setState(() {});
      return;
    }
    if (action == 'custom') {
      await CustomActionSheet.show(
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
        title: Text(tr('卸载 {0}？', [site.name])),
        content: Text(tr('追剧、观看记录和已下载视频会保留，正在下载的任务会暂停。')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(tr('卸载')),
          ),
        ],
      ),
    );
    if (confirmed != true ||
        !mounted ||
        !_store.profile.admin ||
        !_canActOn(site)) {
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
      title: tr('{0} · 网络策略', [site.name]),
      options: [
        ChoiceOption('follow', tr('跟随全局')),
        ChoiceOption('direct', tr('强制直连')),
        ChoiceOption('proxy', tr('强制代理')),
      ],
      selected: current,
      grid: ChoiceGrid.sources,
    );
    if (selected == null ||
        selected == current ||
        !mounted ||
        !_canActOn(site)) {
      return;
    }
    try {
      final repo = AppScope.of(context).repository;
      final store = _store;
      await repo.setSourceNetworkMode(site.id, selected);
      if (store.profileEpoch != _epoch || !store.canBrowse) return;
      await store.setSourceNetworkMode(site.id, selected);
      if (mounted) setState(() {});
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text(tr('设置网络策略失败：{0}', [error]))));
    }
  }

  Future<void> _editGroup(SourceSite site) async {
    final current = _store.sourceGroupOf(site.id);
    final groups = _store.sourceGroups;
    if (groups.isEmpty) {
      final create = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(tr('还没有分组')),
          content: Text(tr('先建一个分组，才能把站源放进去。')),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(tr('取消')),
            ),
            if (_store.profile.admin)
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: Text(tr('去新建')),
              ),
          ],
        ),
      );
      if (create == true && mounted) await _manageGroups();
      return;
    }
    final selected = await showChoicePanel<String>(
      context: context,
      title: tr('{0} · 站点分组', [site.name]),
      options: [
        ChoiceOption('', tr('移出分组')),
        for (final name in groups) ChoiceOption(name, name),
      ],
      selected: groups.contains(current) ? current : '',
      grid: ChoiceGrid.sources,
    );
    if (selected == null ||
        !mounted ||
        !_canActOn(site) ||
        (selected.isNotEmpty && !_store.sourceGroups.contains(selected))) {
      return;
    }
    await _store.setSourceGroupOf(site.id, selected);
    if (mounted) setState(() {});
  }
}

class _SourceChip extends StatelessWidget {
  const _SourceChip({
    super.key,
    required this.site,
    required this.selected,
    required this.networkMode,
    required this.enabled,
    required this.onTap,
    required this.onPickNetwork,
    required this.health,
  });

  final SourceSite site;
  final bool selected;
  final String networkMode;
  final bool enabled;
  final VoidCallback onTap;
  final VoidCallback onPickNetwork;
  final ModuleHealth? health;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final netLabel = switch (networkMode) {
      'direct' => tr('直连'),
      'proxy' => tr('代理'),
      _ => '',
    };
    final pictorial = OperationSkin.isPictorial(theme);
    if (OperationSkin.isIsle(theme) || pictorial) {
      final foreground = selected
          ? colors.onPrimaryContainer
          : colors.onSurface;
      final radius = pictorial
          ? PictorialTheme.controlRadius
          : IsleTheme.thumbnailRadius;
      final border = BorderRadius.circular(radius);
      return FocusRing(
        radius: radius,
        offset: 0,
        scale: 1,
        child: Semantics(
          button: true,
          selected: selected,
          child: Material(
            color: selected
                ? colors.primaryContainer
                : colors.surfaceContainerHigh,
            shape: RoundedRectangleBorder(
              borderRadius: border,
              side: pictorial && selected
                  ? BorderSide(color: colors.primary, width: 1.5)
                  : BorderSide.none,
            ),
            child: InkWell(
              borderRadius: border,
              onTap: onTap,
              onLongPress: onPickNetwork,
              onSecondaryTap: onPickNetwork,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Row(
                      spacing: 4,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (selected)
                          Icon(
                            Icons.check_rounded,
                            size: 16,
                            color: foreground,
                          ),
                        Flexible(
                          child: Text(
                            tr(site.name),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: selected
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                              color: foreground,
                            ),
                          ),
                        ),
                        if (health case final status? when enabled)
                          ModuleHealthIndicator(health: status),
                      ],
                    ),
                    if (!enabled || netLabel.isNotEmpty)
                      Text(
                        [
                          if (!enabled) tr('已禁用'),
                          if (netLabel.isNotEmpty) netLabel,
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: foreground,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }
    final glass = OperationSkin.isFrosted(theme);
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      onLongPress: onPickNetwork,
      onSecondaryTap: onPickNetwork,
      child: Container(
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: glass
              ? FrostedTheme.control(colors, selected: selected)
              : selected
              ? colors.primary.withValues(alpha: 0.16)
              : colors.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(10),
          border: glass
              ? Border.fromBorderSide(
                  FrostedTheme.edge(colors, selected: selected),
                )
              : Border.all(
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
                enabled ? tr(site.name) : '${tr(site.name)} · 已禁用',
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
            if (health case final status? when enabled)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: ModuleHealthIndicator(health: status),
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

class ModuleHealthIndicator extends StatelessWidget {
  const ModuleHealthIndicator({
    super.key,
    required this.health,
    this.showLabel = false,
  });

  final ModuleHealth? health;
  final bool showLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final status = health;
    final color = switch (status) {
      null => colors.outline,
      ModuleHealth(ok: true, playbackChecked: true, latencyMs: <= 2000) =>
        Colors.green,
      ModuleHealth(ok: false, playbackChecked: true) => colors.error,
      ModuleHealth(ok: false, inconclusive: false, failures: >= 2) =>
        colors.error,
      _ => Colors.orange,
    };
    final label = status?.label ?? tr('未检测');
    return Tooltip(
      message: label,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 4,
        children: [
          Icon(Icons.circle, size: 9, color: color),
          if (showLabel)
            Text(
              status?.ok == true ? '${status!.latencyMs} ms' : label,
              style: theme.textTheme.labelSmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
  }
}

Future<void> showModuleHealth(
  BuildContext context, {
  required String name,
  ModuleHealth? initial,
  Future<ModuleHealth?> Function()? probe,
}) => showDialog<void>(
  context: context,
  builder: (_) => _HealthDialog(name: name, initial: initial, probe: probe),
);

class _HealthDialog extends StatefulWidget {
  const _HealthDialog({required this.name, this.initial, this.probe});

  final String name;
  final ModuleHealth? initial;
  final Future<ModuleHealth?> Function()? probe;

  @override
  State<_HealthDialog> createState() => _HealthDialogState();
}

class _HealthDialogState extends State<_HealthDialog> {
  late ModuleHealth? _health = widget.initial;
  bool _loading = false;
  String? _error;

  Future<void> _probe() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await widget.probe!();
      if (mounted && result != null) setState(() => _health = result);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final health = _health;
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    return AlertDialog(
      scrollable: isle || OperationSkin.isPictorial(theme),
      backgroundColor: isle ? theme.colorScheme.surfaceContainer : null,
      title: Text(tr('{0} · 站源状态', [widget.name])),
      content: Text(
        [
          health?.label ?? tr('暂无探测结果'),
          if (health != null && !health.playbackChecked) tr('尚未检测播放链接'),
          if (health?.checkedAt case final time?)
            tr('检测于 {0} {1}', [
              MaterialLocalizations.of(context).formatCompactDate(time),
              MaterialLocalizations.of(
                context,
              ).formatTimeOfDay(TimeOfDay.fromDateTime(time)),
            ]),
          if (health != null && health.statusCode > 0)
            'HTTP ${health.statusCode}',
          if (health != null && health.error.isNotEmpty) health.error,
          ?_error,
        ].join('\n'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(MaterialLocalizations.of(context).closeButtonLabel),
        ),
        if (widget.probe != null)
          FilledButton.tonal(
            style: isle ? IsleTheme.tonalButton(theme.colorScheme) : null,
            onPressed: _loading ? null : _probe,
            child: Text(_loading ? tr('正在检测…') : tr('立即检测')),
          ),
      ],
    );
  }
}

class _Group {
  const _Group(this.key, this.label, this.count);
  final String key;
  final String label;
  final int count;
}

Future<void> showSourceGroupManager(
  BuildContext context,
  LocalStore store, {
  List<SourceModule>? modules,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  backgroundColor: Colors.transparent,
  builder: (_) => _GroupEditor(store: store, modules: modules),
);

typedef _GroupMember = ({String id, String name, String? subtitle});

class _GroupEditor extends StatefulWidget {
  const _GroupEditor({required this.store, this.modules});
  final LocalStore store;
  final List<SourceModule>? modules;

  @override
  State<_GroupEditor> createState() => _GroupEditorState();
}

class _GroupEditorState extends State<_GroupEditor> {
  LocalStore get _store => widget.store;

  bool get _editable => _store.profile.admin && !_store.locked;

  List<_GroupMember> get _members {
    if (widget.modules case final modules?) {
      return [
        for (final module in modules)
          (id: module.id, name: module.name, subtitle: module.id),
      ];
    }
    return [
      for (final site in _store.catalogSources)
        (
          id: site.id,
          name: site.name,
          subtitle: site.group.isEmpty
              ? null
              : tr('来自 {0}', [
                  site.groupLabel.isEmpty ? site.group : site.groupLabel,
                ]),
        ),
    ];
  }

  Future<void> _save(Future<void> Function() change) async {
    if (!mounted || !_editable) return;
    await saveSetting(context, change);
    if (mounted) setState(() {});
  }

  Future<void> _sortGroups() async {
    final groups = _store.sourceGroups;
    final order = await showDialog<List<String>>(
      context: context,
      builder: (_) => _OrderDialog(
        title: tr('分组排序'),
        labels: {for (final group in groups) group: group},
      ),
    );
    if (order == null || listEquals(order, groups)) return;
    await _save(() => _store.setSourceGroups(order));
  }

  Future<void> _create() async {
    final name = await _ask(null);
    if (name == null || _store.sourceGroups.contains(name)) return;
    await _save(() => _store.setSourceGroups([..._store.sourceGroups, name]));
  }

  Future<void> _rename(String old) async {
    final name = await _ask(old);
    if (name == null || _store.sourceGroups.contains(name)) return;
    await _save(() async {
      await _store.setSourceGroups([
        for (final item in _store.sourceGroups) item == old ? name : item,
      ]);
      if (_store.sourceGroup == old) await _store.setSourceGroup(name);
    });
  }

  Future<void> _assign(String name) async {
    final members = _members;
    final result = await showModalBottomSheet<Set<String>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _SourceChecklist(
        store: _store,
        groupName: name,
        members: members,
        searchHint: tr(widget.modules == null ? '筛站源' : '筛选模块'),
      ),
    );
    if (result == null || !_store.sourceGroups.contains(name)) return;
    await _save(() async {
      for (final member in members) {
        final should = result.contains(member.id);
        final current = _store.sourceGroupOf(member.id) == name;
        if (should != current) {
          await _store.setSourceGroupOf(member.id, should ? name : '');
        }
      }
    });
  }

  Future<void> _delete(String name) => _save(() async {
    await _store.setSourceGroups([
      for (final item in _store.sourceGroups)
        if (item != name) item,
    ]);
    if (_store.sourceGroup == name) await _store.setSourceGroup('');
  });

  Future<String?> _ask(String? initial) async {
    var value = initial ?? '';
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: OperationSkin.isPictorial(Theme.of(dialogContext)),
        title: Text(tr(initial == null ? '新建分组' : '重命名分组')),
        content: TextFormField(
          initialValue: initial,
          autofocus: true,
          maxLength: 8,
          decoration: InputDecoration(
            labelText: tr('分组名称'),
            counterText: '',
            border: OperationSkin.isPictorial(Theme.of(dialogContext))
                ? null
                : const OutlineInputBorder(),
          ),
          onChanged: (text) => value = text,
          onFieldSubmitted: (text) => Navigator.of(dialogContext).pop(text),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(value),
            child: Text(tr('确定')),
          ),
        ],
      ),
    );
    final name = result?.trim() ?? '';
    return name.isEmpty ? null : name;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final pictorial = OperationSkin.isPictorial(theme);
    final adaptive = OperationSkin.isIsle(theme) || pictorial;
    final groups = _store.sourceGroups;
    final counts = <String, int>{};
    for (final member in _members) {
      final key = _store.sourceGroupOf(member.id).trim();
      if (key.isNotEmpty) counts[key] = (counts[key] ?? 0) + 1;
    }
    final header = [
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
                tr('分组管理'),
                maxLines: adaptive ? 2 : null,
                overflow: adaptive ? TextOverflow.ellipsis : null,
                style: pictorial
                    ? theme.appBarTheme.titleTextStyle
                    : theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
              ),
            ),
            if (adaptive) ...[
              IconButton(
                tooltip: tr('排序'),
                onPressed: groups.length > 1 && _editable ? _sortGroups : null,
                icon: const Icon(Icons.swap_vert_rounded),
              ),
              IconButton(
                tooltip: tr('新建'),
                onPressed: _editable ? _create : null,
                icon: const Icon(Icons.add_rounded),
              ),
            ] else ...[
              TextButton.icon(
                onPressed: groups.length > 1 ? _sortGroups : null,
                icon: const Icon(Icons.swap_vert_rounded, size: 18),
                label: Text(tr('排序')),
              ),
              TextButton.icon(
                onPressed: _create,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: Text(tr('新建')),
              ),
            ],
          ],
        ),
      ),
    ];
    final empty = groups.isEmpty
        ? Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
            child: Text(
              tr('还没有分组。点右上角「新建」后，即可选择分组成员。'),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          )
        : null;
    Widget groupTile(BuildContext context, int index) {
      final name = groups[index];
      return ListTile(
        contentPadding: adaptive
            ? const EdgeInsets.only(left: 12, right: 4)
            : null,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(
            pictorial ? PictorialTheme.controlRadius : 14,
          ),
        ),
        tileColor: colors.surfaceContainerHigh,
        leading: adaptive
            ? null
            : Icon(Icons.folder_outlined, color: colors.onSurfaceVariant),
        title: Text(
          name,
          maxLines: adaptive ? 2 : null,
          overflow: adaptive ? TextOverflow.ellipsis : null,
        ),
        subtitle: Text(
          widget.modules == null
              ? tr('{0} 个站源', [counts[name] ?? 0])
              : tr('{0} 个模块', [counts[name] ?? 0]),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: tr(widget.modules == null ? '选择站源' : '选择模块'),
              onPressed: () => _assign(name),
              icon: const Icon(Icons.checklist_rounded, size: 20),
            ),
            IconButton(
              tooltip: tr('重命名'),
              onPressed: () => _rename(name),
              icon: const Icon(Icons.edit_outlined, size: 20),
            ),
            IconButton(
              tooltip: tr('删除'),
              onPressed: () => _delete(name),
              icon: const Icon(Icons.delete_outline, size: 20),
            ),
          ],
        ),
      );
    }

    const padding = EdgeInsets.fromLTRB(12, 4, 12, 20);
    Widget separator(BuildContext context, int index) =>
        const SizedBox(height: 6);
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.7,
      ),
      child: OperationSurface(
        color: adaptive ? colors.surfaceContainer : colors.surface,
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(pictorial ? PictorialTheme.groupRadius : 24),
        ),
        child: pictorial
            ? PictorialSourceList(
                header: header,
                padding: empty == null ? padding : EdgeInsets.zero,
                sliver: empty != null
                    ? SliverToBoxAdapter(child: empty)
                    : SliverList.separated(
                        itemCount: groups.length,
                        separatorBuilder: separator,
                        itemBuilder: groupTile,
                      ),
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ...header,
                  Flexible(
                    child:
                        empty ??
                        ListView.separated(
                          shrinkWrap: true,
                          padding: padding,
                          itemCount: groups.length,
                          separatorBuilder: separator,
                          itemBuilder: groupTile,
                        ),
                  ),
                ],
              ),
      ),
    );
  }
}

class _OrderDialog extends StatefulWidget {
  const _OrderDialog({required this.title, required this.labels});

  final String title;
  final Map<String, String> labels;

  @override
  State<_OrderDialog> createState() => _OrderDialogState();
}

class _OrderDialogState extends State<_OrderDialog> {
  late final _order = widget.labels.keys.toList();

  void _move(int from, int to) {
    setState(() => _order.insert(to, _order.removeAt(from)));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: SizedBox(
      width: 360,
      height: (_order.length * 56.0).clamp(
        0,
        MediaQuery.sizeOf(context).height * 0.5,
      ),
      child: ReorderableListView.builder(
        buildDefaultDragHandles: false,
        onReorderItem: _move,
        itemCount: _order.length,
        itemBuilder: (context, index) {
          final id = _order[index];
          return ListTile(
            key: ValueKey(id),
            contentPadding: EdgeInsets.zero,
            title: Text(
              widget.labels[id]!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: tr('上移'),
                  onPressed: index > 0 ? () => _move(index, index - 1) : null,
                  icon: const Icon(Icons.keyboard_arrow_up_rounded),
                ),
                IconButton(
                  tooltip: tr('下移'),
                  onPressed: index < _order.length - 1
                      ? () => _move(index, index + 1)
                      : null,
                  icon: const Icon(Icons.keyboard_arrow_down_rounded),
                ),
                ReorderableDragStartListener(
                  index: index,
                  child: const Padding(
                    padding: EdgeInsets.all(8),
                    child: Icon(Icons.drag_handle_rounded),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(tr('取消')),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _order),
        child: Text(tr('保存')),
      ),
    ],
  );
}

/// 给某个分组批量勾选站源。返回勾选后的 id 集合；取消返回 null。
class _SourceChecklist extends StatefulWidget {
  const _SourceChecklist({
    required this.store,
    required this.groupName,
    required this.members,
    required this.searchHint,
  });
  final LocalStore store;
  final String groupName;
  final List<_GroupMember> members;
  final String searchHint;

  @override
  State<_SourceChecklist> createState() => _SourceChecklistState();
}

class _SourceChecklistState extends State<_SourceChecklist> {
  late final Set<String> _picked = {
    for (final member in widget.members)
      if (widget.store.sourceGroupOf(member.id) == widget.groupName) member.id,
  };
  var _query = '';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final pictorial = OperationSkin.isPictorial(theme);
    final adaptive = OperationSkin.isIsle(theme) || pictorial;
    final keyword = _query.trim().toLowerCase();
    final visible = [
      for (final member in widget.members)
        if (member.name.toLowerCase().contains(keyword) ||
            member.id.toLowerCase().contains(keyword))
          member,
    ];
    final header = [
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
                tr('归入「{0}」', [widget.groupName]),
                maxLines: adaptive ? 2 : null,
                overflow: adaptive ? TextOverflow.ellipsis : null,
                style: pictorial
                    ? theme.appBarTheme.titleTextStyle
                    : theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
              ),
            ),
            if (pictorial)
              Flexible(
                child: Text(
                  tr('已选 {0} 个', [_picked.length]),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              )
            else
              Text(tr('已选 {0} 个', [_picked.length])),
            IconButton(
              onPressed: () => Navigator.of(context).pop(_picked),
              icon: const Icon(Icons.check_rounded),
              tooltip: tr('完成'),
            ),
          ],
        ),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: TextField(
          decoration: InputDecoration(
            hintText: widget.searchHint,
            prefixIcon: const Icon(Icons.search_rounded, size: 18),
            border: pictorial ? null : const OutlineInputBorder(),
            isDense: true,
          ),
          onChanged: (value) => setState(() => _query = value),
        ),
      ),
    ];
    Widget memberTile(BuildContext context, int index) {
      final member = visible[index];
      final checked = _picked.contains(member.id);
      return CheckboxListTile(
        dense: !adaptive,
        selected: adaptive && checked,
        value: checked,
        title: Text(member.name),
        subtitle: switch (member.subtitle) {
          final subtitle? => Text(subtitle),
          null => null,
        },
        onChanged: (value) => setState(() {
          if (value == true) {
            _picked.add(member.id);
          } else {
            _picked.remove(member.id);
          }
        }),
      );
    }

    const padding = EdgeInsets.fromLTRB(12, 8, 12, 20);
    final sheet = ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.8,
      ),
      child: OperationSurface(
        color: adaptive ? colors.surfaceContainer : colors.surface,
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(pictorial ? PictorialTheme.groupRadius : 24),
        ),
        child: pictorial
            ? PictorialSourceList(
                header: header,
                padding: padding,
                sliver: SliverList.builder(
                  itemCount: visible.length,
                  itemBuilder: memberTile,
                ),
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ...header,
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      padding: padding,
                      itemCount: visible.length,
                      itemBuilder: memberTile,
                    ),
                  ),
                ],
              ),
      ),
    );
    return pictorial
        ? Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.viewInsetsOf(context).bottom,
            ),
            child: sheet,
          )
        : sheet;
  }
}
