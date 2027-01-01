import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'diary_service.dart';
import 'platform_capabilities.dart';
import 'windows_process_diagnostics.dart';

class CrashReporter {
  static const _maxLogBytes = 256 * 1024;
  static const _maxEntryLength = 16 * 1024;
  static const _device = MethodChannel('duanju/device');
  static File? _file;
  static WindowsProcessDiagnostics? _windows;
  static final List<String> _recent = <String>[];

  static Future<void> install() async {
    final flutterHandler = FlutterError.onError;
    FlutterError.onError = (details) {
      _record('Flutter', details.exceptionAsString(), details.stack);
      flutterHandler?.call(details);
    };
    final dispatcher = PlatformDispatcher.instance;
    final platformHandler = dispatcher.onError;
    dispatcher.onError = (error, stack) {
      _record('Platform', '$error', stack);
      return platformHandler?.call(error, stack) ?? true;
    };
    try {
      final support = await getApplicationSupportDirectory();
      final file = _file = File('${support.path}/crash.log');
      for (final entry in _recent) {
        _append(file, entry);
      }
    } catch (_) {}
    if (PlatformCapabilities.android) await _collectAndroidDiagnostics();
  }

  static Future<void> startWindowsDiagnostics() async {
    final log = _file;
    if (log == null || !PlatformCapabilities.windows) return;
    final diagnostics = WindowsProcessDiagnostics(log.parent);
    try {
      final previous = diagnostics.previousSession();
      if (previous != null) {
        final existing = (await readDisk()) ?? '';
        if (!existing.contains('$previous\n') && !_append(log, previous)) {
          return;
        }
        _remember(previous, previous);
      }
      final registered = await _device.invokeMethod<bool>(
        'registerWindowsExitMarker',
        diagnostics.markerPath,
      );
      if (registered != true) return;
      diagnostics.begin();
      _windows = diagnostics;
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
  }

  static void noteWindowsPlayback({
    required String backend,
    String? requestedDecoder,
    String? activeDecoder,
  }) => _windows?.notePlayback(
    backend: backend,
    requestedDecoder: requestedDecoder,
    activeDecoder: activeDecoder,
  );

  static void zoneError(Object error, StackTrace stack) {
    _record('Zone', '$error', stack);
  }

  static void _record(String type, String error, StackTrace? stack) {
    final line = '[$type] $error';
    final block =
        '[${_clock(DateTime.now())}] $line'
        '${stack == null ? '' : '\n[$type] $stack'}';
    final entry = block.length <= _maxEntryLength
        ? block
        : '${block.substring(0, _maxEntryLength)}\n[$type] …';
    final file = _file;
    if (file != null) _append(file, entry);
    _remember(entry, line);
  }

  static Future<void> _collectAndroidDiagnostics() async {
    final file = _file;
    try {
      final report = await _device.invokeMapMethod<String, dynamic>(
        'previousProcessDiagnostics',
      );
      final entries = (report?['entries'] as List?)?.whereType<String>();
      if (entries == null || entries.isEmpty) return;
      final existing = (await readDisk()) ?? '';
      var saved = file != null;
      for (final entry in entries) {
        if (file != null &&
            !existing.contains('$entry\n') &&
            !_append(file, entry)) {
          saved = false;
        }
        _remember(entry, entry.split('\n').first);
      }
      if (saved) {
        await _device.invokeMethod<void>('acknowledgeProcessDiagnostics', {
          'lastExit': report?['lastExit'],
          'lastCrash': report?['lastCrash'],
        });
      }
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
  }

  static void _remember(String entry, String diaryLine) {
    _recent.addAll(entry.split('\n'));
    if (_recent.length > 200) _recent.removeRange(0, _recent.length - 200);
    DiaryService.add(diaryLine);
  }

  static bool _append(File file, String entry) {
    try {
      if (file.existsSync() && file.lengthSync() >= _maxLogBytes) {
        final tail = _readTail(file, _maxLogBytes ~/ 2);
        file.writeAsStringSync(tail, flush: true);
      }
      file.writeAsStringSync('$entry\n', mode: FileMode.append, flush: true);
      return true;
    } on FileSystemException {
      return false;
    }
  }

  static String _readTail(File file, int limit) {
    final reader = file.openSync();
    try {
      final length = reader.lengthSync();
      final offset = length > limit ? length - limit : 0;
      reader.setPositionSync(offset);
      final text = utf8.decode(
        reader.readSync(length - offset),
        allowMalformed: true,
      );
      return offset == 0 ? text : text.substring(text.indexOf('\n') + 1);
    } finally {
      reader.closeSync();
    }
  }

  static List<String> get recent => List<String>.unmodifiable(_recent);

  static Future<String?> readDisk() async {
    final file = _file;
    if (file == null) return null;
    try {
      return _readTail(file, _maxLogBytes);
    } on FileSystemException {
      return null;
    }
  }

  static Future<void> clear() async {
    _recent.clear();
    final file = _file;
    if (file == null) return;
    try {
      await file.delete();
    } on FileSystemException {
      return;
    }
  }

  static String _clock(DateTime time) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${time.year}-${two(time.month)}-${two(time.day)} '
        '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
  }
}
