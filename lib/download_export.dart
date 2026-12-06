import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as path;

import 'app_device.dart';
import 'app_language.dart';
import 'core_bridge.dart';
import 'download_collections.dart';
import 'download_merge.dart';
import 'models.dart';
import 'platform_capabilities.dart';

bool get supportsDownloadExport =>
    PlatformCapabilities.mediaLibraryExport ||
    PlatformCapabilities.directoryExport;

String exportFileName(String title, int number, int episodes) {
  final width = max(2, '${max(number, episodes)}'.length);
  return tr('{0} 第{1}集.mp4', [
    safeFileName(title),
    '$number'.padLeft(width, '0'),
  ]);
}

Future<void> exportDownload(
  AppRepository repository,
  DownloadJob job, {
  required bool delete,
  String? directory,
}) async {
  final plan = await repository.localPlayback(job.drama, job.episode);
  if (plan == null ||
      !plan.local ||
      plan.decryptionKey.isNotEmpty ||
      path.extension(plan.url).toLowerCase() != '.mp4') {
    throw AppFailure(tr('第 {0} 集还没有处理成 mp4，暂时不能导出', [job.episode.number]));
  }
  final name = exportFileName(
    job.drama.title,
    job.episode.number,
    job.drama.episodes,
  );
  if (PlatformCapabilities.directoryExport) {
    if (directory == null || !path.isAbsolute(directory)) {
      throw AppFailure(tr('没有选择保存位置'));
    }
    await _copyDownloadToDirectory(plan.url, directory, name);
    return;
  }
  await AppDevice.exportVideo(plan.url, safeFileName(job.drama.title), name);
  if (!delete) return;
  final result = await controlDownloadJobs(repository, 'remove', [job.id]);
  if (result.failures.isNotEmpty) {
    throw AppFailure(
      tr('已导出，但 App 内副本未能删除：{0}', [result.failures.values.first]),
    );
  }
}

final _windowsDeviceName = RegExp(
  r'^(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³])\s*\.',
  caseSensitive: false,
);

Future<void> _copyDownloadToDirectory(
  String source,
  String directory,
  String name,
) async {
  final temporary = await Directory(directory).createTemp('.shijie-export-');
  try {
    final copy = await File(
      source,
    ).copy(path.join(temporary.path, 'video.part'));
    final fileName = _windowsDeviceName.hasMatch(name) ? '_$name' : name;
    final stem = path.basenameWithoutExtension(fileName);
    var destination = path.join(directory, fileName);
    for (
      var suffix = 2;
      FileSystemEntity.typeSync(destination, followLinks: false) !=
          FileSystemEntityType.notFound;
      suffix++
    ) {
      destination = path.join(directory, '$stem ($suffix).mp4');
    }
    copy.renameSync(destination);
  } finally {
    await temporary
        .delete(recursive: true)
        .onError<FileSystemException>((_, _) => temporary);
  }
}
