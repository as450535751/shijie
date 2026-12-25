import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import 'core_bridge.dart';
import 'media_pipeline.dart';
import 'models.dart';

abstract final class VideoCoverExtractor {
  static final _pending = <String, Future<String?>>{};
  static AppRepository? _jobsRepository;
  static Future<List<DownloadJob>>? _jobs;
  static DateTime _jobsAt = DateTime.fromMillisecondsSinceEpoch(0);

  static Future<List<DownloadJob>> _downloads(AppRepository repository) {
    final now = DateTime.now();
    if (_jobsRepository == repository &&
        _jobs != null &&
        now.difference(_jobsAt) < const Duration(seconds: 3)) {
      return _jobs!;
    }
    _jobsRepository = repository;
    _jobsAt = now;
    final future = repository.downloads().catchError(
      (Object _) => <DownloadJob>[],
    );
    _jobs = future;
    return future;
  }

  static Future<String?> coverFor(AppRepository repository, Drama drama) {
    if (drama.id.isEmpty) return Future.value();
    final pending = _pending[drama.id];
    if (pending != null) return pending;
    final future = _extract(repository, drama);
    _pending[drama.id] = future;
    return future.whenComplete(() {
      if (identical(_pending[drama.id], future)) _pending.remove(drama.id);
    });
  }

  static Future<String?> _extract(AppRepository repository, Drama drama) async {
    try {
      final directory = Directory(
        path.join(
          (await getApplicationSupportDirectory()).path,
          'video-covers',
        ),
      );
      final key = sha256.convert(utf8.encode(drama.id)).toString();
      final target = File(path.join(directory.path, '$key.jpg'));
      if (await target.exists() && await target.length() > 0) {
        return target.path;
      }
      DownloadJob? job;
      for (final item in await _downloads(repository)) {
        if (item.completed && item.drama.id == drama.id) {
          job = item;
          break;
        }
      }
      if (job == null) return null;
      final plan = await repository.localPlayback(job.drama, job.episode);
      if (plan == null || !plan.local) return null;
      final source = plan.url;
      if (source.isEmpty || !File(source).existsSync()) return null;
      await directory.create(recursive: true);
      final temporary = File('${target.path}.part');
      final executor = FFmpegExecutor();
      try {
        for (final seek in const ['1', '0']) {
          try {
            await executor.run([
              if (plan.decryptionKey.isNotEmpty) ...[
                '-decryption_key',
                plan.decryptionKey,
              ],
              '-ss',
              seek,
              if (path.extension(source).toLowerCase() == '.m3u8') ...[
                '-allowed_extensions',
                'ALL',
                '-extension_picky',
                '0',
              ],
              '-i',
              source,
              '-frames:v',
              '1',
              '-an',
              '-sn',
              '-vf',
              "scale=w='min(720,iw)':h='min(720,ih)':force_original_aspect_ratio=decrease",
              '-c:v',
              'mjpeg',
              '-pix_fmt',
              'yuvj420p',
              '-q:v',
              '3',
              '-f',
              'image2',
              temporary.path,
            ]);
            if (await temporary.exists() && await temporary.length() > 0) {
              if (await target.exists()) await target.delete();
              await temporary.rename(target.path);
              return target.path;
            }
          } catch (_) {}
        }
        return null;
      } finally {
        if (await temporary.exists()) {
          try {
            await temporary.delete();
          } catch (_) {}
        }
        if (plan.session.isNotEmpty) {
          try {
            await repository.release(plan.session);
          } catch (_) {}
        }
      }
    } catch (_) {
      return null;
    }
  }
}
