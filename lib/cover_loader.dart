import 'dart:async';

import 'core_bridge.dart';
import 'models.dart';

class CoverRequest {
  CoverRequest._(this._start);
  final Future<String> Function(Future<void> cancelled) _start;
  final _cancellation = Completer<void>();
  final _result = Completer<String>();
  Timer? _delay;
  bool _cancelled = false;

  Future<String> get file => _result.future;

  void cancel() {
    if (_cancelled || _result.isCompleted) return;
    _cancelled = true;
    _delay?.cancel();
    _cancellation.complete();
    CoverLoader._waiting.remove(this);
  }

  void _run() {
    CoverLoader._running++;
    _start(
      _cancellation.future,
    ).then(_result.complete, onError: _result.completeError).whenComplete(() {
      CoverLoader._running--;
      CoverLoader._drain();
    });
  }
}

abstract final class CoverLoader {
  static const _limit = 6;
  static const _immediateLimit = 4;
  static const _delay = Duration(milliseconds: 150);
  static final _waiting = <CoverRequest>[];
  static var _running = 0;

  static Future<String>? cached(
    AppRepository repository,
    Drama drama, {
    bool thumbnail = false,
  }) => repository.coverCached(drama, thumbnail: thumbnail)
      ? thumbnail
            ? repository.coverCancelable(
                drama,
                Completer<void>().future,
                thumbnail: true,
              )
            : repository.cover(drama)
      : null;

  static CoverRequest request(
    AppRepository repository,
    Drama drama, {
    bool force = false,
    bool thumbnail = false,
    bool eager = false,
  }) {
    final request = CoverRequest._(
      (cancelled) => repository.coverCancelable(
        drama,
        cancelled,
        force: force,
        thumbnail: thumbnail,
      ),
    );
    void delay() {
      request._delay = Timer(_delay, () {
        if (request._cancelled) return;
        _waiting.add(request);
        _drain();
      });
    }

    if (!eager || force) {
      delay();
      return request;
    }
    request._delay = Timer(Duration.zero, () {
      if (request._cancelled) return;
      if (_running < _immediateLimit) {
        request._run();
      } else {
        delay();
      }
    });
    return request;
  }

  static void _drain() {
    while (_running < _limit && _waiting.isNotEmpty) {
      _waiting.removeLast()._run();
    }
  }
}
