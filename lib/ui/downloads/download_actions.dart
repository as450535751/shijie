import 'dart:async';
import 'dart:math' show min;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../app_device.dart';
import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../download_collections.dart';
import '../../download_export.dart';
import '../../download_merge.dart';
import '../../download_overview.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../platform_capabilities.dart';
import '../app_scope.dart';
import '../widgets/focus_ring.dart';
import 'download_skin.dart';

String formatBytes(int bytes) => bytes >= 1 << 30
    ? '${(bytes / (1 << 30)).toStringAsFixed(1)} GB'
    : bytes >= 1 << 20
    ? '${(bytes / (1 << 20)).toStringAsFixed(1)} MB'
    : '${(bytes / 1024).round()} KB';

void showMessage(BuildContext context, String text) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

Iterable<List<T>> _downloadBatches<T>(List<T> items) sync* {
  for (var start = 0; start < items.length; start += downloadBatchSize) {
    yield items.sublist(start, min(start + downloadBatchSize, items.length));
  }
}

class DownloadActionGuard {
  DownloadActionGuard(this.downloads, Iterable<DownloadJob> jobs)
    : epoch = downloads.store.profileEpoch,
      _expected = {for (final job in jobs) job.id: job};

  final DownloadOverview downloads;
  final int epoch;
  final Map<String, DownloadJob> _expected;

  bool get allowed =>
      downloads.available && downloads.store.profileEpoch == epoch;

  bool get current => _matches(_expected.keys);

  bool _matches(Iterable<String> ids) {
    if (!allowed) return false;
    final remaining = ids.toSet();
    if (remaining.isEmpty) return false;
    for (final job in downloads.jobs) {
      if (!remaining.remove(job.id)) continue;
      final previous = _expected[job.id];
      if (previous == null ||
          !downloads.store.allowsSource(job.drama.source) ||
          job.created != previous.created ||
          job.revision != previous.revision ||
          job.drama.id != previous.drama.id ||
          job.drama.source != previous.drama.source ||
          job.episode.number != previous.episode.number ||
          job.episode.id != previous.episode.id ||
          job.state != previous.state) {
        return false;
      }
      if (remaining.isEmpty) return true;
    }
    return false;
  }

  Future<DownloadBatchResult?> control(String command, List<String> ids) async {
    if (ids.length != _expected.length ||
        !ids.toSet().containsAll(_expected.keys) ||
        !current) {
      return null;
    }
    final completed = <String>[];
    final failures = <String, String>{};
    for (final batch in _downloadBatches(ids)) {
      if (!_matches(batch)) return null;
      final result = await controlDownloadJobs(
        downloads.repository,
        command,
        batch,
      );
      if (!allowed) return null;
      completed.addAll(result.completed);
      failures.addAll(result.failures);
    }
    return DownloadBatchResult(completed: completed, failures: failures);
  }
}

Future<({String? directory})?> chooseDownloadExportTarget() async {
  if (PlatformCapabilities.directoryExport) {
    final directory = await FilePicker.getDirectoryPath(
      dialogTitle: tr('选择 MP4 保存文件夹'),
    );
    return directory == null ? null : (directory: directory);
  }
  if (!await AppDevice.requestVideoExport()) {
    throw AppFailure(tr('未获得存储权限，无法导出'));
  }
  return (directory: null);
}

Future<({int succeeded, bool delete})?> exportDownloadedEpisodes(
  BuildContext context,
  DownloadOverview downloads,
  List<DownloadJob> jobs,
) async {
  if (jobs.isEmpty || !supportsDownloadExport || !downloads.available) {
    return null;
  }
  final navigator = Navigator.of(context, rootNavigator: true);
  final store = downloads.store;
  final guard = DownloadActionGuard(downloads, jobs);
  final saveToDirectory = PlatformCapabilities.directoryExport;
  bool canExport() => guard.allowed;

  try {
    final destination = await chooseDownloadExportTarget();
    if (destination == null || !context.mounted || !guard.current) return null;
    final directory = destination.directory;
    final delete = !saveToDirectory && store.deleteAfterManualExport;
    final exported = ValueNotifier(0);
    var stopped = false;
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
          title: Text(saveToDirectory ? tr('另存 MP4') : tr('导出到 Movies')),
          content: ValueListenableBuilder(
            valueListenable: exported,
            builder: (context, count, _) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 16,
              children: [
                Text(tr('已导出 {0} / {1} 集', [count, jobs.length])),
                LinearProgressIndicator(value: count / jobs.length),
              ],
            ),
          ),
          actions: [
            if (saveToDirectory && jobs.length > 1)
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
      for (final job in jobs) {
        if (stopped || !context.mounted || !canExport()) break;
        if (!DownloadActionGuard(downloads, [job]).current) {
          failures.add(tr('下载任务已变更，请重新选择'));
          break;
        }
        try {
          await exportDownload(
            downloads.repository,
            job,
            delete: delete,
            directory: directory,
          );
          succeeded++;
          exported.value = succeeded;
        } catch (error) {
          failures.add('$error');
        }
      }
    } finally {
      if (dialog.isActive) navigator.removeRoute(dialog);
      exported.dispose();
    }
    await downloads.refresh();
    if (!context.mounted || !canExport()) return null;
    final title = jobs.first.drama.title;
    showMessage(
      context,
      failures.isNotEmpty
          ? tr('{0} 集未能导出：{1}', [failures.length, failures.first])
          : stopped && succeeded < jobs.length
          ? tr('已停止，已导出 {0} 集', [succeeded])
          : directory != null
          ? tr('已保存到 {0}', [directory])
          : jobs.every((job) => job.drama.title == title)
          ? tr('已导出到 Movies/{0}', [safeFileName(title)])
          : tr('已导出到 Movies'),
    );
    return (succeeded: succeeded, delete: delete);
  } catch (error) {
    if (context.mounted && canExport()) showMessage(context, '$error');
    return null;
  }
}

Future<bool> downloadEpisodes(
  BuildContext context,
  LocalStore store,
  DramaDetail detail,
  List<Episode> episodes,
) async {
  if (episodes.isEmpty) return false;
  final epoch = store.profileEpoch;
  final repository = AppScope.of(context).repository;
  bool allowed() =>
      context.mounted &&
      store.profileEpoch == epoch &&
      store.canDownload &&
      store.allowsSource(detail.drama.source) &&
      repository.supportsDownloads;
  if (!allowed()) return false;
  final messenger = ScaffoldMessenger.of(context);
  try {
    final jobs = await repository.downloads();
    if (!allowed()) return false;
    final marks = downloadMarks(jobs, detail.drama.id);
    final scheduled = {...marks.downloaded, ...marks.downloading};
    final pending = [
      for (final episode in episodes)
        if (scheduled.add(episode.number)) episode,
    ];
    final quality = store.downloadPreferences.quality;
    var added = 0;
    for (final batch in _downloadBatches(pending)) {
      if (!allowed()) return false;
      added += await repository.enqueueDownloads(
        detail,
        batch,
        quality: quality,
      );
    }
    if (!allowed() || !messenger.mounted) return false;
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          added == 0 ? tr('所选剧集已在下载列表中') : tr('已加入下载 {0} 集', [added]),
        ),
      ),
    );
    return true;
  } catch (error) {
    if (!allowed() || !messenger.mounted) return false;
    messenger.showSnackBar(SnackBar(content: Text(error.toString())));
    return false;
  }
}

Future<bool> confirmRemoval(
  BuildContext context, {
  required String title,
  required String message,
  required String action,
  DownloadActionGuard? guard,
}) async {
  if (guard != null && !guard.current) return false;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) {
      final colors = Theme.of(context).colorScheme;
      final isle = isIsleDownloadSkin(context);
      return AlertDialog(
        backgroundColor: isle
            ? Theme.of(context).colorScheme.surfaceContainer
            : null,
        shape: isle
            ? RoundedRectangleBorder(borderRadius: downloadGroupRadius(context))
            : null,
        title: Text(title),
        content: Text(message),
        actions: [
          FocusRing(
            radius: 20,
            child: TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(context, false),
              child: Text(tr('保留')),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: colors.error,
                foregroundColor: colors.onError,
              ),
              onPressed: () => Navigator.pop(context, true),
              child: Text(action),
            ),
          ),
        ],
      );
    },
  );
  if (confirmed != true || !context.mounted) return false;
  if (guard == null || guard.current) return true;
  if (guard.allowed) showMessage(context, tr('下载任务已变更，请重新选择'));
  return false;
}

Future<bool> removeDownloads(
  BuildContext context,
  List<String> ids, {
  required String done,
  required DownloadActionGuard guard,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final result = await guard.control('remove', ids);
  if (!context.mounted || !messenger.mounted || !guard.allowed) {
    return false;
  }
  if (result == null) {
    showMessage(context, tr('下载任务已变更，请重新选择'));
    return false;
  }
  messenger.showSnackBar(
    SnackBar(
      content: Text(
        result.failures.isEmpty
            ? done
            : tr('{0} 集未能删除：{1}', [
                result.failures.length,
                result.failures.values.first,
              ]),
      ),
    ),
  );
  return result.failures.isEmpty;
}

class SourceTag extends StatelessWidget {
  const SourceTag(this.source, {super.key});
  final String source;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        SourceSite.byId(source).name,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          height: 1.3,
          color: colors.onSurfaceVariant,
        ),
      ),
    );
  }
}
