import 'dart:io';

import 'package:duanju_app/interface_skin.dart';
import 'package:duanju_app/local_files.dart';
import 'package:duanju_app/local_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late LocalStore store;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final dir = await Directory.systemTemp.createTemp('theme_choice_');
    addTearDown(() => dir.delete(recursive: true));
    store = await LocalStore.open(
      await SharedPreferences.getInstance(),
      LocalFiles(Directory('${dir.path}/data')),
    );
    addTearDown(store.dispose);
  });

  test('纯黑与普通深色每次切换只保存并通知一次', () async {
    expect(store.themeChoice, ThemeChoice.system);
    final changes = <(String, bool)>[];
    store.addListener(() => changes.add((store.themeMode, store.pureBlack)));

    await store.setThemeChoice(ThemeChoice.light);
    await store.setThemeChoice(ThemeChoice.black);
    await store.setThemeChoice(ThemeChoice.black);
    await store.setThemeChoice(ThemeChoice.dark);
    expect(changes, [('light', false), ('dark', true), ('dark', false)]);
    expect(store.themeChoice, ThemeChoice.dark);
  });

  test('旧版纯黑偏好只在手动深色下对应纯黑选项', () async {
    await store.setPureBlack(true);
    expect(store.themeChoice, ThemeChoice.system);
    await store.setThemeMode('light');
    expect(store.themeChoice, ThemeChoice.light);
    await store.setThemeMode('dark');
    expect(store.themeChoice, ThemeChoice.black);

    await store.setThemeChoice(ThemeChoice.system);
    expect(store.themeMode, 'system');
    expect(store.pureBlack, isFalse);
  });

  test('快速切回跟随系统时以最后一次选择为准', () async {
    await Future.wait([
      store.setThemeChoice(ThemeChoice.black),
      store.setThemeChoice(ThemeChoice.system),
    ]);
    await store.reload();
    expect(store.themeChoice, ThemeChoice.system);
    expect(store.pureBlack, isFalse);
  });

  test('切换皮肤、重载和恢复备份保留纯黑选择', () async {
    await store.setThemeChoice(ThemeChoice.black);
    await store.setInterfaceSkin(InterfaceSkin.glass);
    await store.reload();
    expect(store.themeChoice, ThemeChoice.black);
    final backup = await store.exportBackup();
    final data = store.validateBackup(backup);
    expect(data['themeMode'] == 'dark' && data['pureBlack'] == true, isTrue);

    await store.setThemeChoice(ThemeChoice.light);
    expect(store.pureBlack, isFalse);
    await store.importBackup(backup);
    expect(store.themeChoice, ThemeChoice.black);
    expect(store.interfaceSkin, InterfaceSkin.glass);
  });
}
