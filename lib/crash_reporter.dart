import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'diary_service.dart';

class CrashReporter {
  static File? _file;
  static final List<String> _recent = <String>[];

  static Future<void> install() async {
    FlutterError.onError = _flutterError;
    PlatformDispatcher.instance.onError = _platformError;
    try {
      final support = await getApplicationSupportDirectory();
      _file = File('${support.path}/crash.log');
    } catch (_) {}
  }

  static void _flutterError(FlutterErrorDetails details) {
    FlutterError.presentError(details);
    _record('[Flutter] ${details.exceptionAsString()}');
    if (details.stack != null) _record('[Flutter] ${details.stack}');
  }

  static bool _platformError(Object error, StackTrace stack) {
    _record('[Platform] $error');
    _record('[Platform] $stack');
    return true;
  }

  static void zoneError(Object error, StackTrace stack) {
    _record('[Zone] $error');
    _record('[Zone] $stack');
  }

  static void _record(String line) {
    final entry = '[${_clock(DateTime.now())}] $line';
    _recent.add(entry);
    if (_recent.length > 200) _recent.removeRange(0, _recent.length - 200);
    DiaryService.add(line);
    final file = _file;
    if (file == null) return;
    unawaited(_append(file, entry));
  }

  static Future<void> _append(File file, String entry) async {
    try {
      await file.writeAsString('$entry\n', mode: FileMode.append);
    } on FileSystemException {
      return;
    }
  }

  static List<String> get recent => List<String>.unmodifiable(_recent);

  static Future<String?> readDisk() async {
    final file = _file;
    if (file == null) return null;
    try {
      return await file.readAsString();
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
