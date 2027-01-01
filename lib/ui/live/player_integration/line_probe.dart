import 'dart:async';
import 'dart:io';

import '../../../models.dart';
import '../adaptive/live_adaptive.dart';
import 'stream_policy.dart';

class LiveLineProbe {
  final _controller = LiveAdaptiveProbeController<LiveMedia>();
  HttpClient? _client;
  bool get running => _controller.running;

  void cancel() {
    _controller.cancel();
    _client?.close(force: true);
    _client = null;
  }

  static bool supports(LiveMedia media) {
    final uri = Uri.tryParse(media.url);
    return uri != null &&
        uri.userInfo.isEmpty &&
        uri.host.isNotEmpty &&
        (uri.scheme == 'https' || uri.scheme == 'http');
  }

  Future<LiveAdaptiveProbeReport<LiveMedia>> run(
    LiveStreamPolicy policy, {
    required bool Function() current,
    LiveAdaptiveProbeCallback<LiveMedia>? measure,
  }) async {
    cancel();
    final report = await _controller.run(
      channelKey: policy.channelKey,
      candidates: policy.candidates,
      isAllowed: (item) => current() && supports(item.value),
      probe: (item, token) {
        if (!current() ||
            token.cancelled ||
            !policy.candidates.contains(item)) {
          cancel();
          throw StateError('stale');
        }
        return (measure ?? _measure)(item, token);
      },
    );
    if (!report.cancelled && current()) {
      for (final result in report.results) {
        if (!policy.candidates.contains(result.candidate)) continue;
        policy.selector.record(
          LiveAdaptiveAttempt(
            candidateKey: result.candidate.key,
            opened: result.opened,
            openDuration: result.openDuration,
          ),
        );
      }
    }
    return report;
  }

  Future<LiveAdaptiveProbeResult<LiveMedia>> _measure(
    LiveAdaptiveCandidate<LiveMedia> candidate,
    LiveAdaptiveProbeToken token,
  ) async {
    const timeout = Duration(seconds: 4);
    final client = _client = HttpClient()
      ..autoUncompress = false
      ..connectionTimeout = timeout;
    final clock = Stopwatch()..start();
    final stream = candidate.value;
    Future<bool> firstByte() async {
      final request = await client.getUrl(Uri.parse(stream.url));
      if (token.cancelled) {
        request.abort();
        return false;
      }
      request.followRedirects = false;
      for (final entry in stream.headers.entries) {
        final name = entry.key.toLowerCase();
        if (const {
          'host',
          'connection',
          'transfer-encoding',
          'content-length',
          'range',
          'proxy-authorization',
        }.contains(name)) {
          continue;
        }
        request.headers.set(entry.key, entry.value);
      }
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-1023');
      final response = await request.close();
      if (token.cancelled ||
          (response.statusCode != 200 && response.statusCode != 206)) {
        return false;
      }
      return (await response.first).isNotEmpty && !token.cancelled;
    }

    try {
      final opened = await firstByte().timeout(timeout);
      return LiveAdaptiveProbeResult(
        candidate: candidate,
        opened: opened,
        openDuration: opened ? clock.elapsed : null,
      );
    } finally {
      client.close(force: true);
      if (identical(_client, client)) _client = null;
    }
  }
}
