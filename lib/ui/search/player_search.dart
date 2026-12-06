import 'package:flutter/material.dart';

import '../../drama_details.dart';
import '../../playback_session.dart';
import 'search_page.dart';

Future<void> openPlayerSearch(
  BuildContext context,
  PlaybackSession session, {
  bool alternateSource = false,
}) async {
  final route = ModalRoute.of(context);
  if (route?.isCurrent == false) return;
  final store = session.store;
  final epoch = store.profileEpoch;
  final drama = session.detail.drama;
  final index = session.index;
  final episode = session.detail.episodes.elementAtOrNull(index);
  final position = session.currentPosition;
  final duration = session.ready
      ? session.player.state.duration.inMilliseconds / 1000
      : 0;
  final shouldResume = !session.paused && (session.ready || session.loading);
  session.pause();
  try {
    await openTitleSearch(
      context,
      store,
      drama,
      alternateSource: alternateSource,
      resume: alternateSource && episode != null
          ? (
              episode: episode.number,
              position: position,
              finished: duration > 1 && position >= duration - 1,
              label: DramaDetails.resumeEpisodeLabel(episode),
            )
          : null,
      autoplay: alternateSource,
    );
  } finally {
    if (shouldResume &&
        context.mounted &&
        route?.isCurrent != false &&
        session.visible &&
        session.paused &&
        store.profileEpoch == epoch &&
        store.allowsSource(drama.source) &&
        session.detail.drama.id == drama.id &&
        session.index == index) {
      if (session.loading) {
        session.start(index, position: session.currentPosition);
      } else if (session.ready && !session.player.state.playing) {
        session.togglePlayback();
      }
    }
  }
}
