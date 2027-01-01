import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../models.dart';
import '../../module_debug_session.dart';
import '../../source_modules.dart';
import '../app_scope.dart';
import '../player/episode_grid.dart';
import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/group_card.dart';
import 'module_debug_logs.dart';

class ModuleDebugPage extends StatefulWidget {
  const ModuleDebugPage({super.key, this.moduleId});

  final String? moduleId;

  @override
  State<ModuleDebugPage> createState() => _ModuleDebugPageState();
}

class _ModuleDebugPageState extends State<ModuleDebugPage> {
  final _search = TextEditingController();
  List<SourceModule> _modules = const [];
  ModuleDebugSession? _session;
  bool _loading = true;
  String _error = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_loadModules());
    });
  }

  @override
  void dispose() {
    _session?.dispose();
    _search.dispose();
    super.dispose();
  }

  Future<void> _loadModules() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final modules = await AppScope.of(context).repository.modules();
      if (!mounted) return;
      final id = _session?.source ?? widget.moduleId;
      _modules = {
        for (final module in modules) module.id: module,
      }.values.toList();
      final selected = _modules.where((m) => m.id == id).firstOrNull;
      _select(
        selected ?? _modules.firstOrNull,
        live: selected != null && selected.capabilities.contains('live')
            ? _session?.live
            : null,
      );
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _select(SourceModule? module, {bool? live}) {
    _session?.dispose();
    _search.clear();
    final next = module == null
        ? null
        : ModuleDebugSession(
            AppScope.of(context).repository,
            module,
            live: live,
          );
    setState(() {
      _error = '';
      _session = next;
    });
    if (next != null) unawaited(next.refreshDiagnostics());
  }

  Widget _moduleCard(ModuleDebugSession? session) {
    final enabled = !_loading && session?.busy != true;
    final isle = OperationSkin.isIsle(Theme.of(context));
    return GroupCard(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
          child: Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<String>(
                  key: ValueKey(session?.source),
                  initialValue: session?.source,
                  isExpanded: true,
                  decoration: _field(tr('模块')),
                  hint: Text(_loading ? tr('加载中…') : tr('暂无模块')),
                  items: [
                    for (final module in _modules)
                      DropdownMenuItem(
                        value: module.id,
                        child: Text(
                          '${module.name} · ${module.id} ${module.version}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: !enabled
                      ? null
                      : (value) {
                          if (value != null && value != session?.source) {
                            _select(
                              _modules.firstWhere((item) => item.id == value),
                            );
                          }
                        },
                ),
              ),
              if (session != null)
                IconButton(
                  tooltip: tr('模块信息与状态'),
                  icon: const Icon(Icons.info_outline_rounded),
                  onPressed: () => showModuleInfo(context, session),
                ),
              FocusRing(
                radius: 18,
                child: IconButton(
                  tooltip: tr('刷新模块'),
                  onPressed: enabled ? _loadModules : null,
                  icon: const Icon(Icons.refresh_rounded),
                  visualDensity: isle ? null : VisualDensity.compact,
                  constraints: isle
                      ? null
                      : const BoxConstraints.tightFor(width: 40, height: 40),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final session = _session;
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final content = Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1200),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
          child: session == null || _error.isNotEmpty
              ? Column(
                  children: [
                    _moduleCard(session),
                    if (_loading) const LinearProgressIndicator(),
                    Expanded(
                      child: Center(
                        child: Text(
                          _error.isNotEmpty
                              ? _error
                              : _loading
                              ? tr('加载中…')
                              : tr('暂无模块'),
                          style: isle && _error.isNotEmpty
                              ? TextStyle(color: theme.colorScheme.error)
                              : null,
                        ),
                      ),
                    ),
                  ],
                )
              : ListenableBuilder(
                  key: ObjectKey(session),
                  listenable: session,
                  builder: (context, _) => Column(
                    children: [
                      _moduleCard(session),
                      SizedBox(
                        height: 4,
                        child: session.busy || _loading
                            ? const LinearProgressIndicator()
                            : null,
                      ),
                      Expanded(
                        child: IgnorePointer(
                          ignoring: _loading,
                          child: _workspace(session),
                        ),
                      ),
                    ],
                  ),
                ),
        ),
      ),
    );
    return ColoredBox(
      color: isle
          ? theme.colorScheme.surfaceContainerLowest
          : Colors.transparent,
      child: content,
    );
  }

  Widget _workspace(ModuleDebugSession session) => LayoutBuilder(
    builder: (context, box) {
      final wide = box.maxWidth >= 724;
      return DefaultTabController(
        key: ValueKey(wide),
        length: wide ? 3 : 4,
        child: Builder(
          builder: (context) {
            final tabs = DefaultTabController.of(context);
            final tests = _tests(session, tabs, wide);
            final pages = Column(
              children: [
                TabBar(
                  labelPadding: const EdgeInsets.symmetric(horizontal: 3),
                  tabs: [
                    for (final title in [if (!wide) '测试', '结果', '运行日志', '执行日志'])
                      Tab(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(tr(title)),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: TabBarView(
                    children: [
                      if (!wide) tests,
                      _Results(session: session, showStatus: !wide),
                      ModuleDebugLogs(session: session, runtime: true),
                      ModuleDebugLogs(session: session, runtime: false),
                    ],
                  ),
                ),
              ],
            );
            if (!wide) return pages;
            return Row(
              spacing: 12,
              children: [
                SizedBox(
                  width: (box.maxWidth * .4).clamp(320.0, 440.0),
                  child: tests,
                ),
                Expanded(child: pages),
              ],
            );
          },
        ),
      );
    },
  );

  Widget _tests(ModuleDebugSession session, TabController tabs, bool wide) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final enabled = !session.busy && !_loading;
    final module = session.module;
    void results() => tabs.animateTo(wide ? 0 : 1);
    Future<void> lookup(Future<void> Function() action) async {
      final index = tabs.index;
      FocusManager.instance.primaryFocus?.unfocus();
      await action();
      if (mounted &&
          _session == session &&
          tabs.animation != null &&
          tabs.index == index &&
          session.itemCount > 0 &&
          !session.canRetry) {
        results();
      }
    }

    void search() {
      if (_search.text.trim().isEmpty || !enabled) return;
      unawaited(lookup(() => session.testSearch(_search.text)));
    }

    Widget button(String label, IconData icon, VoidCallback action) =>
        FocusRing(
          radius: 16,
          child: OutlinedButton.icon(
            onPressed: enabled ? action : null,
            icon: Icon(icon, size: 18),
            label: Text(tr(label)),
            style: OutlinedButton.styleFrom(
              minimumSize: isle ? null : const Size(0, 38),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              visualDensity: isle ? null : VisualDensity.compact,
            ),
          ),
        );
    return ListView(
      primary: false,
      padding: const EdgeInsets.symmetric(vertical: 6),
      children: [
        GroupCard(
          children: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 10,
                children: [
                  if (module.capabilities.contains('live'))
                    SegmentedButton<bool>(
                      segments: [
                        ButtonSegment(value: false, label: Text(tr('点播'))),
                        ButtonSegment(value: true, label: Text(tr('直播'))),
                      ],
                      selected: {session.live},
                      onSelectionChanged: enabled
                          ? (values) => _select(module, live: values.first)
                          : null,
                    ),
                  if (module.error.isNotEmpty)
                    Text(
                      module.error,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  if (session.categories.isNotEmpty)
                    DropdownButtonFormField<String>(
                      key: ValueKey(session.categoryId),
                      initialValue: session.categoryId,
                      isExpanded: true,
                      decoration: _field(tr('分类')),
                      items: [
                        for (final category in session.categories)
                          DropdownMenuItem(
                            value: category.id,
                            child: Text(
                              category.name,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: !enabled
                          ? null
                          : (id) {
                              if (id != null) {
                                _search.clear();
                                session.selectCategory(id);
                              }
                            },
                    ),
                  Row(
                    spacing: 6,
                    children: [
                      Expanded(
                        child: FormTextField(
                          controller: _search,
                          decoration: _field(tr('搜索关键词（可选）')),
                          enabled: enabled,
                          onSubmitted: (_) => search(),
                        ),
                      ),
                      ValueListenableBuilder(
                        valueListenable: _search,
                        builder: (context, value, _) => IconButton.filledTonal(
                          tooltip: tr('仅测试搜索'),
                          onPressed: enabled && value.text.trim().isNotEmpty
                              ? search
                              : null,
                          icon: const Icon(Icons.search_rounded),
                        ),
                      ),
                    ],
                  ),
                  ValueListenableBuilder(
                    valueListenable: _search,
                    builder: (context, value, _) {
                      final path = [
                        if (value.text.trim().isEmpty) ...[
                          '分类',
                          '列表',
                        ] else
                          '搜索',
                        if (!session.live) '详情',
                        '取流',
                      ];
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 6,
                        children: [
                          FilledButton.icon(
                            onPressed: !enabled
                                ? null
                                : () {
                                    FocusManager.instance.primaryFocus
                                        ?.unfocus();
                                    if (wide) results();
                                    unawaited(session.checkAll(value.text));
                                  },
                            icon: const Icon(Icons.play_arrow_rounded),
                            label: Text(tr('一键检测')),
                          ),
                          Text(
                            path.map((name) => tr(name)).join(' → '),
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      );
                    },
                  ),
                  const Divider(height: 1),
                  Text(
                    tr('分步测试'),
                    style: isle
                        ? theme.textTheme.titleLarge
                        : theme.textTheme.titleSmall,
                  ),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      button(
                        '分类',
                        Icons.category_outlined,
                        session.testCategories,
                      ),
                      button(
                        '列表',
                        Icons.view_list_outlined,
                        () => lookup(session.testCatalog),
                      ),
                      if (!session.live)
                        button(
                          '分页对比',
                          Icons.compare_arrows_rounded,
                          session.comparePages,
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
        if (session.started != null) ...[
          const SizedBox(height: 10),
          GroupCard(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 4, 6, 0),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        tr('本次检测'),
                        style: isle
                            ? theme.textTheme.titleLarge
                            : theme.textTheme.titleSmall,
                      ),
                    ),
                    if (session.canStop)
                      IconButton(
                        tooltip: tr('当前步骤完成后停止'),
                        onPressed: session.stopAfterStep,
                        icon: const Icon(Icons.stop_circle_outlined),
                      ),
                    IconButton(
                      tooltip: tr('复制脱敏摘要'),
                      onPressed: session.busy || session.results.isEmpty
                          ? null
                          : () => copyDebugText(context, session.summary),
                      icon: const Icon(Icons.copy_all_rounded),
                    ),
                  ],
                ),
              ),
              for (final (index, step) in session.steps.indexed)
                if (index < session.results.length)
                  ModuleResultTile(result: session.results[index])
                else
                  ListTile(
                    dense: true,
                    leading: session.running == step
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(
                            Icons.radio_button_unchecked_rounded,
                            size: 18,
                          ),
                    title: Text(step.label),
                    subtitle: session.running == step ? null : Text(tr('未执行')),
                  ),
              if (session.stopping)
                Text(tr(session.busy ? '当前步骤完成后停止' : '已停止')),
              Padding(
                padding: const EdgeInsets.all(8),
                child: Wrap(
                  spacing: 8,
                  children: [
                    if (session.canRetry)
                      FilledButton.tonalIcon(
                        style: isle
                            ? IsleTheme.tonalButton(theme.colorScheme)
                            : null,
                        onPressed: session.retry,
                        icon: const Icon(Icons.replay_rounded),
                        label: Text(tr('从失败步骤重试')),
                      ),
                    if (session.hasResults)
                      TextButton(onPressed: results, child: Text(tr('查看结果'))),
                  ],
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

InputDecoration _field(String label) => InputDecoration(
  labelText: label,
  border: const OutlineInputBorder(),
  isDense: true,
  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
);

class _Results extends StatefulWidget {
  const _Results({required this.session, required this.showStatus});
  final ModuleDebugSession session;
  final bool showStatus;

  @override
  State<_Results> createState() => _ResultsState();
}

class _ResultsState extends State<_Results> {
  final _scroll = ScrollController();
  ModuleDebugSession get session => widget.session;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _openEpisodes(DramaDetail detail) async {
    final index = await showOperationSheet<int>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (context) => FractionallySizedBox(
        heightFactor: .78,
        child: Column(
          children: [
            ListTile(
              title: Text(
                detail.drama.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(tr('选择分集测试取流')),
              trailing: CloseButton(onPressed: () => Navigator.pop(context)),
            ),
            Expanded(
              child: EpisodeGrid(
                episodes: detail.episodes,
                current: session.episode == null
                    ? -1
                    : detail.episodes.indexOf(session.episode!),
                showPlayingRoute: false,
                touch: !desktopPlatform,
                onPick: (index) => Navigator.pop(context, index),
              ),
            ),
          ],
        ),
      ),
    );
    if (mounted && index != null && session.detail == detail) {
      await session.testEpisode(detail.episodes[index]);
    }
  }

  Widget _detail(DramaDetail detail) {
    final items = detail.episodes;
    final theme = Theme.of(context);
    return GroupCard(
      children: [
        ListTile(
          title: Text(
            detail.drama.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(
            '${detail.drama.source} · ${tr('共 {0} 集', [items.length])}',
          ),
          trailing: IconButton(
            tooltip: tr('重新读取详情'),
            onPressed: session.busy
                ? null
                : () => session.testDetail(detail.drama),
            icon: const Icon(Icons.refresh_rounded),
          ),
        ),
        if (items.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
            child: Wrap(
              spacing: 8,
              children: [
                FilledButton.tonalIcon(
                  style: OperationSkin.isIsle(theme)
                      ? IsleTheme.tonalButton(theme.colorScheme)
                      : null,
                  onPressed: session.busy ? null : () => _openEpisodes(detail),
                  icon: const Icon(Icons.playlist_play_rounded),
                  label: Text(tr('选择分集测试取流')),
                ),
                TextButton(
                  onPressed: session.busy
                      ? null
                      : () => session.testEpisode(items.first),
                  child: Text(tr('第一集取流')),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _stream(PlaybackPlan plan) {
    final episode = session.episode;
    final uri = Uri.tryParse(plan.url);
    final quality = plan.quality > 0 ? '${plan.quality}P' : tr('自动');
    return GroupCard(
      children: [
        ListTile(
          title: Text('${tr('取流结果')} · $quality'),
          subtitle: Text(episode?.title ?? session.room?.name ?? ''),
          trailing: IconButton(
            tooltip: tr('复制播放地址'),
            onPressed: () => copyDebugText(context, plan.url),
            icon: const Icon(Icons.copy_rounded),
          ),
        ),
        if (episode != null && plan.qualities.isNotEmpty)
          Wrap(
            spacing: 6,
            children: [
              for (final value in {0, ...plan.qualities})
                ChoiceChip(
                  label: Text(value == 0 ? tr('自动') : '${value}P'),
                  selected: value == session.requestedQuality,
                  onSelected: session.busy
                      ? null
                      : (_) => session.testEpisode(episode, quality: value),
                ),
            ],
          ),
        ExpansionTile(
          key: ObjectKey(plan),
          title: Text(tr('查看播放地址')),
          subtitle: Text(
            uri?.host ?? '',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
          children: [
            SelectableText(
              plan.url,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final latest = session.results.lastOrNull;
    final dramas = session.catalog?.items;
    final rooms = session.rooms;
    final header = <Widget>[
      if (widget.showStatus && latest != null)
        GroupCard(
          children: [
            ModuleResultTile(result: latest),
            if (session.canRetry)
              TextButton(onPressed: session.retry, child: Text(tr('从失败步骤重试'))),
          ],
        ),
      if (session.playback case final plan?) _stream(plan),
      if (session.detail case final detail?) _detail(detail),
      if (session.hasResults)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Text(
            [
              session.query.isEmpty ? tr('列表') : '「${session.query}」',
              tr('共 {0} 条', [session.itemCount]),
            ].join(' · '),
            style: Theme.of(context).textTheme.titleSmall,
          ),
        ),
    ];
    if (header.isEmpty) {
      return Center(
        child: Text(tr('运行检测后可在这里查看结果'), textAlign: TextAlign.center),
      );
    }
    return ListView.builder(
      controller: _scroll,
      itemCount: header.length + session.itemCount,
      itemBuilder: (context, index) {
        if (index < header.length) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: header[index],
          );
        }
        final i = index - header.length;
        final drama = dramas?[i];
        final room = rooms?[i];
        return ListTile(
          dense: !OperationSkin.isIsle(Theme.of(context)),
          leading: Text('${i + 1}'),
          title: Text(
            drama?.title ?? room!.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(
            drama != null
                ? '${tr('共 {0} 集', [drama.episodes])} · ${drama.sourceId.isEmpty ? drama.id : drama.sourceId}'
                : '${room!.nick} · ${room.id}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (drama != null)
                IconButton(
                  tooltip: tr('剧集信息'),
                  icon: const Icon(Icons.info_outline_rounded, size: 19),
                  onPressed: () => showDebugItem(
                    context,
                    drama.title,
                    [
                      'ID: ${drama.id}',
                      if (drama.cover.isNotEmpty) '${tr('封面')}：${drama.cover}',
                      if (drama.description.isNotEmpty)
                        '${tr('简介')}：${drama.description}',
                    ].join('\n\n'),
                  ),
                ),
              Icon(
                drama != null
                    ? Icons.chevron_right_rounded
                    : Icons.play_arrow_rounded,
              ),
            ],
          ),
          onTap: session.busy
              ? null
              : () {
                  _scroll.jumpTo(0);
                  unawaited(
                    drama != null
                        ? session.testDetail(drama)
                        : session.testRoom(room!),
                  );
                },
        );
      },
    );
  }
}
