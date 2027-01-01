import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/exploration_preferences.dart';
import 'package:duanju_app/home_panel_preferences.dart';
import 'package:duanju_app/local_files.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/home_panel/editor/home_panel_edits.dart';
import 'package:duanju_app/ui/home_panel/pages/home_panel_controller.dart';
import 'package:duanju_app/ui/shell/app_shell.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _PanelFiles extends LocalFiles {
  _PanelFiles(super.root);

  Future<void> Function()? beforeWrite;
  int writes = 0;

  @override
  Future<void> write(String name, Object? value) async {
    final hook = beforeWrite;
    beforeWrite = null;
    await hook?.call();
    await super.write(name, value);
    writes++;
  }
}

Future<bool> _rejected(Future<void> operation) async {
  try {
    await operation;
    return false;
  } on StateError {
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const sites = [
    SourceSite('mock_a', 'A', '', group: 'group_a'),
    SourceSite('mock_b', 'B', ''),
    SourceSite('mock_live', 'C', '', group: 'live', live: true),
  ];
  final first = HomePanelCard(id: 'a', sourceId: 'mock_a');
  final second = HomePanelCard(
    id: 'b',
    sourceId: 'mock_b',
    categoryIds: const ['one', 'two', 'three'],
    categoryLabel: 'One / Two / Three',
    title: 'Sample',
    layout: HomePanelLayout.mosaic,
    style: HomePanelStyle.cinema,
    direction: HomePanelDirection.vertical,
  );
  late Directory temp;
  late _PanelFiles files;
  late SharedPreferences preferences;
  late LocalStore store;

  setUp(() async {
    SourceSite.install(sites);
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    temp = await Directory.systemTemp.createTemp('panel-');
    files = _PanelFiles(Directory('${temp.path}/store'));
    store = await LocalStore.open(preferences, files);
  });
  tearDown(() async {
    store.dispose();
    SourceSite.install(const []);
    await temp.delete(recursive: true);
  });

  Future<void> reopen() async {
    store.dispose();
    store = await LocalStore.open(preferences, files);
  }

  HomePanelPreferences read() => store.homePanelPreferences;
  Future<void> enable(List<HomePanelCard> cards) =>
      store.updateHomePanelPreferences(
        (p) => p.copyWith(enabled: true, cards: cards),
      );
  Future<void> toggle(bool value) =>
      store.updateHomePanelPreferences((p) => p.copyWith(enabled: value));
  AppTab? startup({bool tv = false, bool coldStart = true}) =>
      startupAppTab(store, television: tv, coldStart: coldStart);
  List<AppTab> tabs({bool tv = false}) =>
      orderedAppTabs(store, store.dockPreferences.order, television: tv);
  HomePanelAccess access() => HomePanelAccess(
    profileEpoch: () => store.profileEpoch,
    canBrowse: () => store.canBrowse,
    catalogSources: () => store.catalogSources,
    read: read,
  );
  Future<void> protect() => store.saveProfile(
    id: store.profile.id,
    name: 'Test',
    sources: const [],
    download: true,
    pin: 'mock-pin',
  );
  Future<String> addProfile({bool browse = true}) async {
    await store.saveProfile(
      name: 'Other',
      sources: const ['mock_b'],
      download: false,
      browse: browse,
    );
    return store.profiles.singleWhere((p) => !p.admin).id;
  }

  test('default navigation and television stay unchanged', () async {
    final original = tabs();
    final television = tabs(tv: true);
    expect(
      !read().enabled && read().launchOnStartup && read().cards.isEmpty,
      isTrue,
    );
    expect(
      original.first == AppTab.explore && !original.contains(AppTab.home),
      isTrue,
    );
    expect(startup() == null, isTrue);
    await enable([first]);
    expect(listEquals(tabs(), [AppTab.home, ...original]), isTrue);
    expect(listEquals(television, tabs(tv: true)), isTrue);
    expect(startup(tv: true) == null, isTrue);
    await toggle(false);
    expect(listEquals(tabs(), original), isTrue);
  });

  test('old and explicit orders survive disabled tabs and reopening', () async {
    await store.setParseTab(true);
    await store.setLiveTab(true);
    await store.setExplorationPreferences(
      const ExplorationPreferences(enabled: true),
    );
    final old = tabs().reversed.toList();
    await store.setVisibleDockOrder(old.map((tab) => tab.name).toList());
    await enable([first]);
    expect(tabs().length, 8);
    expect(listEquals(tabs(), [AppTab.home, ...old]), isTrue);
    final ordered = [...old]..insert(2, AppTab.home);
    await store.setVisibleDockOrder(ordered.map((tab) => tab.name).toList());
    await toggle(false);
    expect(listEquals(tabs(), old), isTrue);
    await store.setVisibleDockOrder(
      old.reversed.map((tab) => tab.name).toList(),
    );
    await toggle(true);
    await reopen();
    expect(
      listEquals(tabs(), [...old.reversed]..insert(2, AppTab.home)),
      isTrue,
    );
    final partial = orderedAppTabs(store, [
      'mine',
      'mine',
      'unknown',
    ], television: false);
    expect(partial.first == AppTab.home && partial[1] == AppTab.mine, isTrue);
    expect(partial.toSet().length, 8);
  });

  test('launch requires a visible accessible card and both switches', () async {
    await enable([]);
    expect(tabs().contains(AppTab.home) && startup() == null, isTrue);
    await enable([first.copyWith(visible: false)]);
    expect(startup() == null, isTrue);
    await enable([first, second.copyWith(visible: false)]);
    expect(startup() == AppTab.home, isTrue);
    expect(startup(coldStart: false) == null, isTrue);
    await store.setSourceGroupHidden('group_a', true);
    expect(startup() == null, isTrue);
    await store.setSourceGroupHidden('group_a', false);
    await store.setSourceEnabled(first.sourceId, false);
    expect(startup() == null && tabs().contains(AppTab.home), isTrue);
    await store.setSourceEnabled(first.sourceId, true);
    await store.updateHomePanelPreferences(
      (p) => p.copyWith(launchOnStartup: false),
    );
    expect(startup() == null, isTrue);
    await toggle(false);
    await reopen();
    await toggle(true);
    expect(!read().launchOnStartup && startup() == null, isTrue);
    expect(read().cards.length, 2);
  });

  test(
    'eligible Exploration takes priority without changing Discover',
    () async {
      const exploration = ExplorationPreferences(
        enabled: true,
        launchOnStartup: true,
        groups: [
          ExplorationGroup(
            id: 'g',
            name: 'Group',
            rules: [
              ExplorationRule(
                kind: ExplorationRuleKind.source,
                sourceId: 'mock_b',
              ),
            ],
          ),
        ],
      );
      await store.setSource(first.sourceId);
      await store.setExplorationPreferences(exploration);
      await enable([first]);
      expect(
        startup() == AppTab.exploration && startup(tv: true) == null,
        isTrue,
      );
      await store.setSourceEnabled(second.sourceId, false);
      expect(startup() == AppTab.home, isTrue);
      await store.setSourceEnabled(second.sourceId, true);
      await store.setExplorationPreferences(
        exploration.copyWith(launchOnStartup: false),
      );
      expect(startup() == AppTab.home, isTrue);
      await toggle(false);
      expect(startup() == null && store.source == first.sourceId, isTrue);
      expect(store.eligibleExplorationGroup?.id == 'g', isTrue);
    },
  );

  test(
    'queued changes see committed edits, including hidden cards and order',
    () async {
      await enable([first]);
      final pending = [
        store.updateHomePanelPreferences(
          (p) => p.saveCard(
            second.selectSource(second.sourceId),
            original: null,
            catalog: store.catalogSources,
          ),
        ),
        store.updateHomePanelPreferences(
          (p) => p.moveCard(second.id, first.id, after: false),
        ),
        store.updateHomePanelPreferences((p) => p.setCardVisible(first, false)),
        toggle(false),
      ];
      await Future.wait(pending);
      await reopen();
      expect(!read().enabled && startup() == null, isTrue);
      await toggle(true);
      expect(read().cards.length, 2);
      expect(
        read().visibleCards.single.id == second.id &&
            !read().cards.last.visible,
        isTrue,
      );
    },
  );

  test(
    'all layout, style and direction combinations survive persistence',
    () async {
      for (final layout in HomePanelLayout.values) {
        for (final style in HomePanelStyle.values) {
          for (final direction in HomePanelDirection.values) {
            final card = second.copyWith(
              layout: layout,
              style: style,
              direction: direction,
            );
            await enable([card, card.copyWith(id: 'other')]);
            final current = read();
            expect(current.unchanged(card), isTrue);
            expect(access().source(card)?.id == second.sourceId, isTrue);
            expect(
              access().pageKey(card) != access().pageKey(current.cards.last),
              isTrue,
            );
          }
        }
      }
      final previous = read();
      await reopen();
      expect(previous.cards.every(read().unchanged), isTrue);
    },
  );

  test(
    'invalid updates reject the whole change before notifying or writing',
    () async {
      await enable([first]);
      var notices = 0;
      store.addListener(() => notices++);
      final initial = files.writes;
      for (final cards in [
        [first, first],
        [first.copyWith(id: '  ')],
        [first.copyWith(id: ' a ')],
        [first.selectSource('bad id')],
        [first.selectSource('missing')],
        [first.selectSource(linkSourceId)],
        [first.selectSource('mock_live')],
        [
          first.withTarget(
            sourceId: first.sourceId,
            categoryIds: ['one', ''],
            categoryLabel: '',
          ),
        ],
        [
          first.withTarget(
            sourceId: first.sourceId,
            categoryIds: ['one', 'one'],
            categoryLabel: '',
          ),
        ],
        List.generate(21, (i) => first.copyWith(id: 'c$i', visible: false)),
      ]) {
        expect(await _rejected(enable(cards)), isTrue);
      }
      expect(notices, 0);
      expect(files.writes, initial);
      expect(read().cards.length == 1 && read().unchanged(first), isTrue);
      await enable(
        List.generate(20, (i) => first.copyWith(id: 'c$i', visible: false)),
      );
      expect(notices, 1);
      expect(read().cards.length, 20);
    },
  );

  test(
    'legacy, corrupt and missing paths never become whole sources',
    () async {
      const file = 'users/default/settings.json';
      final settings = Map<String, Object?>.from(await files.read(file) as Map);
      for (final raw in [
        false,
        {},
        {'version': 9, 'enabled': true, 'cards': []},
      ]) {
        await files.write(file, {...settings, 'homePanel': raw});
        await reopen();
        expect(!read().enabled && read().cards.isEmpty, isTrue);
      }
      await files.write(file, {
        ...settings,
        'homePanel': {
          'version': 1,
          'enabled': true,
          'cards': [
            first.toJson()..remove('categoryIds'),
            {
              ...first.toJson(),
              'categoryIds': [null],
            },
            second.toJson(),
            second.toJson(),
          ],
        },
      });
      await reopen();
      expect(read().cards.length, 1);
      expect(read().unchanged(second) && read().launchOnStartup, isTrue);
    },
  );

  test(
    'removed sources are inert but can be hidden, retargeted or removed',
    () async {
      await enable([first, second]);
      final current = access();
      SourceSite.install(const []);
      store.sourcesChanged();
      expect(startup() == null && current.source(first) == null, isTrue);
      await store.updateHomePanelPreferences(
        (p) => p.setCardVisible(first, false),
      );
      await toggle(false);
      await toggle(true);
      expect(read().cards.length, 2);
      expect(await _rejected(enable([second.copyWith(id: 'new')])), isTrue);
      expect(await _rejected(enable([second.selectSource('mock_a')])), isTrue);
      SourceSite.install([sites.first]);
      store.sourcesChanged();
      await store.updateHomePanelPreferences(
        (p) => p.removeCard(p.cards.first),
      );
      await store.updateHomePanelPreferences(
        (p) => p.saveCard(
          second.selectSource(first.sourceId),
          original: second,
          catalog: store.catalogSources,
        ),
      );
      expect(
        read().cards.single.sourceId == first.sourceId &&
            startup() == AppTab.home,
        isTrue,
      );
    },
  );

  test(
    'source loss during a save restores the last committed settings',
    () async {
      await enable([first]);
      await store.setSource(first.sourceId);
      files.beforeWrite = () async => SourceSite.install([sites.first]);
      expect(await _rejected(enable([second])), isTrue);
      await reopen();
      expect(read().cards.length == 1 && read().unchanged(first), isTrue);
      expect(store.source == first.sourceId, isTrue);
    },
  );

  test('pending and failed writes never publish draft settings', () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    files.beforeWrite = () {
      entered.complete();
      return release.future;
    };
    final notices = <int>[];
    store.addListener(() => notices.add(files.writes));
    final save = enable([second]);
    await entered.future;
    expect(read().cards.isEmpty && notices.isEmpty, isTrue);
    release.complete();
    await save;
    expect(notices.single == files.writes && read().unchanged(second), isTrue);
    files.beforeWrite = () async => throw const FileSystemException();
    expect(await _rejected(enable([first])), isTrue);
    expect(notices.length, 1);
    await reopen();
    expect(read().cards.length == 1 && read().unchanged(second), isTrue);
    await enable([first]);
    expect(read().unchanged(first), isTrue);
  });

  test(
    'locking while writing invalidates the old generation on disk and in memory',
    () async {
      await protect();
      await enable([first]);
      final old = access();
      var notices = 0;
      store.addListener(() => notices++);
      files.beforeWrite = () async => store.lock();
      expect(await _rejected(enable([second])), isTrue);
      expect(notices, 1);
      expect(!old.allowed && read().cards.isEmpty && startup() == null, isTrue);
      expect(await _rejected(toggle(true)), isTrue);
      await store.switchProfile('default', pin: 'mock-pin');
      expect(
        !old.allowed && read().unchanged(first) && !read().unchanged(second),
        isTrue,
      );
    },
  );

  test(
    'profile changes reject queued edits and isolate stored cards',
    () async {
      await protect();
      final id = await addProfile();
      await enable([first]);
      final previous = access();
      final switching = store.switchProfile(id);
      var invoked = false;
      final stale = _rejected(
        store.updateHomePanelPreferences((p) {
          invoked = true;
          return p.copyWith(enabled: true);
        }),
      );
      await switching;
      expect(await stale && !invoked && !previous.allowed, isTrue);
      expect(!read().enabled && read().cards.isEmpty, isTrue);
      expect(await _rejected(enable([first])), isTrue);
      await enable([second]);
      await store.switchProfile('default', pin: 'mock-pin');
      expect(read().cards.length == 1 && read().unchanged(first), isTrue);
      await store.switchProfile(id);
      expect(read().cards.length == 1 && read().unchanged(second), isTrue);
    },
  );

  test(
    'revoked browsing hides stored preferences and prevents writes',
    () async {
      await protect();
      final id = await addProfile();
      await store.switchProfile(id);
      await enable([second]);
      await store.switchProfile('default', pin: 'mock-pin');
      await store.saveProfile(
        id: id,
        name: 'Other',
        sources: const ['mock_b'],
        browse: false,
        download: false,
      );
      await store.switchProfile(id);
      expect(!store.canBrowse && !tabs().contains(AppTab.home), isTrue);
      expect(
        startup() == null && !read().enabled && read().cards.isEmpty,
        isTrue,
      );
      expect(await _rejected(enable([second])), isTrue);
    },
  );

  test(
    'backup settings survive merge, replacement and a second export',
    () async {
      final legacy = await store.exportBackup();
      await enable([second, first.copyWith(visible: false)]);
      final expected = read();
      final backup = await store.exportBackup();
      final decoded = jsonDecode(backup) as Map;
      final library = decoded['libraries']['default'] as Map;
      expect(library['settings']['homePanel'] is Map, isTrue);
      store.validateBackup(backup);
      await store.importBackup(legacy, merge: true);
      expect(expected.cards.every(read().unchanged), isTrue);
      await enable([first]);
      await store.importBackup(backup, merge: true);
      expect(expected.cards.every(read().unchanged), isTrue);
      final again = await store.exportBackup();
      await store.importBackup(legacy);
      expect(!read().enabled && read().cards.isEmpty, isTrue);
      await store.importBackup(again);
      await reopen();
      expect(
        startup() == AppTab.home && expected.cards.every(read().unchanged),
        isTrue,
      );
      expect(read().cards.first.id == second.id, isTrue);
    },
  );

  test(
    'restoring settings rejects edits queued against the old generation',
    () async {
      await enable([first]);
      final backup = await store.exportBackup();
      final previous = access();
      final restore = store.importBackup(backup);
      final stale = _rejected(enable([second]));
      await restore;
      expect(await stale && !previous.allowed, isTrue);
      expect(read().cards.length == 1 && read().unchanged(first), isTrue);
    },
  );
}
