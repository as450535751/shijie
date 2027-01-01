import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../native_messages.dart';
import '../../source_modules.dart';
import '../app_scope.dart';
import '../explore/source_picker.dart' show ModuleHealthIndicator;
import '../modules/lan_transfer_dialog.dart';
import '../modules/source_controls.dart';
import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';
import '../widgets/form_text_field.dart';
import '../widgets/group_card.dart';
import '../widgets/search_field.dart';

enum _TvboxFilter { all, enabled, disabled }

enum _TvboxBatch { enable, disable, detect, group }

class TvboxPage extends StatefulWidget {
  const TvboxPage({super.key, required this.store});
  final LocalStore store;

  @override
  State<TvboxPage> createState() => _TvboxPageState();
}

class _TvboxPageState extends State<TvboxPage> {
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  List<Map<String, dynamic>> _subs = const [];
  Map<String, ModuleHealth> _health = const {};
  final _collapsed = <String>{};
  String? _error;
  String _query = '';
  var _filter = _TvboxFilter.all;
  bool _selecting = false;
  bool _loading = false;
  final _checked = <String>{};

  LocalStore get _store => widget.store;
  AppRepository get _repository => AppScope.of(context).repository;
  bool get _canManage => _store.profile.admin && !_store.locked;
  bool get _isle => OperationSkin.isIsle(Theme.of(context));
  double get _inset {
    if (!_isle) return 16;
    return AppScope.of(context).television
        ? IsleTheme.televisionInset
        : IsleTheme.pageInset;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _refresh();
    });
  }

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  List<SourceSite> _sourcesFor(Map<String, dynamic> sub) => [
    for (final site in SourceSite.allValues)
      if (site.group == sub['group'] && SourceSite.isAvailable(site.id)) site,
  ];

  Future<void> _refresh() async {
    final repository = _repository;
    try {
      final data = await repository.tvboxStatus();
      final subs = [
        for (final row in data['subscriptions'] as List? ?? const [])
          Map<String, dynamic>.from(row as Map),
      ];
      if (!mounted) return;
      setState(() {
        _subs = subs;
        _error = null;
        _checked.removeWhere((id) => !SourceSite.isKnown(id));
      });
      final ids = [
        for (final sub in subs) ..._sourcesFor(sub).map((site) => site.id),
      ];
      if (ids.isEmpty) return;
      try {
        final health = await repository.moduleHealth(ids);
        if (mounted) setState(() => _health = {..._health, ...health});
      } catch (_) {}
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  Future<ModuleHealth?> _probe(String id) async {
    final result = await _repository.probeModule(id);
    if (mounted && result != null) {
      setState(() => _health = {..._health, id: result});
    }
    return result;
  }

  Future<void> _subscribe(String url, String name) async {
    setState(() => _loading = true);
    try {
      final result = await _repository.tvboxSubscribe(url, name: name);
      if (!mounted) return;
      final notice = result['mirrorNotice'] as String? ?? '';
      final message = notice.isEmpty
          ? tr('订阅已添加')
          : localizeNativeMessage(notice);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
      await _refresh();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(tr('订阅失败：{0}', [error]))));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _addSubscription() async {
    final television = AppScope.of(context).television;
    final url = TextEditingController();
    final name = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (dialog) => SourceDialog(
        scrollable: true,
        title: Text(tr('添加订阅')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            FormTextField(
              controller: name,
              autofocus: !television,
              decoration: InputDecoration(
                labelText: tr('订阅名（选填，自动成为站源分组名）'),
                border: const OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 12),
            FormTextField(
              controller: url,
              url: true,
              decoration: InputDecoration(
                hintText: tr('订阅 JSON 地址 (http/https)'),
                border: const OutlineInputBorder(),
                isDense: true,
              ),
              onSubmitted: (value) => Navigator.pop(dialog, value.trim()),
            ),
          ],
        ),
        actions: [
          if (television)
            TextButton.icon(
              autofocus: true,
              onPressed: () async {
                final address = await showLanAddressDialog(dialog);
                if (address != null &&
                    dialog.mounted &&
                    ModalRoute.of(dialog)?.isCurrent == true) {
                  url.text = address;
                }
              },
              icon: const Icon(Icons.qr_code_rounded),
              label: Text(tr('扫码输入')),
            ),
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: Text(tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, url.text.trim()),
            child: Text(tr('添加')),
          ),
        ],
      ),
    );
    final nameText = name.text.trim();
    url.dispose();
    name.dispose();
    if (result == null || !mounted || !_canManage) return;
    if (result.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(tr('请先填写订阅地址（http/https 开头）'))));
      return;
    }
    await _subscribe(result, nameText);
  }

  Future<void> _removeSub(Map<String, dynamic> sub) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => SourceDialog(
        scrollable: true,
        title: Text(tr('删除订阅「{0}」？', [sub['name'] ?? ''])),
        content: Text(tr('该订阅下的站源会一并移除，追剧和观看记录保留。')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(tr('取消')),
          ),
          FilledButton(
            style: sourceRemovalStyle(dialog),
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(tr('删除')),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true || !_canManage) return;
    setState(() => _loading = true);
    try {
      await _repository.tvboxClear(sub['url'] as String? ?? '');
      await _refresh();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$error')));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _toggle(SourceSite site) async {
    final enabled = !_store.sourceEnabled(site.id);
    try {
      await _store.setSourceEnabled(site.id, enabled);
      if (mounted) setState(() {});
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  Future<void> _detect(SourceSite site) async {
    final health = await _probe(site.id);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('${site.name} · ${health?.label ?? tr('暂无结果')}'),
        ),
      );
    }
  }

  Future<String?> _askGroup(String current) async {
    final groups = _store.sourceGroups;
    if (groups.isEmpty) return _askGroupName();
    return showDialog<String>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: Text(tr('站点分组')),
        children: [
          for (final group in groups)
            SourceGroupOption(
              label: group,
              compact: true,
              selected: current == group,
              onPressed: () => Navigator.pop(dialog, group),
            ),
          if (current.isNotEmpty)
            SourceGroupOption(
              label: tr('移出分组'),
              onPressed: () => Navigator.pop(dialog, ''),
            ),
          SourceGroupOption(
            label: tr('新建分组'),
            onPressed: () async {
              final name = await _askGroupName();
              if (name != null && name.isNotEmpty && dialog.mounted) {
                Navigator.pop(dialog, name);
              }
            },
          ),
        ],
      ),
    );
  }

  Future<void> _groupSelected() async {
    final sources = [
      for (final site in SourceSite.allValues)
        if (_checked.contains(site.id)) site,
    ];
    if (!_canManage || sources.isEmpty) return;
    final current = _store.sourceGroupOf(sources.first.id);
    final picked = await _askGroup(current);
    if (picked == null || !mounted) return;
    final groups = _store.sourceGroups;
    if (picked.isNotEmpty && !groups.contains(picked)) {
      await _store.setSourceGroups([...groups, picked]);
    }
    for (final site in sources) {
      await _store.setSourceGroupOf(site.id, picked);
    }
    if (mounted) setState(() {});
  }

  Future<String?> _askGroupName() async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (dialog) => SourceDialog(
        scrollable: true,
        title: Text(tr('新建分组')),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 8,
          decoration: InputDecoration(
            labelText: tr('分组名称'),
            counterText: '',
            border: const OutlineInputBorder(),
          ),
          onSubmitted: (value) => Navigator.pop(dialog, value.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: Text(tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, controller.text.trim()),
            child: Text(tr('确定')),
          ),
        ],
      ),
    );
    controller.dispose();
    return name?.trim() ?? '';
  }

  Future<void> _runBatch(_TvboxBatch action) async {
    final sources = [
      for (final site in SourceSite.allValues)
        if (_checked.contains(site.id)) site,
    ];
    if (!_canManage || sources.isEmpty) return;
    if (action == _TvboxBatch.group) {
      await _groupSelected();
      return;
    }
    final results = <String>[];
    var succeeded = 0;
    setState(() => _loading = true);
    for (final site in sources) {
      try {
        switch (action) {
          case _TvboxBatch.enable:
          case _TvboxBatch.disable:
            await _store.setSourceEnabled(
              site.id,
              action == _TvboxBatch.enable,
            );
          case _TvboxBatch.detect:
            final health = await _probe(site.id);
            results.add('${site.name} · ${health?.label ?? tr('暂无结果')}');
          case _TvboxBatch.group:
            break;
        }
        succeeded++;
      } catch (error) {
        results.add('${site.name} · $error');
      }
    }
    if (!mounted) return;
    setState(() => _loading = false);
    if (results.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(tr('已处理 {0} 个站源', [succeeded]))));
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (dialog) => SourceDialog(
        title: Text(tr('已处理 {0} / {1} 个站源', [succeeded, sources.length])),
        content: SingleChildScrollView(child: Text(results.join('\n'))),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: Text(MaterialLocalizations.of(dialog).closeButtonLabel),
          ),
        ],
      ),
    );
  }

  List<(Map<String, dynamic>, List<SourceSite>)> _visibleGroups() {
    final query = _query.trim().toLowerCase();
    final groups = <(Map<String, dynamic>, List<SourceSite>)>[];
    for (final sub in _subs) {
      final sources = <SourceSite>[];
      for (final site in _sourcesFor(sub)) {
        if (_filter == _TvboxFilter.enabled && !_store.sourceEnabled(site.id)) {
          continue;
        }
        if (_filter == _TvboxFilter.disabled && _store.sourceEnabled(site.id)) {
          continue;
        }
        if (query.isNotEmpty && !site.name.toLowerCase().contains(query)) {
          continue;
        }
        sources.add(site);
      }
      if (sources.isNotEmpty) groups.add((sub, sources));
    }
    return groups;
  }

  @override
  Widget build(BuildContext context) {
    final background = _isle
        ? Theme.of(context).colorScheme.surfaceContainerLowest
        : null;
    final batch = _selecting && _subs.isNotEmpty;
    return Scaffold(
      backgroundColor: background,
      appBar: AppBar(
        backgroundColor: background,
        title: Text(tr('订阅')),
        actions: [
          if (_canManage)
            IconButton(
              tooltip: tr('添加订阅'),
              icon: const Icon(Icons.add_rounded),
              onPressed: _loading ? null : _addSubscription,
            ),
          if (_subs.isNotEmpty && _canManage)
            IconButton(
              tooltip: _selecting ? tr('完成') : tr('批量操作'),
              icon: Icon(
                _selecting ? Icons.check_rounded : Icons.checklist_rounded,
              ),
              onPressed: () => setState(() {
                _selecting = !_selecting;
                if (!_selecting) _checked.clear();
              }),
            ),
        ],
      ),
      body: SafeArea(
        bottom: _isle && !batch,
        child: SourceBatchLayout(
          list: _body(),
          actions: batch ? _batchBar() : null,
          stretch: false,
        ),
      ),
    );
  }

  Widget _body() {
    if (_error != null && _subs.isEmpty) {
      return ListView(
        padding: EdgeInsets.symmetric(horizontal: _inset, vertical: 24),
        children: [
          GroupCard(
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  _error!,
                  style: _isle
                      ? TextStyle(color: Theme.of(context).colorScheme.error)
                      : null,
                ),
              ),
            ],
          ),
        ],
      );
    }
    if (_subs.isEmpty) return _empty();
    final groups = _visibleGroups();
    return ListView(
      padding: EdgeInsets.fromLTRB(_inset, 8, _inset, 24),
      children: [
        SearchField(
          hint: tr('搜索站源名称'),
          controller: _search,
          focusNode: _searchFocus,
          height: !_isle
              ? 40
              : AppScope.of(context).television
              ? IsleTheme.televisionTarget.height
              : IsleTheme.touchTarget.height,
          onChanged: (value) => setState(() => _query = value),
          onSubmitted: (_) {},
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _chip(tr('全部'), _TvboxFilter.all),
            _chip(tr('启用'), _TvboxFilter.enabled),
            _chip(tr('停用'), _TvboxFilter.disabled),
          ],
        ),
        const SizedBox(height: 12),
        if (groups.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 32),
            child: Center(child: Text(tr('没有匹配的站源'))),
          ),
        for (final (sub, sources) in groups) ...[
          _groupCard(sub, sources),
          const SizedBox(height: 12),
        ],
      ],
    );
  }

  Widget _chip(String label, _TvboxFilter value) {
    final colors = Theme.of(context).colorScheme;
    final selected = _filter == value;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      showCheckmark: _isle,
      checkmarkColor: _isle ? colors.onPrimaryContainer : null,
      selectedColor: _isle ? colors.primaryContainer : null,
      backgroundColor: _isle ? colors.surfaceContainer : null,
      labelStyle: _isle && selected
          ? TextStyle(
              color: colors.onPrimaryContainer,
              fontWeight: FontWeight.w600,
            )
          : null,
      materialTapTargetSize: _isle ? MaterialTapTargetSize.padded : null,
      visualDensity: _isle ? VisualDensity.standard : VisualDensity.compact,
      onSelected: (_) => setState(() => _filter = value),
    );
  }

  Future<void> _toggleGroupVisibility(Map<String, dynamic> sub) async {
    final group = sub['group'] as String? ?? '';
    if (group.isEmpty) return;
    final hidden = _store.sourceGroupHidden(group);
    try {
      await _store.setSourceGroupHidden(group, !hidden);
      if (mounted) setState(() {});
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  Widget _groupCard(Map<String, dynamic> sub, List<SourceSite> sources) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final name = sub['name'] as String? ?? tr('订阅');
    final url = sub['url'] as String? ?? '';
    final key = sub['group'] as String? ?? url;
    final collapsed = _collapsed.contains(key);
    final groupVisible = !_store.sourceGroupHidden(key);
    return GroupCard(
      children: [
        InkWell(
          onTap: () => setState(() {
            if (collapsed) {
              _collapsed.remove(key);
            } else {
              _collapsed.add(key);
            }
          }),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
            child: SourceActionRow(
              stackBelow: _canManage ? 350 : 220,
              details: Row(
                children: [
                  Icon(
                    collapsed
                        ? Icons.expand_more_rounded
                        : Icons.expand_less_rounded,
                    size: 22,
                    color: colors.onSurfaceVariant,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: _isle
                              ? theme.textTheme.titleLarge
                              : theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                        ),
                        if (url.isNotEmpty)
                          Text(
                            url,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: _isle
                                ? theme.textTheme.bodySmall
                                : theme.textTheme.labelSmall?.copyWith(
                                    color: colors.onSurfaceVariant,
                                  ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              actions: [
                Text(
                  tr('{0} 个站源', [sources.length]),
                  style: _isle
                      ? theme.textTheme.bodySmall
                      : theme.textTheme.labelSmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                ),
                if (_canManage)
                  IconButton(
                    tooltip: tr('删除这条订阅'),
                    style: _isle
                        ? IconButton.styleFrom(foregroundColor: colors.error)
                        : null,
                    onPressed: _loading ? null : () => _removeSub(sub),
                    icon: const Icon(Icons.delete_outline_rounded, size: 20),
                  ),
                if (_canManage)
                  Semantics(
                    label: tr('显示分组 {0}', [name]),
                    child: Switch(
                      value: groupVisible,
                      onChanged: _loading
                          ? null
                          : (_) => _toggleGroupVisibility(sub),
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (!collapsed) ...[
          const Divider(height: 1),
          for (var i = 0; i < sources.length; i++) ...[
            if (i > 0) const Divider(height: 1, indent: 16),
            _sourceTile(sources[i]),
          ],
        ],
      ],
    );
  }

  Widget _sourceTile(SourceSite site) {
    final colors = Theme.of(context).colorScheme;
    final selected = _checked.contains(site.id);
    final enabled = _store.sourceEnabled(site.id);
    final highlighted = _isle && _selecting && selected;
    return Ink(
      color: highlighted ? colors.primaryContainer : Colors.transparent,
      child: InkWell(
        onTap: _selecting
            ? () => setState(() {
                if (selected) {
                  _checked.remove(site.id);
                } else {
                  _checked.add(site.id);
                }
              })
            : null,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 8, 0),
          child: Row(
            children: [
              if (_selecting)
                SizedBox.square(
                  dimension: 48,
                  child: Checkbox(
                    value: selected,
                    semanticLabel: site.name,
                    onChanged: _canManage
                        ? (value) => setState(() {
                            if (value == true) {
                              _checked.add(site.id);
                            } else {
                              _checked.remove(site.id);
                            }
                          })
                        : null,
                  ),
                ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 9),
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          site.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: _isle ? 16 : 14.5,
                            fontWeight: highlighted
                                ? FontWeight.w600
                                : FontWeight.w500,
                            color: highlighted
                                ? colors.onPrimaryContainer
                                : enabled
                                ? colors.onSurface
                                : colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      ModuleHealthIndicator(health: _health[site.id]),
                    ],
                  ),
                ),
              ),
              if (!_selecting) ...[
                if (_canManage)
                  IconButton(
                    tooltip: tr('检测'),
                    onPressed: _loading ? null : () => _detect(site),
                    icon: const Icon(Icons.monitor_heart_outlined, size: 20),
                  ),
                if (_canManage)
                  Semantics(
                    label: tr('启用站源 {0}', [site.name]),
                    child: Switch(
                      value: enabled,
                      onChanged: (_) => _toggle(site),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _batchBar() => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Wrap(
        spacing: 8,
        children: [
          TextButton(
            onPressed: () => setState(() {
              final visible = [
                for (final (_, sources) in _visibleGroups())
                  ...sources.map((site) => site.id),
              ];
              _checked.addAll(visible);
            }),
            child: Text(tr('全选当前筛选')),
          ),
          TextButton(
            onPressed: _checked.isEmpty ? null : () => setState(_checked.clear),
            child: Text(tr('清空已选（{0}）', [_checked.length])),
          ),
        ],
      ),
      Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          for (final (action, label) in const [
            (_TvboxBatch.enable, '启用'),
            (_TvboxBatch.disable, '停用'),
            (_TvboxBatch.detect, '检测'),
            (_TvboxBatch.group, '分组'),
          ])
            OutlinedButton(
              onPressed: _checked.isEmpty ? null : () => _runBatch(action),
              child: Text(tr(label)),
            ),
        ],
      ),
    ],
  );

  Widget _empty() {
    final theme = Theme.of(context);
    return ListView(
      padding: EdgeInsets.symmetric(horizontal: _inset, vertical: 24),
      children: [
        GroupCard(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Icon(
                    Icons.rss_feed_rounded,
                    size: 40,
                    color: _isle ? theme.colorScheme.primary : null,
                  ),
                  const SizedBox(height: 10),
                  Text(
                    tr('还没有订阅'),
                    textAlign: TextAlign.center,
                    style: _isle
                        ? theme.textTheme.titleLarge
                        : const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    tr('粘贴影视接口订阅JSON地址，即可导入一组站源。'),
                    textAlign: TextAlign.center,
                    style: _isle
                        ? theme.textTheme.bodySmall
                        : const TextStyle(fontSize: 13),
                  ),
                  const SizedBox(height: 14),
                  FilledButton.icon(
                    onPressed: _loading ? null : _addSubscription,
                    icon: _loading
                        ? SizedBox.square(
                            dimension: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: _isle
                                  ? theme.colorScheme.onSurfaceVariant
                                  : null,
                            ),
                          )
                        : const Icon(Icons.add_rounded),
                    label: Text(tr('添加订阅')),
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}
