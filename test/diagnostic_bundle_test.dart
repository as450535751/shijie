import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:duanju_app/diagnostic_bundle.dart';
import 'package:duanju_app/diary_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('exports only allowlisted decoder backends and fields', () async {
    const allowedBackends = ['exo', 'exo_player', 'mpv', 'exoplayer'];
    final backends = [...allowedBackends, 'mock_player'];
    const marker = 'demo-only';
    final bytes = await DiagnosticBundle.build(
      version: '1.0.0',
      television: false,
      diary: [],
      native: [
        for (final (index, backend) in backends.indexed)
          {
            'time': DateTime.utc(2026, 12, 29, 12, 0, index).toIso8601String(),
            'event': 'video.decoder',
            'message':
                'backend=$backend rendered=1 url=https://example.invalid/$marker '
                'path=/$marker session=$marker detail=$marker',
          },
      ],
      crash: '',
    );
    final archive = ZipDecoder().decodeBytes(bytes);
    final playback = archive.findFile('playback.log');
    expect(playback != null, isTrue, reason: 'playback log is present');
    final entries = LineSplitter.split(
      utf8.decode(playback!.content),
    ).map((line) => jsonDecode(line) as Map<String, dynamic>).toList();
    expect(entries.length, backends.length, reason: 'decoder event count');
    for (final (index, entry) in entries.indexed) {
      final hasAllowedBackend = index < allowedBackends.length;
      expect(
        entry['event'] == 'video.decoder' && entry['rendered'] == 1,
        isTrue,
        reason: 'decoder event and numeric metric are retained',
      );
      expect(
        hasAllowedBackend
            ? entry['backend'] == allowedBackends[index]
            : !entry.containsKey('backend'),
        isTrue,
        reason: 'decoder backend whitelist at row ${index + 1}',
      );
      expect(
        entry.length == (hasAllowedBackend ? 5 : 4) &&
            entry.containsKey('time') &&
            entry.containsKey('level'),
        isTrue,
        reason: 'decoder rows contain only permitted fields',
      );
    }
    expect(
      archive.any((file) => utf8.decode(file.content).contains(marker)),
      isFalse,
      reason: 'mock private values are absent from the archive',
    );
  });

  test('ZIP exports only recognized diagnostic facts', () async {
    final time = DateTime.utc(2026, 12, 29, 12);
    final stamp = time.toIso8601String();
    const marker = 'private-test-only';
    final authValue = ['Bearer', marker].join(' ');
    final mockHeader = '${HttpHeaders.authorizationHeader}: $authValue';
    final mockField = ['token', marker].join('=');
    final queryUrl = Uri.https('private.invalid', '/test', {'cookie': marker});
    final bytes = await DiagnosticBundle.build(
      version: '1.0.0+1',
      television: false,
      diary: [
        (time: time, message: '[App] 应用启动'),
        (time: time, message: '[Play] 自动恢复 剧名 private-title'),
        (time: time, message: '[Core] 调用异常：$mockHeader'),
        (time: time, message: '[private-tag] private-exception'),
      ],
      native: [
        {
          'time': stamp,
          'event': 'stream.upstream_status',
          'level': 'warn',
          'host': 'private-host',
          'source': 'private-source',
          'dramaId': 'private-id',
          'responseType': 'private-mime',
          'httpStatus': 403,
          'message':
              'session=private-session asset=segment '
              'path=/private-path $mockField $queryUrl',
        },
        {
          'time': stamp,
          'event': 'network.timing',
          'elapsedMs': 800,
          'message': 'dns_ms=20 connect_ms=44 tls_ms=-1 ttfb_ms=701',
        },
        {
          'time': stamp,
          'event': 'video.decoder',
          'message': r'hwdec=d3d11va session=private-play C:\private-path',
        },
        {'time': stamp, 'event': 'stream.private-event'},
      ],
      crash: [
        '[2026-12-29 12:00:00] [Flutter] private-exception',
        '[2026-12-29 12:00:00] [Platform] private-exception',
        '[2026-12-29 12:00:00.000] [Zone] private-exception',
        '#0 private-stack (file:///private-path)',
        '[Windows] 上次进程未记录正常退出，启动时间 $stamp · 播放器 private-backend',
        '[Android 系统进程退出] 2026-12-29 12:00:00.000 PID=123，'
            '应用无响应（reason=6，status=0，importance=100，pss=0 KB，rss=0 KB）',
        '[Android Java/Kotlin 未捕获异常] 2026-12-29 12:00:00.000 '
            'PID=123，线程=private-thread',
      ].join('\n'),
    );
    final files = {
      for (final file in ZipDecoder().decodeBytes(bytes))
        file.name: utf8.decode(file.content),
    };
    for (final field in [
      'private-',
      'Bearer',
      HttpHeaders.authorizationHeader,
    ]) {
      expect(
        files.values.any((text) => text.contains(field)),
        isFalse,
        reason: 'Diagnostic export included private data',
      );
    }
    expect(
      files.keys,
      unorderedEquals([
        'environment.json',
        'app.log',
        'playback.log',
        'network.log',
        'crash/report.json',
      ]),
    );
    expect(
      jsonDecode(files['environment.json']!),
      containsPair('appVersion', '1.0.0+1'),
    );
    expect(files['app.log'], contains('"event":"app.start"'));
    expect(files['app.log'], contains('"event":"core.log"'));
    expect(files['playback.log'], contains('"event":"playback.recovery"'));
    expect(files['playback.log'], contains('"httpStatus":403'));
    expect(files['playback.log'], contains('"asset":"segment"'));
    expect(files['playback.log'], contains('"hwdec":"d3d11va"'));
    expect(files['network.log'], contains('"dns_ms":20'));
    expect(files['network.log'], isNot(contains('tls_ms')));
    expect(files['crash/report.json'], contains('"reasonCode":6'));
    expect(files['crash/report.json'], contains('flutter.error'));
    expect(
      files['crash/report.json'],
      contains('windows.previous_session_without_exit_marker'),
    );
    expect(files['crash/report.json'], contains('android.uncaught_exception'));
  });

  test(
    'Export reads both native log rotations and skips malformed rows',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'diagnostic-bundle',
      );
      final log = '${directory.path}/app.log';
      DiaryService.nativeLogPath = log;
      addTearDown(() async {
        DiaryService.nativeLogPath = null;
        await directory.delete(recursive: true);
      });
      const time = '2026-12-29T11:59:00.000Z';
      await File(
        '$log.1',
      ).writeAsString('{"time":"$time","event":"network.reset"}\n{broken}\n');
      await File(log).writeAsString(
        '[]\n{"time":false,"event":"network.monitor"}\n'
        '{"time":"$time","event":"stream.playlist_invalid"}\n',
      );
      final files = ZipDecoder().decodeBytes(
        await DiagnosticBundle.collect(
          version: 'private-build',
          television: true,
        ),
      );
      expect(
        utf8.decode(files.findFile('network.log')!.content),
        contains('network.reset'),
      );
      expect(
        utf8.decode(files.findFile('playback.log')!.content),
        contains('stream.playlist_invalid'),
      );
      expect(
        jsonDecode(utf8.decode(files.findFile('environment.json')!.content)),
        isNot(contains('appVersion')),
      );
      expect(files.findFile('crash/report.json'), isNull);
    },
  );
}
