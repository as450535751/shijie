import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:duanju_app/app_language.dart';
import 'package:duanju_app/backup_codec.dart';
import 'package:duanju_app/webdav_client.dart';
import 'package:duanju_app/webdav_sync_data.dart';
import 'package:flutter_test/flutter_test.dart';

void _expectFailure(
  List<int> bytes,
  BackupDecodeException expected, {
  int maxBytes = webDavMaxBackupBytes,
}) {
  BackupDecodeException? failure;
  try {
    decodeBackupBytes(bytes, maxBytes: maxBytes);
  } on BackupDecodeException catch (error) {
    failure = error;
  } catch (_) {
    fail('解码错误类型');
  }
  expect(failure == expected, isTrue, reason: '解码错误分类');
  expect(failure?.source == null, isTrue, reason: '不携带输入内容');
}

Future<WebDavClient> _client(List<int> body) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  server.listen((request) {
    request.response
      ..add(body)
      ..close();
  });
  final uri = Uri(
    scheme: 'http',
    host: server.address.address,
    port: server.port,
  );
  return WebDavClient(
    WebDavConfig(url: uri.toString()),
    httpClientFactory: () => HttpClient()..findProxy = (_) => 'DIRECT',
  );
}

Future<WebDavException> _webDavFailure(Future<Object?> operation) async {
  try {
    await operation;
  } on WebDavException catch (error) {
    return error;
  } catch (_) {
    fail('WebDAV 错误类型');
  }
  fail('WebDAV 应拒绝此次操作');
}

Uint8List _paddedJson(int size) {
  final bytes = Uint8List(size)..fillRange(0, size, ' '.codeUnitAt(0));
  bytes.first = '['.codeUnitAt(0);
  bytes.last = ']'.codeUnitAt(0);
  return bytes;
}

void main() {
  final text = jsonEncode({'title': '示例'});
  final raw = utf8.encode(text);
  final packed = gzip.encode(raw);

  group('备份内容识别', () {
    test('普通列表读取旧版 JSON 并保留空白', () {
      final plain = ' ${jsonEncode({'version': 1})}\n';
      final bytes = utf8.encode(plain).toList();
      expect(decodeBackupBytes(bytes, maxBytes: bytes.length) == plain, isTrue);
    });

    test('带中文的 UTF-8 与 gzip 原文件解码一致', () {
      for (final bytes in [raw, packed, packed.toList()]) {
        final result = decodeBackupBytes(bytes, maxBytes: webDavMaxBackupBytes);
        expect(result == text, isTrue);
      }
    });

    test('允许 UTF-8 字节顺序标记', () {
      final bytes = utf8.encode('\uFEFF$text');
      for (final data in [bytes, gzip.encode(bytes)]) {
        expect(decodeBackupBytes(data, maxBytes: data.length) == text, isTrue);
      }
    });

    test('拒绝空内容和仅含空白的内容', () {
      for (final value in ['', '\uFEFF', ' \t\r\n']) {
        final bytes = utf8.encode(value);
        _expectFailure(bytes, BackupDecodeException.empty);
        _expectFailure(gzip.encode(bytes), BackupDecodeException.empty);
      }
    });

    test('拒绝不完整的 UTF-8 及非字节值', () {
      final invalid = utf8.encode('例').sublist(0, 1);
      _expectFailure(invalid, BackupDecodeException.damaged);
      _expectFailure(gzip.encode(invalid), BackupDecodeException.damaged);
      _expectFailure([256], BackupDecodeException.damaged);
      _expectFailure([-1], BackupDecodeException.damaged);
    });

    test('拒绝截断的压缩头、压缩数据和尾部', () {
      for (var length = 1; length < packed.length; length++) {
        _expectFailure(
          packed.sublist(0, length),
          BackupDecodeException.damaged,
        );
      }
    });

    test('拒绝压缩方法、校验和或尾部长度损坏的文件', () {
      for (final index in [1, 2, packed.length - 8, packed.length - 4]) {
        final damaged = packed.toList();
        damaged[index] ^= 1;
        _expectFailure(damaged, BackupDecodeException.damaged);
      }
    });
  });

  group('字节上限', () {
    test('同步和完整备份分别允许恰好 8 MiB 和 64 MiB', () {
      expect(webDavMaxSyncBytes, 8 * 1024 * 1024);
      expect(webDavMaxBackupBytes, 64 * 1024 * 1024);
      for (final limit in [webDavMaxSyncBytes, webDavMaxBackupBytes]) {
        final bytes = _paddedJson(limit);
        expect(decodeBackupBytes(bytes, maxBytes: limit).length, limit);
      }
    });

    test('中文按 UTF-8 字节数判断临界值', () {
      expect(decodeBackupBytes(raw, maxBytes: raw.length) == text, isTrue);
      _expectFailure(
        raw,
        BackupDecodeException.tooLarge,
        maxBytes: raw.length - 1,
      );
    });

    test('即使解压后更小也限制压缩输入', () {
      expect(packed.length > raw.length, isTrue);
      expect(
        decodeBackupBytes(packed, maxBytes: packed.length) == text,
        isTrue,
      );
      _expectFailure(
        packed,
        BackupDecodeException.tooLarge,
        maxBytes: packed.length - 1,
      );
    });

    test('分块解压累计字节到达上限成功，再多一个字节失败', () {
      final data = utf8.encode(jsonEncode({'text': '测' * 30000}));
      final compressed = gzip.encode(data);
      final decoded = decodeBackupBytes(compressed, maxBytes: data.length);
      expect(decoded == utf8.decode(data), isTrue);
      _expectFailure(
        compressed,
        BackupDecodeException.tooLarge,
        maxBytes: data.length - 1,
      );
    });

    test('解压时按实际产出限流，即使尾部声明较小', () {
      final bytes = gzip.encode(_paddedJson(256 * 1024));
      bytes.fillRange(bytes.length - 4, bytes.length, 0);
      _expectFailure(bytes, BackupDecodeException.tooLarge, maxBytes: 1024);
    });
  });

  group('WebDAV 读取和写入限额', () {
    test('同一压缩内容可从本地或云端读取', () async {
      final client = await _client(packed);
      final remote = await client.download(
        'test.json',
        maxBytes: webDavMaxBackupBytes,
      );
      final local = decodeBackupBytes(packed, maxBytes: webDavMaxBackupBytes);
      expect(remote.content == local && local == text, isTrue);
    });

    test('空文件和损坏文件保留原异常与空内容标志', () async {
      for (final (body, empty) in [
        (gzip.encode(utf8.encode(' ')), true),
        (packed.sublist(0, packed.length - 1), false),
        (utf8.encode('例').sublist(0, 1), false),
      ]) {
        final client = await _client(body);
        final error = await _webDavFailure(client.download('test.json'));
        expect(error is WebDavDamagedFile && error.empty == empty, isTrue);
      }
    });

    test('压缩输入超过读取上限时保留大小错误', () async {
      final client = await _client(packed);
      final error = await _webDavFailure(
        client.download('test.json', maxBytes: packed.length - 1),
      );
      expect(error is! WebDavDamagedFile && error.statusCode == null, isTrue);
    });

    test('同一数据超出默认同步限额，完整备份仍可读取', () async {
      final size = webDavMaxSyncBytes + 1;
      final client = await _client(gzip.encode(_paddedJson(size)));
      final error = await _webDavFailure(client.download('test.json'));
      expect(error is! WebDavDamagedFile, isTrue);
      expect(error.message == tr('云端同步文件过大'), isTrue);
      final backup = await client.download(
        'test.json',
        maxBytes: webDavMaxBackupBytes,
      );
      expect(backup.content?.length, size);
    });

    test('完整备份解压超过 64 MiB 时提示备份过大', () async {
      final client = await _client(
        gzip.encode(_paddedJson(webDavMaxBackupBytes + 1)),
      );
      final error = await _webDavFailure(
        client.download('test.json', maxBytes: webDavMaxBackupBytes),
      );
      expect(error is! WebDavDamagedFile, isTrue);
      expect(error.message == tr('备份文件过大'), isTrue);
    });

    for (final (limit, message) in [
      (webDavMaxSyncBytes, tr('同步数据超过 8 MiB 上限，请先整理记录')),
      (webDavMaxBackupBytes, tr('备份超过 64 MiB 保存上限，请先整理记录；尚未写出备份文件')),
    ]) {
      test('上传超过 ${limit ~/ (1024 * 1024)} MiB 时在请求前提示对应上限', () async {
        final client = WebDavClient(
          WebDavConfig(
            url: Uri(
              scheme: 'http',
              host: InternetAddress.loopbackIPv4.address,
            ).toString(),
          ),
          httpClientFactory: () => fail('超限不得请求'),
        );
        final content = utf8.decode(_paddedJson(limit + 1));
        final error = await _webDavFailure(
          client.upload('test.json', content, maxBytes: limit),
        );
        expect(error.message == message, isTrue);
      });
    }
  });
}
