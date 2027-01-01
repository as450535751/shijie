import 'dart:async';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../catalog_updates.dart';
import '../../core_bridge.dart';
import '../../danmaku_models.dart';
import '../../download_collections.dart';
import '../../download_export.dart';
import '../../episode_routes.dart';
import '../../merge_queue.dart';
import '../../download_overview.dart';
import '../../local_store.dart';
import '../../media_pipeline.dart';
import '../../models.dart';
import '../../platform_capabilities.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../player/docked_playback_bar.dart';
import '../player/playback_handle.dart';
import '../player/playback_page.dart';
import '../search/library_controls.dart';
import '../shell/app_shell.dart';
import '../theme/motion.dart';
import '../widgets/bar_button.dart';
import '../widgets/cover_image.dart';
import '../widgets/focus_ring.dart';
import '../widgets/library_layout.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/status_view.dart';
import '../widgets/television_group_page.dart';
import 'download_actions.dart';
import 'merge_actions.dart';
import 'download_skin.dart';

Future<void> openDownloadedDramaPlayback(
  BuildContext context,
  LocalStore store,
  DownloadedDrama item,
  int index, {
  DownloadOverview? downloads,
}) async {
  if (index < 0 || index >= item.episodes.length) return;
  final app = AppScope.of(context);
  final local = app.television
      ? _TelevisionDownloads(app.repository, store, item, downloads)
      : null;
  if (local != null && !local.allowed) {
    showMessage(context, tr('当前用户无法下载此剧'));
    return;
  }
  final episode = item.episodes[index].episode;
  final watch = store.watched(item.drama.id);
  final position = watch?.episode == episode.number && !watch!.finished
      ? watch.position
      : 0.0;
  final background = app.backgroundPlayback;
  final docked = app.television
      ? null
      : background?.takeMatching(
          item.drama.id,
          episodeCount: item.episodes.length,
          index: index,
          episodeNumber: episode.number,
        );
  final PlaybackHandle handle;
  if (docked != null) {
    handle = docked;
    if (index != handle.session.index) {
      handle.session.start(index, position: position);
    } else if (handle.session.paused) {
      handle.session.setPlaying(true);
    }
  } else {
    background?.stop();
    handle = PlaybackHandle(
      repository: local ?? app.repository,
      store: store,
      detail:
          local?.playlist ??
          DramaDetail(item.drama, [
            for (final job in item.episodes) job.episode,
          ]),
      index: index,
      position: position,
      preopen:
          !app.television &&
          store.playbackPreferences.preopens(television: app.television),
      television: app.television,
    );
    handle.session.start(index, position: position);
  }
  final navigator = Navigator.of(context, rootNavigator: true);
  final route = MaterialPageRoute<void>(
    builder: (_) => PlaybackPage(store: store, handle: handle),
  );
  void checkAccess() {
    if (local == null || local.allowed) return;
    handle.session.setPlaying(false);
    scheduleMicrotask(() {
      if (navigator.mounted && route.isActive) navigator.removeRoute(route);
    });
  }

  if (local != null) store.addListener(checkAccess);
  try {
    await navigator.push(route);
  } finally {
    if (local != null) store.removeListener(checkAccess);
  }
}

class _TelevisionDownloads extends AppRepository {
  _TelevisionDownloads(
    this._repository,
    this._store,
    this._item,
    this._downloads,
  ) : _epoch = _store.profileEpoch;

  final AppRepository _repository;
  final LocalStore _store;
  final DownloadedDrama _item;
  final DownloadOverview? _downloads;
  final int _epoch;

  bool get allowed =>
      _store.profileEpoch == _epoch &&
      _store.canDownload &&
      _repository.supportsDownloads &&
      _store.allowsSource(_item.drama.source);

  late final playlist = _playlist();

  DramaDetail _playlist() {
    final episodes = [for (final job in _item.episodes) job.episode];
    if (extractDetailRoutes(episodes).isEmpty) {
      return DramaDetail(_item.drama, episodes);
    }
    return DramaDetail(_item.drama, [
      for (final episode in episodes)
        Episode({...episode.raw, 'title': episode.label}, episode.number),
    ]);
  }

  DownloadJob _job(Drama drama, Episode episode) {
    if (!allowed) throw AppFailure(tr('当前用户无法下载此剧'));
    final job = _item.episodes
        .where(
          (job) =>
              job.completed &&
              job.drama.id == drama.id &&
              job.drama.source == drama.source &&
              job.episode.number == episode.number &&
              job.episode.id == episode.id,
        )
        .firstOrNull;
    if (job == null) throw AppFailure(tr('下载任务已变更，请重新选择'));
    return job;
  }

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) => localPlayback(drama, episode);

  @override
  Future<PlaybackPlan> localPlayback(Drama drama, Episode episode) async {
    final job = _job(drama, episode);
    final downloads = _downloads;
    final guard = downloads == null
        ? null
        : DownloadActionGuard(downloads, [job]);
    if (guard?.current == false) throw AppFailure(tr('下载任务已变更，请重新选择'));
    final plan = await _repository.localPlayback(job.drama, job.episode);
    if (allowed &&
        guard?.current != false &&
        plan != null &&
        plan.local &&
        plan.url.isNotEmpty) {
      return plan;
    }
    if (plan != null && plan.session.isNotEmpty) {
      await _repository.release(plan.session);
    }
    if (!allowed) throw AppFailure(tr('当前用户无法下载此剧'));
    if (guard?.current == false) throw AppFailure(tr('下载任务已变更，请重新选择'));
    throw AppFailure(
      tr('第 {0} 集本地文件不可用', [episode.number]),
      code: 'local_media',
    );
  }

  @override
  Future<PlaybackPlan> resolveOnline(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) async {
    final job = _job(drama, episode);
    if (drama.source == linkSourceId) {
      return localPlayback(drama, episode);
    }
    final plan = await _repository.resolveOnline(
      job.drama,
      job.episode,
      quality: quality,
    );
    if (allowed) return plan;
    if (plan.session.isNotEmpty) await _repository.release(plan.session);
    throw AppFailure(tr('当前用户无法下载此剧'));
  }

  @override
  Future<PlaybackPlan> fallback(PlaybackPlan current) {
    if (!allowed || current.local) throw AppFailure(tr('下载任务已变更，请重新选择'));
    return _repository.fallback(current);
  }

  @override
  Future<DanmakuPage> danmaku(
    PlaybackPlan plan, {
    required int startMs,
    required int durationMs,
  }) async {
    if (!allowed || plan.local && !plan.danmakuLocal) {
      return DanmakuPage(
        episodeId: plan.danmakuId,
        startMs: startMs,
        nextMs: durationMs,
        items: const [],
      );
    }
    return _repository.danmaku(plan, startMs: startMs, durationMs: durationMs);
  }

  @override
  Future<void> cancelDanmaku() => _repository.cancelDanmaku();

  @override
  Future<void> cancelPlayback() => _repository.cancelPlayback();

  @override
  Future<void> release(String session) => _repository.release(session);

  @override
  Future<List<DownloadJob>> downloads() async =>
      allowed ? _downloads?.jobs ?? _item.episodes : const [];

  @override
  CatalogUpdates get catalogUpdates => _repository.catalogUpdates;

  @override
  Future<void> initialize() async {}

  @override
  Future<DramaDetail> detail(Drama drama) async => playlist;

  @override
  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String category = '',
    String lane = '',
    bool force = false,
  }) => cached(source, category: category);

  @override
  Future<CatalogPage> cached(String source, {String category = ''}) =>
      _repository.cached(source, category: category);

  @override
  String? knownCover(Drama drama, {bool thumbnail = false}) =>
      _repository.knownCover(drama, thumbnail: thumbnail);

  @override
  Future<String> cover(Drama drama, {bool force = false}) async =>
      knownCover(drama) ?? '';
}

class DownloadedDramaPage extends StatefulWidget {
  const DownloadedDramaPage({
    super.key,
    required this.store,
    required this.downloads,
    required this.merges,
    required this.drama,
  });
  final LocalStore store;
  final DownloadOverview downloads;
  final MergeQueue merges;
  final Drama drama;

  @override
  State<DownloadedDramaPage> createState() => _DownloadedDramaPageState();
}

class _DownloadedDramaPageState extends State<DownloadedDramaPage> {
  DownloadCollectionUpdater? _updater;
  Set<String>? _selection;
  bool _busy = false;
  bool _playing = false;
  int? _profileEpoch;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updater ??= DownloadCollectionUpdater(
      AppScope.of(context).repository,
      widget.store,
    );
  }

  @override
  void dispose() {
    _updater?.dispose();
    super.dispose();
  }

  Future<void> _fill(Drama drama) async {
    final epoch = widget.store.profileEpoch;
    bool allowed() =>
        mounted &&
        epoch == widget.store.profileEpoch &&
        widget.downloads.available &&
        widget.store.allowsSource(drama.source);
    if (!allowed()) return;
    final updater = _updater!;
    final inspection = updater.inspect(drama, widget.downloads.jobs)..ignore();
    final plan = await showDialog<DownloadFill>(
      context: context,
      builder: (context) => _FillDialog(inspection: inspection),
    );
    if (plan == null || !allowed()) return;
    await updater.fill(plan);
    if (!mounted || !allowed()) return;
    showMessage(context, updater.error ?? updater.status);
    await widget.downloads.refresh();
  }

  Future<void> _remove(DownloadedDrama item, Set<String> ids) async {
    final downloads = widget.downloads;
    final jobs = item.episodes.where((job) => ids.contains(job.id)).toList();
    final guard = DownloadActionGuard(downloads, jobs);
    if (_busy ||
        ids.isEmpty ||
        jobs.length != ids.length ||
        !await confirmRemoval(
          context,
          guard: guard,
          title: tr('删除 {0} 集？', [ids.length]),
          message: tr('视频文件会一起删除。'),
          action: tr('删除'),
        ) ||
        !mounted) {
      return;
    }
    if (!guard.current) {
      setState(() => _selection = null);
      return;
    }
    setState(() => _busy = true);
    try {
      final removed = await removeDownloads(
        context,
        ids.toList(),
        done: tr('已删除'),
        guard: guard,
      );
      if (!mounted || !guard.allowed) return;
      await downloads.refresh();
      if (!mounted || !guard.allowed) return;
      if (removed &&
          !downloads.jobs.any(
            (job) => job.completed && job.drama.id == item.drama.id,
          ) &&
          ModalRoute.isCurrentOf(context) == true) {
        Navigator.pop(context);
      } else {
        setState(() => _selection = null);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _merge(DownloadedDrama item, Set<String> ids) async {
    final jobs = item.episodes.where((job) => ids.contains(job.id)).toList();
    final guard = DownloadActionGuard(widget.downloads, jobs);
    if (_busy || !guard.current) return;
    setState(() => _busy = true);
    final queued = await enqueueMerges(context, widget.merges, [jobs]);
    if (!mounted) return;
    if (!guard.allowed) {
      setState(() {
        _busy = false;
        _selection = null;
      });
      return;
    }
    setState(() {
      _busy = false;
      if (queued) _selection = null;
    });
  }

  Future<void> _export(DownloadedDrama item, Set<String> ids) async {
    if (_busy || !widget.store.canDownload) return;
    final epoch = widget.store.profileEpoch;
    final jobs = item.episodes.where((job) => ids.contains(job.id)).toList();
    if (jobs.isEmpty) return;
    final downloads = widget.downloads;
    setState(() => _busy = true);
    try {
      final result = await exportDownloadedEpisodes(context, downloads, jobs);
      if (!mounted || result == null) return;
      if (epoch != widget.store.profileEpoch || !widget.store.canDownload) {
        setState(() => _selection = null);
        return;
      }
      if (result.delete &&
          result.succeeded == item.episodes.length &&
          ModalRoute.isCurrentOf(context) == true &&
          !downloads.jobs.any(
            (job) => job.completed && job.drama.id == item.drama.id,
          )) {
        Navigator.pop(context);
      } else {
        setState(() => _selection = null);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _cacheSelectedDanmaku(
    DownloadedDrama item,
    Set<String> ids,
  ) async {
    final jobs = [
      for (final job in item.episodes)
        if (ids.contains(job.id)) job,
    ];
    if (jobs.isEmpty) return;
    await _cacheDanmakuJobs(item, jobs);
  }

  Future<int> _resolveJobDurationMs(
    AppRepository repository,
    MediaExecutor executor,
    DownloadJob job,
  ) async {
    if (job.durationMs > 0) return job.durationMs;
    final plan = await repository.localPlayback(job.drama, job.episode);
    if (plan == null || !plan.local) {
      throw AppFailure(tr('第 {0} 集本地文件不可用', [job.episode.number]));
    }
    try {
      final probe = await executor.probe(plan.url);
      if (probe.duration.isFinite && probe.duration > 0) {
        return (probe.duration * 1000).round();
      }
      throw AppFailure(tr('无法读取第 {0} 集时长', [job.episode.number]));
    } finally {
      if (plan.session.isNotEmpty) {
        unawaited(repository.release(plan.session));
      }
    }
  }

  Future<void> _cacheDanmakuJobs(
    DownloadedDrama item,
    List<DownloadJob> jobs,
  ) async {
    final downloads = widget.downloads;
    final guard = DownloadActionGuard(downloads, jobs);
    if (_busy || !guard.current) return;
    final repository = AppScope.of(context).repository;
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context, rootNavigator: true);
    final executor = FFmpegExecutor();
    final progress = ValueNotifier(0);
    var stopped = false;
    setState(() => _busy = true);
    final dialog = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => PopScope(
        canPop: false,
        child: AlertDialog(
          backgroundColor: isIsleDownloadSkin(context)
              ? Theme.of(context).colorScheme.surfaceContainer
              : null,
          shape: isIsleDownloadSkin(context)
              ? RoundedRectangleBorder(
                  borderRadius: downloadGroupRadius(context),
                )
              : null,
          title: Text(tr('缓存弹幕')),
          content: ValueListenableBuilder(
            valueListenable: progress,
            builder: (context, count, _) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 16,
              children: [
                Text(tr('已处理 {0} / {1} 集', [count, jobs.length])),
                LinearProgressIndicator(value: count / jobs.length),
              ],
            ),
          ),
          actions: [
            LibraryButtonFocus(
              child: TextButton(
                onPressed: () => stopped = true,
                child: Text(tr('停止')),
              ),
            ),
          ],
        ),
      ),
    );
    unawaited(navigator.push(dialog));
    var succeeded = 0;
    var totalItems = 0;
    final failures = <String>[];
    for (final job in jobs) {
      if (stopped || !mounted || !guard.allowed || !dialog.isActive) break;
      try {
        final durationMs = await _resolveJobDurationMs(
          repository,
          executor,
          job,
        );
        if (stopped || !mounted || !guard.allowed || !dialog.isActive) break;
        totalItems += await repository.cacheDownloadDanmaku(
          job.id,
          durationMs: durationMs,
        );
        succeeded++;
      } catch (error) {
        failures.add('$error');
      }
      progress.value++;
    }
    if (dialog.isActive) navigator.removeRoute(dialog);
    progress.dispose();
    if (mounted && guard.allowed) await downloads.refresh();
    if (!mounted) return;
    if (!guard.allowed) {
      setState(() => _busy = false);
      return;
    }
    final summary = stopped
        ? tr('已停止，已缓存 {0} 集弹幕（共 {1} 条）', [succeeded, totalItems])
        : failures.isEmpty
        ? tr('已缓存 {0} 集弹幕，共 {1} 条', [succeeded, totalItems])
        : tr('已缓存 {0} 集，{1} 集失败：{2}', [
            succeeded,
            failures.length,
            failures.first,
          ]);
    messenger.showSnackBar(SnackBar(content: Text(summary)));
    if (!mounted) return;
    setState(() {
      _busy = false;
      _selection = null;
    });
  }

  Future<void> _play(DownloadedDrama item, int index) async {
    if (_playing || _profileEpoch != widget.store.profileEpoch) return;
    _playing = true;
    try {
      await openDownloadedDramaPlayback(
        context,
        widget.store,
        item,
        index,
        downloads: widget.downloads,
      );
    } finally {
      _playing = false;
    }
  }

  @override
  Widget build(BuildContext context) =>
      LibraryLayout(context: context, child: _page());

  Widget _page() => ListenableBuilder(
    listenable: Listenable.merge([widget.store, widget.downloads, _updater]),
    builder: (context, _) {
      if (_profileEpoch != null && _profileEpoch != widget.store.profileEpoch) {
        _selection = null;
      }
      _profileEpoch = widget.store.profileEpoch;
      final television = AppScope.of(context).television;
      if (television &&
          (!widget.downloads.available ||
              !_updater!.valid ||
              !widget.store.allowsSource(widget.drama.source))) {
        _selection = null;
        return Scaffold(
          body: SafeArea(
            child: StatusView(
              title: tr('当前用户无法下载此剧'),
              icon: Icons.lock_outline_rounded,
              action: tr('返回'),
              onAction: () => Navigator.maybePop(context),
              autofocus: true,
            ),
          ),
        );
      }
      final item = downloadedDramas(
        widget.downloads.jobs,
      ).where((entry) => entry.drama.id == widget.drama.id).firstOrNull;
      final selection = item == null
          ? null
          : _selection?.intersection({for (final job in item.episodes) job.id});
      if (television) _selection = selection;
      final phone = AppScope.formFactorOf(context) == FormFactor.phone;
      return PopScope(
        canPop: _selection == null,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) setState(() => _selection = null);
        },
        child: phone
            ? _phone(context, item, selection)
            : _wide(context, item, selection),
      );
    },
  );

  Widget _toolbarButton(
    String label,
    VoidCallback? onPressed, {
    required IconData icon,
  }) => AppScope.of(context).television
      ? BarButton(icon: icon, tooltip: label, onPressed: onPressed)
      : libraryToolbarButton(context, label, onPressed, icon: icon);

  Widget _fillButton(Drama drama) => _toolbarButton(
    tr('补齐缺集'),
    _updater!.busy || _busy ? null : () => _fill(drama),
    icon: Icons.refresh_rounded,
  );

  void _openDetail(Drama drama) => openPage<void>(
    context,
    (_) => DetailPage(store: widget.store, drama: drama),
  );

  Widget _editButton(DownloadedDrama? item) => _toolbarButton(
    tr('编辑'),
    item == null ? null : () => setState(() => _selection = {}),
    icon: Icons.check_box_outlined,
  );

  Widget _selectAll(DownloadedDrama item, Set<String> selection) {
    final all = {for (final job in item.episodes) job.id};
    return librarySelectAll(
      context,
      ids: all,
      selected: selection.length,
      onChanged: (ids) => setState(() => _selection = ids),
    );
  }

  Widget _mergeButton(
    DownloadedDrama item,
    Set<String> selection, {
    bool compact = false,
  }) => LibraryButtonFocus(
    child: FilledButton.tonalIcon(
      style: compact
          ? FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 6),
            )
          : null,
      onPressed: selection.length < 2 || _busy
          ? null
          : () => _merge(item, selection),
      icon: Icon(Icons.merge_rounded, size: compact ? 16 : 18),
      label: Text(tr('合并'), maxLines: 1, softWrap: false),
    ),
  );

  Widget _danmakuButton(
    DownloadedDrama item,
    Set<String> selection, {
    bool compact = false,
  }) => LibraryButtonFocus(
    child: FilledButton.tonalIcon(
      style: compact
          ? FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 6),
            )
          : null,
      onPressed: selection.isEmpty || _busy
          ? null
          : () => _cacheSelectedDanmaku(item, selection),
      icon: Icon(Icons.subtitles_outlined, size: compact ? 16 : 18),
      label: Text(tr('弹幕'), maxLines: 1, softWrap: false),
    ),
  );

  Widget _exportButton(
    DownloadedDrama item,
    Set<String> selection, {
    bool compact = false,
  }) => LibraryButtonFocus(
    child: FilledButton.tonalIcon(
      style: compact
          ? FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 6),
            )
          : null,
      onPressed: selection.isEmpty || _busy
          ? null
          : () => _export(item, selection),
      icon: Icon(Icons.drive_folder_upload_outlined, size: compact ? 16 : 18),
      label: Text(
        PlatformCapabilities.directoryExport ? tr('另存 MP4') : tr('导出'),
        maxLines: 1,
        softWrap: false,
      ),
    ),
  );

  Widget _deleteButton(
    DownloadedDrama item,
    Set<String> selection, {
    bool compact = false,
  }) {
    final colors = Theme.of(context).colorScheme;
    return LibraryButtonFocus(
      child: FilledButton.icon(
        style: FilledButton.styleFrom(
          backgroundColor: colors.error,
          foregroundColor: colors.onError,
          padding: compact ? const EdgeInsets.symmetric(horizontal: 6) : null,
        ),
        onPressed: selection.isEmpty || _busy
            ? null
            : () => _remove(item, selection),
        icon: Icon(Icons.delete_outline_rounded, size: compact ? 16 : 18),
        label: Text(tr('删除'), maxLines: 1, softWrap: false),
      ),
    );
  }

  Widget _phone(
    BuildContext context,
    DownloadedDrama? item,
    Set<String>? selection,
  ) {
    final drama = item?.drama ?? widget.drama;
    final inset = LibraryLayout.inset(context);
    final height = LibraryLayout.toolbarHeight(context);
    return Scaffold(
      appBar: selection == null || item == null
          ? AppBar(
              toolbarHeight: height,
              title: Text(
                drama.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              actions: [
                if (drama.source != linkSourceId)
                  libraryToolbarButton(
                    context,
                    tr('详情'),
                    () => _openDetail(drama),
                    icon: Icons.info_outline_rounded,
                  ),
                _editButton(item),
                SizedBox(width: inset - 8),
              ],
            )
          : AppBar(
              toolbarHeight: height,
              leading: IconButton(
                tooltip: tr('退出编辑'),
                onPressed: () => setState(() => _selection = null),
                icon: const Icon(Icons.close_rounded),
              ),
              title: Text(
                tr('已选择 {0} 集', [selection.length]),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              actions: [
                if (drama.source != linkSourceId) _fillButton(drama),
                _selectAll(item, selection),
                SizedBox(width: inset - 8),
              ],
            ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: _content(context, item, selection, inset: inset),
      ),
      bottomNavigationBar: selection == null || item == null
          ? DockedPlaybackBar(store: widget.store, bottomInset: true)
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DockedPlaybackBar(store: widget.store),
                LibraryActionBar(
                  actions: [
                    _mergeButton(item, selection, compact: true),
                    if (SourceSite.byId(item.drama.source).danmaku)
                      _danmakuButton(item, selection, compact: true),
                    if (supportsDownloadExport)
                      _exportButton(item, selection, compact: true),
                    _deleteButton(item, selection, compact: true),
                  ],
                ),
              ],
            ),
    );
  }

  Widget _wide(
    BuildContext context,
    DownloadedDrama? item,
    Set<String>? selection,
  ) {
    final drama = item?.drama ?? widget.drama;
    final editing = selection != null && item != null;
    final inset = LibraryLayout.inset(context);
    final television = AppScope.of(context).television;
    final header = LibraryToolbar(
      leading: television
          ? null
          : ToggleIconSwitcher(
              child: editing
                  ? IconButton(
                      key: const ValueKey('close'),
                      tooltip: tr('退出编辑'),
                      onPressed: () => setState(() => _selection = null),
                      icon: const Icon(Icons.close_rounded),
                    )
                  : const BackButton(key: ValueKey('back')),
            ),
      title: FadeSwitcher(
        duration: Motion.short,
        alignment: AlignmentDirectional.centerStart,
        child: Text(
          editing ? tr('已选择 {0} 集', [selection.length]) : drama.title,
          key: ValueKey(editing),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: television
              ? const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)
              : editing
              ? Theme.of(context).textTheme.titleLarge
              : libraryToolbarTitle(context),
        ),
      ),
      actions: editing
          ? [
              if (drama.source != linkSourceId) _fillButton(drama),
              _selectAll(item, selection),
              _mergeButton(item, selection),
              if (SourceSite.byId(item.drama.source).danmaku)
                _danmakuButton(item, selection),
              if (supportsDownloadExport) _exportButton(item, selection),
              _deleteButton(item, selection),
              libraryTextButton(
                tr('完成'),
                () => setState(() => _selection = null),
              ),
            ]
          : [
              if (drama.source != linkSourceId)
                _toolbarButton(
                  tr('详情'),
                  () => _openDetail(drama),
                  icon: Icons.info_outline_rounded,
                ),
              _editButton(item),
            ],
    );
    final body = _content(
      context,
      item,
      selection,
      inset: inset,
      lead: television ? null : inset + LibraryLayout.target(context).width + 8,
    );
    return Scaffold(
      body: SafeArea(
        bottom: television,
        child: television
            ? TelevisionContent(header: header, editing: editing, child: body)
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  header,
                  Expanded(child: body),
                ],
              ),
      ),
    );
  }

  Widget _content(
    BuildContext context,
    DownloadedDrama? item,
    Set<String>? selection, {
    required double inset,
    double? lead,
  }) {
    final colors = Theme.of(context).colorScheme;
    final updater = _updater!;
    final danmakuSupported =
        item != null && SourceSite.byId(item.drama.source).danmaku;
    final danmakuCached = item == null
        ? 0
        : item.episodes.where((job) => job.danmakuCached).length;
    final header = <Widget>[
      if (item != null)
        Padding(
          padding: EdgeInsets.fromLTRB(lead ?? inset, 4, inset, 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SourceTag(item.drama.source),
              Text(
                [
                  tr('已下载 {0} 集', [item.episodes.length]),
                  formatBytes(item.bytes),
                  if (danmakuSupported)
                    tr('弹幕 {0}/{1}', [danmakuCached, item.episodes.length]),
                  if (item.pending > 0) tr('另有 {0} 集在下载中', [item.pending]),
                ].join(' · '),
                style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
              ),
            ],
          ),
        ),
      if (updater.busy)
        Padding(
          padding: EdgeInsets.fromLTRB(inset, 8, inset, 0),
          child: Material(
            color: colors.secondaryContainer,
            borderRadius: isPictorialDownloadSkin(context)
                ? downloadTileRadius(context)
                : BorderRadius.circular(12),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
              child: Row(
                spacing: 12,
                children: [
                  Expanded(
                    child: Text(
                      updater.status,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        color: colors.onSecondaryContainer,
                      ),
                    ),
                  ),
                  libraryTextButton(tr('停止'), updater.cancel),
                ],
              ),
            ),
          ),
        ),
    ];
    return FadeSwitcher(
      scale: true,
      child: KeyedSubtree(
        key: ValueKey(item == null),
        child: _contentBody(context, item, selection, header, inset),
      ),
    );
  }

  Widget _contentBody(
    BuildContext context,
    DownloadedDrama? item,
    Set<String>? selection,
    List<Widget> header,
    double inset,
  ) {
    if (item == null) {
      final television = AppScope.of(context).television;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ...header,
          Expanded(
            child: StatusView(
              title: tr('没有已下载的剧集'),
              icon: Icons.download_done_rounded,
              action: television ? tr('返回') : null,
              onAction: television ? () => Navigator.maybePop(context) : null,
            ),
          ),
        ],
      );
    }
    return _EpisodeList(
      header: header,
      episodes: item.episodes,
      watched: widget.store.watched(item.drama.id)?.episode,
      selection: selection,
      inset: inset,
      touch: AppScope.formFactorOf(context) != FormFactor.window,
      onSelect: (selection) => setState(() => _selection = selection),
      onPlay: (index) => _play(item, index),
      onExport: PlatformCapabilities.directoryExport
          ? (job) => _export(item, {job.id})
          : null,
    );
  }
}

const _cardGap = 12.0;
const _gridTop = 12.0;

class _EpisodeList extends StatefulWidget {
  const _EpisodeList({
    required this.header,
    required this.episodes,
    required this.watched,
    required this.selection,
    required this.inset,
    required this.touch,
    required this.onSelect,
    required this.onPlay,
    this.onExport,
  });
  final List<Widget> header;
  final List<DownloadJob> episodes;
  final int? watched;
  final Set<String>? selection;
  final double inset;
  final bool touch;
  final ValueChanged<Set<String>> onSelect;
  final ValueChanged<int> onPlay;
  final ValueChanged<DownloadJob>? onExport;

  @override
  State<_EpisodeList> createState() => _EpisodeListState();
}

class _EpisodeListState extends State<_EpisodeList> {
  final _scroll = ScrollController();
  final _headerKey = GlobalKey();
  bool? _dragAdds;
  bool _marked = false;
  bool _swallowTap = false;
  int _dragAnchor = 0;
  Set<String> _dragBase = const {};
  Offset? _dragPoint;
  Timer? _autoScroll;
  double _width = 0;
  double _height = 0;
  int _columns = 1;
  late double _cardHeight;

  List<DownloadJob> get _episodes => widget.episodes;
  double get _rowExtent => _cardHeight + _cardGap;

  @override
  void didUpdateWidget(_EpisodeList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selection == null) _dragEnd();
  }

  @override
  void dispose() {
    _autoScroll?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  double get _top => (_headerKey.currentContext?.size?.height ?? 0) + _gridTop;

  double get _cardWidth =>
      (_width - widget.inset * 2 - _cardGap * (_columns - 1)) / _columns;

  int? _hit(Offset point, {bool exact = false}) {
    if (_episodes.isEmpty || !_scroll.hasClients) return null;
    final pitch = _cardWidth + _cardGap;
    final x = point.dx - widget.inset;
    final y = point.dy + _scroll.offset - _top;
    final rows = (_episodes.length / _columns).ceil();
    if (exact &&
        (x < 0 ||
            y < 0 ||
            x >= pitch * _columns ||
            y >= rows * _rowExtent ||
            x % pitch >= _cardWidth ||
            y % _rowExtent >= _cardHeight)) {
      return null;
    }
    final column = (x / pitch).floor().clamp(0, _columns - 1);
    final row = (y / _rowExtent).floor().clamp(0, rows - 1);
    final index = row * _columns + column;
    if (index < _episodes.length) return index;
    return exact ? null : _episodes.length - 1;
  }

  void _mark(int index) {
    final adds = _dragAdds;
    if (adds == null) return;
    _marked = true;
    final range = {
      for (
        var item = min(index, _dragAnchor);
        item <= max(index, _dragAnchor);
        item++
      )
        _episodes[item].id,
    };
    widget.onSelect(
      adds ? _dragBase.union(range) : _dragBase.difference(range),
    );
  }

  void _toggle(int index) {
    if (_swallowTap) return;
    final selection = {...?widget.selection};
    final id = _episodes[index].id;
    if (!selection.remove(id)) selection.add(id);
    widget.onSelect(selection);
  }

  void _dragStart(Offset point) {
    final selection = widget.selection;
    final index = _hit(point, exact: true);
    if (selection == null || index == null) return;
    _dragAdds = !selection.contains(_episodes[index].id);
    _dragAnchor = index;
    _dragBase = Set.of(selection);
    _dragPoint = point;
    if (widget.touch) _mark(index);
  }

  void _longPressStart(Offset point) {
    final index = _hit(point, exact: true);
    if (index == null) return;
    unawaited(HapticFeedback.selectionClick());
    final selection = widget.selection ?? const <String>{};
    _dragAdds = !selection.contains(_episodes[index].id);
    _dragAnchor = index;
    _dragBase = Set.of(selection);
    _dragPoint = point;
    _mark(index);
  }

  void _dragMove(Offset point) {
    if (_dragAdds == null) return;
    _dragPoint = point;
    final index = _hit(point);
    if (index != null && (_marked || index != _dragAnchor)) _mark(index);
    if (_marked && _edgeSpeed(point.dy) != 0) {
      _autoScroll ??= Timer.periodic(
        const Duration(milliseconds: 16),
        (_) => _autoScrollTick(),
      );
    }
  }

  void _pointerUp() {
    _swallowTap = _marked;
    scheduleMicrotask(() => _swallowTap = false);
    _dragEnd();
  }

  void _dragEnd() {
    _dragAdds = null;
    _dragPoint = null;
    _marked = false;
    _autoScroll?.cancel();
    _autoScroll = null;
  }

  double _edgeSpeed(double y) {
    const zone = 64.0;
    final depth = y < zone
        ? y - zone
        : y > _height - zone
        ? y - (_height - zone)
        : 0.0;
    if (depth == 0) return 0;
    final t = (depth.abs() / zone).clamp(0.0, 2.0) / 2;
    return depth.sign * (120 + 1700 * t * t);
  }

  void _autoScrollTick() {
    final point = _dragPoint;
    final speed = point == null ? 0.0 : _edgeSpeed(point.dy);
    if (speed == 0 || !_scroll.hasClients) {
      _autoScroll?.cancel();
      _autoScroll = null;
      return;
    }
    final position = _scroll.position;
    final next = (position.pixels + speed * .016).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (next == position.pixels) return;
    _scroll.jumpTo(next);
    final index = _hit(point!);
    if (index != null) _mark(index);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      _width = constraints.maxWidth;
      _height = constraints.maxHeight;
      final phone = AppScope.formFactorOf(context) == FormFactor.phone;
      final television = AppScope.of(context).television;
      final scale = MediaQuery.textScalerOf(context);
      _cardHeight = _EpisodeCard.heightFor(scale);
      final minWidth =
          (television
              ? 260
              : phone
              ? 160
              : 220) +
          max(0.0, scale.scale(15) - 15) * 8;
      _columns =
          ((_width - widget.inset * 2 + _cardGap) / (minWidth + _cardGap))
              .floor()
              .clamp(1, 99);
      final selection = widget.selection;
      final selecting = selection != null;
      final list = CustomScrollView(
        controller: _scroll,
        slivers: [
          SliverToBoxAdapter(
            child: KeyedSubtree(
              key: _headerKey,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: widget.header,
              ),
            ),
          ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              widget.inset,
              _gridTop,
              widget.inset,
              32,
            ),
            sliver: SliverGrid.builder(
              findChildIndexCallback: television
                  ? (key) {
                      final index = _episodes.indexWhere(
                        (job) => ValueKey(job.id) == key,
                      );
                      return index < 0 ? null : index;
                    }
                  : null,
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: _columns,
                crossAxisSpacing: _cardGap,
                mainAxisSpacing: _cardGap,
                mainAxisExtent: _cardHeight,
              ),
              itemCount: _episodes.length,
              itemBuilder: (context, index) {
                final job = _episodes[index];
                return _EpisodeCard(
                  key: ValueKey(job.id),
                  job: job,
                  watching: !selecting && job.episode.number == widget.watched,
                  selected: selection?.contains(job.id),
                  onExport: !selecting && widget.onExport != null
                      ? () => widget.onExport!(job)
                      : null,
                  onTap: selecting
                      ? () => _toggle(index)
                      : () => widget.onPlay(index),
                  onLongPress: widget.touch || selecting
                      ? null
                      : () => widget.onSelect({job.id}),
                );
              },
            ),
          ),
        ],
      );
      if (widget.touch) {
        return GestureDetector(
          dragStartBehavior: DragStartBehavior.down,
          onHorizontalDragStart: selecting
              ? (details) => _dragStart(details.localPosition)
              : null,
          onHorizontalDragUpdate: selecting
              ? (details) => _dragMove(details.localPosition)
              : null,
          onHorizontalDragEnd: selecting ? (_) => _dragEnd() : null,
          onHorizontalDragCancel: selecting ? _dragEnd : null,
          onLongPressStart: (details) => _longPressStart(details.localPosition),
          onLongPressMoveUpdate: (details) => _dragMove(details.localPosition),
          onLongPressEnd: (_) => _dragEnd(),
          onLongPressCancel: _dragEnd,
          child: list,
        );
      }
      return Listener(
        onPointerDown: selecting
            ? (event) => _dragStart(event.localPosition)
            : null,
        onPointerMove: selecting
            ? (event) => _dragMove(event.localPosition)
            : null,
        onPointerUp: (_) => _pointerUp(),
        onPointerCancel: (_) => _dragEnd(),
        child: list,
      );
    },
  );
}

class _FillDialog extends StatelessWidget {
  const _FillDialog({required this.inspection});
  final Future<DownloadFill> inspection;

  Widget _button(
    BuildContext context,
    String label, {
    DownloadFill? result,
    bool primary = false,
  }) => LibraryButtonFocus(
    child: primary
        ? FilledButton(
            onPressed: () => Navigator.pop(context, result),
            child: Text(label),
          )
        : TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context, result),
            child: Text(label),
          ),
  );

  @override
  Widget build(BuildContext context) => FutureBuilder<DownloadFill>(
    future: inspection,
    builder: (context, snapshot) {
      final plan = snapshot.data;
      final Widget content;
      final List<Widget> actions;
      if (snapshot.hasError) {
        content = Text('${snapshot.error}');
        actions = [
          _button(context, MaterialLocalizations.of(context).closeButtonLabel),
        ];
      } else if (plan == null) {
        content = Row(
          spacing: 16,
          children: [
            SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            Text(tr('正在读取最新分集…')),
          ],
        );
        actions = [_button(context, tr('取消'))];
      } else {
        final vip = plan.skippedVip > 0
            ? tr('\n另有 {0} 集 VIP，下载设置里没有包含 VIP 集，不会加入。', [plan.skippedVip])
            : '';
        content = Text(
          plan.missing == 0
              ? tr('本剧已全部下载，没有需要补齐的集。{0}', [vip])
              : tr('本剧还有 {0} 集没有下载，确认后加入下载。{1}', [plan.missing, vip]),
        );
        actions = plan.missing == 0
            ? [_button(context, tr('知道了'))]
            : [
                _button(context, tr('取消')),
                _button(
                  context,
                  tr('补齐 {0} 集', [plan.missing]),
                  result: plan,
                  primary: true,
                ),
              ];
      }
      final state = snapshot.hasError ? 2 : (plan == null ? 0 : 1);
      final isle = isIsleDownloadSkin(context);
      return AlertDialog(
        backgroundColor: isle
            ? Theme.of(context).colorScheme.surfaceContainer
            : null,
        shape: isle
            ? RoundedRectangleBorder(borderRadius: downloadGroupRadius(context))
            : null,
        title: Text(tr('补齐缺集')),
        content: AnimatedSize(
          duration: Motion.of(context, Motion.medium),
          curve: Motion.standard,
          alignment: Alignment.topLeft,
          child: FadeSwitcher(
            duration: Motion.short,
            alignment: AlignmentDirectional.topStart,
            child: KeyedSubtree(key: ValueKey(state), child: content),
          ),
        ),
        actions: actions,
      );
    },
  );
}

class _EpisodeCard extends StatelessWidget {
  const _EpisodeCard({
    super.key,
    required this.job,
    required this.watching,
    required this.selected,
    required this.onTap,
    this.onLongPress,
    this.onExport,
  });
  final DownloadJob job;
  final bool watching;
  final bool? selected;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onExport;

  static double heightFor(TextScaler scale) {
    final title = max(scale.scale(15) * 1.4, scale.scale(11) * 1.2 + 6);
    return max(
      64,
      18 + title.ceil() + (scale.scale(12) * 1.4).ceil(),
    ).toDouble();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final isle = isIsleDownloadSkin(context);
    final television = AppScope.of(context).television;
    final corners = isPictorialDownloadSkin(context)
        ? downloadTileRadius(context)
        : BorderRadius.circular(14);
    final episode = job.episode;
    final meta = [
      if (job.actualQuality > 0) '${job.actualQuality}P',
      formatBytes(job.bytes),
      if (job.danmakuCached)
        job.danmakuCount > 0 ? tr('弹幕 {0}', [job.danmakuCount]) : tr('无弹幕'),
    ].join(' · ');
    return Semantics(
      button: true,
      checked: selected,
      label: [
        tr('第 {0} 集', [episode.number]),
        if (episode.vip) 'VIP',
        if (watching) tr('看到这里'),
        meta,
      ].join(tr('，')),
      excludeSemantics: onExport == null,
      explicitChildNodes: onExport != null,
      child: FocusRing(
        radius: corners.topLeft.x,
        child: Material(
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
            onTap: onTap,
            onLongPress: onLongPress,
            child: Padding(
              padding: EdgeInsets.fromLTRB(selected == null ? 16 : 8, 8, 12, 8),
              child: Row(
                spacing: 8,
                children: [
                  if (selected case final selected?)
                    ExcludeFocus(
                      excluding: television,
                      child: Checkbox(
                        value: selected,
                        onChanged: (_) => onTap(),
                      ),
                    ),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 2,
                      children: [
                        Row(
                          spacing: 6,
                          children: [
                            Flexible(
                              flex: 4,
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  tr('第 {0} 集', [episode.number]),
                                  maxLines: 1,
                                  style: const TextStyle(
                                    fontSize: 15,
                                    height: 1.4,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                            if (episode.vip) const VipBadge(),
                            if (watching)
                              Flexible(
                                child: Text(
                                  tr('看到这里'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    height: 1.4,
                                    fontWeight: FontWeight.w600,
                                    color: colors.primary,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        Text(
                          meta,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.4,
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (onExport case final save?)
                    ExcludeFocus(
                      excluding: television,
                      child: IconButton(
                        tooltip: tr('另存 MP4'),
                        onPressed: save,
                        icon: const Icon(Icons.save_alt_rounded, size: 20),
                      ),
                    )
                  else if (selected == null)
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: colors.surfaceContainerHighest,
                        shape: television
                            ? BoxShape.rectangle
                            : BoxShape.circle,
                        borderRadius: television ? corners : null,
                      ),
                      child: Icon(
                        Icons.play_arrow_rounded,
                        size: 20,
                        color: colors.onSurface,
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
}
