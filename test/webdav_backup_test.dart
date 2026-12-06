import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/webdav_backup.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const client = WebDavClient();
  const content = '{"title":"测试备份"}';
  late HttpServer server;
  late String base;

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}/dav/';
    server.listen((request) async {
      await request.drain<void>();
      final response = request.response;
      if (request.method == 'PROPFIND' && request.uri.path == '/dav/shijie') {
        response.statusCode = HttpStatus.multiStatus;
        response.write(
          '<d:multistatus xmlns:d="DAV:"><d:response>'
          '<d:href>/dav/shijie/backup.json</d:href>'
          '</d:response></d:multistatus>',
        );
      } else if (request.method == 'GET' &&
          request.uri.path == '/dav/shijie/backup.json') {
        response.add(utf8.encode(content));
      } else {
        response.statusCode = HttpStatus.notFound;
        response.write('missing');
      }
      await response.close();
    });
  });
  tearDown(() => server.close(force: true));

  test('lists a backup and reads its JSON over WebDAV', () async {
    final files = await client.propfind(base, 'shijie', 'test', 'test');
    expect(files, ['backup.json']);
    final bytes = await client.get(
      base,
      'shijie/${files.single}',
      'test',
      'test',
    );
    expect(utf8.decode(bytes), content);
  });

  test('downloads a selected backup directly', () async {
    expect(
      utf8.decode(await client.get(base, 'shijie/backup.json', 'test', 'test')),
      content,
    );
  });

  test('preserves directory and file errors', () async {
    for (final call in [client.propfind, client.get]) {
      await expectLater(
        call(base, 'missing', 'test', 'test'),
        throwsA(
          isA<AppFailure>().having(
            (error) => error.toString(),
            'message',
            contains('404'),
          ),
        ),
      );
    }
  });
}
