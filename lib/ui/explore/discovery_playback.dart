import 'dart:math';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../drama_feed.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../playback_session.dart';

class DiscoveryPlaybackOrigin {
  DiscoveryPlaybackOrigin({
    required this.sourceId,
    required this.category,
    required this.feed,
    required this.store,
  });

  final String sourceId;
  final CatalogCategory category;
  final DramaFeed feed;
  final LocalStore store;
  final _random = Random();

  Future<Drama?> recommend(Drama original, DramaDetail completed) async {
    final excluded = {
      original.id,
      completed.drama.id,
      for (final season in completed.seasons) season.drama.id,
    };
    List<Drama> candidates() => [
      for (final drama in feed.items)
        if (!excluded.contains(drama.id) && store.allowsSource(drama.source))
          drama,
    ];

    if (!store.playbackPreferences.recommendOnDiscoveryCompletion ||
        store.source != sourceId) {
      return null;
    }
    var choices = candidates();
    if (choices.isEmpty && feed.canLoadMore) {
      await feed.loadMore();
      if (store.source != sourceId) return null;
      choices = candidates();
    }
    return choices.isEmpty ? null : choices[_random.nextInt(choices.length)];
  }
}

typedef DiscoveryPlaybackExit = ({
  DramaDetail completed,
  Drama? recommendation,
});

class DiscoveryCompletionView extends StatefulWidget {
  const DiscoveryCompletionView({
    super.key,
    required this.origin,
    required this.original,
    required this.session,
    required this.child,
  });

  final DiscoveryPlaybackOrigin origin;
  final Drama original;
  final PlaybackSession session;
  final Widget child;

  @override
  State<DiscoveryCompletionView> createState() =>
      _DiscoveryCompletionViewState();
}

class _DiscoveryCompletionViewState extends State<DiscoveryCompletionView> {
  DramaDetail? _completed;
  Future<Drama?>? _recommendation;
  bool _returnAutomatically = false;

  @override
  void initState() {
    super.initState();
    _readCompletion();
    widget.session.addListener(_changed);
  }

  @override
  void dispose() {
    widget.session.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (!identical(_completed, widget.session.completedWork)) {
      setState(_readCompletion);
    }
  }

  void _readCompletion() {
    final completed = _completed = widget.session.completedWork;
    final preferences = widget.origin.store.playbackPreferences;
    _returnAutomatically =
        completed != null && preferences.returnToDiscoveryOnCompletion;
    _recommendation =
        completed == null ||
            _returnAutomatically ||
            !preferences.recommendOnDiscoveryCompletion
        ? null
        : Future<Drama?>.microtask(
            () => widget.origin.recommend(widget.original, completed),
          );
  }

  void _exit(DramaDetail completed, {Drama? recommendation}) {
    if (!mounted ||
        !identical(widget.session.completedWork, completed) ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    Navigator.pop<DiscoveryPlaybackExit>(context, (
      completed: completed,
      recommendation: recommendation,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final completed = _completed;
    if (completed != null &&
        _returnAutomatically &&
        ModalRoute.isCurrentOf(context) == true) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _exit(completed));
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        if (completed != null && _recommendation != null)
          Positioned(
            top: 0,
            left: 12,
            right: 12,
            child: SafeArea(
              bottom: false,
              child: Center(
                child: FutureBuilder<Drama?>(
                  future: _recommendation,
                  builder: (context, snapshot) {
                    final drama = snapshot.data;
                    if (drama == null) return const SizedBox.shrink();
                    return DiscoveryRecommendationButton(
                      drama: drama,
                      autofocus: widget.session.television,
                      onPressed: () => _exit(completed, recommendation: drama),
                    );
                  },
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class DiscoveryRecommendationButton extends StatelessWidget {
  const DiscoveryRecommendationButton({
    super.key,
    required this.drama,
    required this.onPressed,
    this.autofocus = false,
  });

  final Drama drama;
  final VoidCallback onPressed;
  final bool autofocus;

  @override
  Widget build(BuildContext context) => FilledButton.icon(
    autofocus: autofocus,
    onPressed: onPressed,
    icon: const Icon(Icons.shuffle_rounded),
    label: Text(tr('接着看：{0}', [drama.title]), overflow: TextOverflow.ellipsis),
  );
}
