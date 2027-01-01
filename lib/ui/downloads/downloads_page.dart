import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../download_collections.dart';
import '../../download_converter.dart';
import '../../download_export.dart';
import '../../download_overview.dart';
import '../../local_store.dart';
import '../../merge_queue.dart';
import '../../models.dart';
import '../../native_messages.dart';
import '../../source_modules.dart';
import '../app_scope.dart';
import '../search/library_controls.dart';
import '../settings/settings_rows.dart';
import '../shell/app_shell.dart';
import '../theme/isle_theme.dart';
import '../theme/motion.dart';
import '../widgets/bar_button.dart';
import '../widgets/choice_panel.dart';
import '../widgets/cover_aspect_cache.dart';
import '../widgets/cover_image.dart';
import '../widgets/drama_grid.dart';
import '../widgets/drama_tile.dart';
import '../widgets/focus_ring.dart';
import '../widgets/library_layout.dart';
import '../widgets/search_field.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/status_view.dart';
import '../widgets/television_group_page.dart';
import 'download_actions.dart';
import 'export_tab.dart';
import 'downloaded_drama_page.dart';
import 'merge_actions.dart';
import 'download_skin.dart';

extension TelevisionDownloadOverview on DownloadOverview {
  List<DownloadJob> get televisionJobs => !available
      ? const []
      : [
          for (final job in jobs)
            if (store.allowsSource(job.drama.source)) job,
        ];
}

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
    this.showDownloaded = false,
  });
  final LocalStore store;
  final DownloadOverview downloads;
  final DownloadConverter converter;
  final MergeQueue merges;
  final bool showDownloaded;

  @override
  State<DownloadsPage> createState() => _DownloadsPageState();
}

class _DownloadsPageState extends State<DownloadsPage>
    with SingleTickerProviderStateMixin {
  late final _tabs = TabController(
    length: 4,
    initialIndex: widget.showDownloaded ? 1 : 0,
    vsync: this,
  )..addListener(_tabChanged);
  final _sources = ['', '', '', ''];
  final _tvExport = GlobalKey<ExportTabState>();
  final _query = TextEditingController();
  final _searchField = FocusNode();
  bool _searching = false;
  Set<String>? _selection;
  bool _busy = false;
  final _enteredJobs = <Object>{};
  int? _profileEpoch;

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
      if (mounted &&
          _searching &&
          _searchField.context != null &&
          ModalRoute.isCurrentOf(context) == true) {
        _searchField.requestFocus();
      }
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
    final downloads = widget.downloads;
    final epoch = widget.store.profileEpoch;
    if (_busy || !downloads.available || _profileEpoch != epoch) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (error) {
      if (mounted &&
          epoch == widget.store.profileEpoch &&
          downloads.available) {
        showMessage(context, error.toString());
      }
    } finally {
      if (mounted &&
          epoch == widget.store.profileEpoch &&
          downloads.available) {
        await downloads.refresh();
      }
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _control(DownloadJob job) async {
    if (AppScope.of(context).television) {
      final guard = DownloadActionGuard(widget.downloads, [job]);
      if (_busy || !guard.current || !(job.active || job.resumable)) return;
      if (job.canRestart) {
        final action = await showChoicePanel<String>(
          context: context,
          library: true,
          grid: ChoiceGrid.sources,
          showCount: false,
          title: tr('{0} 第 {1} 集', [job.drama.title, job.episode.number]),
          options: [
            ChoiceOption('resume', tr('重试')),
            ChoiceOption('restart', tr('重新下载')),
          ],
          selected: 'resume',
        );
        if (!mounted || !guard.current || action == null) return;
        if (action == 'restart') return _restart(job);
      }
    }
    await _run(
      () => AppScope.of(context).repository.controlDownloads(
        job.active ? 'pause' : 'resume',
        id: job.id,
      ),
    );
  }

  Future<void> _restart(DownloadJob job) async {
    final guard = DownloadActionGuard(widget.downloads, [job]);
    if (_busy ||
        !await confirmRemoval(
          context,
          guard: guard,
          title: tr('重新下载第 {0} 集？', [job.episode.number]),
          message: tr('已下载的部分会删除，下载将从头开始。'),
          action: tr('重新下载'),
        ) ||
        !mounted ||
        !guard.current) {
      return;
    }
    await _run(
      () => AppScope.of(
        context,
      ).repository.controlDownloads('restart', id: job.id),
    );
  }

  void _controlAll(String command, List<DownloadJob> jobs) => _run(() async {
    final guard = DownloadActionGuard(widget.downloads, jobs);
    final result = await guard.control(command, [
      for (final job in jobs) job.id,
    ]);
    if (!mounted || !guard.allowed) return;
    if (result == null) {
      showMessage(context, tr('下载任务已变更，请重新选择'));
    } else if (result.failures.isNotEmpty) {
      showMessage(
        context,
        tr('{0} 集未能处理：{1}', [
          result.failures.length,
          result.failures.values.first,
        ]),
      );
    }
  });

  Future<void> _cancel(_View view) async {
    final ids = view.selection!;
    final guard = DownloadActionGuard(
      widget.downloads,
      view.pending.where((job) => ids.contains(job.id)),
    );
    if (_busy ||
        ids.isEmpty ||
        !await confirmRemoval(
          context,
          guard: guard,
          title: tr('取消下载 {0} 集？', [ids.length]),
          message: tr('已下载的部分会一起删除。'),
          action: tr('取消下载'),
        ) ||
        !mounted ||
        !guard.current) {
      return;
    }
    await _run(
      () => removeDownloads(
        context,
        ids.toList(),
        done: tr('已取消下载'),
        guard: guard,
      ),
    );
    if (mounted && guard.allowed) setState(() => _selection = null);
  }

  bool _selectable(DownloadJob job) =>
      !AppScope.of(context).television || job.active || job.resumable;

  List<DownloadJob> get _jobs => AppScope.of(context).television
      ? widget.downloads.televisionJobs
      : widget.downloads.jobs;

  bool _mergeAllowed(MergeTask task) =>
      widget.downloads.available &&
      widget.store.allowsSource(task.drama.source);

  _View _viewFor(int index) {
    final television = AppScope.of(context).television;
    final jobs = _jobs;
    final query = _query.text.trim().toLowerCase();
    bool matches(String title) =>
        query.isEmpty || title.toLowerCase().contains(query);
    final allPending = pendingDownloads(jobs);
    final sourceJobs = index == 0
        ? allPending
        : [
            for (final job in jobs)
              if (job.completed) job,
            if (television && index == 3)
              for (final task in widget.merges.tasks)
                if (task.state == MergeState.done && _mergeAllowed(task))
                  task.jobs.first,
          ];
    final sources = index == 2
        ? const <SourceSite>[]
        : [
            ...downloadSources(sourceJobs),
            if (television &&
                sourceJobs.any((job) => job.drama.source == linkSourceId))
              SourceSite.byId(linkSourceId),
          ];
    final source = sources.any((site) => site.id == _sources[index])
        ? _sources[index]
        : '';
    bool shown(Drama drama) => source.isEmpty || drama.source == source;
    final pending = [
      for (final job in allPending)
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
                  ? {
                      for (final job in pending)
                        if (_selectable(job)) job.id,
                    }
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
        if (!AppScope.of(context).television) ?_activeSourceChip(view),
        Expanded(
          child: ExportTab(
            key: AppScope.of(context).television
                ? _tvExport
                : const ValueKey('download-export'),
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
  Widget build(BuildContext context) =>
      LibraryLayout(context: context, child: _panels());

  Widget _panels() => ListenableBuilder(
    listenable: Listenable.merge([
      widget.store,
      widget.downloads,
      widget.converter,
      widget.merges,
      _tabs,
      _query,
    ]),
    builder: (context, _) {
      final television = AppScope.of(context).television;
      final changed =
          _profileEpoch != null && _profileEpoch != widget.store.profileEpoch;
      if (changed || !widget.downloads.available) {
        _selection = null;
        if (television) {
          _sources.fillRange(0, _sources.length, '');
          if (_searching) {
            _searching = false;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && !_searching) _query.clear();
            });
          }
        }
      }
      _profileEpoch = widget.store.profileEpoch;
      final index = _tabs.index;
      var view = _viewFor(index);
      if (television && view.selection != null) {
        if (!_editable(view)) {
          _selection = null;
          view = _viewFor(index);
        } else if (view.selection!.length != _selection!.length) {
          _selection = view.selection;
        }
      }
      final body = !widget.downloads.available
          ? StatusView(
              title: tr('当前用户没有下载权限'),
              icon: Icons.lock_outline_rounded,
            )
          : _page(context, index, view);
      if (television) return _television(context, view, body);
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
            : LayoutBuilder(
                builder: (context, constraints) => _wide(
                  context,
                  view,
                  swiped,
                  bottomActions:
                      view.selection != null &&
                      constraints.maxWidth <
                          720 * MediaQuery.textScalerOf(context).scale(14) / 14,
                ),
              ),
      );
    },
  );

  Widget _pauseAll(_View view) {
    final active = [
      for (final job in view.pending)
        if (job.active) job,
    ];
    final action = active.isEmpty || _busy
        ? null
        : () => _controlAll('pause', active);
    if (AppScope.of(context).television) {
      return BarButton(
        icon: Icons.pause_rounded,
        tooltip: tr('全部暂停'),
        onPressed: action,
      );
    }
    return libraryToolbarButton(
      context,
      tr('全部暂停'),
      action,
      icon: Icons.pause_rounded,
    );
  }

  Widget _resumeAll(_View view) {
    final paused = [
      for (final job in view.pending)
        if (job.resumable) job,
    ];
    final action = paused.isEmpty || _busy
        ? null
        : () => _controlAll('resume', paused);
    if (AppScope.of(context).television) {
      return BarButton(
        icon: Icons.play_arrow_rounded,
        tooltip: tr('全部继续'),
        onPressed: action,
      );
    }
    return libraryToolbarButton(
      context,
      tr('全部继续'),
      action,
      icon: Icons.play_arrow_rounded,
    );
  }

  bool _editable(_View view) => _pendingTab
      ? view.pending.any(_selectable)
      : _downloadedTab && view.downloaded.isNotEmpty;

  Widget _editButton(_View view) => LibraryButtonFocus(
    child: IconButton(
      tooltip: tr('编辑'),
      onPressed: _editable(view) ? () => setState(() => _selection = {}) : null,
      icon: const Icon(Icons.edit_outlined),
    ),
  );

  Widget _searchButton() => LibraryButtonFocus(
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
    return LibraryButtonFocus(
      child: IconButton(
        tooltip: switch (layout) {
          'wide' => tr('宽图布局'),
          'waterfall' => tr('瀑布流布局'),
          _ => tr('竖图布局'),
        },
        icon: Icon(switch (layout) {
          'wide' => Icons.view_module_rounded,
          'waterfall' => Icons.view_quilt_rounded,
          _ => Icons.grid_view_rounded,
        }, size: 22),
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
    height: LibraryLayout.searchHeight(context),
    controller: _query,
    focusNode: _searchField,
    autofocus: autofocus,
    onSubmitted: (_) {},
    letterKeyboard: widget.store.televisionKeyboard,
  );

  Widget? _filterButton(_View view) {
    if (view.sources.length < 2) return null;
    final active = view.source.isNotEmpty;
    return LibraryButtonFocus(
      child: IconButton(
        key: const ValueKey('download-source-filter'),
        tooltip: tr('筛选来源'),
        onPressed: () => _pickSource(view),
        icon: Icon(
          active ? Icons.filter_alt_rounded : Icons.filter_alt_outlined,
        ),
        color: active ? Theme.of(context).colorScheme.primary : null,
        style: IsleTheme.iconOverlay(context),
      ),
    );
  }

  Future<void> _pickSource(_View view) async {
    if (view.sources.length < 2) return;
    final epoch = widget.store.profileEpoch;
    final index = _tabs.index;
    ScrollChromeLock.acquire();
    try {
      final picked = await showChoicePanel<String>(
        context: context,
        library: true,
        title: tr('筛选来源'),
        options: [
          ChoiceOption('', tr('全部')),
          for (final site in view.sources) ChoiceOption(site.id, site.name),
        ],
        selected: view.source,
        grid: ChoiceGrid.sources,
        compact: true,
      );
      if (!mounted ||
          picked == null ||
          !widget.downloads.available ||
          epoch != widget.store.profileEpoch ||
          index != _tabs.index) {
        return;
      }
      setState(() => _sources[index] = picked);
    } finally {
      ScrollChromeLock.release();
    }
  }

  Widget? _activeSourceChip(_View view) {
    void clear() => setState(() => _sources[_tabs.index] = '');
    if (!AppScope.of(context).television) {
      return activeLibrarySource(
        context,
        sources: view.sources,
        source: view.source,
        onClear: clear,
      );
    }
    if (view.source.isEmpty) return null;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: LibraryLayout.inset(context)),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: LibraryButtonFocus(
          child: Tooltip(
            message: tr('清除筛选'),
            child: FilledButton.tonalIcon(
              onPressed: clear,
              icon: const Icon(Icons.close_rounded),
              label: Text(
                SourceSite.byId(view.source).name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        ),
      ),
    );
  }

  String _selectedTitle(Set<String> selection) => _downloadedTab
      ? tr('已选择 {0} 部', [selection.length])
      : tr('已选择 {0} 集', [selection.length]);

  Widget _clearMerges() {
    final television = AppScope.of(context).television;
    bool canClear() {
      final finished = widget.merges.tasks.where((task) => task.finished);
      return finished.isNotEmpty &&
          (!television || finished.every(_mergeAllowed));
    }

    return LibraryButtonFocus(
      child: IconButton(
        tooltip: tr('清除已结束'),
        onPressed: canClear()
            ? () {
                if (canClear()) widget.merges.clearFinished();
              }
            : null,
        icon: const Icon(Icons.clear_all_rounded),
      ),
    );
  }

  Future<void> _mergeSelected(_View view) async {
    final groups = [
      for (final item in view.downloaded)
        if (view.selection!.contains(item.drama.id)) item.episodes,
    ];
    final guard = DownloadActionGuard(
      widget.downloads,
      groups.expand((e) => e),
    );
    if (_busy || !guard.current) return;
    setState(() => _busy = true);
    final queued = await enqueueMerges(context, widget.merges, groups);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (queued && guard.allowed) _selection = null;
    });
  }

  Future<void> _exportSelected(_View view) async {
    if (_busy) return;
    final selection = _selection;
    final jobs = [
      for (final item in view.downloaded)
        if (view.selection!.contains(item.drama.id)) ...item.episodes,
    ];
    if (jobs.isEmpty) return;
    setState(() => _busy = true);
    try {
      final result = await exportDownloadedEpisodes(
        context,
        widget.downloads,
        jobs,
      );
      if (mounted && result != null && identical(_selection, selection)) {
        setState(() => _selection = null);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _removeSelected(_View view) async {
    final items = [
      for (final item in view.downloaded)
        if (view.selection!.contains(item.drama.id)) item,
    ];
    final jobs = [for (final item in items) ...item.episodes];
    final ids = [for (final job in jobs) job.id];
    final guard = DownloadActionGuard(widget.downloads, jobs);
    if (_busy ||
        ids.isEmpty ||
        !await confirmRemoval(
          context,
          guard: guard,
          title: tr('删除 {0} 部剧？', [items.length]),
          message: tr('共 {0} 集，视频文件会一起删除。', [ids.length]),
          action: tr('删除'),
        ) ||
        !mounted ||
        !guard.current) {
      return;
    }
    await _run(
      () => removeDownloads(context, ids, done: tr('已删除'), guard: guard),
    );
    if (mounted && guard.allowed) setState(() => _selection = null);
  }

  List<Widget> _selectionActions(_View view, {bool compact = false}) {
    if (!_downloadedTab) {
      return [_restartSelectedButton(view), _cancelButton(view)];
    }
    final narrow = compact && supportsDownloadExport;
    return [
      _mergeSelectedButton(view, compact: narrow),
      if (supportsDownloadExport) _exportSelectedButton(view, compact: narrow),
      _removeSelectedButton(view, compact: narrow),
    ];
  }

  Widget _restartSelectedButton(_View view) {
    final selection = view.selection!;
    return LibraryButtonFocus(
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
    final guard = DownloadActionGuard(widget.downloads, jobs);
    if (_busy ||
        jobs.isEmpty ||
        !await confirmRemoval(
          context,
          guard: guard,
          title: tr('重新开始下载 {0} 集？', [jobs.length]),
          message: tr('已下载的部分会删除，下载将从头开始。'),
          action: tr('重新开始下载'),
        ) ||
        !mounted ||
        !guard.current) {
      return;
    }
    _controlAll('restart', jobs);
    if (mounted) setState(() => _selection = null);
  }

  Widget _removeSelectedButton(_View view, {required bool compact}) {
    final colors = Theme.of(context).colorScheme;
    final selection = view.selection!;
    return LibraryButtonFocus(
      child: FilledButton.icon(
        style: FilledButton.styleFrom(
          backgroundColor: colors.error,
          foregroundColor: colors.onError,
          padding: compact ? const EdgeInsets.symmetric(horizontal: 6) : null,
        ),
        onPressed: selection.isEmpty || _busy
            ? null
            : () => _removeSelected(view),
        icon: const Icon(Icons.delete_outline_rounded, size: 18),
        label: Text(tr('删除'), maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
    );
  }

  Widget _mergeSelectedButton(_View view, {required bool compact}) {
    final selection = view.selection!;
    return LibraryButtonFocus(
      child: FilledButton.icon(
        style: compact
            ? FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 6),
              )
            : null,
        onPressed: selection.isEmpty || _busy
            ? null
            : () => _mergeSelected(view),
        icon: const Icon(Icons.merge_rounded, size: 18),
        label: Text(
          compact || selection.isEmpty
              ? tr('合并')
              : tr('各自合并 {0} 部', [selection.length]),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );
  }

  Widget _exportSelectedButton(_View view, {required bool compact}) =>
      LibraryButtonFocus(
        child: FilledButton.tonalIcon(
          style: compact
              ? FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                )
              : null,
          onPressed: view.selection!.isEmpty || _busy
              ? null
              : () => _exportSelected(view),
          icon: const Icon(Icons.drive_folder_upload_outlined, size: 18),
          label: Text(tr('导出'), maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      );

  Widget _selectAll(_View view) {
    final all = _downloadedTab
        ? {for (final item in view.downloaded) item.drama.id}
        : {
            for (final job in view.pending)
              if (_selectable(job)) job.id,
          };
    return librarySelectAll(
      context,
      ids: all,
      selected: view.selection!.length,
      onChanged: (ids) => setState(() => _selection = ids),
    );
  }

  Widget _cancelButton(_View view) {
    final colors = Theme.of(context).colorScheme;
    final selection = view.selection!;
    return LibraryButtonFocus(
      child: FilledButton.icon(
        style: FilledButton.styleFrom(
          backgroundColor: colors.error,
          foregroundColor: colors.onError,
        ),
        onPressed: selection.isEmpty || _busy ? null : () => _cancel(view),
        icon: const Icon(Icons.close_rounded, size: 18),
        label: Text(tr('取消下载')),
      ),
    );
  }

  List<String> _tabLabels() {
    final jobs = _jobs;
    final pending = pendingDownloads(jobs).length;
    final downloaded = downloadedDramas(jobs).length;
    final active = AppScope.of(context).television
        ? widget.merges.tasks
              .where((task) => !task.finished && _mergeAllowed(task))
              .length
        : widget.merges.active;
    return [
      pending == 0 ? tr('下载中') : tr('下载中 {0}', [pending]),
      downloaded == 0 ? tr('已下载') : tr('已下载 {0}', [downloaded]),
      active == 0 ? tr('合并') : tr('合并 {0}', [active]),
      tr('导出'),
    ];
  }

  PreferredSizeWidget _tabBar(
    BuildContext context, {
    List<Widget> actions = const [],
  }) {
    final inset = LibraryLayout.inset(context);
    final padding = LibraryLayout.tabPadding(context);
    const fontSize = 16.0;
    final height = LibraryLayout.tabHeight(context, fontSize);
    Tab tab(String text) => Tab(height: height - 2, text: text);
    return PreferredSize(
      preferredSize: Size.fromHeight(height),
      child: SizedBox(
        height: height,
        child: Padding(
          padding: EdgeInsets.only(left: inset - padding, right: inset),
          child: Row(
            children: [
              Expanded(
                child: TabBar(
                  controller: _tabs,
                  isScrollable: true,
                  tabAlignment: TabAlignment.start,
                  labelPadding: EdgeInsets.symmetric(horizontal: padding),
                  labelStyle: TextStyle(
                    fontSize: fontSize,
                    fontWeight: FontWeight.w700,
                  ),
                  unselectedLabelStyle: TextStyle(
                    fontSize: fontSize,
                    fontWeight: FontWeight.w500,
                  ),
                  tabs: _tabLabels().map(tab).toList(),
                ),
              ),
              ...actions,
            ],
          ),
        ),
      ),
    );
  }

  Widget _phone(BuildContext context, _View view, Widget body) {
    final selection = view.selection;
    final height = LibraryLayout.toolbarHeight(context);
    final end = LibraryLayout.inset(context) - 8;
    final browsing = selection == null && !_searching;
    final actions = [
      if (browsing) ...[
        _searchButton(),
        ?_filterButton(view),
        if (_editable(view)) _editButton(view),
        if (_mergeTab) _clearMerges(),
      ],
    ];
    final extra = [
      if (browsing && _pendingTab && view.pending.isNotEmpty) ...[
        _pauseAll(view),
        _resumeAll(view),
      ],
      if (browsing && _downloadedTab) _layoutButton(),
    ];
    final available =
        MediaQuery.sizeOf(context).width -
        MediaQuery.paddingOf(context).horizontal;
    final split =
        available <
        kToolbarHeight +
            16 +
            end +
            (actions.length + extra.length) *
                LibraryLayout.target(context).width +
            MediaQuery.textScalerOf(context).scale(21) * 4;
    return Scaffold(
      appBar: selection == null
          ? AppBar(
              toolbarHeight: height,
              titleSpacing: _searching ? 0 : 8,
              leading: _searching
                  ? IconButton(
                      tooltip: tr('退出搜索'),
                      onPressed: _stopSearch,
                      icon: const Icon(Icons.close_rounded),
                    )
                  : null,
              title: _searching
                  ? _searchFieldWidget(autofocus: true)
                  : Text(
                      tr('下载'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
              actions: [
                ...actions,
                if (!split) ...extra,
                SizedBox(width: end),
              ],
              bottom: _tabBar(context, actions: split ? extra : const []),
            )
          : AppBar(
              toolbarHeight: height,
              leading: IconButton(
                tooltip: tr('退出编辑'),
                onPressed: () => setState(() => _selection = null),
                icon: const Icon(Icons.close_rounded),
              ),
              title: Text(
                _selectedTitle(selection),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              actions: [
                _selectAll(view),
                SizedBox(width: end),
              ],
            ),
      body: SafeArea(top: false, bottom: false, child: body),
      bottomNavigationBar: selection == null ? null : _selectionBar(view),
    );
  }

  Widget _selectionBar(_View view) =>
      LibraryActionBar(actions: _selectionActions(view, compact: true));

  bool _backFromTelevision() {
    if (_selection != null) {
      setState(() => _selection = null);
    } else if (_tvExport.currentState?.clearSelection() == true) {
      return true;
    } else if (_searching) {
      _stopSearch();
    } else {
      return false;
    }
    return true;
  }

  Widget _television(BuildContext context, _View view, Widget body) {
    final selection = view.selection;
    final available = widget.downloads.available;
    final labels = _tabLabels();
    return TelevisionGroupPage(
      key: ValueKey((_profileEpoch, available)),
      title: tr('下载'),
      labels: labels,
      index: _tabs.index,
      onSelected: (index) => _tabs.index = index,
      editing: selection != null,
      searching: _searching,
      onBack: _backFromTelevision,
      header: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LibraryToolbar(
            title: Text(
              selection == null
                  ? labels[_tabs.index]
                  : _selectedTitle(selection),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
            ),
            actions: [
              if (selection != null) ...[
                _selectAll(view),
                ..._selectionActions(view, compact: true),
                libraryTextButton(tr('完成'), _backFromTelevision),
              ] else if (_searching) ...[
                SizedBox(width: 260, child: _searchFieldWidget()),
                if (_editable(view)) _editButton(view),
                BarButton(
                  tooltip: tr('退出搜索'),
                  onPressed: _stopSearch,
                  icon: Icons.close_rounded,
                ),
              ] else if (available) ...[
                _searchButton(),
                ?_filterButton(view),
                if (_pendingTab && view.pending.isNotEmpty) ...[
                  _pauseAll(view),
                  _resumeAll(view),
                ],
                if (_editable(view)) _editButton(view),
                if (_mergeTab) _clearMerges(),
                if (_downloadedTab) _layoutButton(),
              ],
            ],
          ),
          if (available && selection == null) ?_activeSourceChip(view),
        ],
      ),
      child: body,
    );
  }

  Widget _wide(
    BuildContext context,
    _View view,
    Widget body, {
    required bool bottomActions,
  }) => Scaffold(
    bottomNavigationBar: bottomActions ? _selectionBar(view) : null,
    body: SafeArea(
      bottom: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LibraryToolbar(
            leading: ToggleIconSwitcher(
              child: view.selection == null
                  ? const BackButton(key: ValueKey('back'))
                  : IconButton(
                      key: const ValueKey('close'),
                      tooltip: tr('退出编辑'),
                      onPressed: () => setState(() => _selection = null),
                      icon: const Icon(Icons.close_rounded),
                    ),
            ),
            title: FadeSwitcher(
              duration: Motion.short,
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                view.selection == null
                    ? tr('下载')
                    : _selectedTitle(view.selection!),
                key: ValueKey(view.selection == null),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: view.selection == null
                    ? libraryToolbarTitle(context)
                    : Theme.of(context).textTheme.titleLarge,
              ),
            ),
            actions: [
              if (view.selection == null && !_searching) ...[
                _searchButton(),
                ?_filterButton(view),
              ],
              if (view.selection == null && _searching) ...[
                SizedBox(
                  width: (MediaQuery.sizeOf(context).width - 400).clamp(
                    160.0,
                    280.0,
                  ),
                  child: _searchFieldWidget(autofocus: true),
                ),
                IconButton(
                  tooltip: tr('退出搜索'),
                  onPressed: _stopSearch,
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
              if (view.selection != null) ...[
                _selectAll(view),
                if (!bottomActions) ..._selectionActions(view),
                libraryTextButton(
                  tr('完成'),
                  () => setState(() => _selection = null),
                ),
              ] else if (!_searching) ...[
                if (_pendingTab && view.pending.isNotEmpty) ...[
                  _pauseAll(view),
                  _resumeAll(view),
                ],
                if (_editable(view)) _editButton(view),
                if (_mergeTab) _clearMerges(),
                if (_downloadedTab) _layoutButton(),
              ],
            ],
          ),
          _tabBar(context),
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

  int? Function(Key)? _indexFor<T>(
    List<T> items,
    Object Function(T) id, {
    int offset = 0,
  }) {
    if (!AppScope.of(context).television) return null;
    return (key) {
      if (key is! ValueKey) return null;
      final i = items.indexWhere((item) => id(item) == key.value);
      return i < 0 ? null : i + offset;
    };
  }

  Widget _pendingBody(BuildContext context, _View view) {
    if (view.pending.isEmpty) {
      return StatusView(
        title: tr('没有正在下载的剧集'),
        message: _missingHint(context),
        icon: Icons.download_rounded,
      );
    }
    final inset = LibraryLayout.inset(context);
    final television = AppScope.of(context).television;
    final counts = <String, int>{};
    for (final job in view.pending) {
      counts[job.state] = (counts[job.state] ?? 0) + 1;
    }
    final processing = view.pending
        .where((job) => job.converting && !widget.converter.isWaiting(job.id))
        .length;
    final waiting = view.pending
        .where((job) => job.converting && widget.converter.isWaiting(job.id))
        .length;
    final summary = [
      for (final (state, label) in [
        ('downloading', tr('下载中')),
        ('queued', tr('等待')),
        ('paused', tr('已暂停')),
        ('failed', tr('失败')),
      ])
        if (counts[state] case final count?) '$label $count',
      if (processing > 0) '${tr('处理中')} $processing',
      if (waiting > 0) '${tr('等待处理')} $waiting',
    ].join(' · ');
    return ListView.separated(
      padding: EdgeInsets.fromLTRB(inset, 8, inset, 32),
      itemCount: view.pending.length + 1,
      findItemIndexCallback: _indexFor(
        view.pending,
        (job) => job.id,
        offset: 1,
      ),
      separatorBuilder: (_, index) =>
          SizedBox(height: index == 0 ? 4 : (television ? 12 : 8)),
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
                waiting: widget.converter.isWaiting(view.pending[index - 1].id),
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
    final television = AppScope.of(context).television;
    final query = _query.text.trim().toLowerCase();
    final tasks = [
      for (final task in widget.merges.tasks.reversed)
        if ((!television || _mergeAllowed(task)) &&
            (query.isEmpty || task.drama.title.toLowerCase().contains(query)))
          task,
    ];
    if (tasks.isEmpty) {
      return StatusView(
        title: tr('没有合并任务'),
        message: tr('在已下载的剧集里选择多集，或在「已下载」点「编辑」合并整部剧'),
        icon: Icons.merge_rounded,
      );
    }
    final inset = LibraryLayout.inset(context);
    return ListView.separated(
      padding: EdgeInsets.fromLTRB(inset, 12, inset, 32),
      itemCount: tasks.length,
      findItemIndexCallback: _indexFor(tasks, (task) => task.id),
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) => _MergeRow(
        key: ValueKey(tasks[index].id),
        task: tasks[index],
        onCancel: () {
          final task = tasks[index];
          if (!television || _mergeAllowed(task)) widget.merges.cancel(task);
        },
      ),
    );
  }

  Widget _downloadedTile(
    BuildContext context,
    _View view,
    DownloadedDrama item,
    double tile,
    double coverAspect,
    int index,
    int columns,
  ) {
    final television = AppScope.of(context).television;
    Widget poster(FocusNode? node) => ProgressPoster(
      focusNode: node,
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
          : television
          ? () => _toggle(item.drama.id)
          : null,
    );
    final key = ValueKey(item.drama.id);
    if (television) return _TelevisionPoster(key: key, builder: poster);
    return Focus(
      key: key,
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, event) =>
          wrapGridRow(index, columns, view.downloaded.length, event),
      child: poster(null),
    );
  }

  Widget _downloadedWaterfall(
    BuildContext context,
    _View view,
    double width,
    double inset,
  ) => CoverAspectBuilder(
    dramaIds: view.downloaded.map((item) => item.drama.id),
    builder: (context) {
      final aspects = [
        for (final item in view.downloaded)
          CoverAspectCache.of(item.drama.id) ?? waterfallCoverAspect,
      ];
      return CustomScrollView(
        slivers: [
          SliverPadding(
            padding: EdgeInsets.fromLTRB(inset, 12, inset, 32),
            sliver: SliverWaterfall(
              width: width,
              itemCount: view.downloaded.length,
              estimateHeight: (context, index, tile) =>
                  ProgressPoster.extentFor(
                    context,
                    tile,
                    coverAspect: aspects[index],
                  ),
              itemBuilder: (context, index, tile) => _downloadedTile(
                context,
                view,
                view.downloaded[index],
                tile,
                aspects[index],
                index,
                1,
              ),
            ),
          ),
        ],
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
    final inset = LibraryLayout.inset(context);
    final layout = widget.store.downloadLayout;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!AppScope.of(context).television) ?_activeSourceChip(view),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final width = (constraints.maxWidth - inset * 2).clamp(
                0.0,
                constraints.maxWidth,
              );
              if (layout == 'waterfall') {
                return _downloadedWaterfall(context, view, width, inset);
              }
              final grid = progressPosterGrid(
                context,
                width,
                wide: layout == 'wide',
                overlayCaption: false,
              );
              return GridView.builder(
                padding: EdgeInsets.fromLTRB(inset, 12, inset, 32),
                gridDelegate: grid.delegate,
                itemCount: view.downloaded.length,
                findChildIndexCallback: _indexFor(
                  view.downloaded,
                  (item) => item.drama.id,
                ),
                itemBuilder: (context, index) => _downloadedTile(
                  context,
                  view,
                  view.downloaded[index],
                  grid.tile,
                  grid.aspect,
                  index,
                  grid.delegate.crossAxisCount,
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _TelevisionPoster extends StatefulWidget {
  const _TelevisionPoster({super.key, required this.builder});
  final Widget Function(FocusNode) builder;

  @override
  State<_TelevisionPoster> createState() => _TelevisionPosterState();
}

class _TelevisionPosterState extends State<_TelevisionPoster> {
  final _focus = FocusNode(descendantsAreFocusable: false);

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(_focus);
}

class _JobRow extends StatelessWidget {
  const _JobRow({
    super.key,
    required this.job,
    required this.conversion,
    required this.waiting,
    required this.selected,
    required this.busy,
    required this.onToggle,
    required this.onSelect,
    required this.onControl,
    required this.onRestart,
  });
  final DownloadJob job;
  final double? conversion;
  final bool waiting;
  final bool? selected;
  final bool busy;
  final VoidCallback onToggle;
  final VoidCallback onSelect;
  final VoidCallback onControl;
  final VoidCallback onRestart;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final isle = isIsleDownloadSkin(context);
    final television = AppScope.of(context).television;
    final selectable = !television || job.active || job.resumable;
    final corners = downloadGroupRadius(context);
    final downloading = job.state == 'downloading';
    final failed = job.state == 'failed';
    final converted = (conversion ?? 0) > 0 ? conversion : null;
    final state = downloading
        ? '${(job.progress * 100).round()}%'
        : waiting
        ? tr('等待处理')
        : converted != null
        ? '${job.stateLabel} ${(converted * 100).round()}%'
        : job.stateLabel;
    final detail = switch (job.state) {
      'failed' => localizeNativeMessage(job.error),
      'queued' || 'converting' => '',
      _ when job.total > 0 =>
        '${formatBytes(job.bytes)} / ${formatBytes(job.total)}',
      _ when job.bytes > 0 => formatBytes(job.bytes),
      _ => '',
    };
    final title = tr('{0} 第 {1} 集', [job.drama.title, job.episode.number]);
    final controls = [
      if (selected == null && !job.converting && selectable)
        LibraryButtonFocus(
          child: IconButton.filledTonal(
            tooltip: failed && television
                ? tr('重试')
                : job.active
                ? tr('暂停')
                : tr('继续下载'),
            onPressed: busy ? null : onControl,
            icon: ToggleIconSwitcher(
              child: Icon(
                key: ValueKey((failed, job.active)),
                job.active && !failed
                    ? Icons.pause_rounded
                    : Icons.play_arrow_rounded,
              ),
            ),
          ),
        ),
      if (selected == null && job.canRestart && selectable)
        IconButton(
          tooltip: tr('重新下载'),
          onPressed: busy ? null : onRestart,
          icon: const Icon(Icons.restart_alt_rounded),
        ),
    ];
    final info = ExcludeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 6,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 2,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                job.drama.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                tr('第 {0} 集', [job.episode.number]),
                style: TextStyle(fontSize: 14, color: colors.onSurfaceVariant),
              ),
              DefaultTextStyle.merge(
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                child: SourceTag(job.drama.source),
              ),
            ],
          ),
          LinearProgressIndicator(
            value: job.converting ? converted : job.progress,
            minHeight: 4,
            borderRadius: BorderRadius.circular(2),
            color: downloading || job.converting ? null : colors.outline,
          ),
          _taskStatus(
            colors,
            state,
            detail,
            active: downloading || job.converting,
            failed: failed,
          ),
        ],
      ),
    );
    final tile = Material(
      color: isle && selected == true
          ? colors.primaryContainer
          : colors.surfaceContainer,
      shape: RoundedRectangleBorder(
        borderRadius: corners,
        side: !isle && selected == true
            ? BorderSide(color: colors.primary, width: 2)
            : BorderSide.none,
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: !selectable
            ? null
            : selected != null
            ? onToggle
            : television
            ? onControl
            : null,
        onLongPress: selected == null && selectable ? onSelect : null,
        child: ExcludeFocus(
          excluding: television,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final compact =
                    constraints.maxWidth <
                    176 + MediaQuery.textScalerOf(context).scale(15) * 12;
                return Row(
                  spacing: compact ? 8 : 16,
                  children: [
                    if (selected case final selected? when selectable)
                      Checkbox(value: selected, onChanged: (_) => onToggle()),
                    SizedBox(
                      width: 48,
                      height: 72,
                      child: DramaCover(
                        drama: job.drama,
                        radius: downloadThumbnailRadius(context),
                        details: false,
                      ),
                    ),
                    Expanded(child: info),
                    if (controls.isNotEmpty)
                      Flex(
                        direction: compact ? Axis.vertical : Axis.horizontal,
                        mainAxisSize: MainAxisSize.min,
                        spacing: compact ? 4 : 16,
                        children: controls,
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
    return Semantics(
      label: [title, state, if (detail.isNotEmpty) detail].join(tr('，')),
      checked: selectable ? selected : null,
      child: FocusRing(
        radius: isPictorialDownloadSkin(context) ? corners.topLeft.x : 16,
        scale: television ? 1 : 1.06,
        child: selectable
            ? tile
            : Focus(descendantsAreFocusable: false, child: tile),
      ),
    );
  }
}

Widget _taskStatus(
  ColorScheme colors,
  String state,
  String detail, {
  required bool active,
  required bool failed,
  int detailLines = 1,
}) {
  final secondary = TextStyle(fontSize: 12, color: colors.onSurfaceVariant);
  return Wrap(
    spacing: 12,
    runSpacing: 2,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      Text(
        state,
        style: secondary.copyWith(
          fontWeight: FontWeight.w600,
          color: failed
              ? colors.error
              : active
              ? colors.primary
              : null,
        ),
      ),
      if (detail.isNotEmpty)
        Text(
          detail,
          maxLines: detailLines,
          overflow: TextOverflow.ellipsis,
          style: secondary,
        ),
    ],
  );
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
    final row = Semantics(
      label: [
        task.fileName,
        state,
        if (detail.isNotEmpty) detail,
      ].join(tr('，')),
      child: Material(
        color: colors.surfaceContainer,
        borderRadius: downloadGroupRadius(context),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            spacing: 16,
            children: [
              SizedBox(
                width: 48,
                height: 72,
                child: DramaCover(
                  drama: task.drama,
                  radius: downloadThumbnailRadius(context),
                  details: false,
                ),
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
                      _taskStatus(
                        colors,
                        state,
                        detail,
                        active: running,
                        failed: failed,
                        detailLines: 2,
                      ),
                    ],
                  ),
                ),
              ),
              if (!task.finished)
                LibraryButtonFocus(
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
    if (!AppScope.of(context).television) return row;
    return FocusRing(
      radius: downloadGroupRadius(context).topLeft.x,
      scale: 1,
      child: task.finished
          ? Focus(descendantsAreFocusable: false, child: row)
          : InkWell(
              onTap: onCancel,
              child: ExcludeFocus(child: row),
            ),
    );
  }
}
