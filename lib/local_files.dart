import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'app_language.dart';

import 'package:path/path.dart' as path;

typedef LocalJsonDecoder = Object? Function(Object? value);

abstract interface class LocalJsonDocument {
  Object toJson();
  String encode();
}

Object? _decodeLocalJson(List<int> bytes, LocalJsonDecoder? decode) {
  final value = jsonDecode(utf8.decode(bytes));
  return decode == null ? value : decode(value);
}

Future<Object?> _decodeLargeLocalJson(
  List<int> bytes,
  LocalJsonDecoder? decode,
) => Isolate.run(() => _decodeLocalJson(bytes, decode));

class LocalFiles {
  LocalFiles(this.root);

  static const marker = 'users.json';

  final Directory root;
  final _corruptPrimaries = <String>{};

  Directory get _staging => Directory('${root.path}.new');
  Directory get _retired => Directory('${root.path}.old');

  File _file(Directory directory, String name) =>
      File(path.join(directory.path, name));

  Future<bool> _complete(Directory directory) async =>
      await _file(directory, marker).exists() ||
      await File('${_file(directory, marker).path}.bak').exists();

  Future<bool> exists() async {
    if (!await _complete(root)) {
      for (final candidate in [_staging, _retired]) {
        if (!await _complete(candidate)) continue;
        if (await root.exists()) await root.delete(recursive: true);
        await candidate.rename(root.path);
        _corruptPrimaries.clear();
        break;
      }
    }
    for (final leftover in [_staging, _retired]) {
      if (await leftover.exists()) await leftover.delete(recursive: true);
    }
    return _complete(root);
  }

  Future<Object?> read(String name, {LocalJsonDecoder? decode}) async {
    final file = _file(root, name);
    final backup = File('${file.path}.bak');
    var found = false;
    for (final candidate in [file, backup]) {
      if (!await candidate.exists()) continue;
      found = true;
      final bytes = await load(candidate);
      try {
        final value = bytes.length < 96 * 1024
            ? _decodeLocalJson(bytes, decode)
            : await _decodeLargeLocalJson(bytes, decode);
        if (candidate == file) _corruptPrimaries.remove(file.path);
        return value;
      } on FormatException {
        if (candidate == file) _corruptPrimaries.add(file.path);
        continue;
      }
    }
    if (found) throw FormatException(tr('{0} 内容无法解析', [name]));
    return null;
  }

  Future<void> quarantine(String name) async {
    final file = _file(root, name);
    for (final candidate in [file, File('${file.path}.bak')]) {
      if (await candidate.exists()) {
        await candidate.rename('${candidate.path}.corrupt');
      }
    }
    _corruptPrimaries.remove(file.path);
  }

  Future<List<int>> load(File file) => file.readAsBytes();

  bool _flushOnWrite = true;

  Future<void> persist(File file, String content, {bool flush = true}) =>
      file.writeAsString(content, flush: flush);

  Future<void> _write(
    Directory directory,
    String name,
    Object? value, {
    bool flush = true,
  }) async {
    final file = _file(directory, name);
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.tmp');
    final content = value is LocalJsonDocument
        ? value.encode()
        : jsonEncode(value);
    await persist(temp, content, flush: flush);
    if (await file.exists()) {
      final suffix = _corruptPrimaries.contains(file.path) ? 'corrupt' : 'bak';
      await file.rename('${file.path}.$suffix');
    }
    await temp.rename(file.path);
    _corruptPrimaries.remove(file.path);
  }

  Future<void> write(String name, Object? value) =>
      _write(root, name, value, flush: _flushOnWrite);

  Future<void> writeUnflushed(String name, Object? value) {
    final previous = _flushOnWrite;
    _flushOnWrite = false;
    try {
      return write(name, value);
    } finally {
      _flushOnWrite = previous;
    }
  }

  Future<void> replaceAll(
    Map<String, Object?> files, {
    Future<void> Function()? beforeCommit,
  }) async {
    if (await _staging.exists()) await _staging.delete(recursive: true);
    var retired = false;
    try {
      for (final entry in files.entries) {
        if (entry.key != marker) await _write(_staging, entry.key, entry.value);
      }
      await _write(_staging, marker, files[marker]);
      await beforeCommit?.call();
      if (await root.exists()) {
        if (await _retired.exists()) await _retired.delete(recursive: true);
        await root.rename(_retired.path);
        retired = true;
      }
      await _staging.rename(root.path);
    } catch (_) {
      await _staging.delete(recursive: true).catchError((Object _) => _staging);
      if (retired) await _retired.rename(root.path);
      rethrow;
    }
    _corruptPrimaries.clear();
    await _retired.delete(recursive: true).catchError((Object _) => _retired);
  }

  Future<void> remove(String directory) async {
    final target = Directory(path.join(root.path, directory));
    if (await target.exists()) await target.delete(recursive: true);
    _corruptPrimaries.removeWhere((name) => path.isWithin(target.path, name));
  }

  Future<Map<String, String>> dump() async {
    final files = <String, String>{};
    if (!await root.exists()) return files;
    await for (final entity in root.list(recursive: true)) {
      if (entity is! File) continue;
      final name = path.relative(entity.path, from: root.path);
      files[name.replaceAll(r'\', '/')] = await entity
          .readAsString()
          .catchError((Object _) => '');
    }
    return files;
  }
}
