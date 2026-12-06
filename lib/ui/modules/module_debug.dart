import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core_bridge.dart';
import '../../models.dart';
import '../../source_modules.dart';
import '../app_scope.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/group_card.dart';
import '../widgets/status_view.dart';

class ModuleDebugPage extends StatefulWidget {
  const ModuleDebugPage({super.key, this.moduleId});

  final String? moduleId;

  @override
  State<ModuleDebugPage> createState() => _ModuleDebugPageState();
}

class _DebugLog {
  _DebugLog({
    required this.time,
    required this.step,
    required this.elapsed,
    required this.message,
    this.error = false,
  });
  final String time;
  final String step;
  final int elapsed;
  final String message;
  final bool error;
}

class _ModuleDebugPageState extends State<ModuleDebugPage> {
  AppRepository get _repository => AppScope.of(context).repository;

  List<SourceModule>? _modules;
  String? _selectedId;
  List<CatalogCategory> _categories = const [];
  bool _showCategories = false;
  String? _categoryId;
  CatalogPage? _listPage;
  DramaDetail? _detail;
  PlaybackPlan? _playback;
  final _searchController = TextEditingController();
  final _logs = <_DebugLog>[];
  Map<String, dynamic> _diagnostics = const {};
  Timer? _diagnosticTimer;
  bool _refreshingDiagnostics = false;
  bool _onlyErrors = false;
  var _busy = false;

  @override
  void initState() {
    super.initState();
    _selectedId = widget.moduleId;
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadModules());
  }

  @override
  void dispose() {
    _diagnosticTimer?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  String _clock(DateTime time) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
  }

  void _append(String step, String message, {bool error = false}) {
    setState(() {
      _logs.insert(
        0,
        _DebugLog(
          time: _clock(DateTime.now()),
          step: step,
          elapsed: 0,
          message: message,
          error: error,
        ),
      );
    });
  }

  Future<void> _run(String step, Future<String> Function() task) async {
    final started = DateTime.now();
    setState(() => _busy = true);
    String message;
    var error = false;
    final source = _selectedId;
    final repository = _repository;
    if (source != null) {
      try {
        await repository.moduleDiagnostics(source, command: 'start');
      } catch (_) {}
      if (!mounted) return;
      _diagnosticTimer = Timer.periodic(const Duration(seconds: 2), (_) {
        unawaited(_refreshDiagnostics());
      });
    }
    try {
      message = await task();
    } catch (failure) {
      message = failure is AppFailure
          ? failure.message
          : '${failure.runtimeType}: $failure';
      error = true;
    }
    _diagnosticTimer?.cancel();
    if (source != null) {
      try {
        await repository.moduleDiagnostics(source, command: 'stop');
      } catch (_) {}
    }
    if (!mounted) return;
    unawaited(_refreshDiagnostics());
    setState(() {
      _busy = false;
      _logs.insert(
        0,
        _DebugLog(
          time: _clock(started),
          step: step,
          elapsed: DateTime.now().difference(started).inMilliseconds,
          message: message,
          error: error,
        ),
      );
    });
  }

  Future<void> _refreshDiagnostics({String command = ''}) async {
    final source = _selectedId;
    if (source == null || (_refreshingDiagnostics && command.isEmpty)) return;
    _refreshingDiagnostics = true;
    try {
      final data = await _repository.moduleDiagnostics(
        source,
        command: command,
      );
      if (mounted && _selectedId == source) setState(() => _diagnostics = data);
    } catch (error) {
      if (mounted && command.isNotEmpty) _append('模块状态', '$error', error: true);
    } finally {
      _refreshingDiagnostics = false;
    }
  }

  Future<void> _clearState() async {
    if (!_ensureSource()) return;
    final source = _selectedId;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清空模块状态'),
        content: const Text('清除当前模块保存的状态和临时缓存。模块保存的登录状态可能需要重新登录。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (mounted && confirm == true && source == _selectedId) {
      await _refreshDiagnostics(command: 'clearState');
    }
  }

  Future<void> _comparePages() {
    if (!_ensureSource()) return Future.value();
    final source = _selectedId!;
    return _run('分页对比', () async {
      final category = _categoryId ?? '';
      final first = await _repository.catalog(
        source,
        page: 1,
        category: category,
        force: true,
      );
      if (first.items.isEmpty) return '第 1 页没有结果';
      final second = await _repository.catalog(
        source,
        page: 2,
        category: category,
        force: true,
      );
      if (second.items.isEmpty) return '第 2 页没有结果';
      if (first.items.first.id == second.items.first.id) {
        return '两页首条 ID 相同，分页可能失效（${first.items.first.id}）';
      }
      return '两页首条 ID 不同（${first.items.first.id} / ${second.items.first.id}）';
    });
  }

  bool _ensureSource() {
    if (_selectedId != null) return true;
    _append('提示', '请先选择模块', error: true);
    return false;
  }

  Future<void> _loadModules() => _run('加载模块', () async {
    final modules = await _repository.modules();
    _modules = modules;
    if (_selectedId == null ||
        !modules.any((module) => module.id == _selectedId)) {
      _selectedId = modules.isEmpty ? null : modules.first.id;
    }
    _categories = const [];
    _showCategories = false;
    _categoryId = null;
    _listPage = null;
    _detail = null;
    _playback = null;
    return '模块 ${modules.length} 个';
  });

  Future<void> _testCategories() {
    if (!_ensureSource()) return Future.value();
    if (_categories.isNotEmpty) {
      setState(() => _showCategories = !_showCategories);
      return Future.value();
    }
    final source = _selectedId!;
    return _run('测试分类', () async {
      final categories = await _repository.categories(source, force: false);
      _categories = categories;
      _showCategories = true;
      _categoryId = categories.isEmpty ? null : categories.first.id;
      final names = categories.map((category) => category.name).join('、');
      return '分类 ${categories.length} 个：$names';
    });
  }

  Future<void> _testCatalog() {
    if (!_ensureSource()) return Future.value();
    final source = _selectedId!;
    return _run('测试列表', () async {
      final page = await _repository.catalog(
        source,
        page: 1,
        category: _categoryId ?? '',
        force: true,
      );
      _listPage = page;
      _detail = null;
      _playback = null;
      final first = page.items.isEmpty ? null : page.items.first;
      final head = first == null
          ? ''
          : '，第一条《${first.title}》封面 ${first.cover} 集数 ${first.episodes}';
      return '条数 ${page.items.length}$head';
    });
  }

  Future<void> _testSearch() {
    if (!_ensureSource()) return Future.value();
    final source = _selectedId!;
    return _run('测试搜索', () async {
      final query = _searchController.text.trim();
      final page = await _repository.catalog(
        source,
        page: 1,
        query: query,
        force: false,
      );
      _listPage = page;
      _detail = null;
      _playback = null;
      final first = page.items.isEmpty ? null : page.items.first;
      final head = first == null
          ? ''
          : '，第一条《${first.title}》简介 ${first.description}';
      return '关键词「$query」条数 ${page.items.length}$head';
    });
  }

  Future<void> _testDetail(Drama drama) => _run('测试详情', () async {
    final detail = await _repository.detail(drama);
    _detail = detail;
    _playback = null;
    final titles = detail.episodes
        .take(3)
        .map((episode) => episode.label)
        .join('、');
    final more = detail.episodes.length > 3 ? '…' : '';
    return '《${detail.drama.title}》分集 ${detail.episodes.length}，前几集：$titles$more';
  });

  Future<void> _testResolve(Episode episode) {
    final detail = _detail;
    if (detail == null) {
      _append('测试取流', '请先测试详情获得分集', error: true);
      return Future.value();
    }
    return _run('测试取流', () async {
      final plan = await _repository.resolve(detail.drama, episode);
      _playback = plan;
      final quality = plan.qualities.isEmpty
          ? '${plan.quality}'
          : '${plan.quality}（可选 ${plan.qualities.join('/')}）';
      return '第 ${episode.number} 集画质 $quality';
    });
  }

  Future<void> _testResolveFirst() {
    final detail = _detail;
    if (detail == null || detail.episodes.isEmpty) {
      _append('测试取流', '请先测试详情获得分集', error: true);
      return Future.value();
    }
    return _testResolve(detail.episodes.first);
  }

  Future<void> _copyUrl() async {
    final plan = _playback;
    if (plan == null) return;
    await Clipboard.setData(ClipboardData(text: plan.url));
    if (mounted) {
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(const SnackBar(content: Text('播放地址已复制')));
    }
  }

  Widget _moduleCard() {
    final modules = _modules ?? const <SourceModule>[];
    final selected = _selectedId;
    return GroupCard(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
          child: Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<String>(
                  key: ValueKey('module-$selected'),
                  initialValue: selected,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: '模块',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  hint: const Text('加载中…'),
                  items: [
                    for (final module in modules)
                      DropdownMenuItem(
                        value: module.id,
                        child: Text(
                          '${module.name} · ${module.id}',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: _busy
                      ? null
                      : (value) {
                          if (value == null) return;
                          setState(() {
                            _selectedId = value;
                            _diagnostics = const {};
                            _categories = const [];
                            _showCategories = false;
                            _categoryId = null;
                            _listPage = null;
                            _detail = null;
                            _playback = null;
                          });
                          unawaited(_refreshDiagnostics());
                        },
                ),
              ),
              FocusRing(
                radius: 20,
                child: IconButton.filledTonal(
                  tooltip: '刷新模块',
                  onPressed: _busy ? null : _loadModules,
                  icon: const Icon(Icons.refresh_rounded),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _categoryCard() {
    final categories = _categories;
    if (categories.isEmpty) return const SizedBox.shrink();
    return GroupCard(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
          child: Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<String>(
                  key: ValueKey('category-$_selectedId-$_categoryId'),
                  initialValue: _categoryId,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: '分类',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: [
                    for (final category in categories)
                      DropdownMenuItem(
                        value: category.id,
                        child: Text(
                          category.name,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: _busy
                      ? null
                      : (value) => setState(() => _categoryId = value),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _stepButton(
    String label,
    IconData icon,
    Future<void> Function() onPressed,
  ) => FocusRing(
    radius: 20,
    child: FilledButton.tonalIcon(
      onPressed: _busy ? null : onPressed,
      icon: Icon(icon),
      label: Text(label),
    ),
  );

  Widget _stepsCard() {
    final enabled = _selectedId != null && !_busy;
    return GroupCard(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _stepButton(
                    _showCategories
                        ? '收起分类'
                        : _categories.isEmpty
                        ? '测试分类'
                        : '展开分类',
                    Icons.category_outlined,
                    () => _testCategories(),
                  ),
                  _stepButton(
                    '测试列表',
                    Icons.view_list_outlined,
                    () => _testCatalog(),
                  ),
                  _stepButton(
                    '对比第 2 页',
                    Icons.compare_arrows_rounded,
                    _comparePages,
                  ),
                  _stepButton(
                    '测试取流（第一集）',
                    Icons.play_arrow_outlined,
                    () => _testResolveFirst(),
                  ),
                ],
              ),
              Row(
                children: [
                  Expanded(
                    child: FormTextField(
                      controller: _searchController,
                      decoration: const InputDecoration(
                        hintText: '输入搜索关键词',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      enabled: enabled,
                    ),
                  ),
                  const SizedBox(width: 8),
                  _stepButton(
                    '测试搜索',
                    Icons.search_rounded,
                    () => _testSearch(),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _resultCard() {
    final listPage = _listPage;
    final detail = _detail;
    final playback = _playback;
    final children = <Widget>[];
    final titleStyle = Theme.of(context).textTheme.titleSmall;
    if (listPage != null) {
      children.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 4,
            children: [
              Text('列表 / 搜索（${listPage.items.length} 条）', style: titleStyle),
              if (listPage.items.isEmpty)
                const Text('没有结果')
              else
                for (final drama in listPage.items)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(drama.title),
                    subtitle: Text('集数 ${drama.episodes} · ${drama.sourceId}'),
                    onTap: _busy ? null : () => _testDetail(drama),
                  ),
            ],
          ),
        ),
      );
    }
    if (detail != null) {
      children.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              Text(
                '详情：分集 ${detail.episodes.length}，点击分集测试取流',
                style: titleStyle,
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final episode in detail.episodes.take(12))
                    ActionChip(
                      label: Text(episode.label),
                      onPressed: _busy ? null : () => _testResolve(episode),
                    ),
                ],
              ),
              if (detail.episodes.length > 12)
                Text('共 ${detail.episodes.length} 集，仅显示前 12 集'),
            ],
          ),
        ),
      );
    }
    if (playback != null) {
      children.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 4,
            children: [
              Text('取流结果', style: titleStyle),
              Text(
                '画质 ${playback.quality}'
                '${playback.qualities.isEmpty ? '' : ' · 可选 ${playback.qualities.join('/')}'}'
                '${playback.local ? ' · 本地' : ''}',
              ),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: SelectableText(
                      playback.url,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '复制播放地址',
                    onPressed: _copyUrl,
                    icon: const Icon(Icons.copy_rounded),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }
    if (children.isEmpty) return const SizedBox.shrink();
    return GroupCard(children: children);
  }

  void _showLogDetail(_DebugLog log) {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          log.elapsed > 0 ? '${log.step} · ${log.elapsed}ms' : log.step,
        ),
        content: SingleChildScrollView(
          child: SelectableText(
            log.message,
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: 13,
              color: log.error
                  ? Theme.of(context).colorScheme.error
                  : Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ),
        actions: [
          TextButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: log.message));
              if (context.mounted) Navigator.pop(context);
            },
            icon: const Icon(Icons.copy_rounded, size: 18),
            label: const Text('复制'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Widget _runtimeCard() {
    final module = _modules
        ?.where((module) => module.id == _selectedId)
        .firstOrNull;
    final events = (_diagnostics['items'] as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .where((event) => !_onlyErrors || event['level'] == 'error')
        .toList();
    final preview = _diagnostics['preview'] as String? ?? '';
    final saved = (_diagnostics['saved'] as List? ?? const []).join('、');
    final cached = (_diagnostics['cached'] as List? ?? const []).join('、');
    return GroupCard(
      children: [
        if (module != null)
          ExpansionTile(
            title: const Text('模块信息与状态'),
            subtitle: Text('${module.id} · ${module.version}'),
            children: [
              ListTile(
                subtitle: SelectableText(
                  [
                    '能力 ${module.capabilities.isEmpty ? '无' : module.capabilities.join('、')}',
                    '域名 ${module.hosts.length} 个',
                    if (module.baseUrl.isNotEmpty) '基址 ${module.baseUrl}',
                    '持久状态 ${saved.isEmpty ? '无' : saved}',
                    '内存缓存 ${cached.isEmpty ? '无' : cached}',
                  ].join('\n'),
                  maxLines: 6,
                ),
                trailing: IconButton(
                  tooltip: '清空模块状态',
                  onPressed: _busy ? null : _clearState,
                  icon: const Icon(Icons.delete_outline),
                ),
              ),
            ],
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: Row(
            children: [
              FilterChip(
                label: const Text('仅看失败'),
                selected: _onlyErrors,
                onSelected: (selected) =>
                    setState(() => _onlyErrors = selected),
              ),
              const Spacer(),
              IconButton(
                tooltip: '刷新运行日志',
                onPressed: _refreshingDiagnostics ? null : _refreshDiagnostics,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
        ),
        Expanded(
          child: events.isEmpty
              ? Center(
                  child: Text(_onlyErrors ? '暂无失败记录' : '运行模块测试后显示宿主请求和模块日志'),
                )
              : ListView.builder(
                  reverse: true,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  itemCount: events.length,
                  itemBuilder: (context, index) {
                    final event = events[events.length - 1 - index];
                    final time = DateTime.tryParse(
                      event['time'] as String? ?? '',
                    );
                    final flags = [
                      if (event['blocked'] == true) 'blocked',
                      if (event['oversized'] == true) 'oversized',
                      if (event['backoff'] == true) 'backoff',
                    ];
                    final text =
                        [
                              if (time != null) '[${_clock(time.toLocal())}]',
                              event['host'],
                              event['message'],
                              if (event['httpStatus'] != null)
                                'HTTP ${event['httpStatus']}',
                              event['code'],
                              event['client'],
                              event['protocol'],
                              event['responseType'],
                              if (event['elapsedMs'] != null)
                                '${event['elapsedMs']} ms',
                              ...flags,
                            ]
                            .whereType<String>()
                            .where((word) => word.isNotEmpty)
                            .join(' ');
                    final log = _DebugLog(
                      time: time == null ? '' : _clock(time.toLocal()),
                      step: event['event'] as String? ?? '',
                      elapsed: event['elapsedMs'] as int? ?? 0,
                      message: text,
                      error: event['level'] == 'error',
                    );
                    return ListTile(
                      dense: true,
                      title: Text(
                        text,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () => _showLogDetail(log),
                    );
                  },
                ),
        ),
        if (preview.isNotEmpty)
          ListTile(
            dense: true,
            title: const Text('最近失败响应摘要'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => _showLogDetail(
              _DebugLog(
                time: '',
                step: '最近失败响应摘要',
                elapsed: 0,
                message: preview,
                error: true,
              ),
            ),
          ),
      ],
    );
  }

  Widget _logCard() {
    final colors = Theme.of(context).colorScheme;
    return GroupCard(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '执行日志',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
              TextButton.icon(
                onPressed: _logs.isEmpty
                    ? null
                    : () => setState(() => _logs.clear()),
                icon: const Icon(Icons.delete_outline_rounded, size: 18),
                label: const Text('清空'),
              ),
            ],
          ),
        ),
        Expanded(
          child: _logs.isEmpty
              ? const StatusView(
                  title: '暂无日志',
                  icon: Icons.receipt_long_outlined,
                )
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                  itemCount: _logs.length,
                  itemBuilder: (context, index) {
                    final log = _logs[index];
                    final text =
                        '[${log.time}] ${log.step} ${log.elapsed}ms ${log.message}';
                    return InkWell(
                      onTap: () => _showLogDetail(log),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Text(
                          text,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 12,
                            color: log.error
                                ? colors.error
                                : colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _testPanel() => ListView(
    key: const PageStorageKey('module-debug-tests'),
    padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
    children: [
      _stepsCard(),
      if (_showCategories && _categories.isNotEmpty) ...[
        const SizedBox(height: 8),
        _categoryCard(),
      ],
      if (_listPage != null || _detail != null || _playback != null) ...[
        const SizedBox(height: 8),
        _resultCard(),
      ],
    ],
  );

  @override
  Widget build(BuildContext context) => DefaultTabController(
    length: 3,
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 960),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: _moduleCard(),
            ),
            const TabBar(
              tabs: [
                Tab(text: '测试'),
                Tab(text: '运行日志'),
                Tab(text: '执行日志'),
              ],
            ),
            if (_busy) const LinearProgressIndicator(),
            Expanded(
              child: TabBarView(
                children: [
                  _testPanel(),
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: _runtimeCard(),
                  ),
                  Padding(padding: const EdgeInsets.all(12), child: _logCard()),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
