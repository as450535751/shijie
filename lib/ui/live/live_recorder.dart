import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../../app_device.dart';
import '../../core_bridge.dart';
import '../../download_merge.dart' show safeFileName;
import '../../media_pipeline.dart';
import '../../models.dart';

class LiveRecorder {
  final _executor = FFmpegExecutor();
  bool _stopping = false;

  Future<void> stop() async {
    _stopping = true;
    await _executor.cancel();
  }

  Future<String?> record(LiveMedia media, String title) async {
    var canExport = false;
    if (Platform.isAndroid) {
      try {
        canExport = await AppDevice.requestVideoExport();
      } catch (_) {
        // Use the local recording directory if external storage is unavailable.
      }
    }
    final base = !Platform.isAndroid && !Platform.isIOS
        ? await getDownloadsDirectory()
        : null;
    final directory = Directory(
      path.join(
        (base ?? await getApplicationDocumentsDirectory()).path,
        'Live Recordings',
      ),
    );
    await directory.create(recursive: true);
    if (_stopping) return null;
    final name =
        '${safeFileName(title)}-${DateTime.now().millisecondsSinceEpoch}.mkv';
    final output = File(path.join(directory.path, name));
    final headers = [
      for (final entry in media.headers.entries)
        if (RegExp(r'^[A-Za-z0-9-]+$').hasMatch(entry.key) &&
            !entry.value.contains(RegExp(r'[\r\n\x00]')))
          '${entry.key}: ${entry.value}\r\n',
    ].join();
    final http = Uri.parse(media.url).scheme.startsWith('http');
    try {
      await _executor.run([
        '-loglevel',
        'quiet',
        '-protocol_whitelist',
        'http,https,tcp,tls,crypto,rtmp,rtmps',
        '-rw_timeout',
        '15000000',
        if (http && headers.isNotEmpty) ...['-headers', headers],
        '-i',
        media.url,
        '-map',
        '0:v:0?',
        '-map',
        '0:a:0?',
        '-c',
        'copy',
        '-t',
        '7200',
        '-fs',
        '2147483648',
        output.path,
      ]);
    } catch (_) {
      // FFmpeg can write a playable partial recording on cancellation or disconnect.
    }
    try {
      if (!await output.exists()) throw const FileSystemException();
      verifyMediaDuration(await _executor.probe(output.path), 0);
    } catch (_) {
      if (await output.exists()) await output.delete();
      if (_stopping) return null;
      throw AppFailure('录制失败，直播线路未生成可播放的文件');
    }
    if (canExport) {
      try {
        await AppDevice.exportVideo(output.path, 'Live Recordings', name);
        await output.delete();
        return 'Movies/Live Recordings/$name';
      } catch (_) {
        // Preserve the verified local file if exporting fails.
      }
    }
    return output.path;
  }
}
