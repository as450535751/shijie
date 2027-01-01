import 'dart:math' as math;
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../diary_service.dart';
import '../../lan_module_server.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../native_messages.dart';
import '../../source_modules.dart';
import '../app_scope.dart';
import '../explore/custom_action_sheet.dart';
import '../explore/source_picker.dart'
    show ModuleHealthIndicator, showModuleHealth, showSourceGroupManager;
import '../netdisk/tvbox_page.dart';
import '../settings/proxy_options.dart';
import '../settings/settings_rows.dart';
import '../shell/app_shell.dart';
import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';
import '../theme/tokens.dart' show Radii;
import 'lan_transfer_dialog.dart';
import 'module_debug.dart';
import 'module_editor.dart';
import 'module_install.dart';
import 'source_controls.dart';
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

List<String> get _tabLabels => [tr('已安装'), tr('模块仓库'), tr('内置模块'), tr('安装模块')];

typedef _RepositoryEntry = ({String mirror, ModuleIndexEntry entry});
typedef _RepositoryIndex = ({ModuleStore? store, String? error});

enum _LocalInstall { files, folder }

enum _InstallChoice { install, installWithRecovery }

enum _ModuleFilter { all, enabled, disabled }

enum _ModuleSort { manual, nameAscending, nameDescending, enabled, update }

typedef _InstalledOptions = ({
  _ModuleFilter filter,
  _ModuleSort sort,
  String? group,
});

enum _TileAction { update, toggle, group, detect, debug, edit, uninstall }

enum _BatchAction { enable, disable, detect, group, uninstall }

const _ungrouped = '未分组';

class _ModulesPageState extends State<ModulesPage>
    with SingleTickerProviderStateMixin {
  late final _tabs = TabController(length: _tabLabels.length, vsync: this)
    ..addListener(_tabChanged);
  List<SourceModule>? _modules;
  Map<String, ModuleHealth> _health = const {};
  List<String>? _moving;
  String? _error;
  final _indexes = <String, _RepositoryIndex>{};
  final _indexRequests = <String, Object>{};
  final _collapsedMirrors = <String>{};
  List<String> _customMirrors = const [];
  bool _busy = false;
  bool _selectInstalled = false;
  final _checked = <String>{};
  bool _selectCatalog = false;
  final _checkedCatalog = <String, _RepositoryEntry>{};

  List<String> get _catalogMirrors => _customMirrors;
  Iterable<String> get _mirrors => {..._catalogMirrors, ''};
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
  final _tabBodyKey = GlobalKey();
  final _catalogControllers = {
    1: TextEditingController(),
    2: TextEditingController(),
  };
  final _catalogQueries = {1: '', 2: ''};
  var _query = '';
  var _filter = _ModuleFilter.all;
  var _sort = _ModuleSort.manual;
  String? _groupFilter;

  LocalStore get _store => widget.store;

  AppRepository get _repository => AppScope.of(context).repository;

  bool get _canInstall => _store.profile.admin && !_store.locked && !_busy;

  bool get _isle => OperationSkin.isIsle(Theme.of(context));

  Color? get _background =>
      _isle ? Theme.of(context).colorScheme.surfaceContainerLowest : null;

  double get _searchHeight {
    if (!_isle) return 40;
    return AppScope.of(context).television
        ? IsleTheme.televisionTarget.height
        : IsleTheme.touchTarget.height;
  }

  EdgeInsets _listPadding(double bottom) {
    if (AppScope.of(context).television) {
      return const EdgeInsets.fromLTRB(24, 8, televisionInset, 27);
    }
    final inset = _isle ? IsleTheme.pageInset : 16.0;
    return EdgeInsets.fromLTRB(inset, 8, inset, bottom);
  }

  @override
  void initState() {
    super.initState();
    _customMirrors = widget.store.moduleMirrors;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _refresh();
      _loadIndexes();
    });
  }

  @override
  void dispose() {
    _tabs.dispose();
    _groupsScope.dispose();
    _detailScope.dispose();
    _searchController.dispose();
    _searchFocus.dispose();
    for (final controller in _catalogControllers.values) {
      controller.dispose();
    }
    for (final node in _groupFocus) {
      node.dispose();
    }
    super.dispose();
  }

  var _lastTab = 0;

  void _tabChanged() {
    if (_lastTab == _tabs.index) return;
    setState(() {
      _lastTab = _tabs.index;
      _selectInstalled = false;
      _checked.clear();
      _selectCatalog = false;
      _checkedCatalog.clear();
    });
  }

  Future<void> _refresh() async {
    try {
      final repository = _repository;
      final modules = await repository.modules();
      if (!mounted) return;
      setState(() {
        _modules = modules;
        _error = null;
      });
      if (modules.isEmpty) return;
      try {
        final health = await repository.moduleHealth([
          for (final module in modules) module.id,
        ]);
        if (mounted && identical(_modules, modules)) {
          setState(() {
            _health = {
              ...health,
              for (final module in modules)
                if (_health[module.id] case final current?)
                  if (current.checkedAt case final time?)
                    if (health[module.id]?.checkedAt?.isBefore(time) ?? true)
                      module.id: current,
            };
          });
        }
      } catch (_) {}
    } catch (failure) {
      if (mounted) setState(() => _error = '$failure');
    }
  }

  Future<ModuleHealth?> _probe(AppRepository repository, String id) async {
    final result = await repository.probeModule(id);
    if (mounted && result != null) {
      setState(() => _health = {..._health, id: result});
    }
    return result;
  }

  Future<void> _loadIndexes() async {
    await Future.wait(_mirrors.map(_loadIndex));
  }

  Future<void> _loadIndex(String mirror) async {
    final request = Object();
    setState(() {
      _indexRequests[mirror] = request;
      _indexes.remove(mirror);
    });
    _RepositoryIndex result;
    try {
      final index = await _repository.moduleIndex(
        mirror: mirror,
        separate: true,
      );
      result = (store: index, error: null);
    } catch (failure) {
      result = (store: null, error: '$failure');
    }
    if (mounted && identical(_indexRequests[mirror], request)) {
      setState(() {
        _indexRequests.remove(mirror);
        _indexes[mirror] = result;
      });
    }
  }

  Future<void> _editMirror({String? current}) async {
    final television = AppScope.of(context).television;
    final field = GlobalKey<FormFieldState<String>>();
    final initial = current ?? '';
    var value = initial;
    final address = await showDialog<String>(
      context: context,
      builder: (context) => SourceDialog(
        scrollable: true,
        title: Text(tr(current == null ? '添加仓库' : '编辑仓库')),
        content: TextFormField(
          key: field,
          initialValue: initial,
          autofocus: !television,
          keyboardType: TextInputType.url,
          decoration: InputDecoration(
            labelText: tr('索引地址'),
            hintText: 'https://github.com/owner/repo',
          ),
          onChanged: (text) => value = text,
          onFieldSubmitted: (text) {
            if (text.trim().isNotEmpty) Navigator.pop(context, text);
          },
        ),
        actions: [
          if (television)
            TextButton.icon(
              autofocus: true,
              onPressed: () async {
                final address = await showLanAddressDialog(context);
                if (address != null &&
                    context.mounted &&
                    ModalRoute.of(context)?.isCurrent == true) {
                  value = address;
                  field.currentState?.didChange(address);
                }
              },
              icon: const Icon(Icons.qr_code_rounded),
              label: Text(tr('扫码输入')),
            ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr('取消')),
          ),
          if (current != null)
            TextButton(
              style: OperationSkin.isIsle(Theme.of(context))
                  ? TextButton.styleFrom(
                      foregroundColor: Theme.of(context).colorScheme.error,
                    )
                  : null,
              onPressed: () => Navigator.pop(context, ''),
              child: Text(tr('移除仓库')),
            ),
          FilledButton(
            onPressed: () {
              if (value.trim().isNotEmpty) Navigator.pop(context, value);
            },
            child: Text(tr('保存')),
          ),
        ],
      ),
    );
    if (address == null || !mounted || !_canInstall) return;
    final normalized = _normalizeMirror(address);
    if (normalized == current) return;
    if (normalized.isNotEmpty && _customMirrors.contains(normalized)) {
      _show(tr('仓库地址已存在'));
      return;
    }
    final mirrors = [
      for (final mirror in _customMirrors)
        if (mirror != current)
          mirror
        else if (normalized.isNotEmpty)
          normalized,
      if (current == null && normalized.isNotEmpty) normalized,
    ];
    try {
      await _store.setModuleMirrors(mirrors);
    } catch (failure) {
      _show('$failure');
      return;
    }
    if (!mounted) return;
    setState(() {
      _customMirrors = mirrors;
      if (current != null && current != '') {
        _indexes.remove(current);
        _indexRequests.remove(current);
      }
      _collapsedMirrors.remove(current);
      _checkedCatalog.removeWhere((_, item) => item.mirror == current);
    });
    if (normalized.isNotEmpty) await _loadIndex(normalized);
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

  Future<void> _installIndexed(_RepositoryEntry item) => _run(
    () async => _install(
      (await _repository.prepareModule(
        indexed: item.entry.id,
        bundled: item.entry.bundled,
        mirror: item.mirror,
      )).first,
    ),
  );

  Future<void> _install(SourceModule module) async {
    if (!mounted) return;
    final admin = moduleAdminKey(_store);
    if (admin == null) return;
    final repository = _repository;
    final canAuthorize =
        module.autoSiteRecovery != null &&
        repository.siteRecoveryAdminKey == admin;
    final choice = await showDialog<_InstallChoice>(
      context: context,
      builder: (_) => _ModuleDialog(
        module: module,
        install: true,
        canAuthorize: canAuthorize,
      ),
    );
    if (choice == null || !mounted) return;
    if (admin != moduleAdminKey(_store) ||
        !identical(repository, _repository)) {
      _show(tr('用户已切换，请重新操作'));
      return;
    }
    final warning = await applyModuleInstall(
      repository,
      _store,
      module,
      allowSiteRecovery:
          canAuthorize && choice == _InstallChoice.installWithRecovery,
    );
    _show(warning ?? tr('{0} 已安装', [module.name]));
  }

  Future<void> _installBatch(
    List<SourceModule> modules, {
    List<String> preparationFailures = const [],
  }) async {
    if (!mounted) return;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => SourceDialog(
        title: Text(tr('安装 {0} 个站源？', [modules.length])),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              Text(tr('这些站源会逐个安装并启用。')),
              for (final module in modules)
                Text(
                  module.adult ? '${module.name} · ${tr('限制级')}' : module.name,
                ),
              if (preparationFailures.isNotEmpty)
                Text(
                  tr('{0} 个失败：{1}', [
                    preparationFailures.length,
                    preparationFailures.join(tr('；')),
                  ]),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(tr('安装')),
          ),
        ],
      ),
    );
    if (accepted != true ||
        !mounted ||
        !_store.profile.admin ||
        _store.locked) {
      return;
    }
    final failures = [...preparationFailures];
    final notices = <String>[];
    var installed = 0;
    for (final module in modules) {
      DiaryService.add('[Module] installing ${module.id} ${module.version}');
      try {
        final warning = await _applyInstall(module);
        installed++;
        DiaryService.add('[Module] installed ${module.id}');
        if (warning != null) notices.add(warning);
      } catch (failure) {
        DiaryService.add('[Module] install failed ${module.id}: $failure');
        failures.add(tr('{0}：{1}', [module.name, failure]));
      }
    }
    _show(
      [
        tr('已安装 {0} 个站源', [installed]),
        if (failures.isNotEmpty)
          tr('{0} 个失败：{1}', [failures.length, failures.join(tr('；'))]),
        ...notices,
      ].join('\n'),
    );
  }

  Future<String?> _applyInstall(SourceModule module) =>
      applyModuleInstall(_repository, _store, module);

  Future<void> _installSelected(List<_RepositoryEntry> selected) async {
    final entries = [for (final item in selected) item.entry];
    final mirrors = {for (final item in selected) item.entry.id: item.mirror};
    final accepted = await showDialog<bool>(
      context: context,
      builder: (_) => BatchInstallDialog(
        entries: entries,
        title: tr('安装 {0} 个站源？', [entries.length]),
        message: tr('这些站源会逐个安装并启用。'),
        confirmLabel: '安装',
      ),
    );
    if (accepted != true || !mounted || !_canInstall) return;
    await _run(() async {
      try {
        _show(
          await installIndexedModules(
            _repository,
            _store,
            entries,
            mirrorFor: (entry) => mirrors[entry.id]!,
          ),
        );
      } finally {
        if (mounted) {
          setState(() {
            _checkedCatalog.clear();
            _selectCatalog = false;
          });
        }
      }
    });
  }

  Future<void> _installLocal(_LocalInstall mode, {bool batch = true}) =>
      _run(() async {
        final repository = _repository;
        final modules = <String, SourceModule>{};
        final failures = <String>[];
        Future<void> prepare(
          String name,
          Future<List<SourceModule>> Function() load,
        ) async {
          try {
            for (final module in await load()) {
              final existing = modules[module.id];
              if (existing == null ||
                  isNewerModuleVersion(module.version, existing.version)) {
                modules[module.id] = module;
              }
            }
          } catch (failure) {
            failures.add(tr('{0}：{1}', [name, failure]));
          }
        }

        try {
          switch (mode) {
            case _LocalInstall.files:
              final picked = batch
                  ? await FilePicker.pickFiles(
                      type: FileType.any,
                      windowsOptions: WindowsOptions(lockParentWindow: true),
                    )
                  : [
                      ?await FilePicker.pickFile(
                        type: FileType.any,
                        windowsOptions: WindowsOptions(lockParentWindow: true),
                      ),
                    ];
              final files = [
                for (final file in picked)
                  if (file.extension?.toLowerCase() == 'zip' ||
                      file.name.toLowerCase().endsWith('.zip'))
                    file,
              ];
              DiaryService.add(
                '[Module] picked ${picked.length}, zip ${files.length}',
              );
              if (picked.isNotEmpty && files.isEmpty) {
                throw AppFailure(tr('请选择 zip 格式的模块安装包'));
              }
              if (files.isEmpty) return;
              for (final file in files) {
                await prepare(
                  file.name,
                  () => _preparePickedFile(repository, file),
                );
              }
            case _LocalInstall.folder:
              final location = await _pickModuleDirectory();
              if (location == null) return;
              final directory = Directory(location);
              try {
                await for (final item in _modulePaths(directory)) {
                  await prepare(
                    path.relative(item, from: location),
                    () => repository.prepareModule(file: item),
                  );
                }
              } finally {
                if (Platform.isAndroid) {
                  try {
                    await directory.delete(recursive: true);
                  } on FileSystemException catch (_) {}
                }
              }
          }
        } on PlatformException catch (error) {
          if (error.code == 'explorer_not_found') {
            throw AppFailure(tr('当前设备没有系统文件管理器，请使用「局域网传输安装」或「输入下载地址」'));
          }
          rethrow;
        }
        if (modules.isEmpty) {
          throw AppFailure([tr('没有找到可安装的模块。'), ...failures].join('\n'));
        }
        if (!batch && modules.length == 1 && failures.isEmpty) {
          await _install(modules.values.single);
        } else {
          await _installBatch(
            modules.values.toList(),
            preparationFailures: failures,
          );
        }
      });

  Future<List<SourceModule>> _preparePickedFile(
    AppRepository repository,
    PlatformFile file,
  ) async {
    final location = file.path;
    if (location != null && location.isNotEmpty) {
      final picked = File(location);
      if (await picked.exists()) {
        final cache = await getApplicationCacheDirectory();
        final temporary = await cache.createTemp('module-picked-');
        try {
          final copied = await picked.copy(
            path.join(temporary.path, 'module.zip'),
          );
          DiaryService.add(
            '[Module] picked ${file.name} ${copied.lengthSync()} bytes',
          );
          return await repository.prepareModule(file: copied.path);
        } finally {
          try {
            await temporary.delete(recursive: true);
          } on FileSystemException catch (_) {}
        }
      }
    }
    final size = await file.length();
    if (size == null || size > 8 * 1024 * 1024) {
      throw AppFailure(tr('安装包过大或无法读取'));
    }
    final cache = await getApplicationCacheDirectory();
    final temporary = await cache.createTemp('module-picked-');
    try {
      final copied = File(path.join(temporary.path, 'module.zip'));
      await copied.writeAsBytes(await file.readAsBytes());
      return await repository.prepareModule(file: copied.path);
    } finally {
      try {
        await temporary.delete(recursive: true);
      } on FileSystemException catch (_) {}
    }
  }

  Future<String?> _pickModuleDirectory() async {
    final title = tr('选择模块文件夹');
    if (!Platform.isAndroid) {
      return FilePicker.getDirectoryPath(dialogTitle: title);
    }
    return const MethodChannel(
      'duanju/device',
    ).invokeMethod<String>('pickModuleDirectory');
  }

  Stream<String> _modulePaths(Directory folder) async* {
    final items = await folder.list(followLinks: false).toList();
    final names = {
      for (final item in items.whereType<File>()) path.basename(item.path),
    };
    if (names.contains('manifest.json') && names.contains('main.js')) {
      yield folder.path;
    }
    items.sort((a, b) => a.path.compareTo(b.path));
    for (final item in items) {
      if (path.basename(item.path).startsWith('.')) continue;
      if (item is Directory) {
        yield* _modulePaths(item);
      } else if (item is File &&
          path.extension(item.path).toLowerCase() == '.zip') {
        yield item.path;
      }
    }
  }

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
      builder: (context) => SourceDialog(
        scrollable: true,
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
              style: sourceRemovalStyle(context),
              onPressed: () => Navigator.pop(context, true),
              child: Text(tr('卸载')),
            ),
          ),
        ],
      ),
    );
    return accepted == true;
  }

  Future<void> _uninstallModule(SourceModule module) async {
    if (_repository.supportsDownloads && SourceSite.isAvailable(module.id)) {
      await _repository.controlDownloads('pauseSource', id: module.id);
    }
    await _repository.uninstallModule(module.id);
  }

  Future<void> _remove(SourceModule module) => _run(() async {
    await _uninstallModule(module);
    _show(tr('{0} 已卸载', [module.name]));
  });

  Future<void> _detect(SourceModule module) async {
    final repository = _repository;
    try {
      final health = await repository.moduleHealth([module.id]);
      if (!mounted) return;
      await showModuleHealth(
        context,
        name: module.name,
        initial: health[module.id],
        probe: () => _probe(repository, module.id),
      );
    } catch (error) {
      _show('$error');
    }
  }

  List<SourceModule> get _selectedModules => [
    for (final module in _modules ?? const <SourceModule>[])
      if (_checked.contains(module.id)) module,
  ];

  bool _batchProfileIsCurrent(LocalStore store, int epoch) =>
      mounted &&
      identical(_store, store) &&
      store.profileEpoch == epoch &&
      !store.locked &&
      store.profile.admin;

  Future<void> _runBatch(_BatchAction action) async {
    final selected = _selectedModules;
    if (!_canInstall || selected.isEmpty) return;
    final store = _store;
    final epoch = store.profileEpoch;
    String? group;
    if (action == _BatchAction.group) {
      final groups = {
        for (final module in selected) store.sourceGroupOf(module.id),
      };
      group = await _chooseGroup(groups.length == 1 ? groups.single : null);
      if (group == null ||
          !_batchProfileIsCurrent(store, epoch) ||
          !_canInstall) {
        return;
      }
      if (group.isNotEmpty && !store.sourceGroups.contains(group)) {
        _show(tr('分组已变更，请重试'));
        return;
      }
    } else if (action == _BatchAction.uninstall) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => SourceDialog(
          scrollable: true,
          title: Text(tr('卸载 {0} 个模块？', [selected.length])),
          content: Text(selected.map((module) => module.name).join('、')),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(tr('取消')),
            ),
            FilledButton(
              style: sourceRemovalStyle(context),
              onPressed: () => Navigator.pop(context, true),
              child: Text(tr('卸载')),
            ),
          ],
        ),
      );
      if (confirmed != true ||
          !_batchProfileIsCurrent(store, epoch) ||
          !_canInstall) {
        return;
      }
    }
    final repository = _repository;
    await _run(() async {
      final results = <String>[];
      var succeeded = 0;
      for (final module in selected) {
        if (!_batchProfileIsCurrent(store, epoch)) return;
        try {
          switch (action) {
            case _BatchAction.enable:
            case _BatchAction.disable:
              if (_toggleFor(module) == null) {
                throw FormatException(tr('该模块无法切换状态'));
              }
              final enable = action == _BatchAction.enable;
              await store.setSourceEnabled(module.id, enable);
              if (!enable && repository.supportsDownloads) {
                await repository.controlDownloads('pauseSource', id: module.id);
              }
            case _BatchAction.detect:
              final health = await _probe(repository, module.id);
              results.add('${module.name} · ${health?.label ?? tr('暂无结果')}');
            case _BatchAction.group:
              await store.setSourceGroupOf(module.id, group!);
            case _BatchAction.uninstall:
              await _uninstallModule(module);
          }
          succeeded++;
          if (_batchProfileIsCurrent(store, epoch)) {
            setState(() => _checked.remove(module.id));
          }
        } catch (error) {
          results.add('${module.name} · $error');
        }
      }
      if (!_batchProfileIsCurrent(store, epoch)) return;
      await _showBatchResults(selected.length, succeeded, results);
    });
  }

  Future<void> _setBatchProxy() async {
    final selected = _selectedModules;
    if (!_canInstall || selected.isEmpty) return;
    final store = _store;
    final epoch = store.profileEpoch;
    final repository = _repository;
    await _run(() async {
      final sites = {for (final site in SourceSite.allValues) site.id: site};
      final targets = {
        for (final module in selected)
          if (sites[module.id] case final site?) module.id: site.groupId,
      };
      final skipped = [
        for (final module in selected)
          if (!targets.containsKey(module.id))
            '${module.name} · ${tr('站源未注册')}',
      ];
      if (targets.isEmpty) {
        await _showBatchResults(selected.length, 0, skipped);
        return;
      }

      final groups = targets.values.toSet();
      final settings = await repository.resourceSettings();
      if (!mounted || !_batchProfileIsCurrent(store, epoch)) return;
      final current = {
        for (final group in groups)
          (
            mode: settings.sourceProxies[group]?.mode ?? 'follow',
            url: settings.sourceProxies[group]?.url ?? '',
          ),
      };
      final shared = sites.values.any(
        (site) =>
            groups.contains(site.groupId) && !targets.containsKey(site.id),
      );
      final mode = await showOptionDialog<String>(
        context,
        title: tr('代理连接方式'),
        options: sourceProxyModes,
        selected: current.length == 1 ? current.single.mode : null,
        subtitle: shared ? tr('同一代理组内的其他站源也会使用此设置') : null,
      );
      if (mode == null || !mounted || !_batchProfileIsCurrent(store, epoch)) {
        return;
      }
      var address = '';
      if (mode == 'manual') {
        final entered = await showProxyAddressDialog(
          context,
          initial: current.length == 1 ? current.single.url : '',
        );
        if (entered == null || !_batchProfileIsCurrent(store, epoch)) return;
        address = entered;
      }

      final latest = await repository.resourceSettings();
      if (!_batchProfileIsCurrent(store, epoch)) return;
      await repository.saveResourceSettings(
        latest.withSourceProxies(groups, mode: mode, address: address),
      );
      if (!_batchProfileIsCurrent(store, epoch)) return;
      setState(() => _checked.removeAll(targets.keys));
      await _showBatchResults(selected.length, targets.length, skipped);
    });
  }

  Future<void> _showBatchResults(
    int total,
    int succeeded,
    List<String> results,
  ) async {
    if (results.isEmpty) {
      _show(tr('已处理 {0} 个模块', [succeeded]));
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (context) => SourceDialog(
        title: Text(tr('已处理 {0} / {1} 个模块', [succeeded, total])),
        content: SingleChildScrollView(child: Text(results.join('\n'))),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(MaterialLocalizations.of(context).closeButtonLabel),
          ),
        ],
      ),
    );
  }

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
        appBar: AppBar(title: Text(tr('模块调试'))),
        body: ModuleDebugPage(moduleId: module.id),
      ),
    );
  }

  void _openEditor(SourceModule module) {
    openPage<void>(context, (_) => ModuleEditorPage(moduleId: module.id));
  }

  Future<void> _menu(SourceModule module, _RepositoryEntry? update) =>
      showDialog<void>(
        context: context,
        builder: (menu) => ListenableBuilder(
          listenable: _store,
          builder: (menu, _) {
            final enabled = _canInstall;
            return _ModuleMenu(
              module: module,
              update: update?.entry,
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
              onDetect: enabled
                  ? () {
                      Navigator.pop(menu);
                      _detect(module);
                    }
                  : null,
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
    padding: _listPadding(24),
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
    setState(() => _moving = ids);
    await saveSetting(context, () => _store.setSourceOrder(ids));
    if (mounted) setState(() => _moving = null);
  }

  Widget _reorderable(
    List<SourceModule> all,
    List<SourceModule> visible,
    List<Widget> header,
    Widget Function(SourceModule) card, {
    required bool selecting,
  }) => ReorderableListView(
    padding: _listPadding(12),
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
        Padding(
          key: ValueKey(module.id),
          padding: const EdgeInsets.only(bottom: 12),
          child: selecting
              ? card(module)
              : ReorderableDelayedDragStartListener(
                  index: index,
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
    if (group == null) return true;
    return _store.sourceGroupOf(module.id) == group;
  }

  bool _matchesQuery(SourceModule module, String query) {
    if (query.isEmpty) return true;
    if (module.name.toLowerCase().contains(query) ||
        module.id.toLowerCase().contains(query) ||
        module.description.toLowerCase().contains(query)) {
      return true;
    }
    for (final host in module.hosts) {
      if (host.toLowerCase().contains(query)) return true;
    }
    if (module.baseUrl.toLowerCase().contains(query)) return true;
    final adultLabel = tr('限制级').toLowerCase();
    final safeLabel = tr('非限制级').toLowerCase();
    if (adultLabel.contains(query) || query == 'adult') return module.adult;
    if (safeLabel.contains(query)) return !module.adult;
    return false;
  }

  bool _matchesEntry(ModuleIndexEntry entry, String query) {
    if (query.isEmpty) return true;
    if (entry.name.toLowerCase().contains(query) ||
        entry.id.toLowerCase().contains(query) ||
        entry.description.toLowerCase().contains(query)) {
      return true;
    }
    final adultLabel = tr('限制级').toLowerCase();
    final safeLabel = tr('非限制级').toLowerCase();
    if (adultLabel.contains(query) || query == 'adult') return entry.adult;
    if (safeLabel.contains(query)) return !entry.adult;
    return false;
  }

  String _nameSortKey(String name) => String.fromCharCodes([
    for (final rune in name.runes)
      if (rune >= 0x61 && rune <= 0x7A) rune - 0x20 else rune,
  ]);

  List<SourceModule> _filtered(
    List<SourceModule> modules,
    Map<String, _RepositoryEntry> latest,
  ) {
    final query = _query.trim().toLowerCase();
    final result = [
      for (final module in modules)
        if (_matchesFilter(module) &&
            _matchesGroup(module) &&
            _matchesQuery(module, query))
          module,
    ];
    if (_sort == _ModuleSort.manual) return result;
    final positions = {for (final (i, module) in result.indexed) module.id: i};
    int enabled(SourceModule module) => _store.sourceEnabled(module.id) ? 1 : 0;
    int update(SourceModule module) =>
        _updateFor(module, latest[module.id]?.entry) == null ? 0 : 1;
    return result..sort((a, b) {
      final comparison = switch (_sort) {
        _ModuleSort.manual => 0,
        _ModuleSort.nameAscending => _nameSortKey(
          a.name,
        ).compareTo(_nameSortKey(b.name)),
        _ModuleSort.nameDescending => _nameSortKey(
          b.name,
        ).compareTo(_nameSortKey(a.name)),
        _ModuleSort.enabled => enabled(b).compareTo(enabled(a)),
        _ModuleSort.update => update(b).compareTo(update(a)),
      };
      return comparison != 0
          ? comparison
          : positions[a.id]!.compareTo(positions[b.id]!);
    });
  }

  Future<void> _showInstalledOptions() async {
    var filter = _filter;
    var sort = _sort;
    var group = _groupFilter;
    final options = await showDialog<_InstalledOptions>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => SourceDialog(
          title: Text(tr('筛选和排序')),
          scrollable: true,
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 12,
              children: [
                DropdownButtonFormField<_ModuleFilter>(
                  isExpanded: true,
                  initialValue: filter,
                  decoration: InputDecoration(labelText: tr('启用状态')),
                  items: [
                    for (final (value, label) in const [
                      (_ModuleFilter.all, '全部'),
                      (_ModuleFilter.enabled, '已启用'),
                      (_ModuleFilter.disabled, '已停用'),
                    ])
                      DropdownMenuItem(value: value, child: Text(tr(label))),
                  ],
                  onChanged: (value) => update(() => filter = value!),
                ),
                DropdownButtonFormField<_ModuleSort>(
                  isExpanded: true,
                  initialValue: sort,
                  decoration: InputDecoration(labelText: tr('排序方式')),
                  items: [
                    for (final (value, label) in const [
                      (_ModuleSort.manual, '手动排序'),
                      (_ModuleSort.nameAscending, '名称升序'),
                      (_ModuleSort.nameDescending, '名称降序'),
                      (_ModuleSort.enabled, '已启用优先'),
                      (_ModuleSort.update, '有更新优先'),
                    ])
                      DropdownMenuItem(value: value, child: Text(tr(label))),
                  ],
                  onChanged: (value) => update(() => sort = value!),
                ),
                DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: group,
                  hint: Text(tr('全部分组')),
                  decoration: InputDecoration(labelText: tr('分组')),
                  items: [
                    DropdownMenuItem(child: Text(tr('全部分组'))),
                    DropdownMenuItem(value: '', child: Text(tr(_ungrouped))),
                    for (final name in _store.sourceGroups)
                      DropdownMenuItem(value: name, child: Text(name)),
                  ],
                  onChanged: (value) => update(() => group = value),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(tr('取消')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, (
                filter: filter,
                sort: sort,
                group: group,
              )),
              child: Text(tr('确定')),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (options == null) return;
    setState(() {
      _filter = options.filter;
      _sort = options.sort;
      _groupFilter = options.group;
    });
  }

  Future<void> _manageGroups() async {
    await showSourceGroupManager(
      context,
      _store,
      modules: _modules ?? const [],
    );
    final group = _groupFilter;
    if (mounted &&
        group != null &&
        group.isNotEmpty &&
        !_store.sourceGroups.contains(group)) {
      setState(() => _groupFilter = null);
    }
  }

  Future<String?> _chooseGroup(String? current) => showDialog<String>(
    context: context,
    builder: (context) =>
        _GroupPickerDialog(groups: _store.sourceGroups, current: current),
  );

  Future<void> _pickGroup(SourceModule module) async {
    final store = _store;
    final result = await _chooseGroup(store.sourceGroupOf(module.id));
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
    final latest = <String, _RepositoryEntry>{};
    for (final mirror in _mirrors) {
      for (final entry
          in _indexes[mirror]?.store?.entries ?? const <ModuleIndexEntry>[]) {
        final current = latest[entry.id];
        if (current == null ||
            isNewerModuleVersion(entry.version, current.entry.version)) {
          latest[entry.id] = (mirror: mirror, entry: entry);
        }
      }
    }
    Widget card(SourceModule module) {
      final selecting = _selectInstalled && _store.profile.admin;
      final selected = _checked.contains(module.id);
      final ValueChanged<bool?>? onSelect = selecting && enabled
          ? (value) => setState(() {
              if (value == true) {
                _checked.add(module.id);
              } else {
                _checked.remove(module.id);
              }
            })
          : null;
      final candidate = latest[module.id];
      final update = _updateFor(module, candidate?.entry);
      final toggle = _toggleFor(module);
      final admin = _store.profile.admin;
      final itemEnabled = _store.sourceEnabled(module.id);
      if (television) {
        return _InstalledCard(
          module: module,
          update: update,
          health: _health[module.id],
          selected: selecting ? selected : null,
          onSelect: onSelect,
          enabled: itemEnabled,
          onToggle: toggle,
          admin: admin,
          onDetails: () => _menu(module, update == null ? null : candidate),
          onUpdate: enabled && candidate != null
              ? () => _installIndexed(candidate)
              : null,
          onUninstall: enabled ? () => _uninstall(module) : null,
        );
      }
      return _InstalledTile(
        module: module,
        update: update,
        health: _health[module.id],
        selected: selecting ? selected : null,
        onSelect: onSelect,
        enabled: itemEnabled,
        onToggle: toggle,
        admin: admin,
        onDetails: () => _details(module),
        onUpdate: enabled && candidate != null
            ? () => _installIndexed(candidate)
            : null,
        onUninstall: enabled ? () => _uninstall(module) : null,
        onGroup: () => _pickGroup(module),
        onDetect: enabled ? () => _detect(module) : null,
        onDebug: () => _openDebug(module),
        onEdit: admin ? () => _openEditor(module) : null,
      );
    }

    final visible = all == null ? <SourceModule>[] : _filtered(all, latest);
    final header = [
      SearchField(
        hint: tr('搜索名称、标识、描述、分级或域名'),
        controller: _searchController,
        focusNode: _searchFocus,
        height: _searchHeight,
        onChanged: (value) => setState(() => _query = value),
        onSubmitted: (_) {},
      ),
      if (_error case final error?)
        _Note(localizeNativeMessage(error), error: true),
    ];
    final batchActions =
        _selectInstalled && _store.profile.admin && all?.isNotEmpty == true
        ? Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              Wrap(
                spacing: 8,
                children: [
                  TextButton(
                    onPressed: !enabled || visible.isEmpty
                        ? null
                        : () => setState(
                            () => _checked.addAll(visible.map((m) => m.id)),
                          ),
                    child: Text(tr('全选当前筛选')),
                  ),
                  TextButton(
                    onPressed: enabled && _checked.isNotEmpty
                        ? () => setState(_checked.clear)
                        : null,
                    child: Text(tr('清空已选（{0}）', [_checked.length])),
                  ),
                ],
              ),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final (action, label) in const [
                    (_BatchAction.enable, '启用'),
                    (_BatchAction.disable, '禁用'),
                    (_BatchAction.detect, '检测'),
                    (_BatchAction.group, '归入分组'),
                    (_BatchAction.uninstall, '卸载'),
                  ])
                    OutlinedButton(
                      style: _isle && action == _BatchAction.uninstall
                          ? OutlinedButton.styleFrom(
                              foregroundColor: Theme.of(
                                context,
                              ).colorScheme.error,
                            )
                          : null,
                      onPressed: enabled && _checked.isNotEmpty
                          ? () => _runBatch(action)
                          : null,
                      child: Text(tr(label)),
                    ),
                  OutlinedButton(
                    onPressed: enabled && _checked.isNotEmpty
                        ? _setBatchProxy
                        : null,
                    child: Text(tr('代理连接方式')),
                  ),
                ],
              ),
            ],
          )
        : null;
    if (all == null) {
      return _list([...header, if (_error == null) const _Loading()]);
    }
    if (all.isEmpty) {
      return _list([...header, _Note(tr('还没有安装模块。可在「模块仓库」「内置模块」或「安装模块」中添加。'))]);
    }
    final list = visible.isEmpty
        ? _list([...header, _Note(tr('没有匹配的模块。'))])
        : visible.length > 1 &&
              _sort == _ModuleSort.manual &&
              _store.profile.admin &&
              !_store.locked &&
              !television
        ? _reorderable(all, visible, header, card, selecting: _selectInstalled)
        : _list([...header, for (final module in visible) card(module)]);
    return SourceBatchLayout(list: list, actions: batchActions);
  }

  List<ModuleIndexEntry> _catalogEntries(String mirror, bool bundled) => [
    for (final entry
        in _indexes[mirror]?.store?.entries ?? const <ModuleIndexEntry>[])
      if (entry.bundled == bundled) entry,
  ];

  Widget _repositoryHeader(String mirror, bool collapsed) => GroupCard(
    children: [
      SettingsTile(
        key: ValueKey(mirror),
        icon: collapsed ? Icons.expand_more_rounded : Icons.expand_less_rounded,
        title: mirror,
        trailing: _store.profile.admin
            ? BarButton(
                icon: Icons.edit_outlined,
                tooltip: tr('编辑仓库'),
                onPressed: _canInstall
                    ? () => _editMirror(current: mirror)
                    : null,
              )
            : const SizedBox.shrink(),
        onTap: () => setState(() {
          if (collapsed) {
            _collapsedMirrors.remove(mirror);
          } else {
            _collapsedMirrors.add(mirror);
          }
        }),
      ),
    ],
  );

  Widget _catalogTab({required bool bundled}) {
    final enabled = _canInstall;
    final installed = {for (final module in _modules ?? const []) module.id};
    final missing = _missingSources(_store, _repository);
    final tab = bundled ? 2 : 1;
    final query = (_catalogQueries[tab] ?? '').trim().toLowerCase();
    final selecting = _selectCatalog && _store.profile.admin;
    final selected = <_RepositoryEntry>[];
    final visible = <_RepositoryEntry>[];

    Widget card(_RepositoryEntry item) {
      final entry = item.entry;
      final checked = _checkedCatalog[entry.id]?.mirror == item.mirror;
      return _IndexCard(
        entry: entry,
        records: missing[entry.id],
        selected: selecting ? checked : null,
        onSelect: selecting && enabled
            ? (value) => setState(() {
                if (value == true) {
                  _checkedCatalog[entry.id] = item;
                } else if (checked) {
                  _checkedCatalog.remove(entry.id);
                }
              })
            : null,
        onInstall: enabled ? () => _installIndexed(item) : null,
      );
    }

    final content = <Widget>[
      SearchField(
        hint: tr('搜索名称、标识、描述或分级'),
        controller: _catalogControllers[tab]!,
        height: _searchHeight,
        onChanged: (value) => setState(() => _catalogQueries[tab] = value),
        onSubmitted: (_) {},
      ),
    ];
    if (!bundled && _customMirrors.isEmpty) {
      content.add(_Note(tr('还没有添加仓库。点击右上角「添加仓库」填写索引地址。')));
    }
    for (final mirror in bundled ? const [''] : _catalogMirrors) {
      final collapsed = !bundled && _collapsedMirrors.contains(mirror);
      if (!bundled) {
        content.add(_repositoryHeader(mirror, collapsed));
      }
      final index = _indexes[mirror];
      final listed = _catalogEntries(mirror, bundled);
      final entries = [
        for (final entry in listed)
          if (!installed.contains(entry.id)) entry,
      ];
      final ordered = [
        ...entries.where((entry) => missing.containsKey(entry.id)),
        ...entries.where((entry) => !missing.containsKey(entry.id)),
      ];
      final items = [
        for (final entry in ordered) (mirror: mirror, entry: entry),
      ];
      selected.addAll(
        items.where((item) => _checkedCatalog[item.entry.id]?.mirror == mirror),
      );
      if (collapsed) continue;
      final matches = items
          .where((item) => _matchesEntry(item.entry, query))
          .toList();
      final notice = bundled ? '' : index?.store?.mirrorNotice ?? '';
      if (notice.isNotEmpty) {
        content.add(_Note(localizeNativeMessage(notice)));
      }
      final warning = bundled ? '' : index?.store?.warning ?? '';
      if (warning.isNotEmpty) {
        content.add(_Note(localizeNativeMessage(warning), error: true));
      }
      if (index?.error ?? _error case final error?) {
        content.add(_Note(localizeNativeMessage(error), error: true));
      } else if (index == null || _modules == null) {
        content.add(const _Loading());
      } else if (listed.isEmpty) {
        if (warning.isEmpty) {
          content.add(_Note(tr(bundled ? '这个安装包没有内置模块。' : '仓库里还没有模块。')));
        }
      } else if (items.isEmpty) {
        content.add(_Note(tr(bundled ? '内置模块都已安装。' : '仓库里的模块都已安装。')));
      } else if (matches.isEmpty) {
        content.add(_Note(tr('没有匹配的模块。')));
      } else {
        visible.addAll(matches);
        content.addAll(matches.map(card));
      }
    }
    final body = _list(content);
    if (!selecting) return body;
    final batch = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 8,
      children: [
        Wrap(
          spacing: 8,
          children: [
            TextButton(
              onPressed: !enabled || visible.isEmpty
                  ? null
                  : () => setState(() {
                      for (final item in visible) {
                        _checkedCatalog.putIfAbsent(item.entry.id, () => item);
                      }
                    }),
              child: Text(tr('全选当前筛选')),
            ),
            TextButton(
              onPressed: enabled && _checkedCatalog.isNotEmpty
                  ? () => setState(_checkedCatalog.clear)
                  : null,
              child: Text(tr('清空已选（{0}）', [_checkedCatalog.length])),
            ),
          ],
        ),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            OutlinedButton(
              onPressed: enabled && selected.isNotEmpty
                  ? () => _installSelected(selected)
                  : null,
              child: Text(tr('安装')),
            ),
          ],
        ),
      ],
    );
    return SourceBatchLayout(list: body, actions: batch);
  }

  Widget _manualTab() {
    final enabled = _canInstall;
    return _list([
      GroupCard(
        children: [
          SettingsTile(
            title: tr('选择本地文件'),
            enabled: enabled,
            onTap: enabled
                ? () => _installLocal(_LocalInstall.files, batch: false)
                : null,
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

  Widget? _installedOptionsButton() => _tabs.index == 0
      ? BarButton(
          icon: Icons.tune_rounded,
          tooltip: tr('筛选和排序'),
          onPressed: _showInstalledOptions,
        )
      : null;

  Widget? _manageGroupsButton() => _tabs.index == 0 && _store.profile.admin
      ? BarButton(
          icon: Icons.folder_special_outlined,
          tooltip: tr('分组管理'),
          onPressed: _canInstall ? _manageGroups : null,
        )
      : null;

  Widget? _addRepositoryButton() => _tabs.index == 1 && _store.profile.admin
      ? BarButton(
          icon: Icons.add_rounded,
          tooltip: tr('添加仓库'),
          onPressed: _canInstall ? _editMirror : null,
        )
      : null;

  Widget? _refreshButton() => _tabs.index == 1
      ? BarButton(
          icon: Icons.refresh_rounded,
          tooltip: tr('刷新'),
          onPressed: _canInstall && _indexRequests.isEmpty
              ? _loadIndexes
              : null,
        )
      : null;

  Widget? _localInstallButton() => _tabs.index == 3 && _store.profile.admin
      ? PopupMenuButton<_LocalInstall>(
          icon: const Icon(Icons.create_new_folder_outlined),
          tooltip: tr('批量本地安装'),
          enabled: _canInstall,
          onSelected: _installLocal,
          itemBuilder: (_) => [
            PopupMenuItem(
              value: _LocalInstall.files,
              child: Text(tr('选择多个本地文件')),
            ),
            PopupMenuItem(
              value: _LocalInstall.folder,
              child: Text(tr('选择模块文件夹')),
            ),
          ],
        )
      : null;

  bool get _catalogTabActive => _tabs.index == 1 || _tabs.index == 2;

  bool get _catalogHasEntries {
    if (_selectCatalog) return true;
    final installed = {for (final module in _modules ?? const []) module.id};
    final bundled = _tabs.index == 2;
    return (bundled ? const [''] : _catalogMirrors).any(
      (mirror) => _catalogEntries(
        mirror,
        bundled,
      ).any((entry) => !installed.contains(entry.id)),
    );
  }

  Widget? _batchButton() {
    final installed = _tabs.index == 0;
    if (!_store.profile.admin) return null;
    final available = installed
        ? _modules?.isNotEmpty == true
        : _catalogTabActive && _catalogHasEntries;
    if (!available) return null;
    final selecting = installed ? _selectInstalled : _selectCatalog;
    return BarButton(
      icon: selecting ? Icons.close : Icons.checklist_rounded,
      tooltip: selecting ? tr('退出批量操作') : tr('批量操作'),
      onPressed: !_canInstall
          ? null
          : () => setState(() {
              if (installed) {
                _selectInstalled = !_selectInstalled;
                _checked.clear();
              } else {
                _selectCatalog = !_selectCatalog;
                _checkedCatalog.clear();
              }
            }),
    );
  }

  Widget _tabBar() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 4),
    child: TabBar(
      controller: _tabs,
      isScrollable: true,
      tabAlignment: TabAlignment.start,
      labelStyle: TextStyle(
        fontSize: _isle ? 16 : 15,
        fontWeight: FontWeight.w700,
      ),
      unselectedLabelStyle: TextStyle(
        fontSize: _isle ? 16 : 15,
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
                style: _isle
                    ? Theme.of(context).textTheme.headlineLarge
                    : Theme.of(context).textTheme.headlineSmall?.copyWith(
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                      ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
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
                      fontSize: _isle ? 21 : 22,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              ?_addRepositoryButton(),
              if (_canInstall)
                FocusRing(
                  radius: 20,
                  child: TextButton.icon(
                    onPressed: () => openPage<void>(
                      context,
                      (_) => TvboxPage(store: _store),
                    ),
                    icon: const Icon(Icons.subscriptions_outlined),
                    label: Text(tr('订阅')),
                  ),
                ),
              ?_refreshButton(),
              ?_localInstallButton(),
              ?_manageGroupsButton(),
              ?_installedOptionsButton(),
              ?_batchButton(),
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
      backgroundColor: _background,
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
            backgroundColor: _background,
            appBar: AppBar(
              backgroundColor: _background,
              title: Text(tr('模块')),
              actions: [
                ?_addRepositoryButton(),
                ?_refreshButton(),
                ?_localInstallButton(),
                ?_manageGroupsButton(),
                ?_installedOptionsButton(),
                ?_batchButton(),
                const SizedBox(width: 8),
              ],
              bottom: PreferredSize(
                preferredSize: const Size.fromHeight(48),
                child: _tabBar(),
              ),
            ),
            body: SafeArea(
              top: false,
              left: _isle,
              right: _isle,
              bottom: _isle && !_selectInstalled && !_selectCatalog,
              child: OperationBackdrop(
                child: KeyedSubtree(key: _tabBodyKey, child: _body()),
              ),
            ),
          ),
  );
}

class _ModuleCard extends StatelessWidget {
  const _ModuleCard({
    required this.name,
    required this.adult,
    this.healthIndicator,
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
  final Widget? healthIndicator;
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
          style: OperationSkin.isIsle(theme)
              ? theme.textTheme.titleLarge
              : theme.textTheme.titleMedium?.copyWith(fontSize: 18),
          child: _ModuleTitle(
            name,
            adult: adult,
            healthIndicator: healthIndicator,
          ),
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
                    color: OperationSkin.isIsle(theme)
                        ? theme.colorScheme.outlineVariant
                        : theme.colorScheme.outlineVariant.withValues(
                            alpha: .6,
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

enum _ModuleTone { neutral, install, update, danger }

class _ModuleAction extends StatelessWidget {
  const _ModuleAction({
    required this.icon,
    required this.label,
    required this.tone,
    required this.onPressed,
    this.iconOnly = false,
    this.autofocus = false,
    this.inDialog = false,
  });

  final IconData icon;
  final String label;
  final _ModuleTone tone;
  final VoidCallback? onPressed;
  final bool iconOnly;
  final bool autofocus;
  final bool inDialog;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    final frosted = OperationSkin.isFrosted(theme);
    Color? tint;
    final ButtonStyle? style;
    if (isle) {
      style = switch (tone) {
        _ModuleTone.install || _ModuleTone.update => FilledButton.styleFrom(
          backgroundColor: colors.primaryFixed,
          foregroundColor: colors.onPrimaryFixed,
        ),
        _ModuleTone.neutral => IsleTheme.tonalButton(colors),
        _ModuleTone.danger => FilledButton.styleFrom(
          backgroundColor: colors.errorContainer,
          foregroundColor: colors.onErrorContainer,
        ),
      };
    } else if (frosted) {
      final dark = theme.brightness == Brightness.dark;
      tint = switch (tone) {
        _ModuleTone.neutral => null,
        _ModuleTone.install => dark ? Colors.white : const Color(0xFFCAD5E4),
        _ModuleTone.update => const Color(0xFF64D7AC),
        _ModuleTone.danger => colors.error,
      };
      final ink = switch (tone) {
        _ModuleTone.neutral || _ModuleTone.install => colors.onSurface,
        _ModuleTone.update =>
          dark ? const Color(0xFFABEFD6) : const Color(0xFF126B54),
        _ModuleTone.danger => colors.error,
      };
      style = FilledButton.styleFrom(
        backgroundColor: Colors.transparent,
        disabledBackgroundColor: Colors.transparent,
        foregroundColor: ink,
        minimumSize: iconOnly ? null : const Size(48, 48),
        padding: iconOnly ? null : const EdgeInsets.symmetric(horizontal: 14),
      );
    } else {
      style = inDialog || iconOnly
          ? null
          : _cardButton(
              colors,
              primary:
                  tone == _ModuleTone.install || tone == _ModuleTone.update,
            );
    }
    return FocusRing(
      radius: isle ? Radii.sm : (frosted ? 24 : 20),
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          if (frosted)
            Positioned.fill(
              child: FrostedSurface(
                borderRadius: BorderRadius.circular(24),
                tint: onPressed == null ? null : tint,
                child: const SizedBox.expand(),
              ),
            ),
          if (iconOnly)
            IconButton.filledTonal(
              style: style,
              visualDensity: isle || frosted ? null : VisualDensity.compact,
              tooltip: label,
              onPressed: onPressed,
              icon: Icon(icon),
            )
          else
            FilledButton.tonalIcon(
              autofocus: autofocus,
              style: style,
              onPressed: onPressed,
              icon: Icon(icon),
              label: Text(label),
            ),
        ],
      ),
    );
  }
}

Widget? _moduleLoginButton(
  BuildContext context,
  SourceModule module, {
  required bool admin,
  ButtonStyle? style,
}) {
  if (module.error.isNotEmpty) return null;
  final theme = Theme.of(context);
  final loginStyle = OperationSkin.isIsle(theme)
      ? IsleTheme.tonalButton(theme.colorScheme)
      : style;
  if (module.id == 'sorani') {
    return soraniAccountAvailable()
        ? SoraniAccountButton(admin: admin, style: loginStyle)
        : null;
  }
  if (!admin || !module.capabilities.contains('account')) return null;
  return FocusRing(
    radius: 20,
    child: FilledButton.tonalIcon(
      style: loginStyle,
      onPressed: () => CustomActionSheet.show(
        context,
        source: module.id,
        title: '${module.name} · ${tr('登录')}',
        account: true,
      ),
      icon: const Icon(Icons.login_rounded),
      label: Text(tr('登录')),
    ),
  );
}

class _ModuleFrame extends StatelessWidget {
  const _ModuleFrame({
    required this.selected,
    required this.child,
    this.opacity = 1,
  });

  final bool? selected;
  final Widget child;
  final double opacity;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    return Opacity(
      opacity: isle ? 1 : opacity,
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(IsleTheme.groupRadius),
          border: isle && selected == true
              ? Border.all(color: theme.colorScheme.primary, width: 2)
              : null,
        ),
        child: child,
      ),
    );
  }
}

class _InstalledCard extends StatelessWidget {
  const _InstalledCard({
    required this.module,
    required this.update,
    required this.health,
    required this.selected,
    required this.onSelect,
    required this.enabled,
    required this.onToggle,
    required this.admin,
    required this.onDetails,
    required this.onUpdate,
    required this.onUninstall,
  });
  final SourceModule module;
  final ModuleIndexEntry? update;
  final ModuleHealth? health;
  final bool? selected;
  final ValueChanged<bool?>? onSelect;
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
      healthIndicator: ModuleHealthIndicator(health: health, showLabel: true),
      version: module.version,
      id: module.id,
      body: [
        if (!enabled && OperationSkin.isIsle(Theme.of(context)))
          Text(tr('已停用'), style: TextStyle(color: colors.onSurfaceVariant)),
        if (module.error.isNotEmpty)
          Text(
            localizeNativeMessage(module.error),
            style: TextStyle(color: colors.error),
          )
        else ...[
          if (module.description.isNotEmpty) Text(module.description),
          if (update case final update?)
            Text(
              tr('可更新到 {0}', [update.version]),
              style: TextStyle(color: colors.primary),
            ),
        ],
      ],
      trailing: selected != null
          ? Checkbox(
              value: selected ?? false,
              onChanged: onSelect,
              semanticLabel: module.name,
            )
          : television
          ? null
          : FocusRing(
              radius: 20,
              child: Switch(value: enabled, onChanged: onToggle),
            ),
      onTap: selected == null
          ? onDetails
          : onSelect == null
          ? null
          : () => onSelect!(!(selected ?? false)),
      leading: [
        if (!television)
          ?_moduleLoginButton(
            context,
            module,
            admin: admin,
            style: _cardButton(colors),
          ),
      ],
      actions: television
          ? const []
          : [
              if (update != null) ...[
                _ModuleAction(
                  icon: Icons.cloud_upload_outlined,
                  label: tr('更新'),
                  tone: _ModuleTone.update,
                  onPressed: onUpdate,
                ),
                _ModuleAction(
                  icon: Icons.delete_outline_rounded,
                  label: tr('卸载'),
                  tone: _ModuleTone.danger,
                  iconOnly: true,
                  onPressed: onUninstall,
                ),
              ] else
                _ModuleAction(
                  icon: Icons.delete_outline_rounded,
                  label: tr('卸载'),
                  tone: _ModuleTone.danger,
                  onPressed: onUninstall,
                ),
            ],
    );
    return _ModuleFrame(
      selected: selected,
      opacity: television && !enabled ? .4 : 1,
      child: card,
    );
  }
}

class _InstalledTile extends StatelessWidget {
  const _InstalledTile({
    required this.module,
    required this.update,
    required this.health,
    required this.selected,
    required this.onSelect,
    required this.enabled,
    required this.onToggle,
    required this.admin,
    required this.onDetails,
    required this.onUpdate,
    required this.onUninstall,
    required this.onGroup,
    this.onDetect,
    required this.onDebug,
    this.onEdit,
  });
  final SourceModule module;
  final ModuleIndexEntry? update;
  final ModuleHealth? health;
  final bool? selected;
  final ValueChanged<bool?>? onSelect;
  final bool enabled;
  final ValueChanged<bool>? onToggle;
  final bool admin;
  final VoidCallback onDetails;
  final VoidCallback? onUpdate;
  final VoidCallback? onUninstall;
  final VoidCallback onGroup;
  final VoidCallback? onDetect;
  final VoidCallback onDebug;
  final VoidCallback? onEdit;

  PopupMenuItem<_TileAction> _item(
    _TileAction action,
    IconData icon,
    String label, {
    bool available = true,
  }) => PopupMenuItem(
    value: action,
    enabled: available,
    child: Builder(
      builder: (context) {
        final theme = Theme.of(context);
        final color = !OperationSkin.isIsle(theme)
            ? null
            : !available
            ? theme.disabledColor
            : switch (action) {
                _TileAction.update => theme.colorScheme.primary,
                _TileAction.uninstall => theme.colorScheme.error,
                _ => theme.colorScheme.onSurface,
              };
        return Row(
          spacing: 12,
          children: [
            Icon(icon, size: 20, color: color),
            Flexible(
              child: Text(label, style: TextStyle(color: color)),
            ),
          ],
        );
      },
    ),
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    final meta = theme.textTheme.bodySmall?.copyWith(
      color: colors.onSurfaceVariant,
      height: 1.3,
    );
    final version = module.version.isEmpty ? tr('未标注') : module.version;
    final description = module.error.isNotEmpty
        ? localizeNativeMessage(module.error)
        : module.description;
    final descriptionStyle = module.error.isNotEmpty
        ? meta?.copyWith(color: colors.error)
        : meta;
    final metaLine = Text.rich(
      TextSpan(
        children: [
          if (isle && !enabled)
            TextSpan(
              text: '${tr('已停用')} · ',
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          TextSpan(text: '${tr('版本')} $version · ${tr('标识')} ${module.id}'),
          if (update case final update?)
            TextSpan(
              text: ' · ${tr('可更新到 {0}', [update.version])}',
              style: TextStyle(color: colors.primary),
            ),
        ],
      ),
      maxLines: isle ? 2 : 1,
      overflow: TextOverflow.ellipsis,
      style: meta,
    );
    final login = _moduleLoginButton(
      context,
      module,
      admin: admin,
      style: _cardButton(colors),
    );
    final card = GroupCard(
      children: [
        InkWell(
          onTap: selected == null
              ? onDetails
              : onSelect == null
              ? null
              : () => onSelect!(!(selected ?? false)),
          child: Padding(
            padding: EdgeInsets.fromLTRB(14, 10, isle ? 10 : 4, 10),
            child: SourceActionRow(
              stackBelow: login == null ? 220 : 350,
              details: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  DefaultTextStyle.merge(
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontSize: isle ? 16 : 15,
                      fontWeight: FontWeight.w600,
                      color: isle && !enabled ? colors.onSurfaceVariant : null,
                    ),
                    child: _ModuleTitle(
                      module.name,
                      adult: module.adult,
                      healthIndicator: ModuleHealthIndicator(
                        health: health,
                        showLabel: true,
                      ),
                    ),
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
              actions: [
                ?login,
                if (selected case final checked?)
                  SizedBox.square(
                    dimension: 48,
                    child: Checkbox(
                      value: checked,
                      onChanged: onSelect,
                      semanticLabel: module.name,
                    ),
                  )
                else
                  PopupMenuButton<_TileAction>(
                    tooltip: tr('更多'),
                    icon: const Icon(Icons.more_vert_rounded),
                    onSelected: (action) {
                      switch (action) {
                        case _TileAction.update:
                          onUpdate?.call();
                        case _TileAction.toggle:
                          onToggle?.call(!enabled);
                        case _TileAction.group:
                          onGroup();
                        case _TileAction.detect:
                          onDetect?.call();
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
                        _item(
                          _TileAction.update,
                          Icons.cloud_upload_outlined,
                          tr('更新'),
                          available: onUpdate != null,
                        ),
                      _item(
                        _TileAction.toggle,
                        enabled
                            ? Icons.block_rounded
                            : Icons.check_circle_outline_rounded,
                        enabled ? tr('禁用') : tr('启用'),
                        available: onToggle != null,
                      ),
                      if (onEdit != null)
                        _item(_TileAction.edit, Icons.edit_outlined, tr('编辑')),
                      _item(_TileAction.group, Icons.folder_outlined, tr('分组')),
                      if (onDetect != null)
                        _item(
                          _TileAction.detect,
                          Icons.monitor_heart_outlined,
                          tr('检测'),
                        ),
                      _item(
                        _TileAction.debug,
                        Icons.bug_report_outlined,
                        tr('调试'),
                      ),
                      _item(
                        _TileAction.uninstall,
                        Icons.delete_outline_rounded,
                        tr('卸载'),
                        available: onUninstall != null,
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ],
    );
    return _ModuleFrame(
      selected: selected,
      opacity: enabled ? 1 : .45,
      child: card,
    );
  }
}

class _IndexCard extends StatelessWidget {
  const _IndexCard({
    required this.entry,
    required this.records,
    required this.onInstall,
    this.selected,
    this.onSelect,
  });
  final ModuleIndexEntry entry;
  final String? records;
  final VoidCallback? onInstall;
  final bool? selected;
  final ValueChanged<bool?>? onSelect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    final meta = theme.textTheme.bodySmall?.copyWith(
      color: colors.onSurfaceVariant,
      height: 1.3,
    );
    final version = entry.version.isEmpty ? tr('未标注') : entry.version;
    final metaLine = Text.rich(
      TextSpan(
        children: [
          TextSpan(text: '${tr('版本')} $version · ${tr('标识')} ${entry.id}'),
          if (records != null)
            TextSpan(
              text: ' · ${tr('待恢复：{0}', [records])}',
              style: TextStyle(color: colors.primary),
            ),
        ],
      ),
      maxLines: isle ? 2 : 1,
      overflow: TextOverflow.ellipsis,
      style: meta,
    );
    return _ModuleFrame(
      selected: selected,
      child: GroupCard(
        children: [
          InkWell(
            onTap: selected == null
                ? null
                : onSelect == null
                ? null
                : () => onSelect!(!(selected ?? false)),
            child: Padding(
              padding: EdgeInsets.fromLTRB(14, 10, isle ? 10 : 4, 10),
              child: SourceActionRow(
                stackBelow: selected == null ? 250 : 200,
                details: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    DefaultTextStyle.merge(
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontSize: isle ? 16 : 15,
                        fontWeight: FontWeight.w600,
                      ),
                      child: _ModuleTitle(entry.name, adult: entry.adult),
                    ),
                    const SizedBox(height: 2),
                    metaLine,
                    if (entry.description.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        entry.description,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: meta,
                      ),
                    ],
                  ],
                ),
                actions: [
                  if (selected case final checked?)
                    SizedBox.square(
                      dimension: 48,
                      child: Checkbox(
                        value: checked,
                        onChanged: onSelect,
                        semanticLabel: entry.name,
                      ),
                    )
                  else
                    _ModuleAction(
                      icon: Icons.download_rounded,
                      label: tr('安装'),
                      tone: _ModuleTone.install,
                      onPressed: onInstall,
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ModuleTitle extends StatelessWidget {
  const _ModuleTitle(this.text, {required this.adult, this.healthIndicator});
  final String text;
  final bool adult;
  final Widget? healthIndicator;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    if (!isle && !adult && healthIndicator == null) return Text(text);
    final name = Text(text, maxLines: 1, overflow: TextOverflow.ellipsis);
    final badges = [
      ?healthIndicator,
      if (adult)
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
    ];
    if (isle) {
      return Wrap(
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [name, ...badges],
      );
    }
    return Row(
      spacing: 8,
      children: [
        Flexible(child: name),
        ...badges,
      ],
    );
  }
}

List<(String, String, int, bool, bool)> _moduleFacts(
  SourceModule module, {
  required bool install,
}) {
  final version = module.version.isEmpty ? tr('未标注') : module.version;
  final dynamicHosts = module.dynamicHosts;
  return [
    (
      tr('版本'),
      install && module.installed
          ? '${module.previous.isEmpty ? tr('未标注') : module.previous} → $version'
          : version,
      1,
      false,
      false,
    ),
    (tr('标识'), module.id, 1, false, false),
    (tr('内容分级'), module.adult ? tr('限制级') : tr('非限制级'), 1, false, false),
    (
      tr('可访问的域名'),
      module.hosts.isEmpty ? tr('无') : module.hosts.join('\n'),
      1,
      false,
      true,
    ),
    if (dynamicHosts != null)
      (
        tr('动态域名'),
        describeDynamicHostPolicy(module),
        3,
        isDynamicHostWarning(module),
        false,
      ),
    if (!install && dynamicHosts != null)
      (
        tr('当前动态域名'),
        dynamicHosts.active.isEmpty
            ? tr('尚未获取')
            : dynamicHosts.active.join('\n'),
        1,
        false,
        true,
      ),
    (
      tr('提供的功能'),
      [
        tr('目录、详情和播放'),
        for (final name in module.capabilities)
          moduleCapabilityNames[name] ?? name,
      ].join(tr('、')),
      2,
      false,
      false,
    ),
  ];
}

class _ModuleFact extends StatelessWidget {
  const _ModuleFact(this.title, this.body, {this.warning = false});
  final String title;
  final String body;
  final bool warning;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [
        Text(title, style: Theme.of(context).textTheme.labelLarge),
        Text(
          body,
          style: warning
              ? TextStyle(color: Theme.of(context).colorScheme.error)
              : null,
        ),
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
    final theme = Theme.of(context);
    final label = theme.textTheme.labelLarge;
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
                  for (final (title, body, lines, warning, list) in facts)
                    TableRow(
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(right: 24, bottom: 12),
                          child: Text(title, style: label),
                        ),
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: DefaultTextStyle.merge(
                            style: warning
                                ? TextStyle(color: theme.colorScheme.error)
                                : null,
                            child: _FoldedText(
                              body,
                              maxLines: lines,
                              list: list && body.contains('\n'),
                            ),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            )
          else
            for (final (title, body, _, warning, _) in facts)
              _ModuleFact(title, body, warning: warning),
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

class _ModuleDialog extends StatefulWidget {
  const _ModuleDialog({
    required this.module,
    required this.install,
    this.canAuthorize = false,
  });
  final SourceModule module;
  final bool install;
  final bool canAuthorize;

  @override
  State<_ModuleDialog> createState() => _ModuleDialogState();
}

class _ModuleDialogState extends State<_ModuleDialog> {
  var _allowSiteRecovery = false;

  SourceModule get module => widget.module;
  bool get install => widget.install;

  @override
  Widget build(BuildContext context) => SourceDialog(
    title: Text(
      !install
          ? module.name
          : module.installed
          ? tr('更新 {0}？', [module.name])
          : tr('安装 {0}？', [module.name]),
    ),
    content: _ModuleDetails(
      module: module,
      install: install,
      notes: [
        if (install && widget.canAuthorize)
          if (module.autoSiteRecovery case final recovery?) ...[
            Text(recovery.disclosure),
            if (recovery.pinned)
              Text(tr('域名已手动固定。请先在「换源」中恢复默认域名，再开启自动换址。'))
            else
              FocusRing(
                radius: 12,
                child: CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: Text(tr('允许自动换址')),
                  value: _allowSiteRecovery,
                  onChanged: (value) =>
                      setState(() => _allowSiteRecovery = value == true),
                ),
              ),
          ],
      ],
    ),
    actions: [
      if (install) ...[
        FocusRing(
          radius: 20,
          child: TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context),
            child: Text(tr('取消')),
          ),
        ),
        FocusRing(
          radius: 20,
          child: FilledButton(
            onPressed: () => Navigator.pop(
              context,
              _allowSiteRecovery
                  ? _InstallChoice.installWithRecovery
                  : _InstallChoice.install,
            ),
            child: Text(module.installed ? tr('更新') : tr('安装')),
          ),
        ),
      ] else
        FocusRing(
          radius: 20,
          child: TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context),
            child: Text(MaterialLocalizations.of(context).closeButtonLabel),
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
    this.onDetect,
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
  final VoidCallback? onDetect;
  final VoidCallback onDebug;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final toggle = onToggle;
    return SourceDialog(
      title: Text(module.name, maxLines: 2, overflow: TextOverflow.ellipsis),
      content: _ModuleDetails(
        module: module,
        install: false,
        notes: [
          if (module.error.isNotEmpty)
            Text(
              localizeNativeMessage(module.error),
              style: TextStyle(color: colors.error),
            ),
          if (update case final update?)
            Text(
              tr('可更新到 {0}', [update.version]),
              style: TextStyle(color: colors.primary),
            ),
        ],
      ),
      actions: [
        Wrap(
          alignment: WrapAlignment.end,
          spacing: 8,
          runSpacing: 8,
          children: [
            ?_moduleLoginButton(context, module, admin: admin),
            if (update != null)
              _ModuleAction(
                inDialog: true,
                onPressed: onUpdate,
                icon: Icons.cloud_upload_outlined,
                label: tr('更新'),
                tone: _ModuleTone.update,
              ),
            _ModuleAction(
              inDialog: true,
              onPressed: onGroup,
              icon: Icons.folder_outlined,
              label: tr('分组'),
              tone: _ModuleTone.neutral,
            ),
            if (onDetect != null)
              _ModuleAction(
                inDialog: true,
                onPressed: onDetect,
                icon: Icons.monitor_heart_outlined,
                label: tr('检测'),
                tone: _ModuleTone.neutral,
              ),
            _ModuleAction(
              inDialog: true,
              onPressed: onDebug,
              icon: Icons.bug_report_outlined,
              label: tr('调试'),
              tone: _ModuleTone.neutral,
            ),
            _ModuleAction(
              inDialog: true,
              autofocus: toggle == null,
              onPressed: onUninstall,
              icon: Icons.delete_outline_rounded,
              label: tr('卸载'),
              tone: _ModuleTone.danger,
            ),
            _ModuleAction(
              inDialog: true,
              autofocus: toggle != null,
              onPressed: toggle == null ? null : () => toggle(!enabled),
              icon: enabled
                  ? Icons.block_rounded
                  : Icons.check_circle_outline_rounded,
              label: enabled ? tr('禁用') : tr('启用'),
              tone: _ModuleTone.neutral,
            ),
            if (onEdit != null)
              _ModuleAction(
                inDialog: true,
                onPressed: onEdit,
                icon: Icons.edit_outlined,
                label: tr('编辑'),
                tone: _ModuleTone.neutral,
              ),
          ],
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
  Widget build(BuildContext context) => SourceDialog(
    scrollable: true,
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
  final String? current;

  @override
  Widget build(BuildContext context) => SimpleDialog(
    title: Text(tr('归入分组')),
    children: [
      for (final group in groups)
        SourceGroupOption(
          label: group,
          selected: current == group,
          onPressed: () => Navigator.pop(context, group),
        ),
      SourceGroupOption(
        label: tr(_ungrouped),
        selected: current == '',
        onPressed: () => Navigator.pop(context, ''),
      ),
    ],
  );
}

class _Note extends StatelessWidget {
  const _Note(this.text, {this.error = false});
  final String text;
  final bool error;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Text(
      text,
      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
        color: error && OperationSkin.isIsle(Theme.of(context))
            ? Theme.of(context).colorScheme.error
            : Theme.of(context).colorScheme.onSurfaceVariant,
        height: 1.6,
      ),
    ),
  );
}
