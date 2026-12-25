import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../download_collections.dart';
import '../../download_converter.dart';
import '../../download_overview.dart';
import '../../local_store.dart';
import '../../merge_queue.dart';
import '../../models.dart';
import '../../source_modules.dart';
import '../app_scope.dart';
import '../settings/settings_rows.dart';
import '../shell/app_shell.dart';
import '../theme/motion.dart';
import '../widgets/choice_panel.dart';
import '../widgets/cover_aspect_cache.dart';
import '../widgets/cover_image.dart';
import '../widgets/drama_grid.dart';
import '../widgets/drama_tile.dart';
import '../widgets/focus_ring.dart';
import '../widgets/search_field.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/status_view.dart';
import 'download_actions.dart';
import 'export_tab.dart';
import 'downloaded_drama_page.dart';
import 'merge_actions.dart';

typedef _View = ({
  List<DownloadJob> pending,
  List<DownloadedDrama> downloaded,
  List<SourceSite> sources,
  String source,
  Set<String>? selection,
});

class DownloadsPage extends StatefulWidget {
  const DownloadsPage({
    super.key,
    required this.store,
    required this.downloads,
    required this.converter,
    required this.merges,
  });
  final LocalStore store;
  final DownloadOverview downloads;
  final DownloadConverter converter;
  final MergeQueue merges;

  @override
  State<DownloadsPage> createState() => _DownloadsPageState();
}

class _DownloadsPageState extends State<DownloadsPage>
    with SingleTickerProviderStateMixin {
  late final _tabs = TabController(length: 4, vsync: this)
    ..addListener(_tabChanged);
  final _sources = ['', '', '', ''];
  final _query = TextEditingController();
  final _searchField = FocusNode();
  bool _searching = false;
  Set<String>? _selection;
  bool _busy = false;
  final _enteredJobs = <Object>{};

  bool get _pendingTab => _tabs.index == 0;
  bool get _downloadedTab => _tabs.index == 1;
  bool get _mergeTab => _tabs.index == 2;

  @override
  void initState() {
    super.initState();
    widget.downloads.watch();
  }

  @override
  void didUpdateWidget(DownloadsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.downloads != widget.downloads) {
      oldWidget.downloads.unwatch();
      widget.downloads.watch();
    }
  }

  @override
  void dispose() {
    widget.downloads.unwatch();
    _query.dispose();
    _searchField.dispose();
    _tabs.dispose();
    super.dispose();
  }

  void _startSearch() {
    setState(() => _searching = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchField.requestFocus();
    });
  }

  void _stopSearch() {
    _searchField.unfocus();
    _query.clear();
    if (mounted) setState(() => _searching = false);
  }

  void _tabChanged() {
    if (_tabs.indexIsChanging) return;
    setState(() => _selection = null);
  }

  void _toggle(String id) => setState(() {
    final selection = {...?_selection};
    if (!selection.remove(id)) selection.add(id);
    _selection = selection;
  });

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (error) {
      if (mounted) showMessage(context, error.toString());
    } finally {
      await widget.downloads.refresh();
      if (mounted) setState(() => _busy = false);
    }
  }

  void _control(DownloadJob job) => _run(
    () => AppScope.of(
      context,
    ).repository.controlDownloads(job.active ? 'pause' : 'resume', id: job.id),
  );

  Future<void> _restart(DownloadJob job) async {
    if (_busy ||
        !await confirmRemoval(
          context,
          title: tr('重新下载第 {0} 集？', [job.episode.number]),
          message: tr('已下载的部分会删除，下载将从头开始。'),
          action: tr('重新下载'),
        ) ||
        !mounted) {
      return;
    }
    await _run(
      () => AppScope.of(
        context,
      ).repository.controlDownloads('restart', id: job.id),
    );
  }

  void _controlAll(String command, List<DownloadJob> jobs) => _run(() async {
    final repository = AppScope.of(context).repository;
    final result = await controlDownloadJobs(repository, command, [
      for (final job in jobs) job.id,
    ]);
    if (result.failures.isNotEmpty && mounted) {
      showMessage(
        context,
        tr('{0} 集未能处理：{1}', [
          result.failures.length,
          result.failures.values.first,
        ]),
      );
    }
  });

  Future<void> _cancel(Set<String> ids) async {
    if (ids.isEmpty ||
        !await confirmRemoval(
          context,
          title: tr('取消下载 {0} 集？', [ids.length]),
          message: tr('已下载的部分会一起删除。'),
          action: tr('取消下载'),
        ) ||
        !mounted) {
      return;
    }
    await _run(() => removeDownloads(context, ids.toList(), done: tr('已取消下载')));
    if (mounted) setState(() => _selection = null);
  }

  _View _viewFor(int index) {
    final jobs = widget.downloads.jobs;
    final query = _query.text.trim().toLowerCase();
    bool matches(String title) =>
        query.isEmpty || title.toLowerCase().contains(query);
    final sources = index == 2
        ? const <SourceSite>[]
        : downloadSources(
            index == 0
                ? pendingDownloads(jobs)
                : [
                    for (final job in jobs)
                      if (job.completed) job,
                  ],
          );
    final source = sources.any((site) => site.id == _sources[index])
        ? _sources[index]
        : '';
    bool shown(Drama drama) => source.isEmpty || drama.source == source;
    final pending = [
      for (final job in pendingDownloads(jobs))
        if (shown(job.drama) && matches(job.drama.title)) job,
    ];
    final downloaded = [
      for (final drama in downloadedDramas(jobs))
        if (shown(drama.drama) && matches(drama.drama.title)) drama,
    ];
    return (
      pending: pending,
      downloaded: downloaded,
      sources: sources,
      source: source,
      selection: index != _tabs.index
          ? null
          : _selection?.intersection(
              index == 0
                  ? {for (final job in pending) job.id}
                  : {for (final item in downloaded) item.drama.id},
            ),
    );
  }

  Widget _page(BuildContext context, int index, _View view) => switch (index) {
    0 => _pendingList(context, view),
    1 => _downloadedGrid(context, view),
    2 => _mergeList(context),
    3 => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ?_activeSourceChip(view),
        Expanded(
          child: ExportTab(
            key: const ValueKey('download-export'),
            store: widget.store,
            downloads: widget.downloads,
            merges: widget.merges,
            query: _query.text,
            source: view.source,
          ),
        ),
      ],
    ),
    _ => _mergeList(context),
  };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      widget.store,
      widget.downloads,
      widget.converter,
      widget.merges,
      _tabs,
      _query,
    ]),
    builder: (context, _) {
      final index = _tabs.index;
      final view = _viewFor(index);
      final body = !widget.downloads.available
          ? StatusView(
              title: tr('当前用户没有下载权限'),
              icon: Icons.lock_outline_rounded,
            )
          : _page(context, index, view);
      final touch = switch (AppScope.formFactorOf(context)) {
        FormFactor.phone || FormFactor.pad => true,
        FormFactor.window || FormFactor.television => false,
      };
      final swiped = touch && widget.downloads.available
          ? TabBarView(
              controller: _tabs,
              physics: _selection == null
                  ? null
                  : const NeverScrollableScrollPhysics(),
              children: [
                for (var page = 0; page < _tabs.length; page++)
                  _page(context, page, page == index ? view : _viewFor(page)),
              ],
            )
          : body;
      return PopScope(
        canPop: _selection == null,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) setState(() => _selection = null);
        },
        child: AppScope.formFactorOf(context) == FormFactor.phone
            ? _phone(context, view, swiped)
            : _wide(context, view, swiped),
      );
    },
  );

  Widget _textButton(String label, VoidCallback? onPressed, {IconData? icon}) =>
      FocusRing(
        radius: 20,
        child: icon == null
            ? TextButton(onPressed: onPressed, child: Text(label))
            : TextButton.icon(
                onPressed: onPressed,
                icon: Icon(icon, size: 18),
                label: Text(label),
              ),
      );

  Widget _pauseAll(_View view, {bool icon = true}) {
    final active = [
      for (final job in view.pending)
        if (job.active) job,
    ];
    return _textButton(
      tr('全部暂停'),
      active.isEmpty || _busy ? null : () => _controlAll('pause', active),
      icon: icon ? Icons.pause_rounded : null,
    );
  }

  Widget _resumeAll(_View view, {bool icon = true}) {
    final paused = [
      for (final job in view.pending)
        if (job.resumable) job,
    ];
    return _textButton(
      tr('全部继续'),
      paused.isEmpty || _busy ? null : () => _controlAll('resume', paused),
      icon: icon ? Icons.play_arrow_rounded : null,
    );
  }

  bool _editable(_View view) => _pendingTab
      ? view.pending.isNotEmpty
      : _downloadedTab && view.downloaded.isNotEmpty;

  Widget _editButton(_View view) => FocusRing(
    radius: 20,
    child: IconButton(
      tooltip: tr('编辑'),
      onPressed: _editable(view) ? () => setState(() => _selection = {}) : null,
      icon: const Icon(Icons.edit_outlined),
    ),
  );

  Widget _searchButton() => FocusRing(
    radius: 20,
    child: IconButton(
      tooltip: tr('搜索下载记录'),
      onPressed: _startSearch,
      icon: const Icon(Icons.search_rounded),
    ),
  );

  static const _layoutOrder = ['portrait', 'wide', 'waterfall'];

  Widget _layoutButton() {
    final layout = widget.store.downloadLayout;
    final next = _layoutOrder[(_layoutOrder.indexOf(layout) + 1) % 3];
    return FocusRing(
      radius: 20,
      child: IconButton(
        tooltip: switch (layout) {
          'wide' => tr('宽图布局'),
          'waterfall' => tr('瀑布流布局'),
          _ => tr('竖图布局'),
        },
        icon: Icon(
          switch (layout) {
            'wide' => Icons.view_module_rounded,
            'waterfall' => Icons.view_quilt_rounded,
            _ => Icons.grid_view_rounded,
          },
          size: 22,
        ),
        onPressed: () async {
          await saveSetting(
            context,
            () => widget.store.setDownloadLayout(next),
          );
          if (mounted) setState(() {});
        },
      ),
    );
  }

  Widget _searchFieldWidget({bool autofocus = false}) => SearchField(
    hint: tr('搜索下载记录'),
    controller: _query,
    focusNode: _searchField,
    autofocus: autofocus,
    onSubmitted: (_) {},
    letterKeyboard: widget.store.televisionKeyboard,
  );

  String _sourceName(_View view) {
    for (final site in view.sources) {
      if (site.id == view.source) return site.name;
    }
    return '';
  }

  Widget? _filterButton(_View view) {
    if (view.sources.length < 2) return null;
    final active = view.source.isNotEmpty;
    return FocusRing(
      radius: 20,
      child: IconButton(
        key: const ValueKey('download-source-filter'),
        tooltip: tr('筛选来源'),
        onPressed: () => _pickSource(view),
        icon: Icon(
          active ? Icons.filter_alt_rounded : Icons.filter_alt_outlined,
        ),
        color: active ? Theme.of(context).colorScheme.primary : null,
      ),
    );
  }

  Future<void> _pickSource(_View view) async {
    if (view.sources.length < 2) return;
    ScrollChromeLock.acquire();
    try {
      final picked = await showChoicePanel<String>(
        context: context,
        title: tr('筛选来源'),
        options: [
          ChoiceOption('', tr('全部')),
          for (final site in view.sources) ChoiceOption(site.id, site.name),
        ],
        selected: view.source,
        grid: ChoiceGrid.sources,
        compact: true,
      );
      if (!mounted || picked == null) return;
      setState(() => _sources[_tabs.index] = picked);
    } finally {
      ScrollChromeLock.release();
    }
  }

  Widget? _activeSourceChip(_View view) {
    final name = _sourceName(view);
    if (name.isEmpty) return null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: InputChip(
          label: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 220),
            child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          onDeleted: () => setState(() => _sources[_tabs.index] = ''),
          deleteButtonTooltipMessage: tr('清除筛选'),
        ),
      ),
    );
  }

  String _selectedTitle(Set<String> selection) => _downloadedTab
      ? tr('已选择 {0} 部', [selection.length])
      : tr('已选择 {0} 集', [selection.length]);

  Widget _clearMerges() => FocusRing(
    radius: 20,
    child: IconButton(
      tooltip: tr('清除已结束'),
      onPressed: widget.merges.tasks.any((task) => task.finished)
          ? widget.merges.clearFinished
          : null,
      icon: const Icon(Icons.clear_all_rounded),
    ),
  );

  Future<void> _mergeSelected(_View view) async {
    final groups = [
      for (final item in view.downloaded)
        if (view.selection!.contains(item.drama.id)) item.episodes,
    ];
    setState(() => _busy = true);
    final queued = await enqueueMerges(context, widget.merges, groups);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (queued) _selection = null;
    });
  }

  Future<void> _removeSelected(_View view) async {
    final items = [
      for (final item in view.downloaded)
        if (view.selection!.contains(item.drama.id)) item,
    ];
    final ids = [
      for (final item in items)
        for (final job in item.episodes) job.id,
    ];
    if (ids.isEmpty ||
        !await confirmRemoval(
          context,
          title: tr('删除 {0} 部剧？', [items.length]),
          message: tr('共 {0} 集，视频文件会一起删除。', [ids.length]),
          action: tr('删除'),
        ) ||
        !mounted) {
      return;
    }
    await _run(() => removeDownloads(context, ids, done: tr('已删除')));
    if (mounted) setState(() => _selection = null);
  }

  List<Widget> _selectionActions(_View view) => _downloadedTab
      ? [_mergeSelectedButton(view), _removeSelectedButton(view)]
      : [_restartSelectedButton(view), _cancelButton(view)];

  Widget _restartSelectedButton(_View view) {
    final selection = view.selection!;
    return FocusRing(
      radius: 20,
      child: FilledButton.icon(
        onPressed: selection.isEmpty || _busy
            ? null
            : () => _restartSelected(view),
        icon: const Icon(Icons.restart_alt_rounded, size: 18),
        label: Text(tr('重新开始下载')),
      ),
    );
  }

  Future<void> _restartSelected(_View view) async {
    final jobs = [
      for (final job in view.pending)
        if (view.selection!.contains(job.id)) job,
    ];
    if (_busy ||
        jobs.isEmpty ||
        !await confirmRemoval(
          context,
          title: tr('重新开始下载 {0} 集？', [jobs.length]),
          message: tr('已下载的部分会删除，下载将从头开始。'),
          action: tr('重新开始下载'),
        ) ||
        !mounted) {
      return;
    }
    _controlAll('restart', jobs);
    if (mounted) setState(() => _selection = null);
  }

  Widget _removeSelectedButton(_View view) {
    final colors = Theme.of(context).colorScheme;
    final selection = view.selection!;
    return FocusRing(
      radius: 20,
      child: FilledButton.icon(
        style: FilledButton.styleFrom(
          backgroundColor: colors.error,
          foregroundColor: colors.onError,
        ),
        onPressed: selection.isEmpty || _busy
            ? null
            : () => _removeSelected(view),
        icon: const Icon(Icons.delete_outline_rounded, size: 18),
        label: Text(tr('删除')),
      ),
    );
  }

  Widget _mergeSelectedButton(_View view) {
    final selection = view.selection!;
    return FocusRing(
      radius: 20,
      child: FilledButton.icon(
        onPressed: selection.isEmpty || _busy
            ? null
            : () => _mergeSelected(view),
        icon: const Icon(Icons.merge_rounded, size: 18),
        label: Text(
          selection.isEmpty ? tr('合并') : tr('各自合并 {0} 部', [selection.length]),
        ),
      ),
    );
  }

  Widget _selectAll(_View view) {
    final all = _downloadedTab
        ? {for (final item in view.downloaded) item.drama.id}
        : {for (final job in view.pending) job.id};
    final everything = view.selection!.length == all.length;
    return _textButton(
      everything ? tr('取消全选') : tr('全选'),
      () => setState(() => _selection = everything ? {} : all),
    );
  }

  Widget _cancelButton(_View view) {
    final colors = Theme.of(context).colorScheme;
    final selection = view.selection!;
    return FocusRing(
      radius: 20,
      child: FilledButton.icon(
        style: FilledButton.styleFrom(
          backgroundColor: colors.error,
          foregroundColor: colors.onError,
        ),
        onPressed: selection.isEmpty || _busy ? null : () => _cancel(selection),
        icon: const Icon(Icons.close_rounded, size: 18),
        label: Text(tr('取消下载')),
      ),
    );
  }

  Widget _tabBar(double inset) {
    final pending = pendingDownloads(widget.downloads.jobs).length;
    final downloaded = downloadedDramas(widget.downloads.jobs).length;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: inset),
      child: TabBar(
        controller: _tabs,
        isScrollable: true,
        tabAlignment: TabAlignment.start,
        labelStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
        unselectedLabelStyle: const TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w500,
        ),
        tabs: [
          Tab(text: pending == 0 ? tr('下载中') : tr('下载中 {0}', [pending])),
          Tab(text: downloaded == 0 ? tr('已下载') : tr('已下载 {0}', [downloaded])),
          Tab(
            text: widget.merges.active == 0
                ? tr('合并')
                : tr('合并 {0}', [widget.merges.active]),
          ),
          Tab(text: tr('导出')),
        ],
      ),
    );
  }

  Widget _phone(BuildContext context, _View view, Widget body) {
    final selection = view.selection;
    return Scaffold(
      appBar: selection == null
          ? AppBar(
              titleSpacing: _searching ? 0 : null,
              leading: _searching
                  ? IconButton(
                      tooltip: tr('退出搜索'),
                      onPressed: _stopSearch,
                      icon: const Icon(Icons.close_rounded),
                    )
                  : null,
              title: _searching
                  ? _searchFieldWidget(autofocus: true)
                  : Text(tr('下载')),
              actions: [
                if (!_searching) ...[
                  _searchButton(),
                  ?_filterButton(view),
                  if (_pendingTab && view.pending.isNotEmpty) ...[
                    IconButton(
                      tooltip: tr('全部暂停'),
                      onPressed: view.pending.any((job) => job.active) && !_busy
                          ? () => _controlAll('pause', [
                              for (final job in view.pending)
                                if (job.active) job,
                            ])
                          : null,
                      icon: const Icon(Icons.pause_rounded),
                    ),
                    IconButton(
                      tooltip: tr('全部继续'),
                      onPressed:
                          view.pending.any((job) => job.resumable) && !_busy
                          ? () => _controlAll('resume', [
                              for (final job in view.pending)
                                if (job.resumable) job,
                            ])
                          : null,
                      icon: const Icon(Icons.play_arrow_rounded),
                    ),
                    _editButton(view),
                  ],
                  if (_downloadedTab && view.downloaded.isNotEmpty)
                    _editButton(view),
                  if (_mergeTab) _clearMerges(),
                  if (_downloadedTab) _layoutButton(),
                ],
                const SizedBox(width: 8),
              ],
              bottom: PreferredSize(
                preferredSize: const Size.fromHeight(48),
                child: _tabBar(4),
              ),
            )
          : AppBar(
              leading: IconButton(
                tooltip: tr('退出编辑'),
                onPressed: () => setState(() => _selection = null),
                icon: const Icon(Icons.close_rounded),
              ),
              title: Text(_selectedTitle(selection)),
              actions: [_selectAll(view), const SizedBox(width: 8)],
            ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: body,
      ),
      bottomNavigationBar: selection == null
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: SizedBox(
                  height: 48,
                  child: Row(
                    spacing: 12,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final action in _selectionActions(view))
                        Expanded(child: action),
                    ],
                  ),
                ),
              ),
            ),
    );
  }

  Widget _wide(BuildContext context, _View view, Widget body) => Scaffold(
    body: SafeArea(
      bottom: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 24, 8),
            child: SizedBox(
              height: 48,
              child: Row(
                spacing: 8,
                children: [
                  ToggleIconSwitcher(
                    child: view.selection == null
                        ? const BackButton(key: ValueKey('back'))
                        : IconButton(
                            key: const ValueKey('close'),
                            tooltip: tr('退出编辑'),
                            onPressed: () => setState(() => _selection = null),
                            icon: const Icon(Icons.close_rounded),
                          ),
                  ),
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: FadeSwitcher(
                        duration: Motion.short,
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(
                          view.selection == null
                              ? tr('下载')
                              : _selectedTitle(view.selection!),
                          key: ValueKey(view.selection == null),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 28,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (view.selection == null && !_searching) ...[
                    _searchButton(),
                    ?_filterButton(view),
                  ],
                  if (view.selection == null && _searching)
                    SizedBox(
                      width: (MediaQuery.sizeOf(context).width - 400).clamp(
                        160.0,
                        280.0,
                      ),
                      child: _searchFieldWidget(autofocus: true),
                    ),
                  if (view.selection != null ||
                      (!_searching && (_editable(view) || _mergeTab)))
                    FadeSwitcher(
                      duration: Motion.short,
                      alignment: AlignmentDirectional.centerEnd,
                      child: view.selection != null
                          ? Row(
                              key: const ValueKey('editing'),
                              mainAxisSize: MainAxisSize.min,
                              spacing: 8,
                              children: [
                                _selectAll(view),
                                ..._selectionActions(view),
                                _textButton(
                                  tr('完成'),
                                  () => setState(() => _selection = null),
                                ),
                              ],
                            )
                          : _pendingTab && view.pending.isNotEmpty
                          ? Row(
                              key: const ValueKey('normal'),
                              mainAxisSize: MainAxisSize.min,
                              spacing: 8,
                              children: [
                                _pauseAll(view),
                                _resumeAll(view),
                                _editButton(view),
                              ],
                            )
                          : _downloadedTab && view.downloaded.isNotEmpty
                          ? KeyedSubtree(
                              key: const ValueKey('downloaded'),
                              child: _editButton(view),
                            )
                          : _mergeTab
                          ? KeyedSubtree(
                              key: const ValueKey('merges'),
                              child: _clearMerges(),
                            )
                          : const SizedBox.shrink(key: ValueKey('none')),
                    ),
                  if (view.selection == null && !_searching && _downloadedTab)
                    _layoutButton(),
                ],
              ),
            ),
          ),
          _tabBar(24),
          const SizedBox(height: 8),
          Expanded(child: body),
        ],
      ),
    ),
  );

  Widget _pendingList(BuildContext context, _View view) => FadeSwitcher(
    scale: true,
    child: KeyedSubtree(
      key: ValueKey(view.pending.isEmpty),
      child: _pendingBody(context, view),
    ),
  );

  Widget _pendingBody(BuildContext context, _View view) {
    if (view.pending.isEmpty) {
      return StatusView(
        title: tr('没有正在下载的剧集'),
        message: _missingHint(context),
        icon: Icons.download_rounded,
      );
    }
    final phone = AppScope.formFactorOf(context) == FormFactor.phone;
    final inset = phone ? 16.0 : 24.0;
    final counts = <String, int>{};
    for (final job in view.pending) {
      counts[job.state] = (counts[job.state] ?? 0) + 1;
    }
    final summary = [
      for (final (state, label) in [
        ('downloading', tr('下载中')),
        ('converting', tr('处理中')),
        ('queued', tr('等待')),
        ('paused', tr('已暂停')),
        ('failed', tr('失败')),
      ])
        if (counts[state] case final count?) '$label $count',
    ].join(' · ');
    return ListView.separated(
      padding: EdgeInsets.fromLTRB(inset, 8, inset, 32),
      itemCount: view.pending.length + 1,
      separatorBuilder: (_, index) => SizedBox(height: index == 0 ? 4 : 8),
      itemBuilder: (context, index) => index == 0
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Text(
                summary,
                style: TextStyle(
                  fontSize: 13,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            )
          : EnterOnce(
              key: ValueKey(view.pending[index - 1].id),
              id: view.pending[index - 1].id,
              played: _enteredJobs,
              index: index - 1,
              child: _JobRow(
                key: ValueKey(view.pending[index - 1].id),
                job: view.pending[index - 1],
                conversion: widget.converter.progressOf(
                  view.pending[index - 1].id,
                ),
                selected: view.selection?.contains(view.pending[index - 1].id),
                busy: _busy,
                onToggle: () => _toggle(view.pending[index - 1].id),
                onSelect: () =>
                    setState(() => _selection = {view.pending[index - 1].id}),
                onControl: () => _control(view.pending[index - 1]),
                onRestart: () => _restart(view.pending[index - 1]),
              ),
            ),
    );
  }

  String? _missingHint(BuildContext context) => missingSourceHint(
    AppScope.of(context).repository.missingSourceDownloads(),
    tr('集下载'),
  );

  Widget _mergeList(BuildContext context) {
    final query = _query.text.trim().toLowerCase();
    final tasks = [
      for (final task in widget.merges.tasks.reversed)
        if (query.isEmpty || task.drama.title.toLowerCase().contains(query))
          task,
    ];
    if (tasks.isEmpty) {
      return StatusView(
        title: tr('没有合并任务'),
        message: tr('在已下载的剧集里选择多集，或在「已下载」点「编辑」合并整部剧'),
        icon: Icons.merge_rounded,
      );
    }
    final inset = AppScope.formFactorOf(context) == FormFactor.phone
        ? 16.0
        : 24.0;
    return ListView.separated(
      padding: EdgeInsets.fromLTRB(inset, 12, inset, 32),
      itemCount: tasks.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) => _MergeRow(
        key: ValueKey(tasks[index].id),
        task: tasks[index],
        onCancel: () => widget.merges.cancel(tasks[index]),
      ),
    );
  }

  (int, double, double) _grid(BuildContext context, double width, String layout) {
    final wide = layout == 'wide';
    if (AppScope.formFactorOf(context) == FormFactor.phone) {
      return wide ? (2, 12, 24) : (3, 10, 20);
    }
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    final minimum = wide ? (desktop ? 220.0 : 200.0) : (desktop ? 140.0 : 120.0);
    final gap = desktop ? 18.0 : 16.0;
    final columns = ((width + gap) / (minimum + gap)).floor().clamp(1, 99);
    return (columns, gap, desktop ? 22 : 20);
  }

  Widget _downloadedTile(
    BuildContext context,
    _View view,
    DownloadedDrama item,
    double tile,
    double coverAspect,
    int index,
    int columns,
  ) => Focus(
    key: ValueKey(item.drama.id),
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: (_, event) =>
        wrapGridRow(index, columns, view.downloaded.length, event),
    child: ProgressPoster(
      drama: item.drama,
      width: tile,
      progress: null,
      coverAspect: coverAspect,
      caption: tr('{0} 集 · {1}', [
        item.episodes.length,
        formatBytes(item.bytes),
      ]),
      tag: SourceSite.byId(item.drama.source).name,
      badge: item.pending > 0 ? tr('{0} 集下载中', [item.pending]) : null,
      selected: view.selection?.contains(item.drama.id),
      onTap: view.selection != null
          ? () => _toggle(item.drama.id)
          : () => openPage<void>(
              context,
              (_) => DownloadedDramaPage(
                store: widget.store,
                downloads: widget.downloads,
                merges: widget.merges,
                drama: item.drama,
              ),
            ),
      onMore: view.selection == null
          ? () => setState(() => _selection = {item.drama.id})
          : null,
    ),
  );

  Widget _downloadedWaterfall(
    BuildContext context,
    _View view,
    double width,
    double inset,
  ) => ValueListenableBuilder<int>(
    valueListenable: CoverAspectCache.revision,
    builder: (context, _, _) {
      final phone = AppScope.formFactorOf(context) == FormFactor.phone;
      final gap = phone ? 10.0 : 16.0;
      final columns = phone
          ? 2
          : ((width + gap) / (200 + gap)).floor().clamp(2, 5);
      final tile = (width - gap * (columns - 1)) / columns;
      final buckets = [
        for (var column = 0; column < columns; column++)
          <(DownloadedDrama, double, int)>[],
      ];
      final heights = List<double>.filled(columns, 0);
      for (var index = 0; index < view.downloaded.length; index++) {
        final item = view.downloaded[index];
        final aspect =
            CoverAspectCache.of(item.drama.id) ?? waterfallCoverAspect;
        final height = ProgressPoster.extentFor(
          context,
          tile,
          coverAspect: aspect,
        );
        var target = 0;
        for (var column = 1; column < columns; column++) {
          if (heights[column] < heights[target]) target = column;
        }
        buckets[target].add((item, aspect, index));
        heights[target] += height + gap;
      }
      return SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(inset, 12, inset, 32),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var column = 0; column < columns; column++) ...[
              if (column > 0) SizedBox(width: gap),
              Expanded(
                child: Column(
                  children: [
                    for (final (item, aspect, index) in buckets[column])
                      Padding(
                        padding: EdgeInsets.only(bottom: gap),
                        child: _downloadedTile(
                          context,
                          view,
                          item,
                          tile,
                          aspect,
                          index,
                          1,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ],
        ),
      );
    },
  );

  Widget _downloadedGrid(BuildContext context, _View view) => FadeSwitcher(
    scale: true,
    child: KeyedSubtree(
      key: ValueKey(view.downloaded.isEmpty),
      child: _downloadedBody(context, view),
    ),
  );

  Widget _downloadedBody(BuildContext context, _View view) {
    if (view.downloaded.isEmpty) {
      return StatusView(
        title: tr('没有下载完成的剧集'),
        message: _missingHint(context),
        icon: Icons.download_done_rounded,
      );
    }
    final inset = AppScope.formFactorOf(context) == FormFactor.phone
        ? 16.0
        : 24.0;
    final layout = widget.store.downloadLayout;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ?_activeSourceChip(view),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth - inset * 2;
              if (layout == 'waterfall') {
                return _downloadedWaterfall(context, view, width, inset);
              }
              final (columns, gap, runGap) = _grid(context, width, layout);
              final tile = (width - gap * (columns - 1)) / columns;
              final aspect = layout == 'wide'
                  ? listCoverAspect
                  : defaultCoverAspect;
              return GridView.builder(
                padding: EdgeInsets.fromLTRB(inset, 12, inset, 32),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  crossAxisSpacing: gap,
                  mainAxisSpacing: runGap,
                  mainAxisExtent: ProgressPoster.extentFor(
                    context,
                    tile,
                    coverAspect: aspect,
                  ),
                ),
                itemCount: view.downloaded.length,
                itemBuilder: (context, index) => _downloadedTile(
                  context,
                  view,
                  view.downloaded[index],
                  tile,
                  aspect,
                  index,
                  columns,
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _JobRow extends StatelessWidget {
  const _JobRow({
    super.key,
    required this.job,
    required this.conversion,
    required this.selected,
    required this.busy,
    required this.onToggle,
    required this.onSelect,
    required this.onControl,
    required this.onRestart,
  });
  final DownloadJob job;
  final double? conversion;
  final bool? selected;
  final bool busy;
  final VoidCallback onToggle;
  final VoidCallback onSelect;
  final VoidCallback onControl;
  final VoidCallback onRestart;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final downloading = job.state == 'downloading';
    final failed = job.state == 'failed';
    final converted = (conversion ?? 0) > 0 ? conversion : null;
    final state = downloading
        ? '${(job.progress * 100).round()}%'
        : converted != null
        ? '${job.stateLabel} ${(converted * 100).round()}%'
        : job.stateLabel;
    final detail = switch (job.state) {
      'failed' => job.error,
      'queued' || 'converting' => '',
      _ when job.total > 0 =>
        '${formatBytes(job.bytes)} / ${formatBytes(job.total)}',
      _ when job.bytes > 0 => formatBytes(job.bytes),
      _ => '',
    };
    final secondary = TextStyle(fontSize: 12, color: colors.onSurfaceVariant);
    final title = tr('{0} 第 {1} 集', [job.drama.title, job.episode.number]);
    return Semantics(
      label: [title, state, if (detail.isNotEmpty) detail].join(tr('，')),
      checked: selected,
      child: FocusRing(
        radius: 16,
        child: Material(
          color: colors.surfaceContainer,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: selected == true
                ? BorderSide(color: colors.primary, width: 2)
                : BorderSide.none,
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: selected == null ? null : onToggle,
            onLongPress: selected == null ? onSelect : null,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                spacing: 16,
                children: [
                  if (selected case final selected?)
                    Checkbox(value: selected, onChanged: (_) => onToggle()),
                  SizedBox(
                    width: 48,
                    height: 72,
                    child: DramaCover(
                      drama: job.drama,
                      radius: 8,
                      details: false,
                    ),
                  ),
                  Expanded(
                    child: ExcludeSemantics(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 6,
                        children: [
                          Row(
                            spacing: 8,
                            children: [
                              Flexible(
                                child: Text(
                                  job.drama.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              Text(
                                tr('第 {0} 集', [job.episode.number]),
                                style: TextStyle(
                                  fontSize: 14,
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                              SourceTag(job.drama.source),
                            ],
                          ),
                          LinearProgressIndicator(
                            value: job.converting ? converted : job.progress,
                            minHeight: 4,
                            borderRadius: BorderRadius.circular(2),
                            color: downloading || job.converting
                                ? null
                                : colors.outline,
                          ),
                          Row(
                            spacing: 12,
                            children: [
                              Text(
                                state,
                                style: secondary.copyWith(
                                  fontWeight: FontWeight.w600,
                                  color: failed
                                      ? colors.error
                                      : downloading || job.converting
                                      ? colors.primary
                                      : null,
                                ),
                              ),
                              Expanded(
                                child: Text(
                                  detail,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: secondary,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (selected == null && !job.converting)
                    FocusRing(
                      radius: 20,
                      child: IconButton.filledTonal(
                        tooltip: job.active ? tr('暂停') : tr('继续下载'),
                        onPressed: busy ? null : onControl,
                        icon: ToggleIconSwitcher(
                          child: Icon(
                            key: ValueKey((failed, job.active)),
                            failed
                                ? Icons.play_arrow_rounded
                                : job.active
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                          ),
                        ),
                      ),
                    ),
                  if (selected == null && job.canRestart)
                    IconButton(
                      tooltip: tr('重新下载'),
                      onPressed: busy ? null : onRestart,
                      icon: const Icon(Icons.restart_alt_rounded),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String _remainingLabel(Duration remaining) {
  final seconds = remaining.inSeconds + 1;
  if (seconds < 60) return tr('约剩 {0} 秒', [seconds]);
  final minutes = seconds ~/ 60;
  if (minutes < 60) return tr('约剩 {0} 分 {1} 秒', [minutes, seconds % 60]);
  return tr('约剩 {0} 小时 {1} 分', [minutes ~/ 60, minutes % 60]);
}

class _MergeRow extends StatelessWidget {
  const _MergeRow({super.key, required this.task, required this.onCancel});
  final MergeTask task;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final running = task.state == MergeState.running;
    final failed = task.state == MergeState.failed;
    final progress = task.progress;
    final state = switch (task.state) {
      MergeState.queued => tr('等待合并'),
      MergeState.running when progress != null =>
        '${task.status} ${(progress * 100).floor()}%',
      MergeState.running => task.status,
      MergeState.done => tr('已完成'),
      MergeState.failed => tr('失败'),
      MergeState.cancelled => tr('已取消'),
    };
    final detail = switch (task.state) {
      MergeState.running => switch (task.remaining) {
        final remaining? => _remainingLabel(remaining),
        null => '',
      },
      MergeState.queued => tr('{0} 集', [task.jobs.length]),
      _ => task.message,
    };
    final secondary = TextStyle(fontSize: 12, color: colors.onSurfaceVariant);
    return Semantics(
      label: [
        task.fileName,
        state,
        if (detail.isNotEmpty) detail,
      ].join(tr('，')),
      child: Material(
        color: colors.surfaceContainer,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            spacing: 16,
            children: [
              SizedBox(
                width: 48,
                height: 72,
                child: DramaCover(drama: task.drama, radius: 8, details: false),
              ),
              Expanded(
                child: ExcludeSemantics(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 6,
                    children: [
                      Text(
                        task.fileName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      LinearProgressIndicator(
                        value: switch (task.state) {
                          MergeState.running => progress,
                          MergeState.done => 1,
                          _ => 0,
                        },
                        minHeight: 4,
                        borderRadius: BorderRadius.circular(2),
                        color: running ? null : colors.outline,
                      ),
                      Row(
                        spacing: 12,
                        children: [
                          Text(
                            state,
                            style: secondary.copyWith(
                              fontWeight: FontWeight.w600,
                              color: failed
                                  ? colors.error
                                  : running
                                  ? colors.primary
                                  : null,
                            ),
                          ),
                          Expanded(
                            child: Text(
                              detail,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: secondary,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              if (!task.finished)
                FocusRing(
                  radius: 20,
                  child: IconButton.filledTonal(
                    tooltip: tr('取消合并'),
                    onPressed: onCancel,
                    icon: const Icon(Icons.close_rounded),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
