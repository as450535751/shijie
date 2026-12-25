import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as path;

import '../../app_device.dart';
import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../download_export.dart';
import '../../download_merge.dart';
import '../../download_overview.dart';
import '../../local_store.dart';
import '../../merge_queue.dart';
import '../../models.dart';
import '../../platform_capabilities.dart';
import '../app_scope.dart';
import '../widgets/focus_ring.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/status_view.dart';
import 'download_actions.dart';

typedef _ExportEntry = ({
  String id,
  String title,
  String subtitle,
  String tag,
  int size,
  bool merged,
  DownloadJob? job,
  MergeTask? task,
});

enum _ExportKind { all, downloaded, merged }

class ExportTab extends StatefulWidget {
  const ExportTab({
    super.key,
    required this.store,
    required this.downloads,
    required this.merges,
    required this.query,
  });

  final LocalStore store;
  final DownloadOverview downloads;
  final MergeQueue merges;
  final String query;

  @override
  State<ExportTab> createState() => _ExportTabState();
}

class _ExportTabState extends State<ExportTab> {
  final _selection = <String>{};
  var _kind = _ExportKind.all;
  var _busy = false;

  static const _extensions = {'.mp4', '.mkv', '.mp3', '.m4a', '.webm'};

  List<_ExportEntry> _entries() {
    final query = widget.query.trim().toLowerCase();
    final out = <_ExportEntry>[];
    for (final job in widget.downloads.jobs) {
      if (!job.completed ||
          (query.isNotEmpty &&
              !job.drama.title.toLowerCase().contains(query))) {
        continue;
      }
      out.add((
        id: 'job:${job.id}',
        title: job.drama.title,
        subtitle: tr('第 {0} 集', [job.episode.number]),
        tag: 'MP4',
        size: job.bytes,
        merged: false,
        job: job,
        task: null,
      ));
    }
    for (final task in widget.merges.tasks) {
      if (task.state != MergeState.done ||
          (query.isNotEmpty &&
              !task.drama.title.toLowerCase().contains(query))) {
        continue;
      }
      final file = task.file;
      out.add((
        id: 'merge:${task.id}',
        title: task.drama.title,
        subtitle: task.fileName,
        tag: tr('合并'),
        size: file != null && File(file).existsSync()
            ? File(file).lengthSync()
            : 0,
        merged: true,
        job: null,
        task: task,
      ));
    }
    out.sort((a, b) {
      final title = a.title.compareTo(b.title);
      if (title != 0) return title;
      final numberA = a.job?.episode.number ?? 0;
      final numberB = b.job?.episode.number ?? 0;
      return numberA.compareTo(numberB);
    });
    return out;
  }

  List<_ExportEntry> _shown(List<_ExportEntry> entries) => [
    for (final entry in entries)
      if (_kind == _ExportKind.all ||
          (_kind == _ExportKind.downloaded && !entry.merged) ||
          (_kind == _ExportKind.merged && entry.merged))
        entry,
  ];

  void _toggle(String id) => setState(() {
    if (!_selection.remove(id)) _selection.add(id);
  });

  Future<String> _sourcePath(
    _ExportEntry entry,
    AppRepository repository,
  ) async {
    if (entry.merged) {
      final file = entry.task?.file;
      if (file == null || !File(file).existsSync()) {
        throw AppFailure(tr('合并文件已不在本机，无法导出'));
      }
      return file;
    }
    final job = entry.job!;
    final plan = await repository.localPlayback(job.drama, job.episode);
    if (plan == null ||
        !plan.local ||
        plan.decryptionKey.isNotEmpty ||
        !_extensions.contains(path.extension(plan.url).toLowerCase())) {
      throw AppFailure(tr('第 {0} 集还没有处理成 mp4，暂时不能导出', [job.episode.number]));
    }
    return plan.url;
  }

  String _exportName(_ExportEntry entry, String source) {
    if (entry.merged) {
      return path.basename(entry.task?.file ?? entry.task!.fileName);
    }
    final job = entry.job!;
    final base = path.basenameWithoutExtension(
      exportFileName(job.drama.title, job.episode.number, job.drama.episodes),
    );
    return '$base${path.extension(source).toLowerCase()}';
  }

  Future<void> _export(List<_ExportEntry> items) async {
    if (_busy || items.isEmpty) return;
    if (!supportsDownloadExport) {
      showMessage(context, tr('当前设备不支持导出文件到磁盘'));
      return;
    }
    final saveToDirectory = PlatformCapabilities.directoryExport;
    final String? directory;
    if (saveToDirectory) {
      directory = await FilePicker.getDirectoryPath(
        dialogTitle: tr('选择导出文件的保存文件夹'),
      );
      if (directory == null) return;
    } else {
      directory = null;
      if (!await AppDevice.requestVideoExport()) {
        if (!mounted) return;
        showMessage(context, tr('未获得存储权限，无法导出'));
        return;
      }
    }
    if (!mounted) return;
    final repository = AppScope.of(context).repository;
    final navigator = Navigator.of(context, rootNavigator: true);
    final exported = ValueNotifier(0);
    var stopped = false;
    setState(() => _busy = true);
    final dialog = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: Text(
            saveToDirectory ? tr('另存导出文件') : tr('导出到 Movies / Music'),
          ),
          content: ValueListenableBuilder(
            valueListenable: exported,
            builder: (context, count, _) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 16,
              children: [
                Text(tr('已导出 {0} / {1} 个文件', [count, items.length])),
                LinearProgressIndicator(value: count / items.length),
              ],
            ),
          ),
          actions: [
            if (saveToDirectory && items.length > 1)
              TextButton(
                onPressed: () => stopped = true,
                child: Text(tr('停止')),
              ),
          ],
        ),
      ),
    );
    unawaited(navigator.push(dialog));
    final failures = <String>[];
    var succeeded = 0;
    try {
      for (final entry in items) {
        if (stopped || !mounted) break;
        try {
          final source = await _sourcePath(entry, repository);
          final name = _exportName(entry, source);
          if (saveToDirectory) {
            await copyExportFile(source, directory!, name);
          } else {
            await AppDevice.exportVideo(
              source,
              safeFileName(entry.title),
              name,
            );
          }
          exported.value++;
          succeeded++;
        } catch (error) {
          failures.add('$error');
        }
      }
    } finally {
      if (dialog.isActive) navigator.removeRoute(dialog);
      exported.dispose();
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _selection.clear();
    });
    showMessage(
      context,
      failures.isNotEmpty
          ? tr('{0} 个文件未能导出：{1}', [failures.length, failures.first])
          : stopped && succeeded < items.length
          ? tr('已停止，已导出 {0} 个文件', [succeeded])
          : directory != null
          ? tr('已保存到 {0}', [directory])
          : tr('已导出到 Movies / Music'),
    );
  }

  Widget _filterChip(_ExportKind kind, String label) => FocusRing(
    radius: 8,
    child: ChoiceChip(
      label: Text(label),
      showCheckmark: false,
      selected: _kind == kind,
      onSelected: (_) => setState(() => _kind = kind),
    ),
  );

  Widget _header(List<_ExportEntry> shown) {
    final phone = AppScope.formFactorOf(context) == FormFactor.phone;
    final inset = phone ? 16.0 : 24.0;
    return Padding(
      padding: EdgeInsets.fromLTRB(inset, 8, inset, 4),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _filterChip(_ExportKind.all, tr('全部')),
          _filterChip(_ExportKind.downloaded, tr('已下载')),
          _filterChip(_ExportKind.merged, tr('合并')),
          const SizedBox(width: 8),
          Text(
            tr('已选择 {0} 个文件', [
              _selection.intersection({for (final e in shown) e.id}).length,
            ]),
            style: TextStyle(
              fontSize: 13,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: 8),
          FocusRing(
            radius: 20,
            child: TextButton(
              onPressed: shown.isEmpty
                  ? null
                  : () => setState(() {
                      final ids = {for (final e in shown) e.id};
                      if (_selection.containsAll(ids)) {
                        _selection.removeAll(ids);
                      } else {
                        _selection.addAll(ids);
                      }
                    }),
              child: Text(
                _selection.containsAll({for (final e in shown) e.id})
                    ? tr('取消全选')
                    : tr('全选'),
              ),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton.icon(
              onPressed: _busy || _selection.isEmpty
                  ? null
                  : () => _export([
                      for (final entry in shown)
                        if (_selection.contains(entry.id)) entry,
                    ]),
              icon: const Icon(Icons.ios_share_rounded, size: 18),
              label: Text(
                tr('导出选中 ({0})', [
                  _selection.intersection({for (final e in shown) e.id}).length,
                ]),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _row(_ExportEntry entry) => FadeSwitcher(
    child: InkWell(
      onTap: _busy ? null : () => _toggle(entry.id),
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Row(
          spacing: 12,
          children: [
            Checkbox(
              value: _selection.contains(entry.id),
              onChanged: _busy ? null : (_) => _toggle(entry.id),
            ),
            Icon(
              entry.merged
                  ? Icons.merge_rounded
                  : entry.tag == 'MP4'
                  ? Icons.movie_outlined
                  : Icons.audiotrack_outlined,
              color: Theme.of(context).colorScheme.primary,
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 2,
                children: [
                  Text(
                    entry.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  Text(
                    '${entry.subtitle} · ${formatBytes(entry.size)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            DecoratedBox(
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: Text(
                  entry.tag,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final entries = _entries();
    final shown = _shown(entries);
    _selection.retainWhere((id) => entries.any((entry) => entry.id == id));
    if (entries.isEmpty) {
      return StatusView(
        title: tr('没有可导出的文件'),
        message: tr('已下载与合并的视频可以在这里单选或批量导出到设备'),
        icon: Icons.ios_share_rounded,
      );
    }
    final phone = AppScope.formFactorOf(context) == FormFactor.phone;
    final inset = phone ? 16.0 : 24.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header(shown),
        Expanded(
          child: shown.isEmpty
              ? StatusView(
                  title: tr('没有符合条件的文件'),
                  icon: Icons.search_off_rounded,
                )
              : ListView.separated(
                  padding: EdgeInsets.fromLTRB(inset, 8, inset, 32),
                  itemCount: shown.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 4),
                  itemBuilder: (context, index) => _row(shown[index]),
                ),
        ),
      ],
    );
  }
}
