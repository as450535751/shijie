import 'dart:io';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../dock_preferences.dart';
import '../../header_preferences.dart';
import '../../local_store.dart';
import '../../theme_color.dart';
import '../app_scope.dart';
import '../shell/app_shell.dart';
import '../shell/navigation_dock.dart';
import '../theme/isle_theme.dart';
import '../theme/motion.dart';
import '../theme/operation_skin.dart';
import '../widgets/frosted_header.dart';
import '../widgets/focus_ring.dart';
import '../widgets/group_card.dart';
import '../widgets/isle_controls.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/slider_tile.dart';
import 'interface_scale_tile.dart';
import 'interface_skin_picker.dart';
import 'settings_rows.dart';

Map<ThemeChoice, String> get themeModes => {
  ThemeChoice.light: tr('浅色'),
  ThemeChoice.dark: tr('深色'),
  ThemeChoice.black: tr('纯黑'),
  ThemeChoice.system: tr('跟随系统'),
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

String _languageLabel(String key) => tr(appLanguages[key]!);

class AppearanceSettings extends StatelessWidget {
  const AppearanceSettings({
    super.key,
    required this.store,
    this.targetKeys = const {},
  });
  final LocalStore store;
  final Map<String, GlobalKey> targetKeys;

  GlobalKey? _key(String id) => targetKeys[id];

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    final systemColorAvailable = AppScope.of(context).systemColorAvailable;
    final following = systemColorAvailable && store.followSystemColor;
    final isle = OperationSkin.isIsle(Theme.of(context));
    final television = AppScope.of(context).television;
    final language = SettingsTile(
      key: _key('appearance.language'),
      icon: isle ? Icons.translate_rounded : null,
      iconColor: const Color(0xFF1678F6),
      title: tr('语言'),
      value: isle ? _languageLabel(store.language) : null,
      subtitle: isle ? null : _languageLabel(store.language),
      onTap: () async {
        final selection = await showOptionDialog(
          context,
          title: tr('语言'),
          options: {
            for (final key in appLanguages.keys) key: _languageLabel(key),
          },
          selected: store.language,
        );
        if (selection != null && context.mounted) {
          await saveSetting(context, () => store.setLanguage(selection));
        }
      },
    );
    final mode = _ThemeModePicker(
      key: _key('appearance.theme'),
      mode: store.themeChoice,
      onChanged: (mode) =>
          saveSetting(context, () => store.setThemeChoice(mode)),
    );
    final samples = InterfaceSkinPicker(
      key: _key('appearance.frosted'),
      selected: store.interfaceSkin,
      onChanged: (skin) =>
          saveSetting(context, () => store.setInterfaceSkin(skin)),
    );
    final accent = SwitchTile(
      key: _key('appearance.systemColor'),
      icon: Icons.palette_outlined,
      iconColor: const Color(0xFF6458D1),
      title: tr('跟随系统取色'),
      subtitle: isle && following
          ? tr('关闭「跟随系统取色」后可选')
          : isle && systemColorAvailable
          ? null
          : systemColorAvailable
          ? tr('Android 12 及以上跟随壁纸，Windows 跟随系统强调色')
          : tr('本机不支持系统取色，使用预设色板'),
      value: following,
      onChanged: systemColorAvailable
          ? (value) =>
                saveSetting(context, () => store.setFollowSystemColor(value))
          : null,
    );
    final palette = Padding(
      padding: isle
          ? const EdgeInsets.symmetric(horizontal: 10, vertical: 9)
          : const EdgeInsets.fromLTRB(16, 14, 16, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 12,
        children: [
          if (!isle)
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
              final capacity =
                  (constraints.maxWidth /
                          (isle
                              ? (television ? 52 : 44)
                              : _Swatch.extentOf(context)))
                      .floor();
              final columns = capacity >= colors.length
                  ? colors.length
                  : capacity.clamp(1, 4);
              return Wrap(
                alignment: isle
                    ? WrapAlignment.spaceEvenly
                    : WrapAlignment.start,
                runSpacing: 12,
                children: [
                  for (final color in colors)
                    SizedBox(
                      width: isle
                          ? (constraints.maxWidth / columns).clamp(
                              0.0,
                              television ? 62.0 : 53.0,
                            )
                          : constraints.maxWidth / columns,
                      child: _Swatch(
                        color: color,
                        selected: !following && store.themeColor == color,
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
    );
    final nav = [
      if (store.canBrowse) ...[
        SwitchTile(
          icon: Icons.dashboard_outlined,
          iconColor: const Color(0xFF1678F6),
          title: tr('在主页底栏显示首页'),
          value: store.homePanelPreferences.enabled,
          onChanged: (value) => saveSetting(
            context,
            () => store.updateHomePanelPreferences(
              (current) => current.copyWith(enabled: value),
            ),
          ),
        ),
        const PanelDivider(indent: 55),
        SwitchTile(
          icon: Icons.explore_outlined,
          iconColor: const Color(0xFF007864),
          title: tr('在主页底栏显示探索'),
          value: store.explorationPreferences.enabled,
          onChanged: (value) =>
              saveSetting(context, () => store.setExplorationEnabled(value)),
        ),
        const PanelDivider(indent: 55),
      ],
      SwitchTile(
        icon: Icons.bookmark_border_rounded,
        iconColor: const Color(0xFFFF6C4E),
        title: tr('在主页底栏显示追剧'),
        subtitle: isle ? null : tr('在底栏显示独立的追剧入口'),
        value: store.followTab,
        onChanged: (value) =>
            saveSetting(context, () => store.setFollowTab(value)),
      ),
      const PanelDivider(indent: 55),
      SwitchTile(
        icon: Icons.history_rounded,
        iconColor: const Color(0xFF2999ED),
        title: tr('在主页底栏显示历史'),
        subtitle: isle ? null : tr('在底栏显示独立的历史入口'),
        value: store.historyTab,
        onChanged: (value) =>
            saveSetting(context, () => store.setHistoryTab(value)),
      ),
      const PanelDivider(indent: 55),
      SwitchTile(
        icon: Icons.link_rounded,
        iconColor: const Color(0xFF007864),
        title: tr('在主页底栏显示解析'),
        subtitle: isle ? null : tr('在底栏显示独立的解析入口'),
        value: store.parseTab,
        onChanged: (value) =>
            saveSetting(context, () => store.setParseTab(value)),
      ),
      const PanelDivider(indent: 55),
      SwitchTile(
        icon: Icons.live_tv_rounded,
        iconColor: const Color(0xFFCB5909),
        title: tr('在主页底栏显示直播'),
        subtitle: isle ? null : tr('在底栏显示独立的直播入口'),
        value: store.liveTab,
        onChanged: (value) =>
            saveSetting(context, () => store.setLiveTab(value)),
      ),
      const PanelDivider(indent: 55),
    ];
    final order = _DockOrderSection(store: store, targetKeys: targetKeys);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IsleGroupHeading(tr('界面皮肤'), top: 14),
        GroupCard(children: [samples]),
        IsleGroupHeading(tr('主题模式')),
        GroupCard(children: [mode]),
        IsleGroupHeading(tr('强调色')),
        GroupCard(children: [accent, const PanelDivider(), palette]),
        IsleGroupHeading(tr('页面布局')),
        GroupCard(
          children: [
            if (desktopPlatform && !television) ...[
              ValueTile<DesktopCardSize>(
                key: _key('appearance.desktopCardSize'),
                icon: Icons.grid_view_rounded,
                iconColor: const Color(0xFF1686F6),
                title: tr('视频卡片大小'),
                subtitle: isle ? null : tr('适用于桌面窗口模式下的自动网格'),
                options: {
                  DesktopCardSize.small: tr('小'),
                  DesktopCardSize.standard: tr('默认'),
                  DesktopCardSize.large: tr('大'),
                  DesktopCardSize.extraLarge: tr('特大'),
                },
                value: store.desktopCardSize,
                onChanged: (size) =>
                    saveSetting(context, () => store.setDesktopCardSize(size)),
              ),
              const PanelDivider(indent: 55),
            ],
            SwitchTile(
              key: _key('appearance.exploreContinueWatching'),
              icon: Icons.play_circle_outline_rounded,
              iconColor: const Color(0xFF1678F6),
              title: tr('发现页显示继续观看'),
              value: store.exploreContinueWatching,
              onChanged: (value) => saveSetting(
                context,
                () => store.setExploreContinueWatching(value),
              ),
            ),
            const PanelDivider(indent: 55),
            SwitchTile(
              key: _key('appearance.exploreBanner'),
              icon: Icons.movie_outlined,
              iconColor: const Color(0xFFFF8D25),
              title: tr('发现页显示今日推荐'),
              value: store.exploreBanner,
              onChanged: (value) =>
                  saveSetting(context, () => store.setExploreBanner(value)),
            ),
            const PanelDivider(indent: 55),
            SwitchTile(
              icon: Icons.history_rounded,
              iconColor: const Color(0xFF1678F6),
              title: tr('在「我的」里显示历史'),
              subtitle: isle ? null : tr('在我的页面显示最近观看，可从这里打开全部历史'),
              value: store.mineHistory,
              onChanged: (value) =>
                  saveSetting(context, () => store.setMineHistory(value)),
            ),
            const PanelDivider(indent: 55),
            if (!television) ...[
              SwitchTile(
                icon: Icons.visibility_outlined,
                iconColor: const Color(0xFF007864),
                title: tr('在主页显示模糊封面按钮'),
                subtitle: isle ? null : tr('发现页站源按钮左边显示眼睛按钮，点一下模糊封面，再点恢复'),
                value: store.blurCoversButton,
                onChanged: (value) => saveSetting(
                  context,
                  () => store.setBlurCoversButton(value),
                ),
              ),
              const PanelDivider(indent: 55),
              SwitchTile(
                icon: Icons.visibility_off_outlined,
                iconColor: const Color(0xFF007864),
                title: tr('模糊所有界面的封面'),
                subtitle: store.blurCoversButton
                    ? (isle ? null : tr('关闭后只模糊发现页的封面'))
                    : tr('需先打开在主页显示模糊封面按钮'),
                value: store.blurCoversButton && store.blurAllCovers,
                onChanged: store.blurCoversButton
                    ? (value) => saveSetting(
                        context,
                        () => store.setBlurAllCovers(value),
                      )
                    : null,
              ),
              const PanelDivider(indent: 55),
              SettingsTile(
                icon: isle ? Icons.visibility_off_outlined : null,
                iconColor: const Color(0xFF007864),
                title: tr('开屏自动模糊封面'),
                value: isle && store.blurCoversButton
                    ? coverBlurLaunchModes[store.blurCoversLaunch]
                    : null,
                subtitle: store.blurCoversButton
                    ? (isle
                          ? null
                          : coverBlurLaunchModes[store.blurCoversLaunch]!)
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
            if (television)
              SwitchTile(
                icon: Icons.keyboard_outlined,
                iconColor: const Color(0xFF1678F6),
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
        IsleGroupHeading(tr('导航')),
        GroupCard(children: [if (!television) ...nav, order]),
        IsleGroupHeading(tr('界面与语言')),
        GroupCard(
          children: [
            language,
            const PanelDivider(indent: 55),
            SettingsTile(
              key: _key('appearance.displayMode'),
              icon: isle ? Icons.devices_rounded : null,
              iconColor: const Color(0xFF6458D1),
              title: tr('界面模式'),
              subtitle: isle
                  ? null
                  : displayModes[platformDisplayMode(store.displayMode)]!,
              value: isle
                  ? displayModes[platformDisplayMode(store.displayMode)]!
                  : null,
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
            if (Platform.isAndroid) ...[
              const PanelDivider(),
              const InterfaceScaleTile(),
            ],
          ],
        ),
        const SizedBox(height: 19),
        _HeaderSection(store: store),
        const SizedBox(height: 12),
        _DockSection(store: store),
      ],
    );
  }
}

class _ThemeModePicker extends StatelessWidget {
  const _ThemeModePicker({
    super.key,
    required this.mode,
    required this.onChanged,
  });

  final ThemeChoice mode;
  final ValueChanged<ThemeChoice> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final tv = AppScope.of(context).television;
    final modes = themeModes;
    final fontSize = isle && tv ? 17.0 : 14.0;
    final labelSize = MediaQuery.textScalerOf(context).scale(fontSize);
    final minWidth = modes.length * (labelSize * (englishActive ? 5 : 4) + 10);
    if (isle) {
      return KeyboardControls(
        child: Container(
          margin: const EdgeInsets.all(14),
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(10),
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final vertical = constraints.maxWidth < minWidth;
              final showIcon =
                  vertical ||
                  constraints.maxWidth >= minWidth + 23 * modes.length;
              final choices = [
                for (final option in modes.entries)
                  Semantics(
                    selected: mode == option.key,
                    button: true,
                    child: FocusRing(
                      radius: 8,
                      child: Material(
                        color: mode == option.key
                            ? theme.colorScheme.brightness == Brightness.dark
                                  ? const Color(0xFF555557)
                                  : Colors.white
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(8),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(8),
                          onTap: () => onChanged(option.key),
                          child: Container(
                            constraints: BoxConstraints(
                              minHeight: tv ? 48 : 44,
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 5,
                            ),
                            alignment: Alignment.center,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              spacing: 6,
                              children: [
                                if (showIcon)
                                  Icon(switch (option.key) {
                                    ThemeChoice.light =>
                                      Icons.light_mode_outlined,
                                    ThemeChoice.dark =>
                                      Icons.dark_mode_outlined,
                                    ThemeChoice.black =>
                                      Icons.dark_mode_rounded,
                                    ThemeChoice.system =>
                                      Icons.brightness_auto_outlined,
                                  }, size: 17),
                                Flexible(
                                  child: Text(
                                    option.value,
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: fontSize,
                                      fontWeight: mode == option.key
                                          ? FontWeight.w600
                                          : FontWeight.w400,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ];
              return vertical
                  ? Column(children: choices)
                  : Row(
                      children: [
                        for (final choice in choices) Expanded(child: choice),
                      ],
                    );
            },
          ),
        ),
      );
    }
    final target = tv ? IsleTheme.televisionTarget : IsleTheme.touchTarget;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final vertical = constraints.maxWidth < minWidth;
          return KeyboardControls(
            child: SegmentedButton<ThemeChoice>(
              direction: vertical ? Axis.vertical : Axis.horizontal,
              expandedInsets: vertical ? null : EdgeInsets.zero,
              showSelectedIcon:
                  vertical ||
                  constraints.maxWidth >= modes.length * (labelSize * 7 + 32),
              style: SegmentedButton.styleFrom(
                minimumSize: target,
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                visualDensity: VisualDensity.standard,
              ),
              segments: [
                for (final option in modes.entries)
                  ButtonSegment(
                    value: option.key,
                    label: Text(option.value, textAlign: TextAlign.center),
                  ),
              ],
              selected: {mode},
              emptySelectionAllowed: true,
              onSelectionChanged: (values) =>
                  onChanged(values.singleOrNull ?? mode),
            ),
          );
        },
      ),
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

  static double extentOf(BuildContext context) =>
      10 +
      (AppScope.of(context).television
          ? IsleTheme.televisionTarget.width
          : IsleTheme.touchTarget.width);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final white = color == ThemeColor.white;
    final extent = extentOf(context);
    if (OperationSkin.isIsle(theme)) {
      final fill = IsleTheme.swatch(color, theme.brightness);
      return Semantics(
        selected: selected,
        child: FocusRing(
          radius: 24,
          child: IconButton(
            tooltip: color.label,
            onPressed: onPressed,
            style: IconButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: AppScope.of(context).television
                  ? IsleTheme.televisionTarget
                  : IsleTheme.touchTarget,
            ),
            icon: Opacity(
              opacity: onPressed == null ? .45 : 1,
              child: Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    width: 2,
                    color: selected
                        ? (white ? theme.colorScheme.onSurface : fill)
                        : Colors.transparent,
                  ),
                ),
                child: Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: fill,
                    border: white
                        ? Border.all(color: theme.colorScheme.outline)
                        : null,
                  ),
                  child: selected
                      ? Icon(
                          Icons.check_rounded,
                          size: 19,
                          color: IsleTheme.foregroundFor(fill),
                        )
                      : null,
                ),
              ),
            ),
          ),
        ),
      );
    }
    final scheme = ColorScheme.fromSeed(
      seedColor: Color(color.seed),
      brightness: theme.brightness,
    );
    final ring = white ? theme.colorScheme.onSurface : scheme.primary;
    return Column(
      spacing: 6,
      children: [
        Semantics(
          button: true,
          selected: selected,
          label: color.label,
          enabled: onPressed != null,
          onTap: onPressed,
          excludeSemantics: true,
          child: Opacity(
            opacity: onPressed == null ? .45 : 1,
            child: FocusRing(
              radius: 999,
              child: AnimatedContainer(
                duration: Motion.of(context, Motion.short),
                curve: Motion.standard,
                width: extent,
                height: extent,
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

  void _save(DockPreferences Function(DockPreferences) update) {
    saveSetting(context, () => widget.store.updateDockPreferences(update));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = theme.textTheme;
    final prefs = widget.store.dockPreferences;
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    final frostedSkin = OperationSkin.isFrosted(theme);
    final material = frostedSkin || isle ? prefs.material : DockMaterial.solid;
    final opacity = prefs.opacityFor(material);
    final previewPrefs = pictorial
        ? prefs.copyWith(material: DockMaterial.solid, solidOpacity: 1)
        : _draftOpacity == null
        ? prefs
        : prefs.withOpacity(_draftOpacity!, material);
    final tabs = orderedAppTabs(
      widget.store,
      prefs.order,
      television: AppScope.of(context).television,
    );
    final destinations = [
      for (final tab in tabs)
        NavigationDestination(
          icon: Icon(tab.icon),
          selectedIcon: Icon(tab.selectedIcon),
          label: tab.label,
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
                    _save(
                      (current) => current.copyWith(style: DockStyle.floating),
                    );
                  },
                ),
              ),
              Expanded(
                child: _MaterialButton(
                  label: tr('传统'),
                  selected: prefs.style == DockStyle.classic,
                  onTap: () {
                    setState(() => _draftOpacity = null);
                    _save(
                      (current) => current.copyWith(style: DockStyle.classic),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
        if (pictorial)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Text(
              tr('画报使用不透明的纯色底栏。原有的材质和不透明度设置已保留。'),
              style: text.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          )
        else ...[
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
                      enabled: switch (option.$1) {
                        DockMaterial.solid => true,
                        DockMaterial.frosted => frostedSkin || isle,
                        DockMaterial.liquidGlass =>
                          (frostedSkin || isle) &&
                              prefs.style == DockStyle.floating,
                      },
                      onTap: () {
                        setState(() => _draftOpacity = null);
                        _save(
                          (current) => current.copyWith(material: option.$1),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
          if (!isle && !frostedSkin)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Text(
                tr('经典皮肤的底栏使用纯色。切换到毛玻璃或晴屿可使用磨砂与液态玻璃。'),
                style: text.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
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
            onChanged: (value) =>
                _save((current) => current.withOpacity(value, material)),
          ),
        ],
        if (!AppScope.of(context).television) ...[
          const PanelDivider(),
          SwitchTile(
            title: tr('滚动时自动收起底栏'),
            subtitle: tr('向下浏览列表时自动隐藏底栏，关闭后始终固定'),
            value: prefs.autoHide,
            onChanged: (value) =>
                _save((current) => current.copyWith(autoHide: value)),
          ),
        ],
      ],
    );
  }
}

class _DockOrderSection extends StatelessWidget {
  const _DockOrderSection({required this.store, required this.targetKeys});

  final LocalStore store;
  final Map<String, GlobalKey> targetKeys;

  Future<void> _open(BuildContext context) async {
    final television = AppScope.of(context).television;
    final tabs = orderedAppTabs(
      store,
      store.dockPreferences.order,
      television: television,
    );
    final current = [...tabs];
    var revision = 0;
    await showOperationSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                tr('导航与排序'),
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                tr('拖动右侧手柄调整已启用项目的位置'),
                style: TextStyle(
                  fontSize: 13,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: (56.0 * current.length).clamp(120.0, 420.0).toDouble(),
                child: ReorderableListView.builder(
                  buildDefaultDragHandles: false,
                  itemCount: current.length,
                  onReorderItem: (oldIndex, newIndex) async {
                    final request = ++revision;
                    setSheetState(() {
                      current.insert(newIndex, current.removeAt(oldIndex));
                    });
                    await saveSetting(
                      context,
                      () => store.setVisibleDockOrder([
                        for (final tab in current) tab.name,
                      ]),
                    );
                    if (!context.mounted || request != revision) return;
                    setSheetState(() {
                      current
                        ..clear()
                        ..addAll(
                          orderedAppTabs(
                            store,
                            store.dockPreferences.order,
                            television: television,
                          ),
                        );
                    });
                  },
                  itemBuilder: (context, index) {
                    final tab = current[index];
                    return ListTile(
                      key: ValueKey('dock-order-${tab.name}'),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                      leading: Icon(tab.icon),
                      title: Text(tab.label),
                      trailing: ReorderableDragStartListener(
                        index: index,
                        child: const Icon(Icons.drag_handle_rounded),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tabs = orderedAppTabs(
      store,
      store.dockPreferences.order,
      television: AppScope.of(context).television,
    );
    return SettingsTile(
      key: targetKeys['appearance.dockOrder'],
      icon: Icons.view_sidebar_outlined,
      iconColor: const Color(0xFF6458D1),
      title: tr('导航与排序'),
      subtitle: tabs.isEmpty
          ? tr('没有可排序的底栏项目')
          : [for (final tab in tabs) tab.label].join(' · '),
      enabled: tabs.length > 1,
      onTap: tabs.length > 1 ? () => _open(context) : null,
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
    final theme = Theme.of(context);
    final text = theme.textTheme;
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
          child: ExcludeSemantics(
            child: MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1.3,
              child: _HeaderPreview(preferences: previewPrefs),
            ),
          ),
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
            subtitle: tr('追剧、历史页与剧集详情页的渐变磨砂顶栏生效'),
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
    final isle = OperationSkin.isIsle(theme);
    final target = AppScope.of(context).television
        ? IsleTheme.televisionTarget
        : IsleTheme.touchTarget;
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
          color: selected
              ? colors.primaryContainer
              : isle
              ? colors.surfaceContainerHigh
              : colors.surfaceContainerLow,
          animationDuration: Duration.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: isle
                ? BorderSide.none
                : BorderSide(
                    color: selected ? colors.primary : colors.outlineVariant,
                    width: selected ? 1.5 : 1,
                  ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: enabled ? onTap : null,
            child: Container(
              alignment: Alignment.center,
              constraints: BoxConstraints(minHeight: target.height),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
              child: Text(
                label,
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
