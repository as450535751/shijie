import 'dart:convert';

import 'package:duanju_app/dock_preferences.dart';
import 'package:duanju_app/interface_skin.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/theme_color.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

Future<LocalStore> _reopen(LocalStore store) =>
    openStore(const {}, null, store.files);

void _expectSkin(LocalStore store, InterfaceSkin skin) {
  expect(store.locked, isFalse);
  expect(store.interfaceSkin, skin);
  expect(store.frostedSkin, skin == InterfaceSkin.glass);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('skin names and legacy flags survive migration and reopening', () async {
    for (final (name, flag, expected) in const [
      ('classic', true, InterfaceSkin.classic),
      ('glass', false, InterfaceSkin.glass),
      ('isle', true, InterfaceSkin.isle),
      ('pictorial', true, InterfaceSkin.pictorial),
      ('removed', true, InterfaceSkin.glass),
      ('removed', false, InterfaceSkin.classic),
      ('removed', null, InterfaceSkin.isle),
      (null, true, InterfaceSkin.glass),
      (null, false, InterfaceSkin.classic),
      (null, null, InterfaceSkin.isle),
    ]) {
      final store = await openStore({
        'interfaceSkin': ?name,
        'frostedSkin': ?flag,
      });
      _expectSkin(store, expected);
      _expectSkin(await _reopen(store), expected);
    }
  });

  for (final previous in const [
    InterfaceSkin.classic,
    InterfaceSkin.glass,
    InterfaceSkin.isle,
  ]) {
    test('switching back to ${previous.name} preserves appearance', () async {
      const dock = DockPreferences(
        style: DockStyle.classic,
        autoHide: false,
        solidOpacity: .25,
        frostedOpacity: .5,
        liquidGlassOpacity: .8,
        order: ['mine', 'home', 'follow'],
      );
      void expectAppearance(LocalStore current) {
        expect(current.themeChoice, ThemeChoice.black);
        expect(current.followSystemColor, isFalse);
        expect(current.themeColor, ThemeColor.teal);
        expect(
          current.dockPreferences == dock,
          isTrue,
          reason: 'dock settings',
        );
      }

      final store = await openStore({'interfaceSkin': previous.name});
      await store.setThemeChoice(ThemeChoice.black);
      await store.setFollowSystemColor(false);
      await store.setThemeColor(ThemeColor.teal);
      await store.setDockPreferences(dock);

      await store.setInterfaceSkin(InterfaceSkin.pictorial);
      final active = await _reopen(store);
      _expectSkin(active, InterfaceSkin.pictorial);
      expectAppearance(active);
      await active.setInterfaceSkin(previous);
      final restored = await _reopen(active);
      _expectSkin(restored, previous);
      expectAppearance(restored);
    });
  }

  test('pictorial backups restore by name across stores', () async {
    final source = await openStore({'frostedSkin': true});
    await source.setInterfaceSkin(InterfaceSkin.pictorial);
    final backup = await source.exportBackup();
    final data = source.validateBackup(backup);
    for (final fields in [data, data['settings'] as Map<String, dynamic>]) {
      expect(fields['interfaceSkin'] == 'pictorial', isTrue, reason: 'name');
      expect(fields['frostedSkin'] == false, isTrue, reason: 'legacy flag');
    }

    final target = await openStore({'interfaceSkin': 'classic'});
    await target.importBackup(backup);
    _expectSkin(await _reopen(target), InterfaceSkin.pictorial);

    data.remove('interfaceSkin');
    data['frostedSkin'] = true;
    await target.setInterfaceSkin(InterfaceSkin.glass);
    await target.importBackup(jsonEncode(data), merge: true);
    _expectSkin(await _reopen(target), InterfaceSkin.pictorial);
  });
}
