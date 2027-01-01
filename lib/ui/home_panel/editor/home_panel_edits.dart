import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../category_tree.dart';
import '../../../home_panel_preferences.dart';
import '../../../models.dart';

typedef HomePanelChange =
    HomePanelPreferences Function(HomePanelPreferences current);
typedef HomePanelUpdate = Future<void> Function(HomePanelChange change);

enum HomePanelEditIssue implements Exception {
  full,
  changed,
  unavailable,
  categoryChanged,
}

class HomePanelWriter {
  bool _saving = false;

  bool get saving => _saving;

  Future<bool> apply({
    required HomePanelUpdate update,
    required HomePanelChange change,
    required bool Function() active,
  }) async {
    if (_saving || !active()) return false;
    _saving = true;
    try {
      await update((current) {
        if (!active()) throw HomePanelEditIssue.changed;
        return change(current);
      });
      return active();
    } finally {
      _saving = false;
    }
  }
}

Map<String, SourceSite> homePanelSources(Iterable<SourceSite> catalog) => {
  for (final site in catalog)
    if (site.available &&
        !site.liveOnly &&
        validSourceId(site.id) &&
        site.id != linkSourceId)
      site.id: site,
};

extension HomePanelDraft on HomePanelCard {
  HomePanelCard selectSource(String source) =>
      withTarget(sourceId: source, categoryIds: const [], categoryLabel: '');

  HomePanelCard clearSource() => selectSource('').copyWith(title: '');

  HomePanelCard selectCategory(CategoryTree tree, String selected) {
    final path = tree.pathTo(selected);
    if (path.isEmpty) throw HomePanelEditIssue.categoryChanged;
    return withTarget(
      sourceId: sourceId,
      categoryIds: path.map((item) => item.id).toList(),
      categoryLabel: path.map((item) => item.label).join(' / '),
    );
  }

  bool matchesCategory(CategoryTree? tree) =>
      !wholeSource &&
      tree != null &&
      listEquals(categoryIds, tree.pathTo(category).map((e) => e.id).toList());
}

int _nextCard = 0;

extension HomePanelEdits on HomePanelPreferences {
  HomePanelCard? cardById(String id) =>
      cards.where((card) => card.id == id).firstOrNull;

  HomePanelCard newCard() {
    final now = DateTime.now().microsecondsSinceEpoch;
    String id;
    do {
      id = '$now-${++_nextCard}';
    } while (cardById(id) != null);
    return HomePanelCard(id: id, sourceId: '');
  }

  bool unchanged(HomePanelCard original) {
    final card = cardById(original.id);
    return card != null &&
        card.sameTarget(original) &&
        card.categoryLabel == original.categoryLabel &&
        card.title == original.title &&
        card.layout == original.layout &&
        card.style == original.style &&
        card.direction == original.direction &&
        card.visible == original.visible;
  }

  HomePanelPreferences saveCard(
    HomePanelCard draft, {
    required HomePanelCard? original,
    required Iterable<SourceSite> catalog,
    CategoryTree? tree,
  }) {
    if (draft.id.trim().isEmpty ||
        (original == null
            ? cardById(draft.id) != null
            : original.id != draft.id || !unchanged(original))) {
      throw HomePanelEditIssue.changed;
    }
    if (original == null && cards.length >= HomePanelPreferences.maxCards) {
      throw HomePanelEditIssue.full;
    }
    if (!homePanelSources(catalog).containsKey(draft.sourceId)) {
      throw HomePanelEditIssue.unavailable;
    }
    if (!draft.wholeSource && !draft.matchesCategory(tree)) {
      throw HomePanelEditIssue.categoryChanged;
    }
    final target = draft.wholeSource
        ? draft.selectSource(draft.sourceId)
        : draft.selectCategory(tree!, draft.category);
    final saved = target.copyWith(title: draft.title.trim());
    return copyWith(
      cards: [
        for (final card in cards) card.id == saved.id ? saved : card,
        if (original == null) saved,
      ],
    );
  }

  HomePanelPreferences setCardVisible(HomePanelCard original, bool visible) {
    if (!unchanged(original)) throw HomePanelEditIssue.changed;
    return copyWith(
      cards: [
        for (final card in cards)
          card.id == original.id ? card.copyWith(visible: visible) : card,
      ],
    );
  }

  HomePanelPreferences removeCard(HomePanelCard original) {
    if (!unchanged(original)) throw HomePanelEditIssue.changed;
    return copyWith(
      cards: cards.where((card) => card.id != original.id).toList(),
    );
  }

  HomePanelPreferences moveCard(
    String id,
    String anchorId, {
    required bool after,
  }) {
    final moved = cardById(id);
    if (moved == null) throw HomePanelEditIssue.changed;
    if (id == anchorId) return this;
    final next = cards.toList()..remove(moved);
    final index = next.indexWhere((card) => card.id == anchorId);
    if (index < 0) throw HomePanelEditIssue.changed;
    next.insert(after ? index + 1 : index, moved);
    return copyWith(cards: next);
  }
}

class HomePanelCategoryLoader {
  static int _nextScope = 0;
  Completer<void>? _pending;

  bool get loading => _pending != null;

  void cancel() {
    _pending?.complete();
    _pending = null;
  }

  Future<CategoryTree?> load(
    Future<List<CatalogCategory>> Function(String scope, Future<void> cancelled)
    read, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    cancel();
    final request = _pending = Completer<void>();
    try {
      final items = await Future.any<List<CatalogCategory>?>([
        read('home-editor:${++_nextScope}', request.future),
        request.future.then((_) => null),
      ]).timeout(timeout);
      return request.isCompleted || items == null ? null : CategoryTree(items);
    } catch (_) {
      if (request.isCompleted) return null;
      rethrow;
    } finally {
      if (_pending == request) cancel();
    }
  }
}
