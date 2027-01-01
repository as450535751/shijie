import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/dock_preferences.dart';
import 'package:duanju_app/header_preferences.dart';
import 'package:duanju_app/interface_skin.dart';
import 'package:duanju_app/local_files.dart';
import 'package:duanju_app/theme_color.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _SkinFiles extends LocalFiles {
  _SkinFiles() : super(temporaryFiles().root);

  int writes = 0;
  int? failAt;

  @override
  Future<void> persist(File file, String content, {bool flush = true}) async {
    await super.persist(file, content, flush: flush);
    if (++writes == failAt) throw const FileSystemException('write failed');
  }
}

void _expectFields(Map fields, InterfaceSkin skin) {
  expect(fields['interfaceSkin'], skin.name);
  expect(fields['frostedSkin'], skin == InterfaceSkin.glass);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('skin lookup and backup export never rewrite local settings', () async {
    final store = await openStore();
    for (final (settings, expected) in <(Map<String, Object?>, InterfaceSkin)>[
      ({}, InterfaceSkin.isle),
      ({'frostedSkin': true}, InterfaceSkin.glass),
      ({'frostedSkin': false}, InterfaceSkin.classic),
      ({'frostedSkin': 'true'}, InterfaceSkin.isle),
      ({'interfaceSkin': null, 'frostedSkin': true}, InterfaceSkin.glass),
      ({'interfaceSkin': 1, 'frostedSkin': true}, InterfaceSkin.glass),
      ({'interfaceSkin': 'future', 'frostedSkin': true}, InterfaceSkin.glass),
      ({'interfaceSkin': 'future', 'frostedSkin': 1}, InterfaceSkin.isle),
      for (final skin in InterfaceSkin.values)
        (
          {
            'interfaceSkin': skin.name,
            'frostedSkin': skin != InterfaceSkin.glass,
          },
          skin,
        ),
    ]) {
      await store.files.write('settings.json', settings);
      final restarted = await restartStore(store);
      expect(restarted.interfaceSkin, expected);
      expect(restarted.frostedSkin, expected == InterfaceSkin.glass);
      final backup = jsonDecode(await restarted.exportBackup()) as Map;
      _expectFields(backup, expected);
      _expectFields(backup['settings'] as Map, expected);
      expect(await store.files.read('settings.json'), settings);
    }
  });

  test('legacy preferences and setters use the same selection', () async {
    final store = await openStore({'frostedSkin': true});
    expect(store.interfaceSkin, InterfaceSkin.glass);
    final settings = await store.files.read('settings.json') as Map;
    expect(settings.containsKey('interfaceSkin'), isFalse);
    await store.setInterfaceSkin(InterfaceSkin.glass);
    _expectFields(
      await store.files.read('settings.json') as Map,
      InterfaceSkin.glass,
    );
    await store.setInterfaceSkin(InterfaceSkin.isle);
    await store.setFrostedSkin(true);
    expect((await restartStore(store)).interfaceSkin, InterfaceSkin.glass);
    await store.setFrostedSkin(false);
    expect((await restartStore(store)).interfaceSkin, InterfaceSkin.classic);
  });

  test('one write per choice; a failed write keeps the last success', () async {
    final files = _SkinFiles();
    final store = await openStore({}, null, files);
    final epoch = store.profileEpoch;
    final changes = <InterfaceSkin>[];
    store.addListener(() => changes.add(store.interfaceSkin));
    files
      ..writes = 0
      ..failAt = 2;
    final first = store.setInterfaceSkin(InterfaceSkin.glass);
    final second = store.setInterfaceSkin(InterfaceSkin.isle);
    await expectLater(second, throwsStateError);
    await first;
    expect(files.writes, 2);
    expect(changes, [InterfaceSkin.glass]);
    expect(store.interfaceSkin, InterfaceSkin.glass);
    expect((await restartStore(store)).interfaceSkin, InterfaceSkin.glass);
    await Future.wait([
      store.setInterfaceSkin(InterfaceSkin.isle),
      store.setInterfaceSkin(InterfaceSkin.classic),
      store.setInterfaceSkin(InterfaceSkin.glass),
    ]);
    expect(files.writes, 5);
    expect(changes, [
      InterfaceSkin.glass,
      InterfaceSkin.isle,
      InterfaceSkin.classic,
      InterfaceSkin.glass,
    ]);
    _expectFields(
      await files.read('settings.json') as Map,
      InterfaceSkin.glass,
    );
    expect(store.profileEpoch, epoch);
  });

  test(
    'skin round trips preserve color, material and navigation settings',
    () async {
      final store = await openStore();
      const dock = DockPreferences(
        autoHide: false,
        solidOpacity: .6,
        liquidGlassOpacity: .4,
        order: ['live', 'mine', 'history'],
      );
      const header = HeaderPreferences(opacity: .5);
      await store.setDockPreferences(dock);
      await store.setHeaderPreferences(header);
      await store.setThemeMode('dark');
      await store.setFollowSystemColor(false);
      await store.setThemeColor(ThemeColor.violet);
      await store.setPureBlack(true);
      for (final skin in InterfaceSkin.values) {
        await store.setInterfaceSkin(skin);
        final backup = await store.exportBackup();
        await store.setFrostedSkin(skin != InterfaceSkin.glass);
        await store.setDockPreferences(const DockPreferences());
        await store.setHeaderPreferences(const HeaderPreferences());
        await store.importBackup(backup);
        final restarted = await restartStore(store);
        expect(restarted.interfaceSkin, skin);
        expect(restarted.frostedSkin, skin == InterfaceSkin.glass);
        expect(restarted.dockPreferences, dock);
        expect(restarted.headerPreferences, header);
        expect(restarted.themeMode, 'dark');
        expect(restarted.pureBlack, isTrue);
        expect(restarted.followSystemColor, isFalse);
        expect(restarted.themeColor, ThemeColor.violet);
      }
    },
  );

  test('backup selection never inherits a stale local skin', () async {
    final store = await openStore();
    final base = jsonDecode(await store.exportBackup()) as Map
      ..remove('interfaceSkin')
      ..remove('frostedSkin')
      ..remove('settings');
    for (final (fields, expected) in <(Map<String, Object>, InterfaceSkin)>[
      ({}, InterfaceSkin.isle),
      ({'frostedSkin': true}, InterfaceSkin.glass),
      ({'frostedSkin': false}, InterfaceSkin.classic),
      (
        {
          'settings': {'frostedSkin': true},
        },
        InterfaceSkin.glass,
      ),
      (
        {
          'settings': {'interfaceSkin': 'isle'},
        },
        InterfaceSkin.isle,
      ),
      ({'interfaceSkin': 'future'}, InterfaceSkin.isle),
      ({'interfaceSkin': 'future', 'frostedSkin': true}, InterfaceSkin.glass),
      (
        {'interfaceSkin': 'classic', 'frostedSkin': true},
        InterfaceSkin.classic,
      ),
      ({'interfaceSkin': 'glass', 'frostedSkin': false}, InterfaceSkin.glass),
      (
        {
          'interfaceSkin': 'isle',
          'settings': {'interfaceSkin': 'glass', 'frostedSkin': true},
        },
        InterfaceSkin.isle,
      ),
    ]) {
      for (final merge in [false, true]) {
        await store.setInterfaceSkin(
          expected == InterfaceSkin.isle
              ? InterfaceSkin.glass
              : InterfaceSkin.isle,
        );
        await store.importBackup(
          jsonEncode({...base, ...fields}),
          merge: merge,
        );
        final restarted = await restartStore(store);
        expect(restarted.interfaceSkin, expected);
        _expectFields(await store.files.read('settings.json') as Map, expected);
        _expectFields(
          jsonDecode(await restarted.exportBackup()) as Map,
          expected,
        );
      }
    }
  });

  test('invalid skin types reject the entire backup before restore', () async {
    final store = await openStore();
    await store.setInterfaceSkin(InterfaceSkin.isle);
    final original = await store.exportBackup();
    final epoch = store.profileEpoch;
    for (final invalid in [
      for (final value in [null, true, 1, [], {}]) {'interfaceSkin': value},
      for (final value in [null, 'true', 1]) {'frostedSkin': value},
    ]) {
      for (final nested in [false, true]) {
        final data = jsonDecode(original) as Map;
        data['themeMode'] = 'dark';
        (nested ? data['settings'] as Map : data).addAll(invalid);
        final content = jsonEncode(data);
        expect(() => store.validateBackup(content), throwsFormatException);
        await expectLater(store.importBackup(content), throwsFormatException);
        expect(store.profileEpoch, epoch);
        expect(await store.exportBackup(), original);
      }
    }
  });

  test('only administrators may restore a skin backup', () async {
    final backup = await (await openStore()).exportBackup();
    final viewer = await openStore(viewerPreferences);
    await viewer.setInterfaceSkin(InterfaceSkin.isle);
    await expectLater(viewer.importBackup(backup), throwsStateError);
    await expectLater(viewer.exportBackup(), throwsStateError);
    expect(viewer.interfaceSkin, InterfaceSkin.isle);
  });

  test(
    'a queued selection cannot outlive the profile being restored',
    () async {
      final store = await openStore();
      await store.setInterfaceSkin(InterfaceSkin.isle);
      final backup = await store.exportBackup();
      await store.setInterfaceSkin(InterfaceSkin.classic);
      final restore = store.importBackup(backup);
      final stale = store.setInterfaceSkin(InterfaceSkin.glass);
      await expectLater(stale, throwsStateError);
      await restore;
      expect((await restartStore(store)).interfaceSkin, InterfaceSkin.isle);
    },
  );

  test(
    'reordering visible tabs keeps hidden slots and newly enabled tabs',
    () async {
      final store = await openStore();
      await store.setDockPreferences(
        const DockPreferences(
          autoHide: false,
          order: ['live', 'follow', 'history', 'mine', 'mine', 'resolve'],
        ),
      );
      await Future.wait([
        store.setVisibleDockOrder(['mine', 'explore', 'follow']),
        store.updateDockPreferences((prefs) => prefs.withOpacity(.3)),
      ]);
      final restarted = await restartStore(store);
      expect(restarted.dockPreferences.order, [
        'live',
        'mine',
        'history',
        'explore',
        'resolve',
        'follow',
      ]);
      expect(restarted.dockPreferences.autoHide, isFalse);
      expect(restarted.dockPreferences.opacity, .3);
    },
  );
}
