import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'core_bridge.dart';

class WebDavClient {
  const WebDavClient({this.timeout = const Duration(seconds: 30)});

  final Duration timeout;

  Future<Uint8List> get(
    String server,
    String path,
    String user,
    String password,
  ) => _withClient((client) async {
    final response = await _open(
      client,
      'GET',
      _url(server, path),
      user,
      password,
    );
    try {
      final code = response.statusCode;
      if (code == 401) {
        throw AppFailure('WebDAV 认证失败（401），请检查用户名与应用密码');
      }
      if (code == 403) throw AppFailure('WebDAV 拒绝访问（403）');
      if (code == 404) {
        throw AppFailure('WebDAV 文件不存在（404），请检查服务器地址与备份目录');
      }
      if (code < 200 || code >= 300) {
        throw AppFailure('WebDAV 下载失败（$code）');
      }
      return await _collect(response);
    } finally {
      await response.drain().catchError((Object _) {});
    }
  });

  Future<void> put(
    String server,
    String path,
    String user,
    String password,
    List<int> bytes,
  ) => _withClient((client) async {
    final response = await _open(
      client,
      'PUT',
      _url(server, path),
      user,
      password,
      headers: const {'Content-Type': 'application/octet-stream'},
      body: bytes,
    );
    try {
      final code = response.statusCode;
      if (code == 401) {
        throw AppFailure('WebDAV 认证失败（401），请检查用户名与应用密码');
      }
      if (code == 403) throw AppFailure('WebDAV 拒绝访问（403）');
      if (code == 404) {
        throw AppFailure('WebDAV 路径不存在（404），请检查服务器地址与备份目录');
      }
      if (code == 405) {
        throw AppFailure('WebDAV 上传被拒绝（405），请确认备份目录存在且可写');
      }
      if (code < 200 || code >= 300) {
        throw AppFailure('WebDAV 上传失败（$code）');
      }
    } finally {
      await response.drain().catchError((Object _) {});
    }
  });

  Future<void> mkcol(
    String server,
    String path,
    String user,
    String password,
  ) => _withClient((client) async {
    final response = await _open(
      client,
      'MKCOL',
      _url(server, path),
      user,
      password,
    );
    try {
      final code = response.statusCode;
      if (code == 405) return;
      if (code == 401) {
        throw AppFailure('WebDAV 认证失败（401），请检查用户名与应用密码');
      }
      if (code == 403) throw AppFailure('WebDAV 拒绝访问（403）');
      if (code == 404) {
        throw AppFailure('WebDAV 路径不存在（404），请检查服务器地址');
      }
      if (code < 200 || code >= 300) {
        throw AppFailure('WebDAV 创建目录失败（$code）');
      }
    } finally {
      await response.drain().catchError((Object _) {});
    }
  });

  Future<List<String>> propfind(
    String server,
    String path,
    String user,
    String password,
  ) => _withClient((client) async {
    final body = utf8.encode(
      '<?xml version="1.0" encoding="utf-8"?>'
      '<d:propfind xmlns:d="DAV:"><d:prop><d:displayname/></d:prop></d:propfind>',
    );
    final response = await _open(
      client,
      'PROPFIND',
      _url(server, path),
      user,
      password,
      headers: const {
        'Depth': '1',
        'Content-Type': 'application/xml; charset=utf-8',
      },
      body: body,
    );
    try {
      final code = response.statusCode;
      if (code == 401) {
        throw AppFailure('WebDAV 认证失败（401），请检查用户名与应用密码');
      }
      if (code == 403) throw AppFailure('WebDAV 拒绝访问（403）');
      if (code == 404) {
        throw AppFailure('WebDAV 备份目录不存在（404），请先执行一次备份或确认目录');
      }
      if (code != 207 && (code < 200 || code >= 300)) {
        throw AppFailure('WebDAV 列目录失败（$code）');
      }
      return _parseHrefs(utf8.decode(await _collect(response)));
    } finally {
      await response.drain().catchError((Object _) {});
    }
  });

  Future<T> _withClient<T>(Future<T> Function(HttpClient client) run) async {
    final client = HttpClient();
    client.connectionTimeout = timeout;
    try {
      return await run(client).timeout(timeout);
    } on TimeoutException {
      throw AppFailure('连接 WebDAV 服务器超时，请检查网络或稍后重试');
    } on SocketException {
      throw AppFailure('连接 WebDAV 服务器失败，请检查地址与网络');
    } on HandshakeException {
      throw AppFailure('WebDAV 服务器 TLS 握手失败，请检查地址');
    } on HttpException catch (error) {
      throw AppFailure('连接 WebDAV 服务器失败：${error.message}');
    } finally {
      client.close(force: true);
    }
  }

  Future<HttpClientResponse> _open(
    HttpClient client,
    String method,
    Uri uri,
    String user,
    String password, {
    Map<String, String> headers = const {},
    List<int>? body,
  }) async {
    final request = await client.openUrl(method, uri);
    request.headers.set(
      HttpHeaders.authorizationHeader,
      'Basic ${base64Encode(utf8.encode('$user:$password'))}',
    );
    headers.forEach(request.headers.set);
    if (body != null) {
      request.contentLength = body.length;
      request.add(body);
    }
    return request.close();
  }

  Uri _url(String server, String path) {
    final base = server.endsWith('/')
        ? server.substring(0, server.length - 1)
        : server;
    final segments = path
        .split('/')
        .where((segment) => segment.isNotEmpty)
        .map(Uri.encodeComponent)
        .join('/');
    return Uri.parse(segments.isEmpty ? base : '$base/$segments');
  }

  Future<Uint8List> _collect(HttpClientResponse response) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  List<String> _parseHrefs(String xml) {
    final pattern = RegExp(
      r'<(?:D:)?href[^>]*>([^<]+)</(?:D:)?href>',
      caseSensitive: false,
    );
    final names = <String>{};
    for (final match in pattern.allMatches(xml)) {
      final href = match.group(1)?.trim();
      if (href == null || href.isEmpty) continue;
      final decoded = Uri.decodeComponent(href);
      final name = decoded.split('/').last.trim();
      if (name.isEmpty || name == '.' || name == '..') continue;
      names.add(name);
    }
    return names.toList();
  }
}
