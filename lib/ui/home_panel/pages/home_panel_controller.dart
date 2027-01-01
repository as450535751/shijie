import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../../../core_bridge.dart';
import '../../../home_panel_feed.dart';
import '../../../home_panel_preferences.dart';
import '../../../models.dart';
import '../editor/home_panel_edits.dart';
import '../paging/home_panel_paging.dart';

const homePanelHeaderGap = 10.0;

double homePanelContentBudget({
  required HomePanelDirection direction,
  required double availableHeight,
  required double framePadding,
  required double headerHeight,
  required double minimum,
}) {
  final target = homePanelCardBudget(
    direction: direction,
    availableHeight: availableHeight,
  );
  return math.max(
    minimum,
    target - framePadding - headerHeight - homePanelHeaderGap,
  );
}

HomePanelPreferences moveHomePanelCard(
  HomePanelPreferences prefs,
  HomePanelCard card, {
  required bool down,
}) {
  final cards = prefs.visibleCards.toList();
  final index = cards.indexWhere((item) => item.id == card.id);
  if (index < 0 || !prefs.unchanged(card)) throw HomePanelEditIssue.changed;
  final next = index + (down ? 1 : -1);
  if (next < 0 || next >= cards.length) return prefs;
  return prefs.moveCard(card.id, cards[next].id, after: down);
}

class HomePanelAccess {
  HomePanelAccess({
    required this.profileEpoch,
    required this.canBrowse,
    required this.catalogSources,
    required this.read,
  }) : epoch = profileEpoch();

  final int epoch;
  final int Function() profileEpoch;
  final bool Function() canBrowse;
  final Iterable<SourceSite> Function() catalogSources;
  final HomePanelPreferences Function() read;

  bool get allowed => epoch == profileEpoch() && canBrowse();
  bool get enabled => allowed && read().enabled;

  HomePanelCard? current(HomePanelCard card) {
    if (!allowed || !card.visible) return null;
    final prefs = read();
    if (!prefs.enabled) return null;
    final latest = prefs.cardById(card.id);
    return latest != null && latest.visible && latest.sameTarget(card)
        ? latest
        : null;
  }

  SourceSite? source(HomePanelCard card) => current(card) == null
      ? null
      : homePanelSources(catalogSources())[card.sourceId];

  (int, String, String, String) pageKey(HomePanelCard card) =>
      (epoch, card.id, card.sourceId, jsonEncode(card.categoryIds));
}

abstract class HomePanelController extends ChangeNotifier {
  HomePanelController(this.access, AppRepository repository, this._foreground) {
    feed = HomePanelFeed(
      repository: repository,
      profileEpoch: access.profileEpoch,
      canBrowse: () => access.allowed,
      catalogSources: access.catalogSources,
      isCurrent: (card) => foreground && access.current(card) != null,
    );
  }

  final HomePanelAccess access;
  final bool Function() _foreground;
  late final HomePanelFeed feed;
  bool _disposed = false;

  bool get foreground => !_disposed && _foreground();
  bool get active => foreground && access.enabled;

  void sync();
  Future<void> refresh();
  HomePanelResult? _cached(HomePanelCard card);

  HomePanelResult? resultFor(HomePanelCard card) =>
      feed.canRead(card) ? _cached(card) : null;

  SourceSite? sourceFor(HomePanelCard card) =>
      _cached(card)?.status == HomePanelStatus.unavailable
      ? null
      : access.source(card);

  int? reservedCount(HomePanelCard card) =>
      sourceFor(card) == null ? null : _cached(card)?.items.length;

  bool canOpen(HomePanelCard card, Drama item) =>
      item.source == card.sourceId &&
      (resultFor(card)?.items.contains(item) ?? false);

  @override
  void dispose() {
    _disposed = true;
    feed.dispose();
    super.dispose();
  }
}

class _Preview {
  _Preview(this.card);

  final HomePanelCard card;
  late final Future<void> done;
  HomePanelResult? result;

  bool matches(HomePanelCard other) =>
      card.sameTarget(other) && card.direction == other.direction;
}

class HomePanelPreviews extends HomePanelController {
  HomePanelPreviews(super.access, super.repository, super.foreground);

  final _mounted = <String, HomePanelCard>{};
  final _previews = <String, _Preview>{};

  bool _current(HomePanelCard card) =>
      access.current(card)?.direction == card.direction && feed.canRead(card);

  @override
  HomePanelResult? _cached(HomePanelCard card) {
    final preview = _previews[card.id];
    return preview != null && preview.matches(card) ? preview.result : null;
  }

  void invalidate(HomePanelCard card, HomePanelResult result) {
    if (result.status != HomePanelStatus.invalidCategory &&
        result.status != HomePanelStatus.unavailable) {
      return;
    }
    for (final preview in _previews.values.toList()) {
      if (!preview.card.sameTarget(card)) continue;
      _discard(preview.card.id);
      _previews[preview.card.id] = _Preview(preview.card)
        ..result = result
        ..done = Future.value();
    }
  }

  @override
  void sync() {
    feed.refreshEligibility();
    final prefs = access.allowed
        ? access.read()
        : const HomePanelPreferences.disabled();
    final sources = prefs.enabled
        ? homePanelSources(access.catalogSources())
        : const {};
    for (final preview in _previews.values.toList()) {
      final card = preview.card;
      final latest = prefs.cardById(card.id);
      if (latest == null ||
          !latest.visible ||
          !latest.sameTarget(card) ||
          latest.direction != card.direction ||
          !sources.containsKey(card.sourceId) ||
          !foreground && preview.result == null) {
        _discard(card.id);
      }
    }
  }

  void _discard(String id) {
    _previews.remove(id);
    feed.cancelPreview(id);
  }

  Future<void> show(HomePanelCard card) {
    if (!_current(card)) return Future.value();
    _mounted[card.id] = card;
    final old = _previews[card.id];
    if (old != null && old.matches(card)) return old.done;
    if (old != null) _discard(card.id);
    final preview = _previews[card.id] = _Preview(card);
    return preview.done = _load(preview);
  }

  Future<void> _load(_Preview preview) async {
    final card = preview.card;
    final result = await feed.preview(card);
    if (_previews[card.id] != preview) return;
    if (!_current(card) || result.status == HomePanelStatus.cancelled) {
      _previews.remove(card.id);
      return;
    }
    if (result.status == HomePanelStatus.invalidCategory ||
        result.status == HomePanelStatus.unavailable) {
      invalidate(card, result);
    } else {
      preview.result = result;
    }
    notifyListeners();
  }

  void hide(HomePanelCard card) {
    if (!identical(_mounted[card.id], card)) return;
    _mounted.remove(card.id);
    if (_previews[card.id]?.result == null) _discard(card.id);
  }

  Future<void> retry(HomePanelCard card) {
    if (!_current(card)) return Future.value();
    final preview = _previews[card.id];
    if (preview != null && preview.matches(card) && preview.result == null) {
      return preview.done;
    }
    _discard(card.id);
    notifyListeners();
    return show(card);
  }

  @override
  Future<void> refresh() async {
    if (!active) return;
    feed.cancelPreviews();
    _previews.clear();
    notifyListeners();
    await Future.wait(_mounted.values.toList().map(show));
  }

  @override
  void dispose() {
    _mounted.clear();
    _previews.clear();
    super.dispose();
  }
}

class HomePanelAllController extends HomePanelController {
  HomePanelAllController(
    super.access,
    super.repository,
    super.foreground,
    this.card, {
    this.onInvalidTarget,
  });

  final HomePanelCard card;
  final void Function(HomePanelCard, HomePanelResult)? onInvalidTarget;
  HomePanelAllFeed? _pager;
  HomePanelResult? _result;
  bool _loading = false;

  bool get loading => _loading;

  @override
  HomePanelResult? _cached(HomePanelCard card) =>
      this.card.id == card.id && this.card.sameTarget(card) ? _result : null;

  @override
  void sync() {
    if (access.source(card) == null || !foreground && loading) _reset();
  }

  void _reset() {
    _pager?.dispose();
    _pager = null;
    _loading = false;
    _result = null;
  }

  Future<void> start() => _result == null ? loadMore() : Future.value();

  Future<void> loadMore() async {
    if (_loading || !feed.canRead(card)) return;
    final previous = _result;
    if (previous != null &&
        !previous.hasMore &&
        previous.status != HomePanelStatus.failed) {
      return;
    }
    final pager = _pager ??= feed.openAll(card);
    _loading = true;
    notifyListeners();
    final result = await pager.loadMore();
    if (pager != _pager) return;
    if (!feed.canRead(card) || result.status == HomePanelStatus.cancelled) {
      _reset();
      return;
    }
    _loading = false;
    _result = result;
    if (result.status == HomePanelStatus.unavailable ||
        result.status == HomePanelStatus.invalidCategory) {
      onInvalidTarget?.call(card, result);
    }
    notifyListeners();
  }

  @override
  Future<void> refresh() {
    if (!feed.canRead(card)) return Future.value();
    _reset();
    return start();
  }

  @override
  void dispose() {
    _reset();
    super.dispose();
  }
}
