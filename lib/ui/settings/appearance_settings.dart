import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../dock_preferences.dart';
import '../../header_preferences.dart';
import '../../local_store.dart';
import '../../theme_color.dart';
import '../app_scope.dart';
import '../shell/navigation_dock.dart';
import '../theme/motion.dart';
import '../widgets/frosted_header.dart';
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
            const PanelDivider(),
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
            const PanelDivider(),
            SwitchTile(
              title: tr('毛玻璃皮肤'),
              subtitle: tr('为设置、站源、模块按钮和播放器面板使用半透明玻璃效果'),
              value: store.frostedSkin,
              onChanged: (value) =>
                  saveSetting(context, () => store.setFrostedSkin(value)),
            ),
            const PanelDivider(),
            SettingsTile(
              title: tr('设置面板风格'),
              subtitle: store.settingsPanelStyle == 'liquid'
                  ? tr('液态玻璃')
                  : tr('毛玻璃'),
              onTap: () async {
                final selection = await showOptionDialog(
                  context,
                  title: tr('设置面板风格'),
                  options: {
                    'liquid': tr('液态玻璃'),
                    'frosted': tr('毛玻璃'),
                  },
                  selected: store.settingsPanelStyle,
                );
                if (selection != null && context.mounted) {
                  await saveSetting(
                    context,
                    () => store.setSettingsPanelStyle(selection),
                  );
                }
              },
            ),
            const PanelDivider(),
            SwitchTile(
              title: tr('纯黑深色模式'),
              subtitle: tr('深色时背景改为纯黑，适合 OLED 屏幕'),
              value: store.pureBlack,
              onChanged: (value) =>
                  saveSetting(context, () => store.setPureBlack(value)),
            ),
            const PanelDivider(),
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
            const PanelDivider(),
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
        _DockSection(store: store),
        _HeaderSection(store: store),
        GroupCard(
          children: [
            SwitchTile(
              title: tr('发现页显示横幅卡片'),
              subtitle: tr('关闭后不显示发现页顶部的继续观看与今日推荐横幅'),
              value: store.exploreBanner,
              onChanged: (value) =>
                  saveSetting(context, () => store.setExploreBanner(value)),
            ),
            const PanelDivider(),
            SwitchTile(
              title: tr('在「我的」里显示历史'),
              subtitle: tr('在我的页面显示最近观看，可从这里打开全部历史'),
              value: store.mineHistory,
              onChanged: (value) =>
                  saveSetting(context, () => store.setMineHistory(value)),
            ),
            const PanelDivider(),
            if (!AppScope.of(context).television) ...[
              SwitchTile(
                title: tr('在主页底栏显示追剧'),
                subtitle: tr('在底栏显示独立的追剧入口'),
                value: store.followTab,
                onChanged: (value) =>
                    saveSetting(context, () => store.setFollowTab(value)),
              ),
              const PanelDivider(),
              SwitchTile(
                title: tr('在主页底栏显示历史'),
                subtitle: tr('在底栏显示独立的历史入口'),
                value: store.historyTab,
                onChanged: (value) =>
                    saveSetting(context, () => store.setHistoryTab(value)),
              ),
              const PanelDivider(),
              SwitchTile(
                title: tr('在主页底栏显示解析'),
                subtitle: tr('在底栏显示独立的解析入口'),
                value: store.parseTab,
                onChanged: (value) =>
                    saveSetting(context, () => store.setParseTab(value)),
              ),
              const PanelDivider(),
              SwitchTile(
                title: tr('在主页底栏显示直播'),
                subtitle: tr('在底栏显示独立的直播入口'),
                value: store.liveTab,
                onChanged: (value) =>
                    saveSetting(context, () => store.setLiveTab(value)),
              ),
              const PanelDivider(),
              SwitchTile(
                title: tr('在主页显示模糊封面按钮'),
                subtitle: tr('发现页站源按钮左边显示眼睛按钮，点一下模糊封面，再点恢复'),
                value: store.blurCoversButton,
                onChanged: (value) => saveSetting(
                  context,
                  () => store.setBlurCoversButton(value),
                ),
              ),
              const PanelDivider(),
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
              const PanelDivider(),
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


class _DockSection extends StatefulWidget {
  const _DockSection({required this.store});

  final LocalStore store;

  @override
  State<_DockSection> createState() => _DockSectionState();
}

class _DockSectionState extends State<_DockSection> {
  int _previewIndex = 0;
  double? _draftOpacity;

  void _save(DockPreferences next) {
    saveSetting(context, () => widget.store.setDockPreferences(next));
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final prefs = widget.store.dockPreferences;
    final frostedSkin = widget.store.frostedSkin;
    final material = frostedSkin ? prefs.material : DockMaterial.solid;
    final opacity = prefs.opacityFor(material);
    final previewPrefs = _draftOpacity == null
        ? prefs
        : prefs.withOpacity(_draftOpacity!, material);
    final destinations = [
      NavigationDestination(
        icon: const Icon(Icons.explore_outlined),
        selectedIcon: const Icon(Icons.explore),
        label: tr('发现'),
      ),
      if (widget.store.followTab)
        NavigationDestination(
          icon: const Icon(Icons.bookmark_border_rounded),
          selectedIcon: const Icon(Icons.bookmark_rounded),
          label: tr('追剧'),
        ),
      if (widget.store.explorationPreferences.enabled)
        NavigationDestination(
          icon: const Icon(Icons.auto_awesome_outlined),
          selectedIcon: const Icon(Icons.auto_awesome_rounded),
          label: tr('探索'),
        ),
      if (widget.store.historyTab)
        NavigationDestination(
          icon: const Icon(Icons.history_rounded),
          selectedIcon: const Icon(Icons.history_rounded),
          label: tr('历史'),
        ),
      if (widget.store.parseTab)
        NavigationDestination(
          icon: const Icon(Icons.link_outlined),
          selectedIcon: const Icon(Icons.link_rounded),
          label: tr('解析'),
        ),
      if (widget.store.liveTab)
        NavigationDestination(
          icon: const Icon(Icons.live_tv_rounded),
          selectedIcon: const Icon(Icons.live_tv_rounded),
          label: tr('直播'),
        ),
      NavigationDestination(
        icon: const Icon(Icons.person_outline_rounded),
        selectedIcon: const Icon(Icons.person_rounded),
        label: tr('我的'),
      ),
    ];
    final selectedIndex = _previewIndex.clamp(0, destinations.length - 1);
    return GroupCard(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 4),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Semantics(
              header: true,
              child: Text(tr('底栏'), style: text.titleMedium),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: _DockPreview(
            preferences: previewPrefs,
            frostedSkin: frostedSkin,
            destinations: destinations,
            selectedIndex: selectedIndex,
            onSelected: (index) => setState(() => _previewIndex = index),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            spacing: 8,
            children: [
              Expanded(
                child: _MaterialButton(
                  label: tr('悬浮'),
                  selected: prefs.style == DockStyle.floating,
                  onTap: () {
                    setState(() => _draftOpacity = null);
                    _save(prefs.copyWith(style: DockStyle.floating));
                  },
                ),
              ),
              Expanded(
                child: _MaterialButton(
                  label: tr('传统'),
                  selected: prefs.style == DockStyle.classic,
                  onTap: () {
                    setState(() => _draftOpacity = null);
                    _save(prefs.copyWith(style: DockStyle.classic));
                  },
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Row(
            spacing: 8,
            children: [
              for (final option in const [
                (DockMaterial.solid, '纯色'),
                (DockMaterial.frosted, '磨砂'),
                (DockMaterial.liquidGlass, '液态玻璃'),
              ])
                Expanded(
                  child: _MaterialButton(
                    label: tr(option.$2),
                    selected: material == option.$1,
                    enabled:
                        frostedSkin || option.$1 == DockMaterial.solid,
                    onTap: () {
                      setState(() => _draftOpacity = null);
                      _save(prefs.copyWith(material: option.$1));
                    },
                  ),
                ),
            ],
          ),
        ),
        if (!frostedSkin)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(
              tr('未开启毛玻璃皮肤时底栏使用纯色，开启后可使用磨砂与液态玻璃'),
              style: text.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        SliderTile(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
          title: tr('底栏不透明度'),
          subtitle: tr('0% 为完全透明，各材质分别记忆'),
          value: opacity,
          min: dockOpacityMin,
          max: dockOpacityMax,
          divisions: 80,
          label: (value) => '${(value * 100).round()}%',
          onPreview: (value) => setState(() => _draftOpacity = value),
          onChanged: (value) => _save(prefs.withOpacity(value, material)),
        ),
      ],
    );
  }
}

class _DockPreview extends StatelessWidget {
  const _DockPreview({
    required this.preferences,
    required this.frostedSkin,
    required this.destinations,
    required this.selectedIndex,
    required this.onSelected,
  });

  final DockPreferences preferences;
  final bool frostedSkin;
  final List<NavigationDestination> destinations;
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final cards = [
      (
        const [Color(0xFFFF7A59), Color(0xFFFFB26B)],
        const [Color(0xFF8E3B2E), Color(0xFFB85B3F)],
      ),
      (
        const [Color(0xFF4E89FF), Color(0xFF7FD6FF)],
        const [Color(0xFF284980), Color(0xFF3E6BA3)],
      ),
      (
        const [Color(0xFF56C596), Color(0xFFA7E9AF)],
        const [Color(0xFF29664E), Color(0xFF3B8568)],
      ),
      (
        const [Color(0xFFB36BFF), Color(0xFFFF8EC7)],
        const [Color(0xFF5C338A), Color(0xFF85446C)],
      ),
    ];

    return Container(
      height: 116,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 10, 10, 0),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 8,
              children: [
                for (final palette in cards)
                  Expanded(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: const BorderRadius.vertical(
                          top: Radius.circular(10),
                        ),
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: dark ? palette.$2 : palette.$1,
                        ),
                      ),
                      child: Align(
                        alignment: const Alignment(0, .25),
                        child: Container(
                          margin: const EdgeInsets.symmetric(horizontal: 10),
                          height: 8,
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: .35),
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: NavigationDock(
              preview: true,
              preferences: preferences,
              frostedSkin: frostedSkin,
              selectedIndex: selectedIndex,
              onSelected: onSelected,
              destinations: destinations,
            ),
          ),
        ],
      ),
    );
  }
}

class _HeaderSection extends StatefulWidget {
  const _HeaderSection({required this.store});

  final LocalStore store;

  @override
  State<_HeaderSection> createState() => _HeaderSectionState();
}

class _HeaderSectionState extends State<_HeaderSection> {
  double? _draftOpacity;

  void _save(HeaderPreferences next) {
    saveSetting(context, () => widget.store.setHeaderPreferences(next));
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final prefs = widget.store.headerPreferences;
    final previewPrefs = _draftOpacity == null
        ? prefs
        : prefs.copyWith(opacity: _draftOpacity);
    return GroupCard(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 4),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Semantics(
              header: true,
              child: Text(tr('顶栏'), style: text.titleMedium),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: _HeaderPreview(preferences: previewPrefs),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
          child: Row(
            spacing: 8,
            children: [
              for (final option in const [
                (HeaderStyle.solid, '纯色'),
                (HeaderStyle.frostedGradient, '渐变磨砂'),
              ])
                Expanded(
                  child: _MaterialButton(
                    label: tr(option.$2),
                    selected: prefs.style == option.$1,
                    onTap: () {
                      setState(() => _draftOpacity = null);
                      _save(prefs.copyWith(style: option.$1));
                    },
                  ),
                ),
            ],
          ),
        ),
        if (prefs.style == HeaderStyle.frostedGradient)
          SliderTile(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
            title: tr('顶栏不透明度'),
            subtitle: tr('仅追剧和历史页的渐变磨砂顶栏生效'),
            value: prefs.opacity,
            min: headerOpacityMin,
            max: headerOpacityMax,
            divisions: 80,
            label: (value) => '${(value * 100).round()}%',
            onPreview: (value) => setState(() => _draftOpacity = value),
            onChanged: (value) => _save(prefs.copyWith(opacity: value)),
          ),
      ],
    );
  }
}

class _HeaderPreview extends StatelessWidget {
  const _HeaderPreview({required this.preferences});

  final HeaderPreferences preferences;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final surface = theme.scaffoldBackgroundColor;
    final dark = colors.brightness == Brightness.dark;
    final frosted = preferences.style == HeaderStyle.frostedGradient;
    final cards = [
      (
        const [Color(0xFFFF7A59), Color(0xFFFFB26B)],
        const [Color(0xFF8E3B2E), Color(0xFFB85B3F)],
      ),
      (
        const [Color(0xFF4E89FF), Color(0xFF7FD6FF)],
        const [Color(0xFF284980), Color(0xFF3E6BA3)],
      ),
      (
        const [Color(0xFF56C596), Color(0xFFA7E9AF)],
        const [Color(0xFF29664E), Color(0xFF3B8568)],
      ),
      (
        const [Color(0xFFB36BFF), Color(0xFFFF8EC7)],
        const [Color(0xFF5C338A), Color(0xFF85446C)],
      ),
    ];

    final bar = SizedBox(
      height: 46,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14),
        child: Row(
          children: [
            Expanded(
              child: Text(
                tr('追剧'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: colors.onSurface,
                ),
              ),
            ),
            Text(
              tr('刷新'),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: colors.primary,
              ),
            ),
            const SizedBox(width: 12),
            Text(
              tr('编辑'),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: colors.primary,
              ),
            ),
          ],
        ),
      ),
    );

    final grid = Padding(
      padding: EdgeInsets.fromLTRB(10, frosted ? 0 : 8, 10, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          for (final palette in cards)
            Expanded(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: frosted
                      ? const BorderRadius.vertical(bottom: Radius.circular(10))
                      : BorderRadius.circular(10),
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: dark ? palette.$2 : palette.$1,
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      Container(
                        height: 8,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: .38),
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                      Container(
                        height: 8,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: .28),
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );

    return Container(
      height: 124,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: frosted
          ? Stack(
              fit: StackFit.expand,
              children: [
                grid,
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: FrostedPageHeader(
                    topInset: 0,
                    opacity: preferences.opacity,
                    feather: 18,
                    child: bar,
                  ),
                ),
              ],
            )
          : Column(
              children: [
                ColoredBox(color: surface, child: bar),
                Expanded(child: grid),
              ],
            ),
    );
  }
}

class _MaterialButton extends StatelessWidget {
  const _MaterialButton({
    required this.label,
    required this.selected,
    required this.onTap,
    this.enabled = true,
  });

  final String label;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final foreground = selected
        ? colors.onPrimaryContainer
        : enabled
        ? colors.onSurfaceVariant
        : colors.onSurfaceVariant.withValues(alpha: .45);
    return Semantics(
      selected: selected,
      button: true,
      enabled: enabled,
      child: FocusRing(
        radius: 12,
        child: Material(
          color: selected ? colors.primaryContainer : colors.surfaceContainerLow,
          animationDuration: Duration.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(
              color: selected ? colors.primary : colors.outlineVariant,
              width: selected ? 1.5 : 1,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: enabled ? onTap : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: foreground,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
