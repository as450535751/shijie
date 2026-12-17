import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../dock_preferences.dart';
import '../../header_preferences.dart';
import '../../local_store.dart';
import '../../theme_color.dart';
import '../app_scope.dart';
import '../theme/motion.dart';
import '../widgets/focus_ring.dart';
import '../widgets/group_card.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/slider_tile.dart';
import 'settings_rows.dart';

Map<String, String> get themeModes => {
  'light': tr('浅色'),
  'dark': tr('深色'),
  'system': tr('跟随系统'),
};

Map<String, String> get displayModes => {
  'auto': tr('自动识别设备'),
  'television': tr('电视'),
  'phone': tr('手机'),
  'pad': tr('平板'),
  'window': tr('窗口'),
};

Map<String, String> get availableDisplayModes => {
  for (final MapEntry(:key, :value) in displayModes.entries)
    if (desktopPlatform || key != 'window') key: value,
};

String platformDisplayMode(String mode) =>
    mode == 'window' && !desktopPlatform ? 'pad' : mode;

String _languageLabel(String key) =>
    key == 'system' ? tr(appLanguages[key]!) : appLanguages[key]!;

class AppearanceSettings extends StatelessWidget {
  const AppearanceSettings({super.key, required this.store});
  final LocalStore store;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    final systemColorAvailable = AppScope.of(context).systemColorAvailable;
    final following = systemColorAvailable && store.followSystemColor;
    return Column(
      spacing: 12,
      children: [
        GroupCard(
          children: [
            SettingsTile(
              title: tr('语言'),
              subtitle: _languageLabel(store.language),
              onTap: () async {
                final selection = await showOptionDialog(
                  context,
                  title: tr('语言'),
                  options: {
                    for (final key in appLanguages.keys)
                      key: _languageLabel(key),
                  },
                  selected: store.language,
                );
                if (selection != null && context.mounted) {
                  await saveSetting(
                    context,
                    () => store.setLanguage(selection),
                  );
                }
              },
            ),
            const Divider(indent: 16, endIndent: 16),
            SettingsTile(
              title: tr('主题模式'),
              subtitle: themeModes[store.themeMode] ?? themeModes['system']!,
              onTap: () async {
                final selection = await showOptionDialog(
                  context,
                  title: tr('主题模式'),
                  options: themeModes,
                  selected: store.themeMode,
                );
                if (selection != null && context.mounted) {
                  await saveSetting(
                    context,
                    () => store.setThemeMode(selection),
                  );
                }
              },
            ),
            const Divider(indent: 16, endIndent: 16),
            SwitchTile(
              title: tr('毛玻璃皮肤'),
              subtitle: tr('为设置、站源、模块按钮和播放器面板使用半透明玻璃效果'),
              value: store.frostedSkin,
              onChanged: (value) =>
                  saveSetting(context, () => store.setFrostedSkin(value)),
            ),
            const Divider(indent: 16, endIndent: 16),
            SwitchTile(
              title: tr('纯黑深色模式'),
              subtitle: tr('深色时背景改为纯黑，适合 OLED 屏幕'),
              value: store.pureBlack,
              onChanged: (value) =>
                  saveSetting(context, () => store.setPureBlack(value)),
            ),
            const Divider(indent: 16, endIndent: 16),
            TileFocus(
              builder: (focusNode) => SwitchListTile(
                focusNode: focusNode,
                contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                title: Text(tr('跟随系统取色')),
                subtitle: Text(
                  systemColorAvailable
                      ? tr('Android 12 及以上跟随壁纸，Windows 跟随系统强调色')
                      : tr('本机不支持系统取色，使用预设色板'),
                ),
                value: following,
                onChanged: systemColorAvailable
                    ? (value) => saveSetting(
                        context,
                        () => store.setFollowSystemColor(value),
                      )
                    : null,
              ),
            ),
            const Divider(indent: 16, endIndent: 16),
            Opacity(
              opacity: following ? 0.45 : 1,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 12,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 2,
                      children: [
                        Text(tr('预设色板'), style: text.titleMedium),
                        Text(
                          following ? tr('关闭「跟随系统取色」后可选') : tr('选一个种子色生成整套配色'),
                          style: text.bodyMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        const colors = ThemeColor.values;
                        final columns =
                            constraints.maxWidth >= colors.length * 50
                            ? colors.length
                            : 4;
                        return Wrap(
                          runSpacing: 12,
                          children: [
                            for (final color in colors)
                              SizedBox(
                                width: constraints.maxWidth / columns,
                                child: _Swatch(
                                  color: color,
                                  selected:
                                      !following && store.themeColor == color,
                                  onPressed: following
                                      ? null
                                      : () => saveSetting(
                                          context,
                                          () => store.setThemeColor(color),
                                        ),
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
        GroupCard(
          children: [
            SettingsTile(
              title: tr('底栏样式'),
              subtitle: store.dockPreferences.style == DockStyle.classic
                  ? tr('传统')
                  : tr('悬浮'),
              onTap: () async {
                final selection = await showOptionDialog(
                  context,
                  title: tr('底栏样式'),
                  options: {'floating': tr('悬浮'), 'classic': tr('传统')},
                  selected: store.dockPreferences.style.name,
                );
                if (selection != null && context.mounted) {
                  await saveSetting(
                    context,
                    () => store.setDockPreferences(
                      store.dockPreferences.copyWith(
                        style: selection == 'classic'
                            ? DockStyle.classic
                            : DockStyle.floating,
                      ),
                    ),
                  );
                }
              },
            ),
            const Divider(indent: 16, endIndent: 16),
            SettingsTile(
              title: tr('底栏材质'),
              subtitle: switch (store.dockPreferences.material) {
                DockMaterial.solid => tr('纯色'),
                DockMaterial.frosted => tr('磨砂'),
                DockMaterial.liquidGlass => tr('液态玻璃'),
              },
              onTap: () async {
                final selection = await showOptionDialog(
                  context,
                  title: tr('底栏材质'),
                  options: {
                    'solid': tr('纯色'),
                    'frosted': tr('磨砂'),
                    'liquidGlass': tr('液态玻璃'),
                  },
                  selected: store.dockPreferences.material.name,
                );
                if (selection != null && context.mounted) {
                  final material = DockMaterial.values.asNameMap()[selection] ??
                      DockMaterial.liquidGlass;
                  await saveSetting(
                    context,
                    () => store.setDockPreferences(
                      store.dockPreferences.copyWith(material: material),
                    ),
                  );
                }
              },
            ),
            const Divider(indent: 16, endIndent: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: SliderTile(
                title: tr('底栏不透明度'),
                subtitle: tr('0% 为完全透明，各材质分别记忆'),
                value: store.dockPreferences.opacity,
                min: dockOpacityMin,
                max: dockOpacityMax,
                onChanged: (value) => saveSetting(
                  context,
                  () => store.setDockPreferences(
                    store.dockPreferences.withOpacity(value),
                  ),
                ),
              ),
            ),
          ],
        ),
        GroupCard(
          children: [
            SettingsTile(
              title: tr('顶栏样式'),
              subtitle: store.headerPreferences.style ==
                      HeaderStyle.frostedGradient
                  ? tr('渐变磨砂')
                  : tr('纯色'),
              onTap: () async {
                final selection = await showOptionDialog(
                  context,
                  title: tr('顶栏样式'),
                  options: {
                    'frostedGradient': tr('渐变磨砂'),
                    'solid': tr('纯色'),
                  },
                  selected: store.headerPreferences.style.name,
                );
                if (selection != null && context.mounted) {
                  await saveSetting(
                    context,
                    () => store.setHeaderPreferences(
                      store.headerPreferences.copyWith(
                        style: selection == 'solid'
                            ? HeaderStyle.solid
                            : HeaderStyle.frostedGradient,
                      ),
                    ),
                  );
                }
              },
            ),
            const Divider(indent: 16, endIndent: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: SliderTile(
                title: tr('顶栏不透明度'),
                subtitle: tr('仅追剧和历史页的渐变磨砂顶栏生效'),
                value: store.headerPreferences.opacity,
                min: headerOpacityMin,
                max: headerOpacityMax,
                onChanged: (value) => saveSetting(
                  context,
                  () => store.setHeaderPreferences(
                    store.headerPreferences.copyWith(opacity: value),
                  ),
                ),
              ),
            ),
          ],
        ),
        GroupCard(
          children: [
            SwitchTile(
              title: tr('发现页显示横幅卡片'),
              subtitle: tr('关闭后不显示发现页顶部的继续观看与今日推荐横幅'),
              value: store.exploreBanner,
              onChanged: (value) =>
                  saveSetting(context, () => store.setExploreBanner(value)),
            ),
            const Divider(indent: 16, endIndent: 16),
            SwitchTile(
              title: tr('在「我的」里显示历史'),
              subtitle: tr('在我的页面显示最近观看，可从这里打开全部历史'),
              value: store.mineHistory,
              onChanged: (value) =>
                  saveSetting(context, () => store.setMineHistory(value)),
            ),
            const Divider(indent: 16, endIndent: 16),
            if (!AppScope.of(context).television) ...[
              SwitchTile(
                title: tr('在主页底栏显示历史'),
                subtitle: tr('在底栏显示独立的历史入口'),
                value: store.historyTab,
                onChanged: (value) =>
                    saveSetting(context, () => store.setHistoryTab(value)),
              ),
              const Divider(indent: 16, endIndent: 16),
              SwitchTile(
                title: tr('在主页显示模糊封面按钮'),
                subtitle: tr('发现页站源按钮左边显示眼睛按钮，点一下模糊封面，再点恢复'),
                value: store.blurCoversButton,
                onChanged: (value) => saveSetting(
                  context,
                  () => store.setBlurCoversButton(value),
                ),
              ),
              const Divider(indent: 16, endIndent: 16),
              SwitchTile(
                title: tr('模糊所有界面的封面'),
                subtitle: store.blurCoversButton
                    ? tr('关闭后只模糊发现页的封面')
                    : tr('需先打开在主页显示模糊封面按钮'),
                value: store.blurCoversButton && store.blurAllCovers,
                onChanged: store.blurCoversButton
                    ? (value) => saveSetting(
                        context,
                        () => store.setBlurAllCovers(value),
                      )
                    : null,
              ),
              const Divider(indent: 16, endIndent: 16),
              SettingsTile(
                title: tr('开屏自动模糊封面'),
                subtitle: store.blurCoversButton
                    ? coverBlurLaunchModes[store.blurCoversLaunch]!
                    : tr('需先打开在主页显示模糊封面按钮'),
                enabled: store.blurCoversButton,
                onTap: store.blurCoversButton
                    ? () async {
                        final selection = await showOptionDialog(
                          context,
                          title: tr('开屏自动模糊封面'),
                          options: coverBlurLaunchModes,
                          selected: store.blurCoversLaunch,
                        );
                        if (selection != null && context.mounted) {
                          await saveSetting(
                            context,
                            () => store.setBlurCoversLaunch(selection),
                          );
                        }
                      }
                    : null,
              ),
            ],
            if (AppScope.of(context).television)
              SwitchTile(
                title: tr('搜索用字母键盘'),
                subtitle: tr('开启后按确认键弹出字母键盘，可按拼音首字母搜；关闭时使用系统输入法'),
                value: store.televisionKeyboard,
                onChanged: (value) => saveSetting(
                  context,
                  () => store.setTelevisionKeyboard(value),
                ),
              ),
          ],
        ),
        GroupCard(
          children: [
            SettingsTile(
              title: tr('界面模式'),
              subtitle: displayModes[platformDisplayMode(store.displayMode)]!,
              onTap: () async {
                final selection = await showOptionDialog(
                  context,
                  title: tr('界面模式'),
                  options: availableDisplayModes,
                  selected: platformDisplayMode(store.displayMode),
                );
                if (selection != null && context.mounted) {
                  await saveSetting(
                    context,
                    () => store.setDisplayMode(selection),
                  );
                }
              },
            ),
          ],
        ),
      ],
    );
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({
    required this.color,
    required this.selected,
    required this.onPressed,
  });
  final ThemeColor color;
  final bool selected;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = ColorScheme.fromSeed(
      seedColor: Color(color.seed),
      brightness: theme.brightness,
    );
    final white = color == ThemeColor.white;
    final ring = white ? theme.colorScheme.onSurface : scheme.primary;
    return Column(
      spacing: 6,
      children: [
        Semantics(
          button: true,
          selected: selected,
          label: color.label,
          excludeSemantics: true,
          child: FocusRing(
            radius: 999,
            child: AnimatedContainer(
              duration: Motion.of(context, Motion.short),
              curve: Motion.standard,
              width: 50,
              height: 50,
              padding: const EdgeInsets.all(3),
              decoration: ShapeDecoration(
                shape: CircleBorder(
                  side: BorderSide(
                    color: selected ? ring : Colors.transparent,
                    width: 2,
                  ),
                ),
              ),
              child: Material(
                color: white ? Colors.white : scheme.primary,
                shape: CircleBorder(
                  side: white
                      ? BorderSide(color: theme.colorScheme.outline)
                      : BorderSide.none,
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: onPressed,
                  child: ToggleIconSwitcher(
                    child: selected
                        ? Icon(
                            Icons.check_rounded,
                            key: const ValueKey(true),
                            color: white ? Colors.black : scheme.onPrimary,
                          )
                        : const SizedBox.shrink(key: ValueKey(false)),
                  ),
                ),
              ),
            ),
          ),
        ),
        Text(
          color.label,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}
