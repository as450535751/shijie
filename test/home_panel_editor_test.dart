import 'dart:async';

import 'package:duanju_app/category_tree.dart';
import 'package:duanju_app/home_panel_preferences.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/home_panel/editor/home_panel_edits.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

const _catalog = [SourceSite('demo-a', 'A', ''), SourceSite('demo-b', 'B', '')];

const _nodes = [
  CatalogCategory('p', 'One'),
  CatalogCategory('q', 'Two', parent: 'p'),
  CatalogCategory('r', 'Three', parent: 'q'),
  CatalogCategory('s', 'Three', parent: 'p'),
];

HomePanelPreferences _cards(int count) => HomePanelPreferences(
  enabled: true,
  launchOnStartup: false,
  cards: [
    for (var i = 0; i < count; i++)
      HomePanelCard(id: 'c$i', sourceId: _catalog.first.id, visible: i.isOdd),
  ],
);

bool _sameOrder(HomePanelPreferences prefs, List<String> ids) =>
    listEquals(prefs.cards.map((card) => card.id).toList(), ids);

void main() {
  group('Home panel changes', () {
    test('switches preserve order, visibility and the launch preference', () {
      final prefs = _cards(3);
      final disabled = prefs.copyWith(enabled: false);
      final restored = disabled.copyWith(enabled: true);
      expect(disabled.enabled || disabled.shouldLaunch, isFalse);
      expect(restored.launchOnStartup, isFalse);
      expect(_sameOrder(restored, ['c0', 'c1', 'c2']), isTrue);
      expect(restored.visibleCards.length, 1);
      expect(restored.copyWith(launchOnStartup: true).shouldLaunch, isTrue);
    });

    test('new draft has no default source and cancellation leaves no card', () {
      final prefs = _cards(0);
      final draft = prefs.newCard();
      expect(draft.sourceId.isEmpty, isTrue);
      expect(draft.id.isNotEmpty && draft.id != prefs.newCard().id, isTrue);
      expect(
        () => prefs.saveCard(draft, original: null, catalog: _catalog),
        throwsA(HomePanelEditIssue.unavailable),
      );
      draft.selectSource(_catalog.first.id).copyWith(title: 'X');
      expect(prefs.cards.length, 0);
    });

    test('whole source saves without a category tree and trims the title', () {
      final prefs = _cards(0);
      final draft = prefs
          .newCard()
          .selectSource('demo-a')
          .copyWith(title: ' X ');
      final next = prefs.saveCard(draft, original: null, catalog: _catalog);
      expect(next.cards.length, 1);
      expect(next.cards.single.id == draft.id, isTrue);
      expect(next.cards.single.wholeSource, isTrue);
      expect(next.cards.single.title == 'X', isTrue);
      expect(next.enabled && !next.launchOnStartup, isTrue);
      expect(prefs.cards.length, 0);
    });

    test('parent, leaf and same target with two layouts coexist', () {
      var prefs = _cards(0);
      final tree = CategoryTree(_nodes);
      for (final (id, layout) in [
        ('p', HomePanelLayout.poster),
        ('q', HomePanelLayout.wide),
        ('r', HomePanelLayout.compact),
        ('r', HomePanelLayout.mosaic),
      ]) {
        final draft = prefs
            .newCard()
            .selectSource('demo-a')
            .selectCategory(tree, id)
            .copyWith(layout: layout);
        prefs = prefs.saveCard(
          draft,
          original: null,
          catalog: _catalog,
          tree: tree,
        );
      }
      expect(prefs.cards.map((card) => card.id).toSet().length, 4);
      expect(prefs.cards[0].categoryIds.length, 1);
      expect(prefs.cards[1].categoryIds.length, 2);
      expect(listEquals(prefs.cards[2].categoryIds, ['p', 'q', 'r']), isTrue);
      expect(prefs.cards[2].sameTarget(prefs.cards[3]), isTrue);
      expect(prefs.cards[2].layout != prefs.cards[3].layout, isTrue);
      expect(prefs.cards[2].categoryLabel == 'One / Two / Three', isTrue);
    });

    test('switching source clears the whole path and keeps identity', () {
      final tree = CategoryTree(_nodes);
      final card = _cards(1).cards.single
          .selectCategory(tree, 'r')
          .copyWith(
            title: 'X',
            style: HomePanelStyle.cinema,
            direction: HomePanelDirection.vertical,
          );
      final draft = card.selectSource('demo-b');
      expect(draft.wholeSource && draft.categoryLabel.isEmpty, isTrue);
      expect(draft.sourceId != card.sourceId && draft.id == card.id, isTrue);
      expect(
        draft.style == card.style && draft.direction == card.direction,
        isTrue,
      );
      expect(draft.title == card.title && !draft.visible, isTrue);
      final reset = card.clearSource();
      expect(reset.sourceId.isEmpty && reset.title.isEmpty, isTrue);
      expect(reset.wholeSource && reset.categoryLabel.isEmpty, isTrue);
      expect(reset.id == card.id, isTrue);
    });

    test('lost, disabled, live-only and non-catalog sources cannot save', () {
      const blocked = [
        SourceSite('demo-a', 'A', '', available: false),
        SourceSite('demo-b', 'B', '', group: 'live'),
        SourceSite(linkSourceId, 'C', ''),
        SourceSite('!', 'D', ''),
      ];
      final prefs = _cards(1);
      expect(homePanelSources(blocked).length, 0);
      for (final site in [...blocked, const SourceSite('absent', 'E', '')]) {
        final draft = prefs.newCard().selectSource(site.id);
        expect(
          () => prefs.saveCard(draft, original: null, catalog: blocked),
          throwsA(HomePanelEditIssue.unavailable),
        );
      }
      final original = prefs.cards.first;
      final replacement = original.clearSource().selectSource('demo-b');
      final next = prefs.saveCard(
        replacement,
        original: original,
        catalog: [_catalog.last],
      );
      expect(next.cards.single.sameTarget(replacement), isTrue);
      expect(prefs.removeCard(original).cards.length, 0);
    });

    test('moved or missing paths never fall back to whole or same name', () {
      final prefs = _cards(0);
      final tree = CategoryTree(_nodes);
      final draft = prefs
          .newCard()
          .selectSource('demo-a')
          .selectCategory(tree, 'r');
      final moved = CategoryTree([
        ..._nodes.take(2),
        const CatalogCategory('r', 'Three', parent: 'p'),
      ]);
      for (final stale in [
        null,
        moved,
        CategoryTree(_nodes.where((item) => item.id != 'r').toList()),
        CategoryTree(const []),
      ]) {
        expect(draft.matchesCategory(stale), isFalse);
        expect(
          () => prefs.saveCard(
            draft,
            original: null,
            catalog: _catalog,
            tree: stale,
          ),
          throwsA(HomePanelEditIssue.categoryChanged),
        );
      }
      expect(
        () => draft.selectCategory(tree, 'missing'),
        throwsA(HomePanelEditIssue.categoryChanged),
      );
      expect(draft.selectCategory(moved, 'r').matchesCategory(moved), isTrue);
    });

    test('label changes refresh display only when all path IDs match', () {
      final prefs = _cards(0);
      final draft = prefs
          .newCard()
          .selectSource('demo-a')
          .selectCategory(CategoryTree(_nodes), 'r');
      final updated = CategoryTree([
        const CatalogCategory('p', 'New'),
        ..._nodes.skip(1),
      ]);
      final saved = prefs
          .saveCard(draft, original: null, catalog: _catalog, tree: updated)
          .cards
          .single;
      expect(saved.sameTarget(draft), isTrue);
      expect(saved.categoryLabel == 'New / Two / Three', isTrue);
    });

    test('each of the 36 combinations edits one card in place', () {
      final prefs = _cards(2);
      final original = prefs.cards.first;
      var count = 0;
      for (final layout in HomePanelLayout.values) {
        for (final style in HomePanelStyle.values) {
          for (final direction in HomePanelDirection.values) {
            final edited = prefs.saveCard(
              original.copyWith(
                layout: layout,
                style: style,
                direction: direction,
              ),
              original: original,
              catalog: _catalog,
            );
            final card = edited.cards.first;
            expect(card.layout == layout && card.style == style, isTrue);
            expect(card.direction == direction && !card.visible, isTrue);
            expect(_sameOrder(edited, ['c0', 'c1']), isTrue);
            expect(edited.unchanged(prefs.cards.last), isTrue);
            count++;
          }
        }
      }
      expect(count, 36);
    });

    test('all drag and button targets use final indices and stable IDs', () {
      final prefs = _cards(HomePanelPreferences.maxCards);
      final ids = prefs.cards.map((card) => card.id).toList();
      for (var from = 0; from < ids.length; from++) {
        for (var to = 0; to < ids.length; to++) {
          final expected = [...ids];
          expected.insert(to, expected.removeAt(from));
          final next = prefs.moveCard(ids[from], ids[to], after: to > from);
          expect(_sameOrder(next, expected), isTrue);
          expect(next.cards[to] == prefs.cards[from], isTrue);
          expect(next.visibleCards.length, prefs.visibleCards.length);
        }
      }
      expect(_sameOrder(prefs, ids), isTrue);
    });

    test(
      'hidden cards count toward the cap; existing cards remain editable',
      () {
        final prefs = _cards(HomePanelPreferences.maxCards);
        final extra = prefs.newCard().selectSource('demo-a');
        expect(
          () => prefs.saveCard(extra, original: null, catalog: _catalog),
          throwsA(HomePanelEditIssue.full),
        );
        final old = prefs.cards.first;
        final edited = prefs.saveCard(
          old.copyWith(title: 'Y'),
          original: old,
          catalog: _catalog,
        );
        final shown = edited.setCardVisible(edited.cards.first, true);
        final hidden = shown.setCardVisible(shown.cards.first, false);
        expect(shown.visibleCards.length, prefs.visibleCards.length + 1);
        expect(hidden.visibleCards.length, prefs.visibleCards.length);
        final reduced = hidden.removeCard(hidden.cards.first);
        final filled = reduced.saveCard(
          extra,
          original: null,
          catalog: _catalog,
        );
        expect(filled.cards.length, HomePanelPreferences.maxCards);
        expect(filled.cardById(old.id) == null, isTrue);
        expect(filled.cards.last.id == extra.id, isTrue);
      },
    );

    test('stale edits, deletes and duplicate submissions are rejected', () {
      final prefs = _cards(2);
      final card = prefs.cards.first;
      final removed = prefs.removeCard(card);
      final changed = prefs.setCardVisible(card, true);
      for (final stale in [removed, changed]) {
        expect(
          () => stale.saveCard(card, original: card, catalog: _catalog),
          throwsA(HomePanelEditIssue.changed),
        );
        expect(
          () => stale.removeCard(card),
          throwsA(HomePanelEditIssue.changed),
        );
        expect(
          () => stale.setCardVisible(card, true),
          throwsA(HomePanelEditIssue.changed),
        );
      }
      expect(
        () => prefs.saveCard(card, original: null, catalog: _catalog),
        throwsA(HomePanelEditIssue.changed),
      );
      expect(
        () =>
            prefs.saveCard(card, original: prefs.cards.last, catalog: _catalog),
        throwsA(HomePanelEditIssue.changed),
      );
      expect(
        () => removed.moveCard('c1', 'c0', after: true),
        throwsA(HomePanelEditIssue.changed),
      );
    });
  });

  group('Home panel callback writes', () {
    test(
      'queued write uses latest order and suppresses double submission',
      () async {
        final writer = HomePanelWriter();
        final gate = Completer<void>();
        var prefs = _cards(3);
        final original = prefs.cards.first;
        var attempts = 0;
        Future<bool> submit() => writer.apply(
          active: () => true,
          update: (change) async {
            attempts++;
            await gate.future;
            prefs = change(prefs);
          },
          change: (current) => current.saveCard(
            original.copyWith(title: 'Z'),
            original: original,
            catalog: _catalog,
          ),
        );
        final pending = submit();
        expect(writer.saving, isTrue);
        expect(await submit(), isFalse);
        prefs = prefs
            .moveCard('c0', 'c2', after: true)
            .copyWith(launchOnStartup: true);
        gate.complete();
        expect(await pending, isTrue);
        expect(attempts, 1);
        expect(writer.saving, isFalse);
        expect(_sameOrder(prefs, ['c1', 'c2', 'c0']), isTrue);
        expect(prefs.launchOnStartup && prefs.cards.last.title == 'Z', isTrue);
      },
    );

    test(
      'revocation before queued change and after write blocks stale work',
      () async {
        final writer = HomePanelWriter();
        var active = true;
        var changes = 0;
        HomePanelPreferences edit(HomePanelPreferences current) {
          changes++;
          return current;
        }

        await expectLater(
          writer.apply(
            active: () => active,
            update: (change) async {
              active = false;
              change(_cards(0));
            },
            change: edit,
          ),
          throwsA(HomePanelEditIssue.changed),
        );
        expect(changes, 0);
        expect(writer.saving, isFalse);
        active = true;
        final accepted = await writer.apply(
          active: () => active,
          update: (change) async {
            change(_cards(0));
            active = false;
          },
          change: edit,
        );
        expect(accepted, isFalse);
        expect(changes, 1);
      },
    );

    test(
      'write error releases the guard for an unchanged draft retry',
      () async {
        final writer = HomePanelWriter();
        var prefs = _cards(0);
        final draft = prefs.newCard().selectSource('demo-b');
        HomePanelPreferences add(HomePanelPreferences current) =>
            current.saveCard(draft, original: null, catalog: _catalog);
        await expectLater(
          writer.apply(
            active: () => true,
            update: (change) async {
              change(prefs);
              throw StateError('test');
            },
            change: add,
          ),
          throwsStateError,
        );
        expect(prefs.cards.length, 0);
        expect(writer.saving, isFalse);
        final accepted = await writer.apply(
          active: () => true,
          update: (change) async => prefs = change(prefs),
          change: add,
        );
        expect(accepted && prefs.cards.single.id == draft.id, isTrue);
      },
    );
  });

  group('Home panel category requests', () {
    test(
      'new scope cancels prior reads and ignores late results and errors',
      () async {
        final loader = HomePanelCategoryLoader();
        final first = Completer<List<CatalogCategory>>();
        final second = Completer<List<CatalogCategory>>();
        final scopes = <String>{};
        var cancelled = 0;
        final old = loader.load((scope, stop) {
          scopes.add(scope);
          stop.then((_) => cancelled++);
          return first.future;
        });
        final other = loader.load((scope, stop) {
          scopes.add(scope);
          stop.then((_) => cancelled++);
          return second.future;
        });
        final latest = loader.load((scope, _) async {
          scopes.add(scope);
          return _nodes;
        });
        expect(await old == null && await other == null, isTrue);
        expect(cancelled, 2);
        first.complete(const []);
        second.completeError(StateError('test'));
        expect((await latest)?.categories.length, _nodes.length);
        expect(scopes.length, 3);
        expect(loader.loading, isFalse);
      },
    );

    test('closing one editor does not cancel another editor', () async {
      final a = HomePanelCategoryLoader();
      final b = HomePanelCategoryLoader();
      final response = Completer<List<CatalogCategory>>();
      final scopes = <String>{};
      Future<List<CatalogCategory>> read(String scope, Future<void> _) {
        scopes.add(scope);
        return response.future;
      }

      final first = a.load(read);
      final second = b.load(read);
      a.cancel();
      a.cancel();
      expect(await first == null, isTrue);
      expect(!a.loading && b.loading, isTrue);
      response.complete(_nodes);
      expect((await second)?.roots.length, 1);
      expect(scopes.length, 2);
    });

    test(
      'timeout cancels its scope and error and empty reads can retry',
      () async {
        final loader = HomePanelCategoryLoader();
        final response = Completer<List<CatalogCategory>>();
        late Future<void> cancelled;
        await expectLater(
          loader.load((_, stop) {
            cancelled = stop;
            return response.future;
          }, timeout: Duration.zero),
          throwsA(isA<TimeoutException>()),
        );
        await expectLater(
          cancelled.timeout(const Duration(seconds: 1)),
          completes,
        );
        response.complete(_nodes);
        expect(loader.loading, isFalse);
        await expectLater(
          loader.load((_, _) async => throw StateError('test')),
          throwsStateError,
        );
        expect(loader.loading, isFalse);
        expect((await loader.load((_, _) async => const []))?.roots.length, 0);
        expect((await loader.load((_, _) async => _nodes))?.roots.length, 1);
      },
    );
  });
}
