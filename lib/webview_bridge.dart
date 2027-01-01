import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'core_bridge.dart';
import 'platform_capabilities.dart';

abstract final class WebViewBridge {
  static const MethodChannel _channel = MethodChannel('duanju/webview');
  static const MethodChannel _spiderChannel = MethodChannel('duanju/spider');
  static Future<HttpServer>? _server;
  static final String _renderToken = _newRenderToken();
  static const int _renderRequestLimit = 48 * 1024;

  static String _newRenderToken() {
    final random = Random.secure();
    return List.generate(
      32,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  static bool get supported =>
      !kIsWeb &&
      (Platform.isAndroid ||
          Platform.isIOS ||
          Platform.isMacOS ||
          Platform.isWindows);

  static bool get renderSupported =>
      !kIsWeb && PlatformCapabilities.mayRenderModulePages;

  static final _renderResources = <String, (int, DateTime, HttpClient)>{};

  static bool get spiderSupported => !kIsWeb && Platform.isAndroid;

  static bool isChallengeError(AppFailure? failure, [String message = '']) {
    final raw = failure == null ? message : rawFailureMessage(failure);
    return failure?.code == 'source_challenge' ||
        (failure == null || failure.code.isEmpty) &&
            (raw.contains('CF_CHALLENGE') ||
                raw.contains('Cloudflare 人机验证') ||
                raw.contains('完成人机验证') ||
                raw.contains('手动完成验证'));
  }

  static Future<int> _ensureServer() async {
    final starting = _server ??= _startServer();
    try {
      return (await starting).port;
    } catch (_) {
      if (identical(_server, starting)) _server = null;
      rethrow;
    }
  }

  static Future<HttpServer> _startServer() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      try {
        if (request.uri.path == '/render') {
          await _render(request);
          return;
        }
        if (request.uri.path == '/spider' && request.method == 'POST') {
          final bodyText = await utf8.decoder.bind(request).join();
          final payload = Map<String, dynamic>.from(
            jsonDecode(bodyText) as Map,
          );
          final res = await _spiderChannel.invokeMapMethod<String, dynamic>(
            'callSpider',
            payload,
          );
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode({
              'ok': res?['ok'] == true,
              'json': res?['json'] as String? ?? '',
              'error': res?['error'] as String? ?? '',
            }),
          );
          return;
        }
        request.response.statusCode = HttpStatus.notFound;
      } catch (error) {
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({'ok': false, 'error': '$error'}));
      } finally {
        await request.response.close();
      }
    });
    return server;
  }

  static Future<void> _render(HttpRequest request) async {
    final response = request.response;
    if (request.method != 'POST') {
      response.statusCode = HttpStatus.methodNotAllowed;
      return;
    }
    final authorization = request.headers[HttpHeaders.authorizationHeader];
    final expected = 'Bearer $_renderToken';
    final candidate = authorization?.length == 1 ? authorization!.single : '';
    var mismatch = candidate.length ^ expected.length;
    for (var i = 0; i < expected.length && i < candidate.length; i++) {
      mismatch |= expected.codeUnitAt(i) ^ candidate.codeUnitAt(i);
    }
    if (mismatch != 0) {
      response.statusCode = HttpStatus.forbidden;
      return;
    }
    if (!renderSupported ||
        request.headers.contentType?.mimeType != ContentType.json.mimeType ||
        request.contentLength < 1 ||
        request.contentLength > _renderRequestLimit) {
      response.statusCode = HttpStatus.badRequest;
      return;
    }
    final bytes = await request
        .fold(BytesBuilder(copy: false), (buffer, chunk) {
          if (buffer.length + chunk.length > _renderRequestLimit) {
            throw const FormatException();
          }
          return buffer..add(chunk);
        })
        .timeout(const Duration(seconds: 2));
    final payload = jsonDecode(utf8.decode(bytes.takeBytes()));
    if (payload is! Map<String, dynamic>) {
      response.statusCode = HttpStatus.badRequest;
      return;
    }
    response.headers.contentType = ContentType.json;
    try {
      final result = Platform.isWindows
          ? await _renderWindows(payload)
          : await _channel.invokeMapMethod<String, dynamic>(
              'renderPage',
              payload,
            );
      response.write(jsonEncode(result ?? {'ok': false, 'error': '网页渲染失败'}));
    } on MissingPluginException {
      response.write(jsonEncode(_renderUnavailable));
    } on TimeoutException {
      response.write(jsonEncode({'ok': false, 'error': '网页渲染等待就绪超时'}));
    } on PlatformException catch (error) {
      final details = error.details;
      response.write(
        jsonEncode({
          'ok': false,
          'error': error.message ?? '网页渲染失败',
          'code': error.code,
          if (details is Map) 'status': details['status'],
          if (details is Map) 'url': details['url'],
        }),
      );
    }
  }

  static const _renderUnavailable = {
    'ok': false,
    'code': 'render_unavailable',
    'error': '站源网页渲染能力不可用，需要 Microsoft Edge WebView2 运行时',
  };

  static Future<Map<String, dynamic>?> _renderWindows(
    Map<String, dynamic> payload,
  ) async {
    final port = payload['resourcePort'];
    final token = payload['resourceToken'];
    final deadlineMs = payload['deadlineMs'];
    if (port is! int ||
        port < 1 ||
        port > 65535 ||
        token is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(token) ||
        deadlineMs is! int ||
        _renderResources.containsKey(token)) {
      return _renderUnavailable;
    }
    final deadline = DateTime.fromMillisecondsSinceEpoch(deadlineMs);
    final remaining = deadline.difference(DateTime.now());
    if (remaining <= Duration.zero || remaining > const Duration(seconds: 15)) {
      return {'ok': false, 'error': '网页渲染等待就绪超时'};
    }
    final client = HttpClient()..findProxy = ((_) => 'DIRECT');
    _renderResources[token] = (port, deadline, client);
    try {
      final result = await _channel
          .invokeMapMethod<String, dynamic>('renderPage', payload)
          .timeout(remaining + const Duration(milliseconds: 250));
      if (result?['ok'] != true) return result;
      final html = jsonDecode(result?['snapshot'] as String);
      if (html is! String ||
          html.isEmpty ||
          utf8.encode(html).length > 1 << 20) {
        return {'ok': false, 'error': '渲染后的 HTML 超过大小限制或为空'};
      }
      return {'ok': true, 'url': result?['url'], 'html': html};
    } finally {
      _renderResources.remove(token);
      client.close(force: true);
    }
  }

  static Future<Map<String, Object>> _renderResource(MethodCall call) async {
    if (call.method != 'renderResource') throw MissingPluginException();
    final args = Map<String, dynamic>.from(call.arguments as Map);
    final token = args.remove('token');
    final session = _renderResources[token];
    if (session == null) return {'status': HttpStatus.forbidden};
    final (port, deadline, client) = session;
    final remaining = deadline.difference(DateTime.now());
    if (remaining <= Duration.zero) return {'status': HttpStatus.forbidden};
    try {
      return await (() async {
        final request = await client.post('127.0.0.1', port, '/resource');
        request.followRedirects = false;
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(args));
        final response = await request.close();
        final bytes = await response.fold(BytesBuilder(copy: false), (
          buffer,
          chunk,
        ) {
          if (buffer.length + chunk.length > 4 << 20) {
            throw const FormatException();
          }
          return buffer..add(chunk);
        });
        final headers = StringBuffer();
        response.headers.forEach((name, values) {
          if (name == HttpHeaders.contentLengthHeader ||
              name == HttpHeaders.transferEncodingHeader ||
              name == HttpHeaders.connectionHeader) {
            return;
          }
          for (final value in values) {
            headers.write('$name: $value\r\n');
          }
        });
        return {
          'status': response.statusCode,
          'headers': headers.toString(),
          'body': bytes.takeBytes(),
        };
      })().timeout(remaining);
    } on Exception {
      return {'status': HttpStatus.forbidden};
    }
  }

  static Future<void> ensureRenderBridge(AppRepository repo) async {
    if (!renderSupported) return;
    if (Platform.isWindows) {
      try {
        if (await _channel.invokeMethod<bool>('renderAvailable') != true) {
          return;
        }
      } on MissingPluginException {
        return;
      } on PlatformException {
        return;
      }
      _channel.setMethodCallHandler(_renderResource);
    }
    await repo.registerRenderBridge(await _ensureServer(), _renderToken);
  }

  static Future<void> ensureSpiderBridge(AppRepository repo) async {
    if (!spiderSupported) return;
    final port = await _ensureServer();
    await repo.registerSpiderBridge(port);
  }

  static Future<bool> verifySource(
    AppRepository repo,
    String source, {
    String origin = '',
  }) async {
    if (!supported) return false;
    final url = await repo.sourceChallengeUrl(source, origin: origin);
    if (url.isEmpty) return false;
    final res = await _channel.invokeMapMethod<String, dynamic>(
      'openChallenge',
      {'url': url},
    );
    return res?['ok'] == true;
  }
}
