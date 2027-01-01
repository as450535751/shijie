import 'dart:async';

import 'app_language.dart';
import 'core_bridge.dart';
import 'models.dart';

class PlaybackLoader {
  PlaybackLoader(this.repository);

  static final _activeLoaders = Expando<PlaybackLoader>();

  final AppRepository repository;
  int _generation = 0;
  bool _closed = false;

  Future<PlaybackPlan?> load(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool localOnly = false,
    bool online = false,
  }) => _load(() async {
    if (online) {
      return repository.resolveOnline(drama, episode, quality: quality);
    }
    if (localOnly) {
      final plan = await repository.localPlayback(drama, episode);
      if (plan == null || !plan.local) {
        throw AppFailure(tr('本地视频不可用，请重新下载或选择在线播放。'), code: 'local_media');
      }
      return plan;
    }
    return repository.resolve(drama, episode, quality: quality);
  });

  Future<PlaybackPlan?> fallback(PlaybackPlan current) =>
      _load(() => repository.fallback(current));

  Future<PlaybackPlan?> use(PlaybackPlan prepared) async {
    if (_closed) return null;
    if (_activeLoaders[repository] != null) {
      _activeLoaders[repository] = null;
      unawaited(repository.cancelPlayback().catchError((Object _) {}));
    }
    return prepared;
  }

  Future<PlaybackPlan?> _load(Future<PlaybackPlan> Function() resolve) async {
    if (_closed) {
      return null;
    }
    final replacing = _activeLoaders[repository] != null;
    final generation = ++_generation;
    _activeLoaders[repository] = this;
    bool current() =>
        identical(_activeLoaders[repository], this) &&
        generation == _generation;

    try {
      if (replacing) {
        await repository.cancelPlayback();
        if (!current()) return null;
      }
      final plan = await resolve();
      if (!current()) {
        await repository.release(plan.session);
        return null;
      }
      return plan;
    } catch (_) {
      if (!current()) return null;
      rethrow;
    } finally {
      if (current()) _activeLoaders[repository] = null;
    }
  }

  Future<void> close() async {
    _closed = true;
    if (!identical(_activeLoaders[repository], this)) return;
    _activeLoaders[repository] = null;
    await repository.cancelPlayback();
  }
}
