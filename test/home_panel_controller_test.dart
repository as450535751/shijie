import 'dart:async';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/home_panel_feed.dart';
import 'package:duanju_app/home_panel_preferences.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/home_panel/editor/home_panel_edits.dart';
import 'package:duanju_app/ui/home_panel/layouts/home_panel_geometry.dart';
import 'package:duanju_app/ui/home_panel/pages/home_panel_controller.dart';
import 'package:duanju_app/ui/home_panel/paging/home_panel_paging.dart';
import 'package:flutter_test/flutter_test.dart';

const _one = SourceSite('fake-a', 'A', '');
const _two = SourceSite('fake-b', 'B', '');

HomePanelCard _card(
  String id, {
  String source = 'fake-a',
  List<String> path = const [],
}) => HomePanelCard(id: id, sourceId: source, categoryIds: path);

CatalogPage _page({
  String source = 'fake-a',
  int page = 1,
  int count = 1,
  bool more = false,
}) => CatalogPage(
  [
    for (var i = 0; i < count; i++)
      Drama(id: '$source:$page-$i', source: source, title: 'T'),
  ],
  page: page,
  hasMore: more,
);

class _Repo implements AppRepository {
  final calls =
      <({String source, String category, int page, bool foreground})>[];
  int categoryCalls = 0;
  int cancelled = 0;
  final cancellation = Completer<void>();
  Future<void> waitForCancel() =>
      cancellation.future.timeout(const Duration(seconds: 2));
  int unexpected = 0;
  List<CatalogCategory> tree = const [
    CatalogCategory('r', 'R'),
    CatalogCategory('c', 'C', parent: 'r'),
  ];
  Future<CatalogPage> Function(String source, int page)? answer;

  @override
  Future<CatalogPage> explorationCatalog(
    String source, {
    String category = '',
    int page = 1,
    required String scope,
    required Future<void> cancelled,
    bool foreground = false,
  }) async {
    calls.add((
      source: source,
      category: category,
      page: page,
      foreground: foreground,
    ));
    unawaited(
      cancelled.then((_) {
        this.cancelled++;
        if (!cancellation.isCompleted) cancellation.complete();
      }),
    );
    return answer?.call(source, page) ?? _page(source: source, page: page);
  }

  @override
  Future<List<CatalogCategory>> explorationCategories(
    String source, {
    required String scope,
    required Future<void> cancelled,
    bool foreground = false,
  }) async {
    categoryCalls++;
    return tree;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    unexpected++;
    throw StateError('unexpected call');
  }
}

class _Session {
  _Session(List<HomePanelCard> cards)
    : prefs = HomePanelPreferences(enabled: true, cards: cards) {
    addTearDown(() {
      previews.dispose();
      expect(repo.unexpected, 0);
    });
  }

  final repo = _Repo();
  HomePanelPreferences prefs;
  int epoch = 1;
  bool browse = true;
  bool visible = true;
  List<SourceSite> sources = [_one, _two];

  HomePanelAccess access() => HomePanelAccess(
    profileEpoch: () => epoch,
    canBrowse: () => browse,
    catalogSources: () => sources,
    read: () => prefs,
  );

  late final previews = HomePanelPreviews(access(), repo, () => visible);

  HomePanelAllController all(HomePanelCard card) {
    final controller = HomePanelAllController(
      access(),
      repo,
      () => visible,
      card,
      onInvalidTarget: previews.invalidate,
    );
    addTearDown(controller.dispose);
    return controller;
  }
}

void main() {
  final a = _card('a');
  final b = _card('b', source: 'fake-b');
  final nested = _card('n', path: ['r', 'c']);

  test(
    'preview limits and content budgets compose across all 36 choices',
    () async {
      final session = _Session([a]);
      final home = session.previews;
      session.repo.answer = (_, _) async => _page(count: 32, more: true);
      var choices = 0;
      for (final direction in HomePanelDirection.values) {
        for (final layout in HomePanelLayout.values) {
          for (final style in HomePanelStyle.values) {
            final card = a.copyWith(
              direction: direction,
              layout: layout,
              style: style,
            );
            session.prefs = session.prefs.copyWith(cards: [card]);
            home.sync();
            await home.show(card);
            final count = home.resultFor(card)!.items.length;
            expect(count, direction.previewLimit);
            final padding = style == HomePanelStyle.plain ? 0.0 : 24.0;
            final budget = homePanelContentBudget(
              direction: direction,
              availableHeight: 720,
              framePadding: padding,
              headerHeight: 50,
              minimum: 44,
            );
            final paging = HomePanelPaging(
              direction: direction,
              itemCount: count,
              width: 352 - padding,
              maxHeight: budget,
              measure: (width, height) => HomePanelGeometry.measure(
                layout: layout,
                style: style,
                lines: (title: 20, subtitle: 17, feature: 26, captionGap: 6),
                width: width,
                maxHeight: height,
                gap: 11,
              ).metrics,
            );
            expect(
              paging.height + padding + 60 <=
                  (direction == HomePanelDirection.horizontal ? 417.6 : 600),
              isTrue,
            );
            expect(
              paging.groupCount > 0 && paging.groupCount <= direction.maxGroups,
              isTrue,
            );
            expect(paging.capacity <= 6 && paging.itemCount <= count, isTrue);
            expect(paging.range(paging.groupCount - 1).end, paging.itemCount);
            choices++;
          }
        }
      }
      expect(choices, 36);
      expect(session.repo.calls.length, 2);
    },
  );

  test('short viewports preserve the accessible minimum', () {
    for (final direction in HomePanelDirection.values) {
      expect(
        homePanelContentBudget(
          direction: direction,
          availableHeight: 120,
          framePadding: 24,
          headerHeight: 124,
          minimum: 66,
        ),
        66,
      );
    }
  });

  test(
    'only a mounted eligible preview starts, with no automatic next page',
    () async {
      final cards = List.generate(20, (i) => _card('$i'));
      final session = _Session(cards);
      final home = session.previews;
      session.repo.answer = (_, _) async => _page(count: 32, more: true);
      home.sync();
      expect(session.repo.calls.length, 0);
      await home.show(cards.first);
      await home.show(cards.first);
      expect(session.repo.calls.length, 1);
      expect(session.repo.calls.single.foreground, isFalse);
      expect(home.resultFor(cards.first)?.items.length, 18);
      expect(home.resultFor(cards.last) == null, isTrue);
    },
  );

  test(
    'hidden, unavailable, live-only and removed entries do not read',
    () async {
      final hidden = a.copyWith(visible: false);
      final session = _Session([hidden, b, nested]);
      final home = session.previews;
      session.sources = const [
        SourceSite('fake-a', 'A', '', group: 'live'),
        SourceSite('fake-b', 'B', '', available: false),
      ];
      await home.show(b);
      await home.show(nested);
      session.sources = [_one, _two];
      await home.show(hidden);
      await home.show(a);
      await home.show(_card('x'));
      await home.show(_card('n'));
      await home.refresh();
      expect(session.repo.calls.length + session.repo.categoryCalls, 0);
    },
  );

  test(
    'hidden routes, disabled settings and locked users cannot read or navigate',
    () async {
      final session = _Session([a]);
      final home = session.previews;
      final all = session.all(a);
      Future<void> attempt() async {
        home.sync();
        all.sync();
        await home.show(a);
        await all.start();
        await all.refresh();
        await home.retry(a);
        expect(home.active || all.active, isFalse);
      }

      session.visible = false;
      await attempt();
      session.visible = true;
      session.prefs = session.prefs.copyWith(enabled: false);
      await attempt();
      session.prefs = session.prefs.copyWith(enabled: true);
      session.browse = false;
      await attempt();
      expect(session.repo.calls.length, 0);
    },
  );

  test(
    'cancel on leaving the viewport and ignore late responses for the same ID',
    () async {
      final session = _Session([a]);
      final home = session.previews;
      final slow = Completer<CatalogPage>();
      session.repo.answer = (_, _) => slow.future;
      final first = home.show(a);
      home.hide(a);
      await first;
      await session.repo.waitForCancel();
      expect(session.repo.cancelled, 1);
      session.repo.answer = null;
      await home.show(a);
      slow.complete(_page(count: 4));
      await Future<void>.delayed(Duration.zero);
      expect(home.resultFor(a)?.items.length, 1);
      expect(session.repo.calls.length, 2);
    },
  );

  test(
    'same source and path share work but have independent lifetimes and keys',
    () async {
      final other = a.copyWith(id: 'other');
      final session = _Session([a, other]);
      final home = session.previews;
      final slow = Completer<CatalogPage>();
      session.repo.answer = (_, _) => slow.future;
      final first = home.show(a);
      final second = home.show(other);
      home.hide(a);
      slow.complete(_page());
      await Future.wait([first, second]);
      expect(session.repo.calls.length, 1);
      expect(session.repo.cancelled, 0);
      expect(home.resultFor(a) == null, isTrue);
      expect(home.resultFor(other)?.items.length, 1);
      expect(home.access.pageKey(a) != home.access.pageKey(other), isTrue);
    },
  );

  test(
    'reordering visible neighbors skips hidden cards and retains cached results',
    () async {
      final hidden = nested.copyWith(visible: false);
      final session = _Session([a, hidden, b]);
      final home = session.previews;
      await home.show(a);
      final original = home.resultFor(a);
      session.prefs = moveHomePanelCard(session.prefs, a, down: true);
      expect(session.prefs.visibleCards.first.id == b.id, isTrue);
      expect(session.prefs.cards.contains(hidden), isTrue);
      session.prefs = moveHomePanelCard(session.prefs, a, down: false);
      expect(session.prefs.visibleCards.first.id == a.id, isTrue);
      final edited = a.copyWith(
        title: 'N',
        style: HomePanelStyle.surface,
        layout: HomePanelLayout.wide,
      );
      session.prefs = session.prefs.copyWith(cards: [edited, hidden, b]);
      home.sync();
      await home.show(edited);
      expect(identical(home.resultFor(edited), original), isTrue);
      expect(home.access.pageKey(edited) == home.access.pageKey(a), isTrue);
      expect(session.repo.calls.length, 1);
      expect(
        () => moveHomePanelCard(session.prefs, a, down: true),
        throwsA(isA<HomePanelEditIssue>()),
      );
    },
  );

  test(
    'changed direction recalculates limits; page identity separates entire paths',
    () async {
      final session = _Session([a]);
      final home = session.previews;
      session.repo.answer = (_, _) async => _page(count: 24);
      await home.show(a);
      final vertical = a.copyWith(direction: HomePanelDirection.vertical);
      session.prefs = session.prefs.copyWith(cards: [vertical]);
      home.sync();
      await home.show(a);
      await home.show(vertical);
      expect(home.resultFor(vertical)?.items.length, 12);
      expect(session.repo.calls.length, 2);
      final key = home.access.pageKey;
      expect(key(a) != key(_card('a', source: 'fake-b')), isTrue);
      expect(
        key(_card('a', path: ['x/y', 'z'])) !=
            key(_card('a', path: ['x', 'y', 'z'])),
        isTrue,
      );
      expect(key(nested) != key(_card('n', path: ['c'])), isTrue);
    },
  );

  test('retargeting cancels pending reads and rejects old taps', () async {
    final session = _Session([a]);
    final home = session.previews;
    final slow = Completer<CatalogPage>();
    session.repo.answer = (_, _) => slow.future;
    final pending = home.show(a);
    final next = b.copyWith(id: a.id);
    session.prefs = session.prefs.copyWith(cards: [next]);
    home.sync();
    await pending;
    await session.repo.waitForCancel();
    expect(session.repo.cancelled, 1);
    session.repo.answer = null;
    await home.show(next);
    final old = _page();
    slow.complete(old);
    await Future<void>.delayed(Duration.zero);
    expect(home.resultFor(a) == null, isTrue);
    expect(home.canOpen(a, old.items.single), isFalse);
    expect(home.canOpen(next, old.items.single), isFalse);
    expect(home.canOpen(next, home.resultFor(next)!.items.single), isTrue);
  });

  test(
    'revoking and restoring source access cannot resurrect old content',
    () async {
      final session = _Session([a, b]);
      final home = session.previews;
      await home.show(a);
      await home.show(b);
      final item = home.resultFor(a)!.items.single;
      session.sources = [_two];
      expect(home.canOpen(a, item), isFalse);
      expect(home.sourceFor(a) == null, isTrue);
      home.sync();
      session.sources = [_one, _two];
      expect(home.resultFor(a) == null, isTrue);
      expect(home.resultFor(b)?.items.length, 1);
      await home.show(a);
      expect(home.canOpen(a, item), isFalse);
      expect(session.repo.calls.length, 3);
    },
  );

  test(
    'background cancels only unfinished previews; restoring foreground keeps position data',
    () async {
      final session = _Session([a, b]);
      final home = session.previews;
      await home.show(a);
      final item = home.resultFor(a)!.items.single;
      final slow = Completer<CatalogPage>();
      session.repo.answer = (_, _) => slow.future;
      final pending = home.show(b);
      session.visible = false;
      home.sync();
      await pending;
      expect(home.resultFor(a) == null, isTrue);
      expect(home.reservedCount(a), 1);
      expect(home.canOpen(a, item), isFalse);
      await session.repo.waitForCancel();
      expect(session.repo.cancelled, 1);
      slow.complete(_page(source: b.sourceId));
      session.visible = true;
      home.sync();
      await home.show(a);
      expect(home.canOpen(a, item), isTrue);
      expect(home.resultFor(b) == null, isTrue);
      expect(session.repo.calls.length, 2);
    },
  );

  test(
    'epoch invalidation stops all routes and isolates their storage keys',
    () async {
      final session = _Session([a]);
      final home = session.previews;
      final all = session.all(a);
      await home.show(a);
      final slow = Completer<CatalogPage>();
      session.repo.answer = (_, _) => slow.future;
      final pending = all.start();
      session.epoch++;
      home.sync();
      all.sync();
      await pending;
      slow.complete(_page());
      await all.start();
      await home.show(a);
      expect(session.repo.cancelled, 1);
      expect(session.repo.calls.length, 2);
      expect(home.sourceFor(a) == null && all.resultFor(a) == null, isTrue);
      expect(home.access.pageKey(a) != session.access().pageKey(a), isTrue);
    },
  );

  test(
    'refresh drops stale callbacks and reloads only mounted targets',
    () async {
      final session = _Session([a, b, nested]);
      final home = session.previews;
      await home.show(a);
      home.hide(a);
      await home.show(b);
      final old = home.resultFor(b)!.items.single;
      await home.refresh();
      expect(session.repo.calls.length, 3);
      expect(session.repo.categoryCalls, 0);
      expect(home.resultFor(a) == null, isTrue);
      expect(home.canOpen(b, old), isFalse);
      session.prefs = session.prefs.setCardVisible(b, false);
      home.sync();
      await home.refresh();
      expect(home.resultFor(b) == null, isTrue);
      expect(session.repo.calls.length, 3);
    },
  );

  test(
    'empty and failed cards stay independent, retries are explicit',
    () async {
      final session = _Session([a, b]);
      final home = session.previews;
      session.repo.answer = (source, _) async {
        if (source == a.sourceId) throw StateError('offline');
        return CatalogPage(const []);
      };
      await home.show(a);
      await home.show(b);
      await home.show(a);
      expect(home.resultFor(a)?.status == HomePanelStatus.failed, isTrue);
      expect(home.resultFor(b)?.status == HomePanelStatus.empty, isTrue);
      session.repo.answer = null;
      await home.retry(a);
      expect(home.resultFor(a)?.items.length, 1);
      expect(home.resultFor(b)?.status == HomePanelStatus.empty, isTrue);
      expect(session.repo.calls.length, 3);
    },
  );

  test(
    'all loads the exact path independently; failed continuation retries the same page',
    () async {
      final session = _Session([nested]);
      final home = session.previews;
      final all = session.all(nested);
      var fail = true;
      session.repo.answer = (_, page) async {
        if (page == 2 && fail) throw StateError('offline');
        return _page(page: page, more: page == 1);
      };
      await home.show(nested);
      await Future.wait([all.start(), all.start()]);
      await all.loadMore();
      expect(all.resultFor(nested)?.status == HomePanelStatus.failed, isTrue);
      expect(all.resultFor(nested)?.items.length, 1);
      await all.start();
      expect(session.repo.calls.length, 3);
      fail = false;
      await all.loadMore();
      await all.loadMore();
      final calls = session.repo.calls;
      expect(calls.length, 4);
      expect(calls.every((call) => call.category == nested.category), isTrue);
      expect(calls.where((call) => call.foreground).length, 3);
      expect(calls.where((call) => call.page == 2).length, 2);
      expect(all.resultFor(nested)?.items.length, 2);
      expect(home.resultFor(nested)?.items.length, 1);
      expect(all.resultFor(nested)?.hasMore, isFalse);
    },
  );

  test(
    'completed all feed survives a detail visit without reopening page one',
    () async {
      final session = _Session([a]);
      final all = session.all(a);
      session.repo.answer = (_, page) async => _page(page: page, more: true);
      await all.start();
      await all.loadMore();
      final item = all.resultFor(a)!.items.last;
      session.visible = false;
      all.sync();
      await all.loadMore();
      expect(all.canOpen(a, item), isFalse);
      expect(all.reservedCount(a), 2);
      session.visible = true;
      all.sync();
      await all.start();
      expect(all.canOpen(a, item), isTrue);
      await all.loadMore();
      expect(session.repo.calls.length, 3);
      expect(session.repo.calls.last.page, 3);
    },
  );

  test(
    'invalid category from all clears stale previews without a whole-source fallback',
    () async {
      final duplicate = nested.copyWith(id: 'o');
      final session = _Session([nested, duplicate, a]);
      final home = session.previews;
      final all = session.all(nested);
      await home.show(nested);
      await home.show(duplicate);
      await home.show(a);
      final stale = home.resultFor(duplicate)!.items.single;
      session.repo.tree = const [CatalogCategory('c', 'C')];
      await all.start();
      expect(
        all.resultFor(nested)?.status == HomePanelStatus.invalidCategory,
        isTrue,
      );
      expect(
        home.resultFor(nested)?.status == HomePanelStatus.invalidCategory,
        isTrue,
      );
      expect(home.canOpen(duplicate, stale), isFalse);
      expect(home.resultFor(a)?.items.length, 1);
      expect(session.repo.calls.length, 3);
    },
  );

  test(
    'source rejected by catalog hides its metadata even while covered',
    () async {
      final session = _Session([a]);
      final home = session.previews;
      final all = session.all(a);
      await home.show(a);
      session.repo.answer = (_, _) async => throw AppFailure('请选择有效站源');
      await all.start();
      expect(all.sourceFor(a) == null && home.sourceFor(a) == null, isTrue);
      session.visible = false;
      expect(all.sourceFor(a) == null && home.sourceFor(a) == null, isTrue);
    },
  );

  test(
    'all page refresh cancels old work and ignores late completion',
    () async {
      final session = _Session([a]);
      final all = session.all(a);
      final slow = Completer<CatalogPage>();
      session.repo.answer = (_, _) => slow.future;
      final pending = all.start();
      session.repo.answer = null;
      await all.refresh();
      await pending;
      slow.complete(_page(count: 5));
      await Future<void>.delayed(Duration.zero);
      expect(session.repo.cancelled, 1);
      expect(all.loading, isFalse);
      expect(all.resultFor(a)?.items.length, 1);
    },
  );

  test(
    'leaving the all route cancels pending work; removal prevents restart',
    () async {
      final session = _Session([a]);
      final all = session.all(a);
      final slow = Completer<CatalogPage>();
      session.repo.answer = (_, _) => slow.future;
      final pending = all.start();
      session.visible = false;
      all.sync();
      await pending;
      slow.complete(_page());
      session.prefs = session.prefs.removeCard(a);
      session.visible = true;
      all.sync();
      await all.start();
      expect(session.repo.cancelled, 1);
      expect(session.repo.calls.length, 1);
      expect(all.resultFor(a) == null, isTrue);
    },
  );
}
