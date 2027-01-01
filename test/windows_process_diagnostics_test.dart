import 'dart:io';

import 'package:duanju_app/windows_process_diagnostics.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a surviving marker preserves the last playback configuration', () {
    final directory = Directory.systemTemp.createTempSync('windows-session-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final session = WindowsProcessDiagnostics(directory);
    expect(session.previousSession(), isNull);

    session.begin();
    session.notePlayback(backend: 'mpv', requestedDecoder: 'd3d11va');
    session.notePlayback(
      backend: 'mpv',
      requestedDecoder: 'd3d11va',
      activeDecoder: 'd3d11va-copy',
    );
    final next = WindowsProcessDiagnostics(directory);
    expect(next.previousSession(), contains('上次进程未记录正常退出'));
    expect(next.previousSession(), contains('播放器 mpv'));
    expect(next.previousSession(), contains('实际硬解 d3d11va-copy'));

    next.begin();
    next.notePlayback(
      backend: 'mpv',
      activeDecoder: 'https://example.test/video',
    );
    expect(next.previousSession(), contains('播放器 mpv'));
    expect(next.previousSession(), isNot(contains('example.test')));
    expect(next.previousSession(), isNot(contains('d3d11va')));

    File(next.markerPath).deleteSync();
    expect(WindowsProcessDiagnostics(directory).previousSession(), isNull);
  });
}
