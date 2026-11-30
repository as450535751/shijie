import 'dart:math' as math;
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../lan_module_server.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../source_modules.dart';
import '../app_scope.dart';
import '../settings/settings_rows.dart';
import '../shell/app_shell.dart';
import 'lan_transfer_dialog.dart';
import 'module_debug.dart';
import 'module_editor.dart';
import 'module_install.dart';
import '../settings/sorani_account_view.dart';
import '../widgets/bar_button.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/group_card.dart';
import '../widgets/search_field.dart';

class ModulesPage extends StatefulWidget {
  const ModulesPage({super.key, required this.store});
  final LocalStore store;

  @override
  State<ModulesPage> createState() => _ModulesPageState();
}

ModuleIndexEntry? _updateFor(SourceModule module, ModuleIndexEntry? entry) =>
    entry != null &&
        module.error.isEmpty &&
        isNewerModuleVersion(entry.version, module.version)
    ? entry
    : null;

Map<String, String> _missingSources(
  LocalStore store,
  AppRepository repository,
) {
  final records = store.missingSourceRecords();
  final downloads = repository.missingSourceDownloads();
  final sources = {
    ...records.follows.keys,
    ...records.history.keys,
    ...downloads.keys,
  }.toList()..sort();
  String describe(String source) => [
    if (records.follows[source] case final count?) tr('追剧 {0} 部', [count]),
    if (records.history[source] case final count?) tr('观看记录 {0} 条', [count]),
    if (downloads[source] case final count?) tr('下载 {0} 集', [count]),
  ].join(tr('，'));
  return {for (final source in sources) source: describe(source)};
}

List<SourceModule> _arranged(List<SourceModule> modules, List<String> order) {
  final byId = {for (final module in modules) module.id: module};
  return [for (final id in order) ?byId.remove(id), ...byId.values];
}

List<String> get _tabLabels => [tr('已安装'), tr('在线仓库'), tr('内置'), tr('手动')];

enum _ModuleFilter { all, enabled, disabled }

enum _TileAction { update, toggle, group, debug, edit, uninstall }

const _ungrouped = '未分组';

class _ModulesPageState extends State<ModulesPage>
    with SingleTickerProviderStateMixin {
  late final _tabs = TabController(length: _tabLabels.length, vsync: this)
    ..addListener(_tabChanged);
  List<SourceModule>? _modules;
  List<String>? _moving;
  String? _error;
  ModuleStore? _index;

  /// 自定义仓库地址；非空时优先读它，而不是内置的索引地址列表。
  String _customMirror = '';
  String? _indexError;
  bool _busy = false;
  final _groupsScope = FocusScopeNode(
    debugLabel: 'modules-groups',
    traversalEdgeBehavior: TraversalEdgeBehavior.parentScope,
  );
  final _detailScope = FocusScopeNode(
    debugLabel: 'modules-detail',
    traversalEdgeBehavior: TraversalEdgeBehavior.parentScope,
  );
  final _groupFocus = [for (final _ in _tabLabels) FocusNode()];
  var _detailFocused = false;
  final _searchController = TextEditingController();
  final _searchFocus = FocusNode();
  var _query = '';
  var _filter = _ModuleFilter.all;
  var _sortByName = false;
  var _groupFilter = '';

  LocalStore get _store => widget.store;

  AppRepository get _repository => AppScope.of(context).repository;

  bool get _canInstall => _store.profile.admin && !_store.locked && !_busy;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refresh();
      _customMirror = widget.store.moduleMirror;
      _loadIndex();
    });
  }

  @override
  void dispose() {
    _tabs.dispose();
    _groupsScope.dispose();
    _detailScope.dispose();
    _searchController.dispose();
    _searchFocus.dispose();
    for (final node in _groupFocus) {
      node.dispose();
    }
    super.dispose();
  }

  void _tabChanged() {
    if (!_tabs.indexIsChanging) setState(() {});
  }

  Future<void> _refresh() async {
    try {
      final modules = await _repository.modules();
      if (mounted) {
        setState(() {
          _modules = modules;
          _error = null;
        });
      }
    } catch (failure) {
      if (mounted) setState(() => _error = '$failure');
    }
  }

  Future<void> _loadIndex({String? mirror}) async {
    if (mirror != null) _customMirror = mirror.trim();
    setState(() {
      _index = null;
      _indexError = null;
    });
    try {
      final index = await _repository.moduleIndex(mirror: _customMirror);
      if (mounted) setState(() => _index = index);
    } catch (failure) {
      if (mounted) setState(() => _indexError = '$failure');
    }
  }

  /// 输入框里填仓库的「索引文件地址」，也可以只填仓库地址，
  /// 按常见路径（index.json / modules.json）补齐。
  Future<void> _editCustomMirror() async {
    final controller = TextEditingController(text: _customMirror);
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('自定义仓库'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: controller,
              autofocus: true,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: '索引地址',
                hintText: 'https://github.com/owner/repo',
                helperText: '填仓库地址即可，自动找 index.json 并切换可用镜像',
              ),
              onSubmitted: (text) => Navigator.pop(context, text),
            ),
            const SizedBox(height: 10),
            Text(
              '支持 GitHub 仓库地址、owner/repo，或任意 index.json 直链。留空则使用内置索引。',
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, ''),
            child: const Text('清除'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('使用'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (value == null || !mounted) return;
    final address = _normalizeMirror(value);
    if (address == _customMirror) return;
    // 地址本身要落盘，否则重启/重装后会退回默认索引
    try {
      await widget.store.setModuleMirror(address);
    } catch (_) {
      if (mounted) _show('仓库地址未能保存，本次仍然生效');
    }
    if (!mounted) return;
    await _loadIndex(mirror: address);
  }

  /// 只做最基本的清洗；仓库地址如何展开成索引地址由原生层处理
  /// （github.com/owner/repo、owner/repo、完整 json 地址都支持）。
  String _normalizeMirror(String raw) {
    var text = raw.trim();
    if (text.isEmpty) return '';
    // 裸 owner/repo 不要加协议前缀，原生层按仓库识别
    if (text.contains('/') &&
        !text.contains('://') &&
        RegExp(r'^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$').hasMatch(text)) {
      return text;
    }
    if (!text.startsWith('http://') && !text.startsWith('https://')) {
      text = 'https://$text';
    }
    return text.replaceAll(RegExp(r'/+$'), '');
  }

  void _show(String message) {
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _run(Future<void> Function() work) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await work();
    } catch (failure) {
      _show('$failure');
    } finally {
      if (mounted) setState(() => _busy = false);
      await _refresh();
    }
  }

  Future<void> _installIndexed(ModuleIndexEntry entry) => _run(
    () async => _install(
      (await _repository.prepareModule(
        indexed: entry.id,
        bundled: entry.bundled,
        mirror: _customMirror,
      )).first,
    ),
  );

  Future<void> _install(SourceModule module) async {
    if (!mounted) return;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (_) => _ModuleDialog(module: module, install: true),
    );
    if (accepted != true) return;
    _show(await _applyInstall(module) ?? tr('{0} 已安装', [module.name]));
  }

  Future<void> _installBatch(List<SourceModule> modules) async {
    if (!mounted) return;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text('安装 ${modules.length} 个站源？'),
        content: Text(
          '${modules.map((module) => module.name).join('、')}\n\n将逐个安装并启用。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('安装'),
          ),
        ],
      ),
    );
    if (accepted != true) return;
    await _run(() async {
      final failures = <String>[];
      for (final module in modules) {
        try {
          final warning = await _applyInstall(module);
          if (warning != null) failures.add('${module.name}：$warning');
        } catch (failure) {
          failures.add('${module.name}：$failure');
        }
      }
      final ok = modules.length - failures.length;
      _show(
        [
          '已安装 $ok 个站源',
          if (failures.isNotEmpty)
            '${failures.length} 个失败：${failures.join('；')}',
        ].join('\n'),
      );
    });
  }

  Future<String?> _applyInstall(SourceModule module) =>
      applyModuleInstall(_repository, _store, module);

  Future<void> _installAll(List<ModuleIndexEntry> entries) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (_) => BatchInstallDialog(
        entries: entries,
        title: tr('安装 {0} 个站源？', [entries.length]),
        message: tr('这些站源会逐个安装并启用。'),
      ),
    );
    if (accepted != true) return;
    await _run(
      () async =>
          _show(await installIndexedModules(_repository, _store, entries)),
    );
  }

  Future<void> _installFile() => _run(() async {
    final PlatformFile? file;
    try {
      file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['zip'],
      );
    } on PlatformException catch (error) {
      if (error.code == 'explorer_not_found') {
        throw AppFailure(tr('当前设备没有系统文件管理器，请使用「局域网传输安装」或「输入下载地址」'));
      }
      rethrow;
    }
    if (file == null) return;
    var location = file.path;
    if (location == null) {
      final size = await file.length();
      if (size == null || size > 8 * 1024 * 1024) {
        throw AppFailure(tr('安装包过大或无法读取'));
      }
      location = path.join(
        (await getApplicationCacheDirectory()).path,
        'module-picked.zip',
      );
      await File(location).writeAsBytes(await file.readAsBytes());
    }
    final modules = await _repository.prepareModule(file: location);
    if (modules.length == 1) {
      await _install(modules.first);
    } else {
      await _installBatch(modules);
    }
  });

  Future<void> _installAddress() async {
    final address = await showDialog<String>(
      context: context,
      builder: (_) => const _AddressDialog(),
    );
    if (address == null || address.isEmpty) return;
    await _run(() async {
      final modules = await _repository.prepareModule(url: address);
      if (modules.length == 1) {
        await _install(modules.first);
      } else {
        await _installBatch(modules);
      }
    });
  }

  Future<void> _installLan() async {
    final payload = await showLanTransferDialog(context);
    if (payload == null || !mounted) return;
    await _run(() async {
      switch (payload) {
        case LanModuleUrl(:final url):
          final byUrl = await _repository.prepareModule(url: url);
          if (byUrl.length == 1) {
            await _install(byUrl.first);
          } else {
            await _installBatch(byUrl);
          }
        case LanModuleFile(:final path):
          try {
            final byFile = await _repository.prepareModule(file: path);
            if (byFile.length == 1) {
              await _install(byFile.first);
            } else {
              await _installBatch(byFile);
            }
          } finally {
            try {
              await File(path).delete();
            } catch (_) {}
          }
      }
    });
  }

  Future<void> _uninstall(SourceModule module) async {
    if (await _confirmUninstall(module)) await _remove(module);
  }

  Future<bool> _confirmUninstall(SourceModule module) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('卸载 {0}？', [module.name])),
        content: Text(tr('该站源的追剧、观看记录和已下载视频会保留，但在重新安装前不再显示，正在下载的集会暂停。')),
        actions: [
          FocusRing(
            radius: 20,
            child: TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(context, false),
              child: Text(tr('取消')),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(tr('卸载')),
            ),
          ),
        ],
      ),
    );
    return accepted == true;
  }

  Future<void> _remove(SourceModule module) => _run(() async {
    if (_repository.supportsDownloads && SourceSite.isAvailable(module.id)) {
      await _repository.controlDownloads('pauseSource', id: module.id);
    }
    await _repository.uninstallModule(module.id);
    _show(tr('{0} 已卸载', [module.name]));
  });

  Future<void> _toggle(SourceModule module, bool value) {
    final repository = _repository;
    return saveSetting(context, () async {
      await _store.setSourceEnabled(module.id, value);
      if (!value && repository.supportsDownloads) {
        await repository.controlDownloads('pauseSource', id: module.id);
      }
    });
  }

  ValueChanged<bool>? _toggleFor(SourceModule module) =>
      _store.profile.admin &&
          module.error.isEmpty &&
          SourceSite.isAvailable(module.id)
      ? (value) => _toggle(module, value)
      : null;

  Future<void> _details(SourceModule module) => showDialog<void>(
    context: context,
    builder: (_) => _ModuleDialog(module: module, install: false),
  );

  void _openDebug(SourceModule module) {
    openPage<void>(
      context,
      (_) => Scaffold(
        appBar: AppBar(title: const Text('模块调试')),
        body: ModuleDebugPage(moduleId: module.id),
      ),
    );
  }

  void _openEditor(SourceModule module) {
    openPage<void>(context, (_) => ModuleEditorPage(moduleId: module.id));
  }

  Future<void> _menu(SourceModule module, ModuleIndexEntry? update) =>
      showDialog<void>(
        context: context,
        builder: (menu) => ListenableBuilder(
          listenable: _store,
          builder: (menu, _) {
            final enabled = _canInstall;
            return _ModuleMenu(
              module: module,
              update: update,
              enabled: _store.sourceEnabled(module.id),
              onToggle: _toggleFor(module),
              admin: _store.profile.admin,
              onUpdate: update != null && enabled
                  ? () {
                      Navigator.pop(menu);
                      _installIndexed(update);
                    }
                  : null,
              onUninstall: enabled
                  ? () async {
                      if (!await _confirmUninstall(module) || !menu.mounted) {
                        return;
                      }
                      Navigator.pop(menu);
                      await _remove(module);
                    }
                  : null,
              onGroup: () {
                Navigator.pop(menu);
                _pickGroup(module);
              },
              onDebug: () {
                Navigator.pop(menu);
                _openDebug(module);
              },
              onEdit: _store.profile.admin
                  ? () {
                      Navigator.pop(menu);
                      _openEditor(module);
                    }
                  : null,
            );
          },
        ),
      );

  Widget _list(List<Widget> children) => ListView.separated(
    padding: AppScope.of(context).television
        ? const EdgeInsets.fromLTRB(24, 8, televisionInset, 27)
        : const EdgeInsets.fromLTRB(16, 8, 16, 24),
    itemCount: children.length,
    itemBuilder: (_, index) => children[index],
    separatorBuilder: (_, _) => const SizedBox(height: 12),
  );

  Future<void> _reorder(
    List<SourceModule> all,
    List<SourceModule> visible,
    int from,
    int to,
  ) async {
    final visibleOrder = [for (final module in visible) module.id];
    visibleOrder.insert(to, visibleOrder.removeAt(from));
    final visibleSet = {for (final module in visible) module.id};
    final next = visibleOrder.iterator..moveNext();
    final ids = <String>[];
    for (final module in all) {
      if (visibleSet.contains(module.id)) {
        ids.add(next.current);
        next.moveNext();
      } else {
        ids.add(module.id);
      }
    }
    setState(() {
      _moving = ids;
      _sortByName = false;
    });
    await saveSetting(context, () => _store.setSourceOrder(ids));
    if (mounted) setState(() => _moving = null);
  }

  Widget _reorderable(
    List<SourceModule> all,
    List<SourceModule> visible,
    List<Widget> header,
    Widget Function(SourceModule) card,
  ) => ReorderableListView(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
    buildDefaultDragHandles: false,
    header: header.isEmpty
        ? null
        : Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Column(spacing: 12, children: header),
          ),
    onReorderItem: (from, to) => _reorder(all, visible, from, to),
    proxyDecorator: (child, _, animation) => ScaleTransition(
      scale: Tween(begin: 1.0, end: 1.03).animate(animation),
      child: Material(type: MaterialType.transparency, child: child),
    ),
    children: [
      for (final (index, module) in visible.indexed)
        ReorderableDelayedDragStartListener(
          key: ValueKey(module.id),
          index: index,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: card(module),
          ),
        ),
    ],
  );

  bool _matchesFilter(SourceModule module) => switch (_filter) {
    _ModuleFilter.enabled => _store.sourceEnabled(module.id),
    _ModuleFilter.disabled => !_store.sourceEnabled(module.id),
    _ModuleFilter.all => true,
  };

  bool _matchesGroup(SourceModule module) {
    final group = _groupFilter;
    if (group.isEmpty) return true;
    if (group == _ungrouped) return _store.sourceGroupOf(module.id).isEmpty;
    return _store.sourceGroupOf(module.id) == group;
  }

  bool _matchesQuery(SourceModule module, String query) {
    if (query.isEmpty) return true;
    return module.name.toLowerCase().contains(query) ||
        module.id.toLowerCase().contains(query) ||
        module.description.toLowerCase().contains(query);
  }

  String _nameSortKey(String name) => String.fromCharCodes([
    for (final rune in name.runes)
      if (rune >= 0x61 && rune <= 0x7A) rune - 0x20 else rune,
  ]);

  List<SourceModule> _filtered(List<SourceModule> modules) {
    final query = _query.trim().toLowerCase();
    final result = [
      for (final module in modules)
        if (_matchesFilter(module) &&
            _matchesGroup(module) &&
            _matchesQuery(module, query))
          module,
    ];
    if (_sortByName) {
      result.sort(
        (a, b) => _nameSortKey(a.name).compareTo(_nameSortKey(b.name)),
      );
    }
    return result;
  }

  Widget _filterChip(String label, _ModuleFilter value) => ChoiceChip(
    label: Text(label),
    selected: _filter == value,
    showCheckmark: false,
    visualDensity: VisualDensity.compact,
    onSelected: (_) => setState(() => _filter = value),
  );

  List<Widget> _groupChips() {
    final groups = _store.sourceGroups;
    final chips = <Widget>[
      for (final group in groups)
        ChoiceChip(
          label: Text(group),
          selected: _groupFilter == group,
          showCheckmark: false,
          visualDensity: VisualDensity.compact,
          onSelected: (_) =>
              setState(() => _groupFilter = _groupFilter == group ? '' : group),
        ),
      ChoiceChip(
        label: const Text(_ungrouped),
        selected: _groupFilter == _ungrouped,
        showCheckmark: false,
        visualDensity: VisualDensity.compact,
        onSelected: (_) => setState(
          () => _groupFilter = _groupFilter == _ungrouped ? '' : _ungrouped,
        ),
      ),
      ActionChip(
        avatar: const Icon(Icons.folder_special_outlined, size: 18),
        label: const Text('管理分组'),
        visualDensity: VisualDensity.compact,
        onPressed: _canInstall ? _manageGroups : null,
      ),
    ];
    return chips;
  }

  Future<void> _manageGroups() async {
    final store = _store;
    final groups = [...store.sourceGroups];
    var changed = false;
    final result = await showDialog<List<String>>(
      context: context,
      builder: (context) => _GroupManagerDialog(groups: groups),
    );
    if (result == null || !mounted) return;
    changed = result.length != store.sourceGroups.length;
    if (!changed) {
      for (var index = 0; index < result.length; index++) {
        if (result[index] != store.sourceGroups[index]) {
          changed = true;
          break;
        }
      }
    }
    if (!changed) return;
    await saveSetting(context, () => store.setSourceGroups(result));
    if (_groupFilter.isNotEmpty &&
        !result.contains(_groupFilter) &&
        _groupFilter != _ungrouped) {
      setState(() => _groupFilter = '');
    }
  }

  Future<void> _pickGroup(SourceModule module) async {
    final store = _store;
    final current = store.sourceGroupOf(module.id);
    final result = await showDialog<String>(
      context: context,
      builder: (context) =>
          _GroupPickerDialog(groups: store.sourceGroups, current: current),
    );
    if (result == null || !mounted) return;
    await saveSetting(context, () => store.setSourceGroupOf(module.id, result));
    if (mounted) setState(() {});
  }

  Widget _installedTab() {
    final television = AppScope.of(context).television;
    final all = switch (_modules) {
      final loaded? => _arranged(
        loaded,
        _moving ?? [for (final site in SourceSite.allValues) site.id],
      ),
      null => null,
    };
    final enabled = _canInstall;
    final latest = <String, ModuleIndexEntry>{};
    for (final entry in _index?.entries ?? const <ModuleIndexEntry>[]) {
      final current = latest[entry.id];
      if (current == null ||
          isNewerModuleVersion(entry.version, current.version)) {
        latest[entry.id] = entry;
      }
    }
    Widget card(SourceModule module) {
      final update = _updateFor(module, latest[module.id]);
      final toggle = _toggleFor(module);
      final admin = _store.profile.admin;
      final itemEnabled = _store.sourceEnabled(module.id);
      if (television) {
        return _InstalledCard(
          module: module,
          update: update,
          enabled: itemEnabled,
          onToggle: toggle,
          admin: admin,
          onDetails: () => _menu(module, update),
          onUpdate: enabled ? () => _installIndexed(latest[module.id]!) : null,
          onUninstall: enabled ? () => _uninstall(module) : null,
        );
      }
      return _InstalledTile(
        module: module,
        update: update,
        enabled: itemEnabled,
        onToggle: toggle,
        admin: admin,
        onDetails: () => _details(module),
        onUpdate: enabled ? () => _installIndexed(latest[module.id]!) : null,
        onUninstall: enabled ? () => _uninstall(module) : null,
        onGroup: () => _pickGroup(module),
        onDebug: () => _openDebug(module),
        onEdit: admin ? () => _openEditor(module) : null,
      );
    }

    final header = [
      SearchField(
        hint: '搜索名称、标识或描述',
        controller: _searchController,
        focusNode: _searchFocus,
        height: 40,
        onChanged: (value) => setState(() => _query = value),
        onSubmitted: (_) {},
      ),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          _filterChip('全部', _ModuleFilter.all),
          _filterChip('启用', _ModuleFilter.enabled),
          _filterChip('停用', _ModuleFilter.disabled),
          ..._groupChips(),
          ChoiceChip(
            label: const Text('按名称排序'),
            selected: _sortByName,
            showCheckmark: false,
            visualDensity: VisualDensity.compact,
            onSelected: (_) => setState(() => _sortByName = !_sortByName),
          ),
        ],
      ),
      if (_error case final error?) _Note(error),
    ];
    if (all == null) {
      return _list([...header, if (_error == null) const _Loading()]);
    }
    if (all.isEmpty) {
      return _list([
        ...header,
        const _Note('还没有安装模块。站源以模块的形式提供，可以从在线仓库、内置或手动安装。'),
      ]);
    }
    final visible = _filtered(all);
    if (visible.isEmpty) {
      return _list([...header, const _Note('没有匹配的模块。')]);
    }
    if (visible.length > 1 &&
        _store.profile.admin &&
        !_store.locked &&
        !television) {
      return _reorderable(all, visible, header, card);
    }
    return _list([...header, for (final module in visible) card(module)]);
  }

  Widget _catalogTab({required bool bundled}) {
    final enabled = _canInstall;
    final installed = {for (final module in _modules ?? const []) module.id};
    final missing = _missingSources(_store, _repository);
    final warning = bundled ? '' : _index?.warning ?? '';
    final listed = [
      for (final entry in _index?.entries ?? const <ModuleIndexEntry>[])
        if (entry.bundled == bundled) entry,
    ];
    final entries =
        [
          for (final entry in listed)
            if (!installed.contains(entry.id)) entry,
        ]..sort(
          (a, b) => (missing.containsKey(a.id) ? 0 : 1).compareTo(
            missing.containsKey(b.id) ? 0 : 1,
          ),
        );
    return _list([
      if (!bundled)
        SettingsCard(
          children: [
            SettingsTile(
              icon: Icons.source_rounded,
              title: '自定义仓库',
              subtitle: _customMirror.isEmpty
                  ? '默认索引，点击可换成自己的仓库'
                  : _customMirror,
              value: _customMirror.isEmpty ? '默认' : '自定义',
              onTap: _editCustomMirror,
            ),
          ],
        ),
      if (warning.isNotEmpty) _Note(warning),
      if (!bundled && entries.isNotEmpty)
        SettingsCard(
          children: [
            SettingsTile(
              icon: Icons.download_rounded,
              title: tr('安装全部站源'),
              subtitle: tr('在线仓库里还有 {0} 个未安装', [entries.length]),
              enabled: enabled,
              onTap: enabled ? () => _installAll(entries) : null,
            ),
          ],
        ),
      if (_indexError ?? _error case final error?)
        _Note(error)
      else if (_index == null || _modules == null)
        const _Loading()
      else if (listed.isEmpty && warning.isEmpty)
        _Note(bundled ? tr('这个安装包没有内置模块。') : tr('仓库里还没有模块。'))
      else if (entries.isEmpty && listed.isNotEmpty)
        _Note(bundled ? tr('内置模块都已安装。') : tr('仓库里的模块都已安装。'))
      else
        for (final entry in entries)
          _IndexCard(
            entry: entry,
            records: missing[entry.id],
            onInstall: enabled ? () => _installIndexed(entry) : null,
          ),
    ]);
  }

  Widget _manualTab() {
    final enabled = _canInstall;
    return _list([
      GroupCard(
        children: [
          SettingsTile(
            title: tr('选择本地文件'),
            enabled: enabled,
            onTap: enabled ? _installFile : null,
          ),
        ],
      ),
      GroupCard(
        children: [
          SettingsTile(
            title: tr('输入下载地址'),
            enabled: enabled,
            onTap: enabled ? _installAddress : null,
          ),
        ],
      ),
      GroupCard(
        children: [
          SettingsTile(
            title: tr('局域网传输安装'),
            subtitle: tr('同一局域网下扫码发送地址或上传 .zip 安装包'),
            enabled: enabled,
            onTap: enabled ? _installLan : null,
          ),
        ],
      ),
    ]);
  }

  Widget? _refreshButton() => _tabs.index == 1
      ? BarButton(
          icon: Icons.refresh_rounded,
          tooltip: tr('刷新'),
          onPressed: _index == null && _indexError == null ? null : _loadIndex,
        )
      : null;

  Widget _tabBar() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 4),
    child: TabBar(
      controller: _tabs,
      isScrollable: true,
      tabAlignment: TabAlignment.start,
      labelStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
      unselectedLabelStyle: const TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.w500,
      ),
      tabs: [for (final label in _tabLabels) Tab(text: label)],
    ),
  );

  Widget _body() => Column(
    children: [
      if (_busy) const LinearProgressIndicator(),
      Expanded(
        child: TabBarView(
          controller: _tabs,
          children: [
            _installedTab(),
            _catalogTab(bundled: false),
            _catalogTab(bundled: true),
            _manualTab(),
          ],
        ),
      ),
    ],
  );

  Widget _content() => switch (_tabs.index) {
    0 => _installedTab(),
    1 => _catalogTab(bundled: false),
    2 => _catalogTab(bundled: true),
    _ => _manualTab(),
  };

  void _select(int index) => _tabs.index = index;

  FocusNode? _detailTarget({required bool resume}) {
    final last = _detailScope.focusedChild;
    if (resume && last != null && last.canRequestFocus) return last;
    final first = FocusTraversalGroup.of(
      context,
    ).findFirstFocus(_detailScope, ignoreCurrentFocus: true);
    return first == _detailScope ? null : first;
  }

  KeyEventResult _onGroupsKey(KeyEvent event) {
    if (event is KeyUpEvent ||
        event.logicalKey != LogicalKeyboardKey.arrowRight) {
      return KeyEventResult.ignored;
    }
    final target = _detailTarget(resume: true);
    if (target == null) return KeyEventResult.ignored;
    revealFocus(target);
    return KeyEventResult.handled;
  }

  KeyEventResult _onDetailKey(KeyEvent event) {
    if (event is KeyUpEvent ||
        event.logicalKey != LogicalKeyboardKey.arrowLeft) {
      return KeyEventResult.ignored;
    }
    final focus = FocusManager.instance.primaryFocus;
    if (focus != null && focus.focusInDirection(TraversalDirection.left)) {
      return KeyEventResult.handled;
    }
    revealFocus(_groupFocus[_tabs.index]);
    return KeyEventResult.handled;
  }

  Widget _groupList() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(televisionInset, 27, 12, 0),
        child: SizedBox(
          height: 48,
          child: Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Text(
                tr('模块'),
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ),
        ),
      ),
      Expanded(
        child: ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(televisionInset, 4, 16, 27),
            children: [
              for (final (index, label) in _tabLabels.indexed)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: SettingsGroupItem(
                    label: label,
                    selected: index == _tabs.index,
                    focusNode: _groupFocus[index],
                    autofocus: index == _tabs.index,
                    onTap: () => _select(index),
                    onFocus: () => _select(index),
                  ),
                ),
            ],
          ),
        ),
      ),
    ],
  );

  Widget _detail() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 27, televisionInset, 0),
        child: SizedBox(
          height: 48,
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    _tabLabels[_tabs.index],
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              ?_refreshButton(),
            ],
          ),
        ),
      ),
      if (_busy) const LinearProgressIndicator(),
      Expanded(
        child: KeyedSubtree(key: ValueKey(_tabs.index), child: _content()),
      ),
    ],
  );

  Widget _television() => PopScope(
    canPop: !_detailFocused,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) revealFocus(_groupFocus[_tabs.index]);
    },
    child: Scaffold(
      body: SafeArea(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: 280,
              child: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onKeyEvent: (_, event) => _onGroupsKey(event),
                child: FocusScope(node: _groupsScope, child: _groupList()),
              ),
            ),
            Expanded(
              child: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onFocusChange: (focused) =>
                    setState(() => _detailFocused = focused),
                onKeyEvent: (_, event) => _onDetailKey(event),
                child: FocusScope(node: _detailScope, child: _detail()),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _store,
    builder: (context, _) => AppScope.of(context).television
        ? _television()
        : Scaffold(
            appBar: AppBar(
              title: Text(tr('模块')),
              actions: [?_refreshButton(), const SizedBox(width: 8)],
              bottom: PreferredSize(
                preferredSize: const Size.fromHeight(48),
                child: _tabBar(),
              ),
            ),
            body: _body(),
          ),
  );
}

class _ModuleCard extends StatelessWidget {
  const _ModuleCard({
    required this.name,
    required this.adult,
    required this.version,
    required this.id,
    required this.body,
    this.trailing,
    this.leading = const [],
    this.actions = const [],
    this.onTap,
  });
  final String name;
  final bool adult;
  final String version;
  final String id;
  final List<Widget> body;
  final Widget? trailing;
  final List<Widget> leading;
  final List<Widget> actions;
  final VoidCallback? onTap;

  void _reveal(BuildContext context) {
    final box = context.findRenderObject();
    if (box is RenderBox && box.hasSize) {
      box.showOnScreen(rect: (Offset.zero & box.size).inflate(16));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final television = AppScope.of(context).television;
    final meta = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      height: 1.35,
    );
    final footer = leading.isNotEmpty || actions.isNotEmpty;
    final bottom = footer ? 10.0 : 14.0;
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DefaultTextStyle.merge(
          style: theme.textTheme.titleMedium?.copyWith(fontSize: 18),
          child: _ModuleTitle(name, adult: adult),
        ),
        const SizedBox(height: 2),
        Text(
          tr('版本：{0}', [version.isEmpty ? tr('未标注') : version]),
          style: meta,
        ),
        Text(tr('标识：{0}', [id]), style: meta),
        if (body.isNotEmpty) ...[const SizedBox(height: 6), ...body],
      ],
    );
    final header = television
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: _televisionDetails(details, bottom)),
              if (trailing case final trailing?)
                Padding(
                  padding: const EdgeInsets.fromLTRB(0, 14, 12, 0),
                  child: trailing,
                ),
            ],
          )
        : Padding(
            padding: EdgeInsets.fromLTRB(18, 14, 12, bottom),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: details),
                ?trailing,
              ],
            ),
          );
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (focused) {
        if (focused && television) _reveal(context);
      },
      child: GroupCard(
        children: [
          InkWell(
            onTap: television ? null : onTap,
            child: Column(
              children: [
                header,
                if (footer) ...[
                  Divider(
                    height: 1,
                    indent: 18,
                    endIndent: 18,
                    color: theme.colorScheme.outlineVariant.withValues(
                      alpha: 0.6,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                    child: Row(
                      spacing: 8,
                      children: [...leading, const Spacer(), ...actions],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _televisionDetails(Widget details, double bottom) {
    final padded = Padding(
      padding: EdgeInsets.fromLTRB(18, 14, 12, bottom),
      child: details,
    );
    final tap = onTap;
    if (tap == null) return padded;
    return TileFocus(
      builder: (focusNode) =>
          InkWell(focusNode: focusNode, onTap: tap, child: padded),
    );
  }
}

ButtonStyle _cardButton(ColorScheme colors, {bool primary = false}) =>
    FilledButton.styleFrom(
      visualDensity: VisualDensity.compact,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      backgroundColor: primary ? colors.primaryContainer : null,
      foregroundColor: primary ? colors.onPrimaryContainer : null,
    );

class _InstalledCard extends StatelessWidget {
  const _InstalledCard({
    required this.module,
    required this.update,
    required this.enabled,
    required this.onToggle,
    required this.admin,
    required this.onDetails,
    required this.onUpdate,
    required this.onUninstall,
  });
  final SourceModule module;
  final ModuleIndexEntry? update;
  final bool enabled;
  final ValueChanged<bool>? onToggle;
  final bool admin;
  final VoidCallback onDetails;
  final VoidCallback? onUpdate;
  final VoidCallback? onUninstall;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final television = AppScope.of(context).television;
    final card = _ModuleCard(
      name: module.name,
      adult: module.adult,
      version: module.version,
      id: module.id,
      body: [
        if (module.error.isNotEmpty)
          Text(module.error, style: TextStyle(color: colors.error))
        else ...[
          if (module.description.isNotEmpty) Text(module.description),
          if (update case final update?)
            Text(
              tr('可更新到 {0}', [update.version]),
              style: TextStyle(color: colors.primary),
            ),
        ],
      ],
      trailing: television
          ? null
          : FocusRing(
              radius: 20,
              child: Switch(value: enabled, onChanged: onToggle),
            ),
      onTap: onDetails,
      leading: [
        if (!television && module.id == 'sorani' && soraniAccountAvailable())
          SoraniAccountButton(admin: admin, style: _cardButton(colors)),
      ],
      actions: television
          ? const []
          : [
              if (update != null) ...[
                FocusRing(
                  radius: 20,
                  child: FilledButton.tonalIcon(
                    style: _cardButton(colors, primary: true),
                    onPressed: onUpdate,
                    icon: const Icon(Icons.cloud_upload_outlined),
                    label: Text(tr('更新')),
                  ),
                ),
                FocusRing(
                  radius: 20,
                  child: IconButton.filledTonal(
                    visualDensity: VisualDensity.compact,
                    tooltip: tr('卸载'),
                    onPressed: onUninstall,
                    icon: const Icon(Icons.delete_outline_rounded),
                  ),
                ),
              ] else
                FocusRing(
                  radius: 20,
                  child: FilledButton.tonalIcon(
                    style: _cardButton(colors),
                    onPressed: onUninstall,
                    icon: const Icon(Icons.delete_outline_rounded),
                    label: Text(tr('卸载')),
                  ),
                ),
            ],
    );
    return television && !enabled ? Opacity(opacity: 0.4, child: card) : card;
  }
}

class _InstalledTile extends StatelessWidget {
  const _InstalledTile({
    required this.module,
    required this.update,
    required this.enabled,
    required this.onToggle,
    required this.admin,
    required this.onDetails,
    required this.onUpdate,
    required this.onUninstall,
    required this.onGroup,
    required this.onDebug,
    this.onEdit,
  });
  final SourceModule module;
  final ModuleIndexEntry? update;
  final bool enabled;
  final ValueChanged<bool>? onToggle;
  final bool admin;
  final VoidCallback onDetails;
  final VoidCallback? onUpdate;
  final VoidCallback? onUninstall;
  final VoidCallback onGroup;
  final VoidCallback onDebug;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final meta = theme.textTheme.bodySmall?.copyWith(
      color: colors.onSurfaceVariant,
      height: 1.3,
    );
    final version = module.version.isEmpty ? '未标注' : module.version;
    final description = module.error.isNotEmpty
        ? module.error
        : module.description;
    final descriptionStyle = module.error.isNotEmpty
        ? meta?.copyWith(color: colors.error)
        : meta;
    final metaLine = Text.rich(
      TextSpan(
        children: [
          TextSpan(text: '版本 $version · 标识 ${module.id}'),
          if (update case final update?)
            TextSpan(
              text: ' · 可更新到 ${update.version}',
              style: TextStyle(color: colors.primary),
            ),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: meta,
    );
    final card = GroupCard(
      children: [
        InkWell(
          onTap: onDetails,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 4, 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (module.id == 'sorani' && soraniAccountAvailable())
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: SoraniAccountButton(
                      admin: admin,
                      style: _cardButton(colors),
                    ),
                  ),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      DefaultTextStyle.merge(
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                        child: _ModuleTitle(module.name, adult: module.adult),
                      ),
                      const SizedBox(height: 2),
                      metaLine,
                      if (description.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(
                          description,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: descriptionStyle,
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                PopupMenuButton<_TileAction>(
                  tooltip: '更多',
                  icon: const Icon(Icons.more_vert_rounded),
                  onSelected: (action) {
                    switch (action) {
                      case _TileAction.update:
                        onUpdate?.call();
                      case _TileAction.toggle:
                        onToggle?.call(!enabled);
                      case _TileAction.group:
                        onGroup();
                      case _TileAction.debug:
                        onDebug();
                      case _TileAction.edit:
                        onEdit?.call();
                      case _TileAction.uninstall:
                        onUninstall?.call();
                    }
                  },
                  itemBuilder: (context) => [
                    if (update != null)
                      PopupMenuItem(
                        value: _TileAction.update,
                        enabled: onUpdate != null,
                        child: const Row(
                          children: [
                            Icon(Icons.cloud_upload_outlined, size: 20),
                            SizedBox(width: 12),
                            Text('更新'),
                          ],
                        ),
                      ),
                    PopupMenuItem(
                      value: _TileAction.toggle,
                      enabled: onToggle != null,
                      child: Row(
                        children: [
                          Icon(
                            enabled
                                ? Icons.block_rounded
                                : Icons.check_circle_outline_rounded,
                            size: 20,
                          ),
                          const SizedBox(width: 12),
                          Text(enabled ? '禁用' : '启用'),
                        ],
                      ),
                    ),
                    PopupMenuItem(
                      value: _TileAction.group,
                      child: const Row(
                        children: [
                          Icon(Icons.folder_outlined, size: 20),
                          SizedBox(width: 12),
                          Text('分组'),
                        ],
                      ),
                    ),
                    PopupMenuItem(
                      value: _TileAction.debug,
                      child: const Row(
                        children: [
                          Icon(Icons.bug_report_outlined, size: 20),
                          SizedBox(width: 12),
                          Text('调试'),
                        ],
                      ),
                    ),
                    if (onEdit != null)
                      PopupMenuItem(
                        value: _TileAction.edit,
                        child: const Row(
                          children: [
                            Icon(Icons.edit_outlined, size: 20),
                            SizedBox(width: 12),
                            Text('编辑'),
                          ],
                        ),
                      ),
                    PopupMenuItem(
                      value: _TileAction.uninstall,
                      enabled: onUninstall != null,
                      child: const Row(
                        children: [
                          Icon(Icons.delete_outline_rounded, size: 20),
                          SizedBox(width: 12),
                          Text('卸载'),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
    return enabled ? card : Opacity(opacity: 0.45, child: card);
  }
}

class _IndexCard extends StatelessWidget {
  const _IndexCard({
    required this.entry,
    required this.records,
    required this.onInstall,
  });
  final ModuleIndexEntry entry;
  final String? records;
  final VoidCallback? onInstall;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return _ModuleCard(
      name: entry.name,
      adult: entry.adult,
      version: entry.version,
      id: entry.id,
      body: [
        if (entry.description.isNotEmpty) Text(entry.description),
        if (records != null)
          Text(
            tr('待恢复：{0}', [records]),
            style: TextStyle(color: colors.primary),
          ),
      ],
      trailing: FocusRing(
        radius: 20,
        child: FilledButton.tonalIcon(
          style: _cardButton(colors, primary: true),
          onPressed: onInstall,
          icon: const Icon(Icons.download_rounded),
          label: Text(tr('安装')),
        ),
      ),
    );
  }
}

class _ModuleTitle extends StatelessWidget {
  const _ModuleTitle(this.text, {required this.adult});
  final String text;
  final bool adult;

  @override
  Widget build(BuildContext context) {
    if (!adult) return Text(text);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Row(
      spacing: 8,
      children: [
        Flexible(child: Text(text)),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: colors.errorContainer,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            tr('限制级'),
            style: theme.textTheme.labelSmall?.copyWith(
              color: colors.onErrorContainer,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}

List<(String, String, int)> _moduleFacts(
  SourceModule module, {
  required bool install,
}) {
  final version = module.version.isEmpty ? tr('未标注') : module.version;
  return [
    (
      tr('版本'),
      install && module.installed
          ? '${module.previous.isEmpty ? tr('未标注') : module.previous} → $version'
          : version,
      1,
    ),
    (tr('标识'), module.id, 1),
    (tr('内容分级'), module.adult ? tr('限制级') : tr('非限制级'), 1),
    (tr('可访问的域名'), module.hosts.isEmpty ? tr('无') : module.hosts.join('\n'), 1),
    (
      tr('提供的功能'),
      [
        tr('目录、详情和播放'),
        for (final name in module.capabilities)
          moduleCapabilityNames[name] ?? name,
      ].join(tr('、')),
      2,
    ),
  ];
}

class _ModuleFact extends StatelessWidget {
  const _ModuleFact(this.title, this.body);
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [
        Text(title, style: Theme.of(context).textTheme.labelLarge),
        Text(body),
      ],
    ),
  );
}

class _ModuleDetails extends StatelessWidget {
  const _ModuleDetails({
    required this.module,
    required this.install,
    this.notes = const [],
  });
  final SourceModule module;
  final bool install;
  final List<Widget> notes;

  @override
  Widget build(BuildContext context) {
    final television = AppScope.of(context).television;
    final label = Theme.of(context).textTheme.labelLarge;
    final facts = _moduleFacts(module, install: install);
    final content = SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: television ? 4 : 0,
        children: [
          ...notes,
          if (module.description.isNotEmpty)
            television
                ? _FoldedText(module.description, maxLines: 3)
                : Text(module.description),
          if (television)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Table(
                columnWidths: const {0: IntrinsicColumnWidth()},
                defaultVerticalAlignment: TableCellVerticalAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  for (final (title, body, lines) in facts)
                    TableRow(
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(right: 24, bottom: 12),
                          child: Text(title, style: label),
                        ),
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: _FoldedText(
                            body,
                            maxLines: lines,
                            list: body.contains('\n'),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            )
          else
            for (final (title, body, _) in facts) _ModuleFact(title, body),
        ],
      ),
    );
    return television ? SizedBox(width: 600, child: content) : content;
  }
}

class _FoldedText extends StatelessWidget {
  const _FoldedText(this.text, {required this.maxLines, this.list = false});
  final String text;
  final int maxLines;
  final bool list;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final items = list ? text.split('\n') : [text];
      final shown = items.first;
      final suffix = items.length > 1 ? ' +${items.length - 1}' : null;
      final painter = TextPainter(
        text: TextSpan(text: shown, style: DefaultTextStyle.of(context).style),
        maxLines: maxLines,
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout(maxWidth: constraints.maxWidth);
      final folded = suffix != null || painter.didExceedMaxLines;
      painter.dispose();
      final label = Text(
        shown,
        maxLines: maxLines,
        overflow: TextOverflow.ellipsis,
      );
      final content = suffix == null
          ? label
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(child: label),
                Text(suffix),
              ],
            );
      if (!folded) return content;
      return FocusRing(
        radius: 8,
        scale: 1,
        child: InkWell(
          focusColor: Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          onTap: () => showDialog<void>(
            context: context,
            builder: (_) => _FullTextDialog(text),
          ),
          child: content,
        ),
      );
    },
  );
}

class _FullTextDialog extends StatefulWidget {
  const _FullTextDialog(this.text);
  final String text;

  @override
  State<_FullTextDialog> createState() => _FullTextDialogState();
}

class _FullTextDialogState extends State<_FullTextDialog> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(KeyEvent event) {
    final step = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowUp => -120.0,
      LogicalKeyboardKey.arrowDown => 120.0,
      _ => null,
    };
    if (event is KeyUpEvent || step == null || !_scroll.hasClients) {
      return KeyEventResult.ignored;
    }
    final position = _scroll.position;
    _scroll.animateTo(
      (position.pixels + step).clamp(0, position.maxScrollExtent),
      duration: const Duration(milliseconds: 150),
      curve: Curves.easeOut,
    );
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    content: SizedBox(
      width: math.min(600.0, MediaQuery.sizeOf(context).width - 48),
      child: Focus(
        autofocus: true,
        onKeyEvent: (_, event) => _onKey(event),
        child: SingleChildScrollView(
          controller: _scroll,
          child: Text(widget.text),
        ),
      ),
    ),
  );
}

class _ModuleDialog extends StatelessWidget {
  const _ModuleDialog({required this.module, required this.install});
  final SourceModule module;
  final bool install;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      !install
          ? module.name
          : module.installed
          ? tr('更新 {0}？', [module.name])
          : tr('安装 {0}？', [module.name]),
    ),
    content: _ModuleDetails(module: module, install: install),
    actions: [
      if (install) ...[
        FocusRing(
          radius: 20,
          child: TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context, false),
            child: Text(tr('取消')),
          ),
        ),
        FocusRing(
          radius: 20,
          child: FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(module.installed ? tr('更新') : tr('安装')),
          ),
        ),
      ] else
        FocusRing(
          radius: 20,
          child: TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context),
            child: Text(tr('关闭')),
          ),
        ),
    ],
  );
}

class _ModuleMenu extends StatelessWidget {
  const _ModuleMenu({
    required this.module,
    required this.update,
    required this.enabled,
    required this.onToggle,
    required this.admin,
    required this.onUpdate,
    required this.onUninstall,
    required this.onGroup,
    required this.onDebug,
    this.onEdit,
  });
  final SourceModule module;
  final ModuleIndexEntry? update;
  final bool enabled;
  final ValueChanged<bool>? onToggle;
  final bool admin;
  final VoidCallback? onUpdate;
  final VoidCallback? onUninstall;
  final VoidCallback onGroup;
  final VoidCallback onDebug;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final toggle = onToggle;
    return AlertDialog(
      title: Text(module.name),
      content: _ModuleDetails(
        module: module,
        install: false,
        notes: [
          if (module.error.isNotEmpty)
            Text(module.error, style: TextStyle(color: colors.error)),
          if (update case final update?)
            Text(
              tr('可更新到 {0}', [update.version]),
              style: TextStyle(color: colors.primary),
            ),
        ],
      ),
      actions: [
        if (module.id == 'sorani' && soraniAccountAvailable())
          SoraniAccountButton(admin: admin),
        if (update != null)
          FocusRing(
            radius: 20,
            child: FilledButton.tonalIcon(
              onPressed: onUpdate,
              icon: const Icon(Icons.cloud_upload_outlined),
              label: Text(tr('更新')),
            ),
          ),
        FocusRing(
          radius: 20,
          child: FilledButton.tonalIcon(
            onPressed: onGroup,
            icon: const Icon(Icons.folder_outlined),
            label: const Text('分组'),
          ),
        ),
        FocusRing(
          radius: 20,
          child: FilledButton.tonalIcon(
            onPressed: onDebug,
            icon: const Icon(Icons.bug_report_outlined),
            label: const Text('调试'),
          ),
        ),
        if (onEdit != null)
          FocusRing(
            radius: 20,
            child: FilledButton.tonalIcon(
              onPressed: onEdit,
              icon: const Icon(Icons.edit_outlined),
              label: const Text('编辑'),
            ),
          ),
        FocusRing(
          radius: 20,
          child: FilledButton.tonalIcon(
            autofocus: toggle == null,
            onPressed: onUninstall,
            icon: const Icon(Icons.delete_outline_rounded),
            label: Text(tr('卸载')),
          ),
        ),
        FocusRing(
          radius: 20,
          child: FilledButton.tonalIcon(
            autofocus: true,
            onPressed: toggle == null ? null : () => toggle(!enabled),
            icon: Icon(
              enabled
                  ? Icons.block_rounded
                  : Icons.check_circle_outline_rounded,
            ),
            label: Text(enabled ? tr('禁用') : tr('启用')),
          ),
        ),
      ],
    );
  }
}

class _AddressDialog extends StatefulWidget {
  const _AddressDialog();

  @override
  State<_AddressDialog> createState() => _AddressDialogState();
}

class _AddressDialogState extends State<_AddressDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() => Navigator.pop(context, _controller.text.trim());

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(tr('从地址安装')),
    content: FormTextField(
      controller: _controller,
      autofocus: true,
      url: true,
      decoration: const InputDecoration(hintText: 'https://…/module.zip'),
      onSubmitted: (_) => _submit(),
    ),
    actions: [
      FocusRing(
        radius: 20,
        child: TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('取消')),
        ),
      ),
      FocusRing(
        radius: 20,
        child: FilledButton(onPressed: _submit, child: Text(tr('下一步'))),
      ),
    ],
  );
}

class _Loading extends StatelessWidget {
  const _Loading();

  @override
  Widget build(BuildContext context) => const Padding(
    padding: EdgeInsets.all(24),
    child: Center(child: CircularProgressIndicator()),
  );
}

class _GroupPickerDialog extends StatelessWidget {
  const _GroupPickerDialog({required this.groups, required this.current});
  final List<String> groups;
  final String current;

  @override
  Widget build(BuildContext context) => SimpleDialog(
    title: const Text('归入分组'),
    children: [
      for (final group in groups)
        SimpleDialogOption(
          onPressed: () => Navigator.pop(context, group),
          child: Row(
            children: [
              Icon(
                current == group
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_off_rounded,
                size: 20,
              ),
              const SizedBox(width: 12),
              Expanded(child: Text(group)),
            ],
          ),
        ),
      SimpleDialogOption(
        onPressed: () => Navigator.pop(context, ''),
        child: Row(
          children: [
            Icon(
              current.isEmpty
                  ? Icons.radio_button_checked_rounded
                  : Icons.radio_button_off_rounded,
              size: 20,
            ),
            const SizedBox(width: 12),
            const Expanded(child: Text(_ungrouped)),
          ],
        ),
      ),
    ],
  );
}

class _GroupManagerDialog extends StatefulWidget {
  const _GroupManagerDialog({required this.groups});
  final List<String> groups;

  @override
  State<_GroupManagerDialog> createState() => _GroupManagerDialogState();
}

class _GroupManagerDialogState extends State<_GroupManagerDialog> {
  late final List<String> _groups = [...widget.groups];
  final _newGroup = TextEditingController();

  @override
  void dispose() {
    _newGroup.dispose();
    super.dispose();
  }

  void _add() {
    final name = _newGroup.text.trim();
    if (name.isEmpty || _groups.contains(name)) return;
    setState(() {
      _groups.add(name);
      _newGroup.clear();
    });
  }

  Future<void> _rename(int index) async {
    final controller = TextEditingController(text: _groups[index]);
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('重命名分组'),
        content: FormTextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: '分组名'),
          onSubmitted: (value) => Navigator.pop(context, value),
        ),
        actions: [
          FocusRing(
            radius: 20,
            child: TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton(
              onPressed: () => Navigator.pop(context, controller.text),
              child: const Text('保存'),
            ),
          ),
        ],
      ),
    );
    controller.dispose();
    final cleaned = name?.trim() ?? '';
    if (cleaned.isEmpty || cleaned == _groups[index]) return;
    if (_groups.contains(cleaned)) return;
    setState(() => _groups[index] = cleaned);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('管理分组'),
    content: SizedBox(
      width: 360,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_groups.isEmpty)
            const Padding(
              padding: EdgeInsets.only(bottom: 8),
              child: Text('还没有分组，新建一个后即可给模块归类。'),
            )
          else
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final (index, group) in _groups.indexed)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(group),
                      onTap: () => _rename(index),
                      trailing: IconButton(
                        tooltip: '删除',
                        icon: const Icon(Icons.close_rounded, size: 20),
                        onPressed: () =>
                            setState(() => _groups.removeAt(index)),
                      ),
                    ),
                ],
              ),
            ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: FormTextField(
                  controller: _newGroup,
                  decoration: const InputDecoration(hintText: '新分组名'),
                  onSubmitted: (_) => _add(),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.tonal(onPressed: _add, child: const Text('添加')),
            ],
          ),
        ],
      ),
    ),
    actions: [
      FocusRing(
        radius: 20,
        child: TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
      ),
      FocusRing(
        radius: 20,
        child: FilledButton(
          onPressed: () => Navigator.pop(context, _groups),
          child: const Text('完成'),
        ),
      ),
    ],
  );
}

class _Note extends StatelessWidget {
  const _Note(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Text(
      text,
      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
        height: 1.6,
      ),
    ),
  );
}
