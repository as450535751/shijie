import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;

class WindowsProcessDiagnostics {
  WindowsProcessDiagnostics(Directory support)
    : _marker = File(path.join(support.path, 'windows-process-session.json'));

  static final _identifier = RegExp(r'^[a-zA-Z0-9_-]{1,40}$');
  final File _marker;
  Map<String, Object?>? _session;

  String get markerPath => _marker.absolute.path;

  String? previousSession() {
    try {
      if (_marker.lengthSync() > 4096) return null;
      final raw = jsonDecode(_marker.readAsStringSync());
      if (raw is! Map || raw['started'] is! String) return null;
      final started = DateTime.tryParse(raw['started'] as String);
      if (started == null) return null;
      final backend = _value(raw['backend']);
      final requested = _value(raw['requestedDecoder']);
      final active = _value(raw['activeDecoder']);
      return [
        '[Windows] 上次进程未记录正常退出，启动时间 ${started.toIso8601String()}',
        if (backend != null) '播放器 $backend',
        if (requested != null) '硬解配置 $requested',
        if (active != null) '实际硬解 $active',
      ].join(' · ');
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  void begin() {
    final session = <String, Object?>{
      'started': DateTime.now().toUtc().toIso8601String(),
    };
    if (_save(session)) _session = session;
  }

  void notePlayback({
    required String backend,
    String? requestedDecoder,
    String? activeDecoder,
  }) {
    final session = _session;
    if (session == null) return;
    final playback = <String, String?>{
      'backend': _value(backend),
      'requestedDecoder': _value(requestedDecoder),
      'activeDecoder': _value(activeDecoder),
    };
    if (playback.entries.every((entry) => session[entry.key] == entry.value)) {
      return;
    }
    final next = {...session, ...playback};
    if (_save(next)) _session = next;
  }

  static String? _value(Object? value) =>
      value is String && _identifier.hasMatch(value) ? value : null;

  bool _save(Map<String, Object?> data) {
    final temporary = File('${_marker.path}.tmp-$pid');
    try {
      _marker.parent.createSync(recursive: true);
      temporary.writeAsStringSync(jsonEncode(data), flush: true);
      temporary.renameSync(_marker.path);
      return true;
    } on FileSystemException {
      try {
        temporary.deleteSync();
      } on FileSystemException {
        return false;
      }
      return false;
    }
  }
}
