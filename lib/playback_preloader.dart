import 'dart:async';

import 'package:flutter/foundation.dart';

import 'app_language.dart';
import 'core_bridge.dart';
import 'models.dart';

typedef _PreloadIdentity = ({
  String source,
  String drama,
  String episode,
  int number,
  String url,
  int quality,
  bool online,
});

class PlaybackPreloader extends ChangeNotifier {
  PlaybackPreloader(this.repository, {DateTime Function()? now})
    : _now = now ?? DateTime.now;

  final AppRepository repository;
  final DateTime Function() _now;
  static int _nextScope = 0;
  final String _scope = '${++_nextScope}';
  ({Completer<void> cancelled, Completer<void> settled})? _request;
  bool _handingOff = false;
  bool get handingOff => _handingOff;
  PlaybackPlan? _ready;
  _PreloadIdentity? _identity;
  Timer? _delay;
  DateTime _expires = DateTime(2000), _retryAt = DateTime(2000);

  /// 本次预取的有效期；详情页预取比「预开下一集」留得更久。
  Duration _ttl = const Duration(minutes: 2);
  int _generation = 0;
  bool _closed = false, loading = false;
  String error = '';
  void _release(PlaybackPlan plan) =>
      unawaited(repository.release(plan.session).catchError((Object _) {}));

  bool get ready => _ready != null && _now().isBefore(_expires);
  PlaybackPlan? get prepared => ready ? _ready : null;

  String get status {
    if (_ready != null && _now().isBefore(_expires)) {
      final bytes = _ready!.prefetchedBytes;
      return _ready!.local
          ? tr('下一集已下载')
          : bytes > 0
          ? tr('下一集已准备 · 预取 {0} KB', [(bytes / 1024).ceil()])
          : tr('下一集播放地址已准备');
    }
    if (loading || _delay != null) return tr('正在准备下一集');
    return error.isNotEmpty ? tr('下一集预加载暂不可用，切集时会重新获取') : tr('播放后段提前准备下一集');
  }

  _PreloadIdentity _key(
    Drama drama,
    Episode episode,
    int quality,
    bool online,
  ) => (
    source: drama.source,
    drama: drama.id,
    episode: episode.id,
    number: episode.number,
    url: stringValue(episode.raw['videoUrl']),
    quality: quality,
    online: online,
  );

  void prepare(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
    bool resolveOnly = false,
    Duration delay = const Duration(milliseconds: 600),
    Duration ttl = const Duration(minutes: 2),
  }) {
    if (_closed) return;
    final identity = _key(drama, episode, quality, online);
    if (_identity != identity) {
      clear();
      _identity = identity;
    }
    _ttl = ttl;
    if (_ready != null && !_now().isBefore(_expires)) {
      final expired = _ready!;
      _ready = null;
      _release(expired);
    }
    if (_ready != null ||
        loading ||
        _delay != null ||
        _now().isBefore(_retryAt)) {
      return;
    }
    final ticket = _generation;
    _delay = Timer(delay, () async {
      _delay = null;
      final request = _request = (
        cancelled: Completer<void>(),
        settled: Completer<void>(),
      );
      loading = true;
      notifyListeners();
      try {
        if (_closed || ticket != _generation) return;
        final requestPlan = resolveOnly
            ? repository.preparePlayback
            : repository.preloadScoped;
        final plan = await requestPlan(
          drama,
          episode,
          scope: _scope,
          cancelled: request.cancelled.future,
          quality: quality,
          online: online,
        );
        if (_closed || ticket != _generation) {
          if (plan != null) _release(plan);
          return;
        }
        if (plan == null || plan.url.isEmpty) {
          if (plan != null) _release(plan);
          throw AppFailure(tr('未取得预加载结果'));
        }
        var expires = _now().add(_ttl);
        if (plan.expiresAt > 0) {
          final authorizationExpiry = DateTime.fromMillisecondsSinceEpoch(
            plan.expiresAt,
          ).subtract(const Duration(seconds: 5));
          if (authorizationExpiry.isBefore(expires)) {
            expires = authorizationExpiry;
          }
        }
        if (!expires.isAfter(_now())) {
          _release(plan);
          throw AppFailure(tr('下一集播放凭证即将过期'));
        }
        _ready = plan;
        _expires = expires;
        error = '';
      } catch (failure) {
        if (_closed || ticket != _generation) return;
        error = failure.toString();
        final retryAt = failure is AppFailure ? failure.retryAt : null;
        final now = _now();
        _retryAt = retryAt != null && retryAt.isAfter(now)
            ? retryAt
            : now.add(const Duration(seconds: 30));
      } finally {
        if (identical(_request?.cancelled, request.cancelled)) {
          _request = null;
          request.settled.complete();
        }
        if (!_closed && ticket == _generation) {
          loading = false;
          notifyListeners();
        }
      }
    });
    notifyListeners();
  }

  Future<PlaybackPlan?>? claimInFlight(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
  }) {
    final request = _request;
    if (request == null ||
        handingOff ||
        _identity != _key(drama, episode, quality, online)) {
      return null;
    }
    _handingOff = true;
    final ticket = _generation;
    return request.settled.future
        .timeout(const Duration(milliseconds: 250), onTimeout: () {})
        .then((_) {
          if (ticket != _generation) return null;
          _handingOff = false;
          return take(drama, episode, quality: quality, online: online);
        });
  }

  PlaybackPlan? take(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
  }) {
    if (handingOff) return null;
    final result =
        _identity == _key(drama, episode, quality, online) &&
            _now().isBefore(_expires)
        ? _ready
        : null;
    if (result != null) _ready = null;
    clear();
    return result;
  }

  void pause() {
    final changed = loading || _delay != null;
    _handingOff = false;
    _generation++;
    _delay?.cancel();
    _delay = null;
    final request = _request;
    _request = null;
    request?.cancelled.complete();
    request?.settled.complete();
    loading = false;
    if (changed && !_closed) notifyListeners();
  }

  void clear() {
    final old = _ready;
    _ready = null;
    _identity = null;
    _retryAt = DateTime(2000);
    error = '';
    pause();
    if (old != null) _release(old);
    if (!_closed) notifyListeners();
  }

  @override
  void dispose() {
    _closed = true;
    clear();
    super.dispose();
  }
}
