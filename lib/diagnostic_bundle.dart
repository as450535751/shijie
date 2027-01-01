import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'crash_reporter.dart';
import 'diary_service.dart';

class DiagnosticBundle {
  static Future<Uint8List> collect({
    required String version,
    required bool television,
  }) async {
    final diary = DiaryService.localEntries;
    final native = await DiaryService.readRecentNativeEvents();
    final crash = await CrashReporter.readDisk();
    return build(
      version: version,
      television: television,
      diary: diary,
      native: native,
      crash: [?crash, ...CrashReporter.recent].join('\n'),
    );
  }

  static Future<Uint8List> build({
    required String version,
    required bool television,
    required List<DiaryEntry> diary,
    required List<Map<String, dynamic>> native,
    required String crash,
  }) => Isolate.run(() {
    final archive = Archive();
    final logs = <String, List<Map<String, Object>>>{};
    void append(String group, Map<String, Object> entry) {
      (logs[group] ??= []).add(entry);
    }

    for (final entry in diary) {
      final category = _diaryTags[_tag.firstMatch(entry.message)?[1]];
      if (category == null) continue;
      final detail = entry.message;
      final event = switch (category) {
        'app' when detail.startsWith('[App] 应用启动') => 'app.start',
        'app' when detail.startsWith('[App] 生命周期：') => 'app.lifecycle',
        'playback' when detail.startsWith('[Play] 停滞检测') => 'playback.stall',
        'playback' when detail.startsWith('[Play] 自动恢复') => 'playback.recovery',
        'playback' when detail.startsWith('[Play] 画质增强降级') =>
          'playback.enhancement_fallback',
        'playback' when detail.startsWith('[Play] ExoPlayer 播放失败') =>
          'playback.exo_fallback',
        _ => '$category.log',
      };
      append(category == 'playback' ? 'playback' : 'app', {
        'time': entry.time.toUtc().toIso8601String(),
        'event': event,
        'level': _failure.hasMatch(detail) ? 'warning' : 'info',
      });
    }
    for (final row in native) {
      final event = row['event'];
      final stamp = row['time'];
      if (event is! String || stamp is! String) continue;
      final group = _nativeGroups[event];
      final time = DateTime.tryParse(stamp);
      if (group == null || time == null) continue;
      final status = row['httpStatus'];
      final elapsed = row['elapsedMs'];
      final message = row['message'];
      append(group, {
        'time': time.toUtc().toIso8601String(),
        'event': event,
        'level': switch (row['level']) {
          'error' => 'error',
          'warn' || 'warning' => 'warning',
          _ => 'info',
        },
        if (status is int && status >= 100 && status < 600)
          'httpStatus': status,
        if (elapsed is int && elapsed >= 0) 'elapsedMs': elapsed,
        if (message is String) ..._metrics(event, message),
      });
    }

    final exits = <Map<String, Object>>[];
    for (final line in LineSplitter.split(crash).toSet()) {
      final windows = _windowsExit.firstMatch(line);
      final android = _androidExit.firstMatch(line);
      final dart = _dartError.firstMatch(line);
      final stamp = windows?[1] ?? android?[2] ?? dart?[1];
      final time = stamp == null ? null : DateTime.tryParse(stamp);
      if (time == null) continue;
      final event = switch (android?[1] ?? dart?[2]) {
        '系统进程退出' => 'android.process_exit',
        'Java/Kotlin 未捕获异常' => 'android.uncaught_exception',
        '会话线索' => 'android.previous_activity',
        'Flutter' => 'flutter.error',
        'Platform' => 'dart.platform_error',
        'Zone' => 'dart.zone_error',
        _ => 'windows.previous_session_without_exit_marker',
      };
      final reason = android?[3];
      exits.add({
        'time': time.toUtc().toIso8601String(),
        'event': event,
        if (reason != null) 'reasonCode': int.parse(reason),
      });
    }

    archive.addFile(
      ArchiveFile.string(
        'environment.json',
        jsonEncode({
          'formatVersion': 1,
          if (_appVersion.hasMatch(version)) 'appVersion': version,
          'platform': Platform.operatingSystem,
          'abi': Abi.current().toString(),
          'television': television,
        }),
      ),
    );
    for (final group in logs.entries) {
      _sort(group.value);
      archive.addFile(
        ArchiveFile.string(
          '${group.key}.log',
          '${group.value.map(jsonEncode).join('\n')}\n',
        ),
      );
    }
    if (exits.isNotEmpty) {
      _sort(exits);
      archive.addFile(
        ArchiveFile.string('crash/report.json', jsonEncode(exits)),
      );
    }
    return ZipEncoder().encodeBytes(archive);
  });

  static void _sort(List<Map<String, Object>> entries) {
    entries.sort(
      (a, b) => (a['time'] as String).compareTo(b['time'] as String),
    );
  }

  static Map<String, Object> _metrics(String event, String message) {
    if (event != 'video.decoder' &&
        !event.startsWith('stream.') &&
        !event.startsWith('network.')) {
      return const {};
    }
    final values = <String, Object>{};
    for (final match in _field.allMatches(message)) {
      final key = match[1]!;
      final value = match[2]!;
      final number = _numericFields.contains(key) ? int.tryParse(value) : null;
      if (number != null && number >= 0 && number <= 0x7fffffff) {
        values[key] = number;
      } else if (_enumFields[key]?.contains(value) == true) {
        values[key] = value;
      }
    }
    return values;
  }

  static final _appVersion = RegExp(
    r'^\d{1,4}\.\d{1,4}\.\d{1,4}(?:\+\d{1,10})?$',
  );
  static final _tag = RegExp(r'^\[([^\]\r\n]{1,12})\]');
  static final _failure = RegExp(
    r'失败|异常|报错|无法播放|超时|\b(?:error|failed|exception|timeout)\b',
    caseSensitive: false,
  );
  static const _wallTime = r'\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}(?:\.\d{1,6})?';
  static final _windowsExit = RegExp(
    r'^\[Windows\] 上次进程未记录正常退出，启动时间 '
    r'(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3,6}Z)(?: · |$)',
  );
  static final _androidExit = RegExp(
    r'^\[Android (系统进程退出|Java/Kotlin 未捕获异常|会话线索)\] '
    '($_wallTime) '
    r'PID=\d+(?:，[^（\r\n]+（reason=(\d{1,3})，status=)?',
  );
  static final _dartError = RegExp(
    '^\\[($_wallTime)\\] \\[(Flutter|Platform|Zone)\\] ',
  );
  static final _field = RegExp(
    r'(?:^| )([a-z][a-z0-9_-]{0,31})=([a-zA-Z0-9_.-]{1,32})(?= |$)',
  );
  static const _diaryTags = {
    'App': 'app',
    'Core': 'core',
    'Play': 'playback',
    'Video': 'playback',
    'Download': 'download',
    '下载': 'download',
    '存储': 'storage',
    'WebDAV': 'webdav',
    'Explore': 'explore',
    'Module': 'module',
  };
  static const _nativeGroups = {
    'cover_failed': 'app',
    'module': 'app',
    'module_load': 'app',
    'module.fetch': 'network',
    'network.browser_request': 'network',
    'network.ech_request': 'network',
    'network.fallback': 'network',
    'network.hostname_retry': 'network',
    'network.monitor': 'network',
    'network.preferred_failed': 'network',
    'network.reset': 'network',
    'network.timing': 'network',
    'proxy.pac_failed': 'network',
    'proxy.system_updated': 'network',
    'stream.asset_missing': 'playback',
    'stream.playlist_invalid': 'playback',
    'stream.playlist_read_failed': 'playback',
    'stream.playlist_rewrite': 'playback',
    'stream.segment': 'playback',
    'stream.session_cancel': 'playback',
    'stream.transform_failed': 'playback',
    'stream.upstream_error': 'playback',
    'stream.upstream_read_error': 'playback',
    'stream.upstream_status': 'playback',
    'stream.warm_media_hit': 'playback',
    'video.decoder': 'playback',
  };
  static const _numericFields = {
    'queue_ms',
    'dns_ms',
    'connect_ms',
    'tls_ms',
    'ttfb_ms',
    'elapsed_ms',
    'attempts',
    'rendered',
    'dropped',
  };
  static const _enumFields = {
    'asset': {'entry_playlist', 'playlist', 'media', 'segment', 'key', 'map'},
    'backend': {'exo', 'exo_player', 'exoplayer', 'mpv'},
    'hwdec': {
      'no',
      'auto',
      'auto-safe',
      'none',
      'unavailable',
      'd3d11va',
      'd3d11va-copy',
      'dxva2',
      'dxva2-copy',
      'mediacodec',
      'mediacodec-copy',
      'videotoolbox',
      'videotoolbox-copy',
      'vaapi',
      'vaapi-copy',
      'nvdec',
      'nvdec-copy',
      'vulkan',
      'vulkan-copy',
    },
    'error': {
      'canceled',
      'deadline',
      'tls',
      'dns',
      'connect',
      'timeout',
      'unexpected_eof',
      'io_error',
    },
  };
}
