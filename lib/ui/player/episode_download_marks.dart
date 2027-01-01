import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core_bridge.dart';
import '../../download_collections.dart';
import '../../models.dart';

class EpisodeDownloadMarks extends ChangeNotifier {
  EpisodeDownloadMarks(this.repository);

  final AppRepository repository;
  Set<int> downloaded = const {};
  Set<int> downloading = const {};
  String _drama = '';
  List<Episode> _episodes = const [];
  bool _watching = false;
  bool _disposed = false;
  int _request = 0;

  bool get hasMarks => downloaded.isNotEmpty || downloading.isNotEmpty;

  bool locked(int index) =>
      downloaded.contains(index) || downloading.contains(index);

  void watch(DramaDetail detail) {
    final episodes = detail.episodes;
    final changed =
        _drama != detail.drama.id ||
        _episodes.length != episodes.length ||
        [
          for (var i = 0; i < episodes.length; i++)
            if (episodes[i].number != _episodes[i].number) i,
        ].isNotEmpty;
    _drama = detail.drama.id;
    _episodes = episodes;
    if (!_watching) {
      _watching = true;
      repository.addDownloadListener(_onDownloadsChanged);
    }
    if (changed) unawaited(_reload());
  }

  void _onDownloadsChanged() {
    if (!_disposed) unawaited(_reload());
  }

  Future<void> _reload() async {
    final request = ++_request;
    try {
      final jobs = await repository.downloads();
      if (_disposed || request != _request) return;
      final marks = downloadMarks(jobs, _drama);
      Set<int> indexes(Set<int> numbers) => {
        for (final (index, episode) in _episodes.indexed)
          if (numbers.contains(episode.number)) index,
      };
      final nextDownloaded = indexes(marks.downloaded);
      final nextDownloading = indexes(marks.downloading);
      if (setEquals(nextDownloaded, downloaded) &&
          setEquals(nextDownloading, downloading)) {
        return;
      }
      downloaded = nextDownloaded;
      downloading = nextDownloading;
      notifyListeners();
    } catch (_) {}
  }

  @override
  void dispose() {
    _disposed = true;
    if (_watching) repository.removeDownloadListener(_onDownloadsChanged);
    super.dispose();
  }
}
