import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

typedef DiaryEntry = ({DateTime time, String message});

class DiaryService {
  static final _entries = <DiaryEntry>[];
  static const int maxEntries = 500;
  static String? nativeLogPath;
  static String _nativeText = '';
  static int _clears = 0;
  static final ValueNotifier<int> revision = ValueNotifier<int>(0);

  static void add(String message) {
    _entries.add((time: DateTime.now(), message: message));
    if (_entries.length > maxEntries) {
      _entries.removeRange(0, _entries.length - maxEntries);
    }
    revision.value++;
    debugPrint('[Diary] $message');
  }

  static List<DiaryEntry> get localEntries => List.unmodifiable(_entries);

  static List<String> get entries => List<String>.unmodifiable([
    ..._entries.map(_localLine),
    if (_nativeText.isNotEmpty) ..._nativeText.split('\n'),
  ]);

  static Future<void> clear() async {
    _entries.clear();
    _nativeText = '';
    _clears++;
    revision.value++;
    final path = nativeLogPath;
    if (path == null) return;
    for (final name in [path, '$path.1', '$path.2']) {
      try {
        await File(name).delete();
      } on FileSystemException {
        continue;
      }
    }
  }

  static String get fullText =>
      [_entries.map(_localLine).join('\n'), _nativeText].join('\n');

  static Future<void> refreshNativeLogs() async {
    final clears = _clears;
    final lines = <String>[];
    for (final event in await readRecentNativeEvents()) {
      final name = event['event'];
      final timestamp = event['time'];
      if (name is! String || timestamp is! String) continue;
      final time = DateTime.tryParse(timestamp)?.toLocal();
      if (time == null) continue;
      if (name.startsWith('stream.')) {
        lines.add(_nativeLine(event, name.substring('stream.'.length), time));
      } else if (name == 'module' ||
          name == 'module_load' ||
          name.startsWith('module.')) {
        lines.add(
          [
            '[${_clock(time)}] [模块:${event['source'] ?? ''}]',
            event['host'],
            if (event['httpStatus'] != null) 'HTTP ${event['httpStatus']}',
            if (event['elapsedMs'] != null) '${event['elapsedMs']} ms',
            event['message'],
          ].whereType<String>().where((part) => part.isNotEmpty).join(' '),
        );
      } else if (name == 'video.decoder') {
        lines.add('[${_clock(time)}] [Video] ${event['message']}');
      }
    }
    if (clears != _clears) return;
    _nativeText = lines
        .skip(lines.length > maxEntries ? lines.length - maxEntries : 0)
        .join('\n');
  }

  static Future<List<Map<String, dynamic>>> readRecentNativeEvents() async {
    final path = nativeLogPath;
    if (path == null) return const [];
    final clears = _clears;
    final events = <Map<String, dynamic>>[];
    for (final name in ['$path.1', path]) {
      RandomAccessFile? file;
      try {
        file = await File(name).open();
        final size = await file.length();
        final start = size > 128 * 1024 ? size - 128 * 1024 : 0;
        await file.setPosition(start);
        final text = utf8.decode(
          await file.read(size - start),
          allowMalformed: true,
        );
        for (final line in text.split('\n').skip(start > 0 ? 1 : 0)) {
          try {
            final event = jsonDecode(line);
            if (event is Map<String, dynamic>) events.add(event);
          } on FormatException {
            continue;
          }
        }
      } on FileSystemException {
        continue;
      } finally {
        await file?.close();
      }
    }
    return clears == _clears ? events : const [];
  }

  static String _localLine(DiaryEntry entry) =>
      '[${_clock(entry.time)}] ${entry.message}';

  static String _nativeLine(
    Map<String, dynamic> event,
    String name,
    DateTime time,
  ) {
    final status = event['httpStatus'];
    return [
      '[${_clock(time)}] [Stream] $name',
      event['host'],
      if (status != null) 'HTTP $status',
      event['responseType'],
      event['message'],
    ].whereType<String>().where((part) => part.isNotEmpty).join(' ');
  }

  static String _clock(DateTime time) =>
      '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}:${time.second.toString().padLeft(2, '0')}.${time.millisecond ~/ 100}';
}
