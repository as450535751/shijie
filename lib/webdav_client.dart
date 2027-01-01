import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:xml/xml.dart';

import 'app_build.dart';
import 'app_language.dart';
import 'backup_codec.dart';
import 'webdav_sync_data.dart';

class WebDavException implements Exception {
  const WebDavException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

class WebDavDamagedFile extends WebDavException {
  WebDavDamagedFile({this.empty = false})
    : super(tr(empty ? '云端文件为空' : '云端文件损坏'));

  WebDavDamagedFile.sync({required this.empty})
    : super(
        empty
            ? tr('云端同步文件为空。请在记录完整的设备上选择「覆盖同步 → 用本机覆盖云端」。')
            : tr('云端同步文件损坏。请在记录完整的设备上选择「覆盖同步 → 用本机覆盖云端」。'),
      );

  final bool empty;
}

class WebDavDownload {
  const WebDavDownload({
    this.content,
    this.etag,
    this.notFound = false,
    this.notModified = false,
  });

  final String? content;
  final String? etag;
  final bool notFound;
  final bool notModified;
}

typedef _DavResponse = ({int status, String? etag, List<int>? body});

class WebDavClient {
  WebDavClient(
    this.config, {
    this._preferences,
    Duration? timeout,
    HttpClient Function()? httpClientFactory,
  }) : _timeout = timeout ?? const Duration(seconds: 20),
       _httpClientFactory = httpClientFactory ?? HttpClient.new;

  static const _writeRedirects = {301, 302, 307, 308};
  static const _putSuccess = {200, 201, 204};
  static const _moveSuccess = {201, 204};
  static const _methodUnsupported = {405, 501};
  static final _stagingName = RegExp('^$appSlug-[0-9a-f]{32}\\.tmp\$');
  static final _activeStages = <String>{};
  static final _strongEtag = RegExp(r'^"[\x21\x23-\x7e\x80-\xff]*"$');
  static final _propertyOk = RegExp(r'^HTTP/\S+\s+200(?:\s|$)');
  static const _freshReadHeaders = {
    HttpHeaders.acceptEncodingHeader: 'identity',
    HttpHeaders.cacheControlHeader: 'no-cache',
  };

  static bool isStrongEtag(String? value) =>
      value != null && _strongEtag.hasMatch(value);

  final WebDavConfig config;
  final SharedPreferences? _preferences;
  final Duration _timeout;
  final HttpClient Function() _httpClientFactory;
  late final _stagingKey =
      'webdav.staging.${jsonEncode([config.targetDirectoryUri().toString(), config.username])}';
  bool _checkedStaging = false;
  bool _moveUnsupported = false;
  bool _guardedMoveConflict = false;
  bool? _conditionalMoveSupported;

  bool get _hasCredentials =>
      config.username.isNotEmpty || config.password.isNotEmpty;

  String get _basicHeader =>
      'Basic ${base64Encode(utf8.encode('${config.username}:${config.password}'))}';

  Future<void> testConnection() async {
    config.validate();
    await _withClient((client) async {
      final base = config.baseUri();
      final probe = await _send(
        client,
        'PROPFIND',
        base,
        headers: const {'Depth': '0'},
      );
      if (probe.status == HttpStatus.methodNotAllowed ||
          probe.status == HttpStatus.notImplemented) {
        final fallback = await _send(client, 'OPTIONS', base);
        _expectStatus('OPTIONS', fallback.status, const {200, 204, 207});
      } else {
        _expectStatus('PROPFIND', probe.status, const {200, 204, 207});
      }
      await _ensureDirectory(client);
    });
  }

  Future<List<String>> listFiles() async {
    config.validate();
    return _withClient((client) async {
      final response = await _send(
        client,
        'PROPFIND',
        config.targetDirectoryUri(),
        headers: const {
          'Depth': '1',
          'Content-Type': 'application/xml; charset=utf-8',
        },
        body: utf8.encode(
          '<?xml version="1.0" encoding="utf-8"?>'
          '<d:propfind xmlns:d="DAV:"><d:prop><d:displayname/></d:prop></d:propfind>',
        ),
        readLimit: webDavMaxSyncBytes,
      );
      if (response.status == HttpStatus.notFound) return const <String>[];
      _expectStatus('PROPFIND', response.status, const {200, 207});
      final bytes = response.body;
      if (bytes == null) throw WebDavException(tr('WebDAV 目录列表过大'));
      return _fileNames(utf8.decode(bytes));
    });
  }

  List<String> _fileNames(String xml) {
    final pattern = RegExp(
      r'<(?:[A-Za-z][A-Za-z0-9_-]*:)?href\b[^>]*>([^<]+)</(?:[A-Za-z][A-Za-z0-9_-]*:)?href>',
      caseSensitive: false,
    );
    final names = <String>{};
    for (final match in pattern.allMatches(xml)) {
      final raw = match.group(1)?.trim();
      if (raw == null || raw.isEmpty || raw.endsWith('/')) continue;
      final href = raw
          .replaceAll('&amp;', '&')
          .replaceAll('&lt;', '<')
          .replaceAll('&gt;', '>')
          .replaceAll('&quot;', '"')
          .replaceAll('&apos;', "'");
      final uri = Uri.tryParse(href);
      if (uri == null) continue;
      final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
      if (segments.isEmpty) continue;
      final name = segments.last;
      if (name.isEmpty || name == '.' || name == '..') continue;
      names.add(name);
    }
    return names.toList();
  }

  static WebDavException _sizeError(int maxBytes, {bool upload = false}) {
    return WebDavException(switch (maxBytes) {
      webDavMaxBackupBytes =>
        upload ? tr('备份超过 64 MiB 保存上限，请先整理记录；尚未写出备份文件') : tr('备份文件过大'),
      webDavMaxSyncBytes =>
        upload ? tr('同步数据超过 8 MiB 上限，请先整理记录') : tr('云端同步文件过大'),
      _ => tr('文件过大'),
    });
  }

  Future<WebDavDownload> download(
    String fileName, {
    String? ifNoneMatch,
    int maxBytes = webDavMaxSyncBytes,
  }) async {
    config.validate();
    return _withClient((client) async {
      final uri = config.fileUri(fileName);
      final conditional = ifNoneMatch != null && ifNoneMatch.isNotEmpty;
      final response = await _send(
        client,
        'GET',
        uri,
        headers: {
          ..._freshReadHeaders,
          if (conditional) HttpHeaders.ifNoneMatchHeader: ifNoneMatch,
        },
        readLimit: maxBytes,
      );
      if (conditional && response.status == HttpStatus.notModified) {
        return WebDavDownload(
          notModified: true,
          etag: response.etag ?? ifNoneMatch,
        );
      }
      if (response.status == HttpStatus.notFound ||
          response.status == HttpStatus.gone ||
          (response.status == HttpStatus.conflict &&
              await _collectionMissing(client))) {
        return const WebDavDownload(notFound: true);
      }
      _expectStatus('GET', response.status, const {200});
      final bytes = response.body;
      if (bytes == null) throw _sizeError(maxBytes);
      try {
        final content = decodeBackupBytes(bytes, maxBytes: maxBytes);
        return WebDavDownload(content: content, etag: response.etag);
      } on BackupDecodeException catch (failure) {
        throw switch (failure) {
          BackupDecodeException.tooLarge => _sizeError(maxBytes),
          BackupDecodeException.empty => WebDavDamagedFile(empty: true),
          BackupDecodeException.damaged => WebDavDamagedFile(),
        };
      }
    });
  }

  Future<String?> verifiedSyncEtag(String fileName, String content) async {
    config.validate();
    final uri = config.fileUri(fileName);
    final tag = await _withClient((client) => _fileEtag(client, uri));
    if (tag == null) return null;

    final latest = await download(fileName);
    if (latest.content != content ||
        (isStrongEtag(latest.etag) && latest.etag != tag)) {
      throw WebDavException(
        tr('云端同步文件已变化，请重试'),
        statusCode: HttpStatus.preconditionFailed,
      );
    }
    return tag;
  }

  Future<String?> _fileEtag(HttpClient client, Uri uri) async {
    final head = await _send(
      client,
      'HEAD',
      uri,
      headers: _freshReadHeaders,
      followRedirects: false,
    );
    if (head.status == HttpStatus.ok && isStrongEtag(head.etag)) {
      return head.etag;
    }
    _checkMetadataStatus('HEAD', head.status);
    final properties = await _send(
      client,
      'PROPFIND',
      uri,
      headers: const {
        'Depth': '0',
        'Content-Type': 'application/xml; charset=utf-8',
        HttpHeaders.cacheControlHeader: 'no-cache',
      },
      body: utf8.encode(
        '<?xml version="1.0" encoding="utf-8"?>'
        '<d:propfind xmlns:d="DAV:"><d:prop><d:getetag/></d:prop></d:propfind>',
      ),
      readLimit: 64 * 1024,
      followRedirects: false,
    );
    _checkMetadataStatus('PROPFIND', properties.status);
    final bytes = properties.body;
    if (bytes == null || !const {200, 207}.contains(properties.status)) {
      return null;
    }
    try {
      final root = XmlDocument.parse(utf8.decode(bytes)).rootElement;
      const dav = 'DAV:';
      for (final file in root.findElements('response', namespaceUri: dav)) {
        final href = file
            .getElement('href', namespaceUri: dav)
            ?.innerText
            .trim();
        if (href == null || href.isEmpty || uri.resolve(href) != uri) continue;
        for (final group in file.findElements('propstat', namespaceUri: dav)) {
          final status = group
              .getElement('status', namespaceUri: dav)
              ?.innerText;
          if (status == null || !_propertyOk.hasMatch(status.trim())) continue;
          final tag = group
              .getElement('prop', namespaceUri: dav)
              ?.getElement('getetag', namespaceUri: dav)
              ?.innerText
              .trim();
          if (isStrongEtag(tag)) return tag;
        }
      }
    } on FormatException {
      return null;
    } on XmlException {
      return null;
    }
    return null;
  }

  void _checkMetadataStatus(String method, int status) {
    if (status == HttpStatus.unauthorized ||
        status == HttpStatus.tooManyRequests ||
        (status >= 500 && status != HttpStatus.notImplemented)) {
      _expectStatus(method, status, const {});
    }
  }

  Future<String?> upload(
    String fileName,
    String content, {
    String? ifMatch,
    bool createOnly = false,
    bool onlyIfMissing = false,
    bool explicitOverwrite = false,
    int maxBytes = webDavMaxSyncBytes,
  }) async {
    config.validate();
    final uri = config.fileUri(fileName);
    final raw = utf8.encode(content);
    if (raw.length > maxBytes) {
      throw _sizeError(maxBytes, upload: true);
    }
    final compressed = gzip.encode(raw);
    final useGzip = compressed.length < raw.length;
    final bytes = useGzip ? compressed : raw;
    final contentType = useGzip
        ? 'application/gzip'
        : 'application/json; charset=utf-8';
    final mustCreate = createOnly || onlyIfMissing;
    return _withClient((client) async {
      await _cleanupKnownStages(client);
      final canStage =
          !_moveUnsupported &&
          !(_guardedMoveConflict && (ifMatch != null || mustCreate)) &&
          !(ifMatch != null && mustCreate) &&
          (ifMatch == null ||
              (_conditionalMoveSupported != false && isStrongEtag(ifMatch)));
      if (canStage) {
        try {
          final staged = await _uploadViaMove(
            client,
            uri,
            bytes,
            contentType,
            ifMatch,
            mustCreate,
          );
          if (staged != null) return staged.etag;
        } on WebDavException catch (failure) {
          if (!explicitOverwrite ||
              mustCreate ||
              ifMatch != null ||
              failure.statusCode != HttpStatus.conflict) {
            rethrow;
          }
          final existing = await _send(
            client,
            'GET',
            uri,
            headers: _freshReadHeaders,
            readLimit: 0,
          );
          if (existing.status == HttpStatus.notFound ||
              existing.status == HttpStatus.gone) {
            rethrow;
          }
          _expectStatus('GET', existing.status, const {200});
          ifMatch = isStrongEtag(existing.etag)
              ? existing.etag
              : await _fileEtag(client, uri) ?? '*';
        }
      }

      final response = await _putFile(client, uri, bytes, {
        HttpHeaders.contentTypeHeader: contentType,
        HttpHeaders.ifMatchHeader: ?ifMatch,
        if (mustCreate) HttpHeaders.ifNoneMatchHeader: '*',
      });
      _expectStatus('PUT', response.status, _putSuccess);
      return response.etag;
    });
  }

  Future<_DavResponse?> _uploadViaMove(
    HttpClient client,
    Uri destination,
    List<int> bytes,
    String contentType,
    String? ifMatch,
    bool mustCreate,
  ) async {
    final name = await _reserveStage();
    final source = config.fileUri(name);
    var removeRemote = true;
    try {
      final staged = await _putFile(client, source, bytes, {
        HttpHeaders.contentTypeHeader: contentType,
        HttpHeaders.ifNoneMatchHeader: '*',
      }, stage: true);
      if (staged.status == HttpStatus.preconditionFailed ||
          staged.status == HttpStatus.conflict) {
        removeRemote = false;
        if (staged.status == HttpStatus.conflict &&
            (ifMatch != null || mustCreate)) {
          _guardedMoveConflict = true;
        }
      }
      if (_writeRedirects.contains(staged.status)) {
        _moveUnsupported = true;
        return null;
      }
      _expectStatus('PUT .tmp', staged.status, _putSuccess);
      if (ifMatch != null) {
        _conditionalMoveSupported ??= await _probeConditionalMove(
          client,
          source,
        );
        if (_conditionalMoveSupported == false) return null;
      }
      final moved = await _move(
        client,
        source,
        destination,
        ifMatch: ifMatch,
        mustCreate: mustCreate,
      );
      if (_methodUnsupported.contains(moved.status) ||
          _writeRedirects.contains(moved.status)) {
        _moveUnsupported = true;
        return null;
      }
      if (ifMatch != null && moved.status == HttpStatus.badRequest) {
        _conditionalMoveSupported = false;
        return null;
      }
      if (moved.status == HttpStatus.conflict &&
          (ifMatch != null || mustCreate)) {
        _guardedMoveConflict = true;
      }
      _expectStatus('MOVE', moved.status, _moveSuccess);
      removeRemote = false;
      return moved;
    } finally {
      await _finishStage(client, name, removeRemote: removeRemote);
    }
  }

  Future<_DavResponse> _putFile(
    HttpClient client,
    Uri uri,
    List<int> bytes,
    Map<String, String> headers, {
    bool stage = false,
  }) async {
    for (var attempt = 0; ; attempt++) {
      final response = await _send(
        client,
        'PUT',
        uri,
        headers: headers,
        body: bytes,
        followRedirects: !stage,
      );
      if (attempt == 0 &&
          (response.status == HttpStatus.notFound ||
              (response.status == HttpStatus.conflict &&
                  (stage || await _collectionMissing(client))))) {
        await _ensureDirectory(client);
        continue;
      }
      return response;
    }
  }

  Future<_DavResponse> _move(
    HttpClient client,
    Uri source,
    Uri destination, {
    String? ifMatch,
    required bool mustCreate,
  }) => _send(
    client,
    'MOVE',
    source,
    followRedirects: false,
    headers: {
      'Destination': destination.toString(),
      'Overwrite': mustCreate ? 'F' : 'T',
      if (ifMatch != null) 'If': '<$destination> ([$ifMatch])',
    },
  );

  Future<bool> _probeConditionalMove(HttpClient client, Uri source) async {
    final name = await _reserveStage();
    var removeRemote = true;
    try {
      final probe = await _move(
        client,
        source,
        config.fileUri(name),
        ifMatch: '"missing"',
        mustCreate: true,
      );
      if (_moveSuccess.contains(probe.status)) return false;
      if (_methodUnsupported.contains(probe.status) ||
          _writeRedirects.contains(probe.status)) {
        _moveUnsupported = true;
      }
      final supported = probe.status == HttpStatus.preconditionFailed;
      _expectStatus('MOVE', probe.status, {
        HttpStatus.preconditionFailed,
        HttpStatus.badRequest,
        HttpStatus.conflict,
        ..._methodUnsupported,
        ..._writeRedirects,
      });
      removeRemote = false;
      return supported;
    } finally {
      await _finishStage(client, name, removeRemote: removeRemote);
    }
  }

  Future<String> _reserveStage() async {
    final random = Random.secure();
    final id = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final name = '$appSlug-$id.tmp';
    _activeStages.add(name);
    await _trackStage(name, add: true);
    return name;
  }

  Future<void> _finishStage(
    HttpClient client,
    String name, {
    required bool removeRemote,
  }) async {
    try {
      if (removeRemote) {
        await _removeStage(client, name);
      } else {
        await _trackStage(name, add: false);
      }
    } finally {
      _activeStages.remove(name);
    }
  }

  Future<void> _cleanupKnownStages(HttpClient client) async {
    if (_checkedStaging) return;
    _checkedStaging = true;
    final prefs = _preferences;
    if (prefs == null) return;
    final pending = prefs.getStringList(_stagingKey) ?? const <String>[];
    for (final name in pending.where(_stagingName.hasMatch).take(4)) {
      if (_activeStages.contains(name)) continue;
      await _removeStage(client, name);
    }
  }

  Future<void> _removeStage(HttpClient client, String name) async {
    try {
      final result = await _send(
        client,
        'DELETE',
        config.fileUri(name),
        followRedirects: false,
      );
      if (const {200, 204, 404, 410}.contains(result.status)) {
        await _trackStage(name, add: false);
      }
    } catch (_) {}
  }

  Future<void> _trackStage(String name, {required bool add}) async {
    final prefs = _preferences;
    if (prefs == null) return;
    try {
      final pending = prefs.getStringList(_stagingKey)?.toSet() ?? <String>{};
      if (add ? !pending.add(name) : !pending.remove(name)) return;
      if (pending.isEmpty) {
        await prefs.remove(_stagingKey);
      } else {
        await prefs.setStringList(_stagingKey, pending.toList());
      }
    } catch (_) {}
  }

  Future<void> _ensureDirectory(HttpClient client) async {
    for (final dirUri in config.directoryUris()) {
      final res = await _send(client, 'MKCOL', dirUri);
      if (const {200, 201, 204, 301, 302, 405}.contains(res.status)) {
        continue;
      }
      if (res.status == HttpStatus.conflict) {
        final probe = await _probeCollection(client, dirUri);
        if (const {200, 207}.contains(probe.status)) continue;
      }
      _expectStatus('MKCOL', res.status, const {201});
    }
  }

  Future<_DavResponse> _probeCollection(HttpClient client, Uri uri) =>
      _send(client, 'PROPFIND', uri, headers: const {'Depth': '0'});

  Future<bool> _collectionMissing(HttpClient client) async {
    final probe = await _probeCollection(client, config.targetDirectoryUri());
    return const {404, 410}.contains(probe.status);
  }

  Future<T> _withClient<T>(Future<T> Function(HttpClient client) action) async {
    final client = _httpClientFactory();
    client.connectionTimeout = _timeout;
    try {
      return await action(client).timeout(_timeout);
    } on WebDavException {
      rethrow;
    } on TimeoutException {
      throw WebDavException(tr('连接 WebDAV 超时，请检查网络与服务器地址'));
    } on HandshakeException {
      throw WebDavException(tr('WebDAV TLS/HTTPS 证书校验失败'));
    } on SocketException catch (error) {
      throw WebDavException(tr('无法连接 WebDAV 服务器：{0}', [error.message]));
    } on HttpException catch (error) {
      throw WebDavException(tr('WebDAV 网络请求失败：{0}', [error.message]));
    } on FormatException catch (error) {
      throw WebDavException(error.message);
    } finally {
      client.close(force: true);
    }
  }

  Future<_DavResponse> _send(
    HttpClient client,
    String method,
    Uri uri, {
    Map<String, String> headers = const {},
    List<int>? body,
    int? readLimit,
    bool followRedirects = true,
    bool useDigestFallback = false,
    bool sendCredentials = true,
    int redirects = 0,
  }) async {
    final request = await client.openUrl(method, uri);
    request.followRedirects = false;
    for (final entry in headers.entries) {
      request.headers.set(entry.key, entry.value);
    }
    if (sendCredentials && !useDigestFallback && _hasCredentials) {
      request.headers.set(HttpHeaders.authorizationHeader, _basicHeader);
    }
    if (body != null) {
      request.contentLength = body.length;
      request.add(body);
    }
    final response = await request.close();
    final isRead = method == 'GET' || method == 'HEAD';
    final redirectable = response.statusCode == HttpStatus.seeOther
        ? isRead
        : _writeRedirects.contains(response.statusCode);
    if (followRedirects && redirects < 5 && redirectable) {
      final location = response.headers.value(HttpHeaders.locationHeader);
      if (location != null && location.isNotEmpty) {
        final next = uri.resolve(location);
        final validTarget =
            (next.scheme == 'http' || next.scheme == 'https') &&
            next.host.isNotEmpty;
        final sameHost = next.host.toLowerCase() == uri.host.toLowerCase();
        final samePort =
            next.port == uri.port ||
            (uri.scheme == 'http' &&
                next.scheme == 'https' &&
                uri.port == 80 &&
                next.port == 443);
        final sameAuthority = sameHost && samePort;
        final safeScheme =
            next.scheme == uri.scheme ||
            (uri.scheme == 'http' && next.scheme == 'https');
        if (validTarget && safeScheme && (sameAuthority || isRead)) {
          final nextSendCredentials = sendCredentials && sameAuthority;
          if (!nextSendCredentials) {
            client.authenticate = null;
          }
          final nextHeaders = nextSendCredentials
              ? headers
              : {
                  for (final entry in headers.entries)
                    if (entry.key.toLowerCase() !=
                            HttpHeaders.authorizationHeader &&
                        entry.key.toLowerCase() !=
                            HttpHeaders.ifNoneMatchHeader)
                      entry.key: entry.value,
                };
          await response.drain<void>();
          return _send(
            client,
            method,
            next,
            headers: nextHeaders,
            body: body,
            readLimit: readLimit,
            useDigestFallback: nextSendCredentials && useDigestFallback,
            sendCredentials: nextSendCredentials,
            redirects: redirects + 1,
          );
        }
      }
    }
    final wwwAuth = response.headers.value(HttpHeaders.wwwAuthenticateHeader);
    if (sendCredentials &&
        !useDigestFallback &&
        _hasCredentials &&
        response.statusCode == HttpStatus.unauthorized &&
        wwwAuth != null &&
        wwwAuth.toLowerCase().contains('digest')) {
      await response.drain<void>();
      final attempted = <String>{};
      client.authenticate = (authUri, scheme, realm) async {
        if (authUri.host.toLowerCase() != uri.host.toLowerCase() ||
            authUri.port != uri.port) {
          return false;
        }
        final key = '${authUri.origin}|$scheme|$realm';
        if (!attempted.add(key)) return false;
        if (scheme.toLowerCase() == 'digest') {
          client.addCredentials(
            authUri,
            realm ?? '',
            HttpClientDigestCredentials(config.username, config.password),
          );
          return true;
        }
        client.addCredentials(
          authUri,
          realm ?? '',
          HttpClientBasicCredentials(config.username, config.password),
        );
        return true;
      };
      return _send(
        client,
        method,
        uri,
        headers: headers,
        body: body,
        readLimit: readLimit,
        followRedirects: followRedirects,
        useDigestFallback: true,
        sendCredentials: true,
        redirects: redirects,
      );
    }
    if (readLimit == null) {
      await response.drain<void>();
      return (
        status: response.statusCode,
        etag: response.headers[HttpHeaders.etagHeader]?.singleOrNull?.trim(),
        body: const <int>[],
      );
    }
    final bytes = await _readLimited(response, readLimit);
    return (
      status: response.statusCode,
      etag: response.headers[HttpHeaders.etagHeader]?.singleOrNull?.trim(),
      body: bytes,
    );
  }

  Future<List<int>?> _readLimited(
    HttpClientResponse response,
    int limit,
  ) async {
    final buffer = BytesBuilder(copy: false);
    await for (final chunk in response) {
      if (buffer.length + chunk.length > limit) return null;
      buffer.add(chunk);
    }
    return buffer.takeBytes();
  }

  void _expectStatus(String method, int status, Set<int> allowed) {
    if (allowed.contains(status)) return;
    switch (status) {
      case HttpStatus.unauthorized:
        throw WebDavException(
          tr('WebDAV 账号或密码错误'),
          statusCode: HttpStatus.unauthorized,
        );
      case HttpStatus.forbidden:
        throw WebDavException(
          tr('WebDAV 没有访问或写入权限'),
          statusCode: HttpStatus.forbidden,
        );
      case HttpStatus.notFound:
        throw WebDavException(
          tr('WebDAV 路径不存在，请检查服务器地址'),
          statusCode: HttpStatus.notFound,
        );
      case HttpStatus.conflict:
        throw WebDavException(
          tr('WebDAV 文件操作冲突（{0}，HTTP 409），请检查远程目录和同名文件', [method]),
          statusCode: status,
        );
      case HttpStatus.tooManyRequests:
        throw WebDavException(
          tr('WebDAV 请求过于频繁，请稍后再试'),
          statusCode: HttpStatus.tooManyRequests,
        );
      case HttpStatus.insufficientStorage:
        throw WebDavException(
          tr('WebDAV 云端存储空间不足'),
          statusCode: HttpStatus.insufficientStorage,
        );
      default:
        throw WebDavException(
          tr('WebDAV 请求失败（HTTP {0}）', [status]),
          statusCode: status,
        );
    }
  }
}
