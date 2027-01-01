import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../models.dart';
import '../../resource_settings.dart';
import '../../resource_settings_editor.dart';
import '../../source_proxy_filter.dart';
import '../theme/operation_skin.dart';
import '../widgets/focus_ring.dart';
import '../widgets/group_card.dart';
import '../widgets/search_field.dart';
import 'proxy_options.dart';
import 'settings_rows.dart';

class SourceProxyPanel extends StatefulWidget {
  const SourceProxyPanel({
    super.key,
    required this.editor,
    required this.header,
    this.toolbarKey,
  });

  final ResourceSettingsEditor editor;
  final List<Widget> header;
  final GlobalKey? toolbarKey;

  @override
  State<SourceProxyPanel> createState() => _SourceProxyPanelState();
}

class _SourceProxyPanelState extends State<SourceProxyPanel> {
  static final _toolbarBlur = ImageFilter.blur(sigmaX: 18, sigmaY: 18);

  final _scroll = ScrollController();
  final _headerKey = GlobalKey();
  final _toolbarKey = GlobalKey();
  final _search = TextEditingController();
  var _filter = const SourceProxyFilter();
  Set<String>? _selected;
  List<SourceSite> _sites = const [];
  List<SourceGroup> _groups = const [];
  List<SourceProxyMatch> _visible = const [];

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void didUpdateWidget(SourceProxyPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    _refresh();
  }

  @override
  void dispose() {
    _scroll.dispose();
    _search.dispose();
    super.dispose();
  }

  void _refresh() {
    final editor = widget.editor;
    final settings = editor.settings;
    final sites = settings == null
        ? const <SourceSite>[]
        : SourceSite.allValues;
    if (!identical(_sites, sites)) {
      _sites = sites;
      _groups = SourceGroup.fromSources(sites);
      _selected?.retainAll(_groups.map((group) => group.id));
    }
    _visible = settings == null
        ? const []
        : _filter.apply(
            _groups,
            settings: settings,
            query: _search.text,
            sourceEnabled: editor.store.sourceEnabled,
            sourceGroupOf: editor.store.sourceGroupOf,
          );
  }

  void _filterChanged() {
    setState(_refresh);
    final top = _headerKey.currentContext?.size?.height;
    if (top != null && _scroll.offset > top) _scroll.jumpTo(top);
  }

  Future<void> _chooseFilter() async {
    final next = await _showFilters(
      context,
      _filter,
      widget.editor.store.sourceGroups,
    );
    if (!mounted || next == null) return;
    _filter = next;
    _filterChanged();
  }

  Future<void> _setProxy(List<SourceGroup> targets, {String? mode}) async {
    if (!mounted) return;
    final editor = widget.editor;
    final settings = editor.settings;
    if (settings == null || editor.saving || targets.isEmpty) return;
    final ids = targets.map((group) => group.id).toSet();
    final batch = mode == null;
    if (batch) {
      final modes = {
        for (final id in ids) settings.sourceProxies[id]?.mode ?? 'follow',
      };
      final hidden =
          ids.length -
          _visible.where((item) => ids.contains(item.group.id)).length;
      mode = await showOptionDialog<String>(
        context,
        title: tr('代理连接方式'),
        options: sourceProxyModes,
        selected: modes.singleOrNull,
        subtitle: [
          tr('已选 {0} 个代理组', [ids.length]),
          if (hidden > 0) tr('其中 {0} 个不在当前筛选结果中', [hidden]),
          if (targets.any((group) => group.sources.length > 1))
            tr('同一代理组内的其他站源也会使用此设置'),
        ].join('\n'),
      );
      if (mode == null || !mounted || !editor.allowed) return;
    }
    var address = '';
    if (mode == 'manual') {
      final addresses = {
        for (final id in ids) settings.sourceProxies[id]?.url ?? '',
      };
      final entered = await showProxyAddressDialog(
        context,
        initial: addresses.singleOrNull ?? '',
      );
      if (entered == null || !mounted) return;
      address = entered;
    }
    final latest = editor.settings;
    if (latest == null || editor.saving) return;
    final next = latest.withSourceProxies(ids, mode: mode, address: address);
    await saveSetting(context, () async {
      await editor.save(next);
      if (!mounted || !editor.allowed || !batch) return;
      setState(() => _selected = null);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(tr('已更新 {0} 个代理组', [ids.length]))));
    });
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => _list(
      pinToolbar:
          constraints.maxHeight >=
          300 * MediaQuery.textScalerOf(context).scale(1),
    ),
  );

  Widget _list({required bool pinToolbar}) {
    final settings = widget.editor.settings;
    final glass =
        FrostedTheme.useBackdropBlur &&
        OperationSkin.isFrosted(Theme.of(context)) &&
        !MediaQuery.highContrastOf(context);
    return CustomScrollView(
      controller: _scroll,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        SliverToBoxAdapter(
          child: Column(
            key: _headerKey,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: widget.header,
          ),
        ),
        if (settings != null && _groups.isNotEmpty) ...[
          if (pinToolbar && glass)
            SliverLayoutBuilder(
              builder: (context, constraints) => PinnedHeaderSliver(
                child: _toolbar(
                  glass: true,
                  scrolledUnder: constraints.scrollOffset > 0,
                ),
              ),
            )
          else if (pinToolbar)
            PinnedHeaderSliver(child: _toolbar())
          else
            SliverToBoxAdapter(child: _toolbar(glass: glass)),
          if (_visible.isEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Column(
                  children: [
                    Text(tr('没有匹配的模块')),
                    TextButton(
                      onPressed: () {
                        _search.clear();
                        _filter = const SourceProxyFilter();
                        _filterChanged();
                      },
                      child: Text(tr('清除搜索和筛选')),
                    ),
                  ],
                ),
              ),
            )
          else
            SliverList.builder(
              itemCount: _visible.length,
              itemBuilder: (context, index) => _row(_visible[index], settings),
            ),
        ],
      ],
    );
  }

  Widget _toolbar({bool glass = false, bool scrolledUnder = false}) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    final selected = _selected;
    final saving = widget.editor.saving;
    final filters = [
      if (_filter.mode case final mode?) sourceProxyModes[mode]!,
      if (_filter.enabled case final enabled?) tr(enabled ? '已启用' : '已停用'),
      if (_filter.group case final group?) group.isEmpty ? tr('未分组') : group,
    ];
    final toolbar = Material(
      key: widget.toolbarKey ?? _toolbarKey,
      color: glass
          ? Colors.transparent
          : isle
          ? colors.surfaceContainerLowest
          : colors.surface,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${tr('站源代理')}  ${_visible.length}/${_groups.length}',
                    style: theme.textTheme.titleSmall,
                  ),
                ),
                TextButton.icon(
                  icon: Icon(
                    filters.isEmpty
                        ? Icons.tune_rounded
                        : Icons.filter_alt_rounded,
                  ),
                  label: Text(tr('筛选')),
                  onPressed: _chooseFilter,
                ),
                TextButton.icon(
                  icon: Icon(
                    selected == null
                        ? Icons.checklist_rounded
                        : Icons.close_rounded,
                  ),
                  label: Text(tr(selected == null ? '多选' : '取消')),
                  onPressed: saving
                      ? null
                      : () => setState(() {
                          _selected = selected == null ? <String>{} : null;
                        }),
                ),
              ],
            ),
            Row(
              children: [
                Expanded(
                  child: SearchField(
                    controller: _search,
                    fillColor: glass
                        ? FrostedTheme.control(colors)
                        : isle
                        ? colors.surfaceContainer
                        : null,
                    hint: tr('搜索模块名称、标识或域名'),
                    onChanged: (_) => _filterChanged(),
                    onSubmitted: (_) => _filterChanged(),
                  ),
                ),
                if (_search.text.isNotEmpty)
                  IconButton(
                    tooltip: tr('清除搜索'),
                    onPressed: () {
                      _search.clear();
                      _filterChanged();
                    },
                    icon: const Icon(Icons.close_rounded),
                  ),
              ],
            ),
            if (filters.isNotEmpty)
              Row(
                children: [
                  Expanded(
                    child: Text(
                      filters.join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  TextButton(
                    onPressed: () {
                      _filter = const SourceProxyFilter();
                      _filterChanged();
                    },
                    child: Text(tr('清除筛选')),
                  ),
                ],
              ),
            if (selected != null) _batchActions(selected),
          ],
        ),
      ),
    );
    if (!glass) return toolbar;
    return Stack(
      fit: StackFit.passthrough,
      children: [
        if (scrolledUnder)
          Positioned.fill(
            child: ClipRRect(
              borderRadius: FrostedTheme.panelRadius,
              child: BackdropFilter(
                filter: _toolbarBlur,
                child: ColoredBox(
                  color: (theme.cardTheme.color ?? colors.surface).withValues(
                    alpha: .68,
                  ),
                ),
              ),
            ),
          ),
        toolbar,
      ],
    );
  }

  Widget _batchActions(Set<String> selected) {
    final saving = widget.editor.saving;
    final canApply = !saving && selected.isNotEmpty;
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        TextButton(
          onPressed: saving || _visible.isEmpty
              ? null
              : () => setState(
                  () => selected.addAll(_visible.map((item) => item.group.id)),
                ),
          child: Text(tr('全选结果')),
        ),
        TextButton(
          onPressed: canApply ? () => setState(selected.clear) : null,
          child: Text(tr('清空已选')),
        ),
        FilledButton(
          onPressed: canApply
              ? () => _setProxy([
                  for (final group in _groups)
                    if (selected.contains(group.id)) group,
                ])
              : null,
          child: Text(tr('设置代理（{0}）', [selected.length])),
        ),
      ],
    );
  }

  Widget _row(SourceProxyMatch item, ResourceSettings settings) {
    final (:group, :site) = item;
    final proxy = settings.sourceProxies[group.id];
    final mode = proxy?.mode ?? 'follow';
    final editable = !widget.editor.saving;
    final selected = _selected;
    final store = widget.editor.store;
    final shared = group.sources.length > 1;
    final subtitle = [
      if (shared) tr('{0} 个站源共用', [group.sources.length]),
      if (shared &&
          _search.text.trim().isEmpty &&
          _filter.group == null &&
          _filter.enabled == null)
        '${group.sources.take(2).map((member) => member.name).join(tr('、'))}${group.sources.length > 2 ? '…' : ''}'
      else ...[
        if (site.name != group.name) site.name,
        site.id,
        if (store.sourceGroupOf(site.id) case final name when name.isNotEmpty)
          name,
        if (!store.sourceEnabled(site.id)) tr('已停用'),
      ],
    ].join(' · ');
    return Padding(
      key: ValueKey(group.id),
      padding: const EdgeInsets.only(bottom: 6),
      child: SettingsCard(
        children: [
          if (selected != null)
            TileFocus(
              builder: (focusNode) => CheckboxListTile(
                focusNode: focusNode,
                controlAffinity: ListTileControlAffinity.leading,
                title: Text(group.name),
                subtitle: Text('$subtitle · ${sourceProxyModes[mode]}'),
                value: selected.contains(group.id),
                onChanged: !editable
                    ? null
                    : (checked) => setState(() {
                        if (checked == true) {
                          selected.add(group.id);
                        } else {
                          selected.remove(group.id);
                        }
                      }),
              ),
            )
          else ...[
            ValueTile<String>(
              title: group.name,
              subtitle: subtitle,
              options: sourceProxyModes,
              value: mode,
              onChanged: editable
                  ? (value) => _setProxy([group], mode: value)
                  : null,
            ),
            if (mode == 'manual')
              SettingsTile(
                title: tr('{0} · 代理地址', [group.name]),
                value: tr('已设置'),
                enabled: editable,
                onTap: () => _setProxy([group], mode: 'manual'),
              ),
          ],
        ],
      ),
    );
  }
}

Future<SourceProxyFilter?> _showFilters(
  BuildContext context,
  SourceProxyFilter filter,
  List<String> groups,
) {
  var mode = filter.mode;
  var enabled = filter.enabled;
  var group = filter.group == '' || groups.contains(filter.group)
      ? filter.group
      : null;
  return showDialog<SourceProxyFilter>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(tr('筛选模块')),
      scrollable: true,
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 12,
          children: [
            _filterField<String>(
              tr('代理连接方式'),
              mode,
              sourceProxyModes,
              (value) => mode = value,
            ),
            _filterField<bool>(tr('启用状态'), enabled, {
              true: tr('已启用'),
              false: tr('已停用'),
            }, (value) => enabled = value),
            if (groups.isNotEmpty)
              _filterField<String>(tr('分组'), group, {
                '': tr('未分组'),
                for (final name in groups) name: name,
              }, (value) => group = value),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, const SourceProxyFilter()),
          child: Text(tr('清除筛选')),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('取消')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(
            context,
            SourceProxyFilter(mode: mode, enabled: enabled, group: group),
          ),
          child: Text(tr('确定')),
        ),
      ],
    ),
  );
}

Widget _filterField<T>(
  String title,
  T? value,
  Map<T, String> options,
  ValueChanged<T?> onChanged,
) => DropdownButtonFormField<T>(
  initialValue: value,
  isExpanded: true,
  decoration: InputDecoration(labelText: title),
  items: [
    DropdownMenuItem(child: Text(tr('全部'))),
    for (final option in options.entries)
      DropdownMenuItem(
        value: option.key,
        child: Text(option.value, overflow: TextOverflow.ellipsis),
      ),
  ],
  onChanged: onChanged,
);
