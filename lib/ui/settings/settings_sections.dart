import 'dart:math' as math;
import 'dart:io';

import 'package:flutter/material.dart';

import '../../app_device.dart';
import '../../core_bridge.dart';
import '../../download_preferences.dart';
import '../../local_store.dart';
import '../../media_controls.dart';
import '../../mini_edge_snap.dart';
import '../../models.dart';
import '../../playback_preferences.dart';
import '../../resource_settings.dart';
import '../../resource_settings_editor.dart';
import '../../window_on_top.dart';
import '../app_scope.dart';
import '../modules/module_debug.dart';
import '../player/danmaku_settings.dart';
import '../users/users_view.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/choice_panel.dart';
import '../widgets/group_card.dart';
import 'appearance_settings.dart';
import 'backup_actions.dart';
import 'boss_key_tile.dart';
import 'crash_view.dart';
import 'diary_view.dart';
import 'settings_rows.dart';
import 'player_bindings_settings.dart';
import 'storage_view.dart';
import 'webdav_view.dart';

enum SettingsGroup {
  appearance('外观', Icons.palette_outlined),
  playback('播放', Icons.play_arrow_rounded),
  bindings('快捷键', Icons.keyboard_outlined),
  danmaku('弹幕', Icons.subtitles_outlined),
  slacking('摸鱼', Icons.set_meal_outlined),
  download('下载', Icons.download_rounded),
  storage('存储', Icons.folder_outlined),
  backup('备份', Icons.backup_outlined),
  proxy('代理', Icons.language_rounded),
  users('用户', Icons.manage_accounts_outlined),
  diagnostics('诊断', Icons.receipt_long_outlined);

  const SettingsGroup(this.label, this.icon);
  final String label;
  final IconData icon;

  bool visibleFor({required bool television}) => switch (this) {
    bindings => desktopPlatform && !television,
    slacking => Platform.isWindows || Platform.isMacOS,
    _ => true,
  };
}

typedef OpenSubpage = void Function(String title, WidgetBuilder body);

const adminOnly = '需要管理员';
const _noDownload = '当前用户没有下载权限';
const _proxyModes = {'auto': '自动', 'direct': '直连', 'manual': '手动代理'};
const _sourceProxyModes = {'follow': '跟随全局', ..._proxyModes};
const _counts = {1: '1', 2: '2', 3: '3', 4: '4', 5: '5', 6: '6'};
const _decoders = {
  TelevisionDecoder.optimized: '默认',
  TelevisionDecoder.hardware: '硬解（兼容）',
  TelevisionDecoder.software: '软解（兼容）',
};
const _iosDecoders = {..._decoders, TelevisionDecoder.hardwareDirect: '硬解（直通）'};
const _androidDecoders = {
  ..._decoders,
  TelevisionDecoder.hardwareDirect: '硬解（直通）',
};

class SettingsSection extends StatelessWidget {
  const SettingsSection({
    super.key,
    required this.group,
    required this.store,
    required this.editor,
    required this.open,
  });
  final SettingsGroup group;
  final LocalStore store;
  final ResourceSettingsEditor editor;
  final OpenSubpage open;

  Future<void> _saveResource(BuildContext context, ResourceSettings settings) =>
      saveSetting(context, () => editor.save(settings));

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([store, editor]),
    builder: (context, _) => group == SettingsGroup.appearance
        ? AppearanceSettings(store: store)
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: switch (group) {
              SettingsGroup.playback => _playback(context),
              SettingsGroup.danmaku => _danmaku(context),
              SettingsGroup.bindings => [PlayerBindingsSettings(store: store)],
              SettingsGroup.slacking => _slacking(context),
              SettingsGroup.download => _download(context),
              SettingsGroup.storage => _storage(),
              SettingsGroup.backup => _backup(context),
              SettingsGroup.proxy => _proxy(context),
              SettingsGroup.users => [UsersView(store: store, open: open)],
              SettingsGroup.diagnostics => _diagnostics(),
              _ => const [],
            },
          ),
  );

  Widget? _editorError() => switch (editor.error) {
    final error? => SettingsTile(
      title: '无法读取网络与下载设置',
      subtitle: error,
      trailing: const Icon(Icons.refresh_rounded),
      onTap: editor.load,
    ),
    null => null,
  };

  List<Widget> _danmaku(BuildContext context) {
    final preferences = store.playbackPreferences;
    void savePreferences(PlaybackPreferences next) =>
        saveSetting(context, () => store.setPlaybackPreferences(next));
    return [
      SettingsCard(
        children: [
          SwitchTile(
            title: '显示弹幕',
            subtitle: '与播放页的弹幕开关同步',
            value: preferences.danmaku,
            onChanged: (value) =>
                savePreferences(preferences.copyWith(danmaku: value)),
          ),
        ],
      ),
      SettingsCard(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: DanmakuSettings(
              preferences: preferences,
              save: savePreferences,
            ),
          ),
        ],
      ),
    ];
  }

  List<Widget> _playback(BuildContext context) {
    final preferences = store.playbackPreferences;
    final television = AppScope.of(context).television;
    void savePreferences(PlaybackPreferences next) =>
        saveSetting(context, () => store.setPlaybackPreferences(next));
    return [
      SettingsCard(
        children: [
          ValueTile<double>(
            title: '默认倍速',
            subtitle: '与播放器内设置同步',
            options: {for (final speed in playbackSpeeds) speed: '${speed}x'},
            value: preferences.speed,
            onChanged: (speed) =>
                savePreferences(preferences.copyWith(speed: speed)),
          ),
          ValueTile<double>(
            title: '长按倍速',
            subtitle: '按住画面或方向键时临时使用的倍速',
            options: {for (final speed in boostSpeeds) speed: '${speed}x'},
            value: preferences.boostSpeed,
            onChanged: (speed) =>
                savePreferences(preferences.copyWith(boostSpeed: speed)),
          ),
          ValueTile<int>(
            title: '默认清晰度',
            subtitle: '指定清晰度不可用时，使用源站可用画质',
            options: {
              for (final quality in {
                ...DownloadPreferences.qualities,
                preferences.quality,
              }.toList()..sort((a, b) => b - a))
                quality: quality == 0 ? '自动（优先高清）' : '${quality}P',
            },
            value: preferences.quality,
            onChanged: (quality) =>
                savePreferences(preferences.copyWith(quality: quality)),
          ),
        ],
      ),
      SettingsCard(
        children: [
          SwitchTile(
            title: '进度条缩略图',
            subtitle: '拖动进度条时在气泡中显示当前画面预览',
            value: preferences.thumbnailPreview,
            onChanged: (value) =>
                savePreferences(preferences.copyWith(thumbnailPreview: value)),
          ),
          SwitchTile(
            title: '边下边播',
            subtitle: '播放时后台下载整集，退出时可按需保留到已下载',
            value: preferences.downloadWhilePlaying,
            onChanged: (value) => savePreferences(
              preferences.copyWith(downloadWhilePlaying: value),
            ),
          ),
          ValueTile<EqualizerPreset>(
            title: '均衡器预设',
            subtitle: '纯音频播放页生效',
            options: {
              for (final preset in EqualizerPreset.values) preset: preset.label,
            },
            value: preferences.equalizerPreset,
            onChanged: (preset) => savePreferences(
              preferences.copyWith(
                equalizerPreset: preset,
                equalizerGains: preset.gains,
              ),
            ),
          ),
        ],
      ),
      SettingsCard(
        children: [
          ValueTile<TelevisionDecoder>(
            title: '解码方式',
            subtitle: Platform.isIOS
                ? '默认和硬解直通支持画中画，遇到播放问题可切换兼容模式。下次打开视频时生效'
                : '有声音没画面或卡顿时可换兼容方式，下次打开视频时生效',
            options: Platform.isAndroid
                ? _androidDecoders
                : Platform.isIOS
                ? _iosDecoders
                : _decoders,
            value: preferences.televisionDecoder,
            onChanged: (decoder) => savePreferences(
              preferences.copyWith(televisionDecoder: decoder),
            ),
          ),
          if (Platform.isAndroid) const _RenderingTile(),
          ValueTile<int>(
            title: '预缓存时长',
            subtitle: '按播放时长提前缓存视频，网络波动时更扛抖',
            options: const {
              60: '1 分钟',
              120: '2 分钟',
              180: '3 分钟',
              300: '5 分钟',
              600: '10 分钟',
              900: '15 分钟',
              1200: '20 分钟',
              1800: '30 分钟',
            },
            value: preferences.cacheSeconds,
            onChanged: (seconds) =>
                savePreferences(preferences.copyWith(cacheSeconds: seconds)),
          ),
          SwitchTile(
            title: '预开下一集',
            subtitle: '提前打开下一集的播放器，切集无需等待',
            value: preferences.preopens(television: television),
            onChanged: (value) =>
                savePreferences(preferences.copyWith(preopen: value)),
          ),
          SwitchTile(
            title: '播完自动下一集',
            subtitle: '关闭后播完停在当前集',
            value: preferences.autoAdvance,
            onChanged: (value) =>
                savePreferences(preferences.copyWith(autoAdvance: value)),
          ),
          SwitchTile(
            title: '播放失败自动换线路',
            subtitle: '这条线路播不出来时，自动换到下一条线路的同集重试',
            value: preferences.autoSwitchRoute,
            onChanged: (value) =>
                savePreferences(preferences.copyWith(autoSwitchRoute: value)),
          ),
          if (!television)
            SwitchTile(
              title: '横屏视频默认横屏播放',
              subtitle: preferences.portraitStyleForWide
                  ? '需先关闭下方的「横屏视频也使用竖屏样式」'
                  : '横屏视频一进入播放就自动切到横屏',
              value: preferences.autoLandscapeForWide,
              onChanged: (value) => savePreferences(
                preferences.copyWith(
                  autoLandscapeForWide: value,
                  portraitStyleForWide: value
                      ? false
                      : preferences.portraitStyleForWide,
                ),
              ),
            ),
          SwitchTile(
            title: '横屏视频也使用竖屏样式',
            subtitle: preferences.autoLandscapeForWide
                ? '需先关闭上方的「横屏视频默认横屏播放」'
                : Platform.isAndroid || Platform.isIOS
                ? '竖屏观看横屏视频时画面居中，上下滑动切集，点选集右边的按钮进入全屏'
                : '窗口竖长时横屏视频画面居中，滚轮切集，点选集右边的按钮进入全屏',
            value: preferences.portraitStyleForWide,
            onChanged: preferences.autoLandscapeForWide
                ? null
                : (value) => savePreferences(
                    preferences.copyWith(portraitStyleForWide: value),
                  ),
          ),
          if (!television)
            SwitchTile(
              title: '点开剧集直接播放',
              subtitle: '跳过详情页直接进入播放，返回时回到列表',
              value: preferences.directPlay,
              onChanged: (value) =>
                  savePreferences(preferences.copyWith(directPlay: value)),
            ),
        ],
      ),
      if ((Platform.isAndroid || Platform.isIOS) && !television)
        SettingsCard(
          children: [
            SwitchTile(
              title: '双击快退/快进',
              subtitle: '左侧 1/4 双击快退，右侧 1/4 双击快进，关闭时均为暂停',
              value: preferences.doubleTapSeek,
              onChanged: (value) =>
                  savePreferences(preferences.copyWith(doubleTapSeek: value)),
            ),
            if (preferences.doubleTapSeek)
              _SeekStepTile(
                value: preferences.seekStep,
                onSelected: (step) =>
                    savePreferences(preferences.copyWith(seekStep: step)),
              ),
            _SwipeSeekSpanTile(
              value: preferences.swipeSeekSpan,
              onSelected: (span) =>
                  savePreferences(preferences.copyWith(swipeSeekSpan: span)),
            ),
            SwitchTile(
              title: '滑动快进震动',
              subtitle: '横向拖动快进时按刻度轻震，越滑越快越密',
              value: preferences.swipeSeekHaptic,
              onChanged: (value) =>
                  savePreferences(preferences.copyWith(swipeSeekHaptic: value)),
            ),
            SwitchTile(
              title: '滑动调节亮度/音量',
              subtitle: '左侧上下滑动调整亮度，右侧上下滑动调整音量',
              value: preferences.swipeLevels,
              onChanged: (value) =>
                  savePreferences(preferences.copyWith(swipeLevels: value)),
            ),
            SwitchTile(
              title: '上下滑动切换剧集',
              subtitle: preferences.swipeLevels
                  ? '需先关闭滑动调节亮度/音量'
                  : '横屏全屏时上滑播放下一集，下滑播放上一集',
              value: preferences.swipeEpisodes,
              onChanged: preferences.swipeLevels
                  ? null
                  : (value) => savePreferences(
                      preferences.copyWith(swipeEpisodes: value),
                    ),
            ),
            SwitchTile(
              title: '竖屏自动隐藏播控',
              subtitle: '竖屏播放几秒后隐藏标题、进度条和选集，单击暂停时重新显示',
              value: preferences.autoHideControls,
              onChanged: (value) => savePreferences(
                preferences.copyWith(autoHideControls: value),
              ),
            ),
            SwitchTile(
              title: '状态栏跟随播控隐藏',
              subtitle: preferences.autoHideControls
                  ? '播控隐藏时一起收起系统状态栏和导航栏'
                  : '需先打开竖屏自动隐藏播控',
              value: preferences.hideSystemBars,
              onChanged: preferences.autoHideControls
                  ? (value) => savePreferences(
                      preferences.copyWith(hideSystemBars: value),
                    )
                  : null,
            ),
            SwitchTile(
              title: '横屏底部进度线',
              subtitle: '横屏全屏播控隐藏后，在画面底边保留一条细进度线',
              value: preferences.progressLine,
              onChanged: (value) =>
                  savePreferences(preferences.copyWith(progressLine: value)),
            ),
          ],
        ),
      SettingsCard(
        children: [
          SwitchTile(
            title: '全屏显示时间',
            subtitle: '全屏播放时在画面顶部显示当前时间',
            value: preferences.showClock,
            onChanged: (value) =>
                savePreferences(preferences.copyWith(showClock: value)),
          ),
          SwitchTile(
            title: '全屏显示网速',
            subtitle: '全屏播放时在画面顶部显示当前下载速度',
            value: preferences.showNetworkSpeed,
            onChanged: (value) =>
                savePreferences(preferences.copyWith(showNetworkSpeed: value)),
          ),
        ],
      ),
      if (MediaControls.supported)
        SettingsCard(
          children: [
            SwitchTile(
              title: '后台播放',
              subtitle: Platform.isAndroid || Platform.isIOS
                  ? '离开应用或锁屏后继续播放，可在通知栏、锁屏和耳机上控制'
                  : '最小化后继续播放，可用键盘媒体键和系统媒体控件控制',
              value: preferences.backgroundPlayback,
              onChanged: (value) => savePreferences(
                preferences.copyWith(backgroundPlayback: value),
              ),
            ),
          ],
        ),
      if ((Platform.isAndroid || Platform.isIOS) && !television)
        SettingsCard(
          children: [
            SwitchTile(
              title: '离开应用时自动小窗',
              subtitle: '播放中回到桌面时自动进入画中画',
              value: preferences.autoPictureInPicture,
              onChanged: (value) => savePreferences(
                preferences.copyWith(autoPictureInPicture: value),
              ),
            ),
          ],
        ),
      if (Platform.isWindows || Platform.isMacOS || Platform.isLinux)
        SettingsCard(
          children: [
            ValueListenableBuilder(
              valueListenable: windowOnTop,
              builder: (context, enabled, _) => SwitchTile(
                title: '窗口置顶',
                subtitle: '窗口始终显示在其他窗口上方，重启应用后仍然生效',
                value: enabled,
                onChanged: (value) =>
                    saveSetting(context, () => setWindowOnTop(value)),
              ),
            ),
          ],
        ),
    ];
  }

  List<Widget> _slacking(BuildContext context) => [
    SettingsCard(
      children: [
        const BossKeySwitchTile(),
        if (Platform.isWindows)
          ValueListenableBuilder(
            valueListenable: miniEdgeSnap,
            builder: (context, enabled, _) => SwitchTile(
              title: '小窗贴边隐藏',
              subtitle: '小窗拖到屏幕边缘时自动收起，鼠标移到边缘展开',
              value: enabled,
              onChanged: (value) =>
                  saveSetting(context, () => setMiniEdgeSnap(value)),
            ),
          ),
        if (Platform.isWindows)
          ListenableBuilder(
            listenable: Listenable.merge([miniEdgeSnap, miniEdgePause]),
            builder: (context, _) => SwitchTile(
              title: '贴边自动暂停',
              subtitle: '小窗贴边收起时暂停播放，展开后继续',
              value: miniEdgePause.value,
              onChanged: miniEdgeSnap.value
                  ? (value) =>
                        saveSetting(context, () => setMiniEdgePause(value))
                  : null,
            ),
          ),
      ],
    ),
  ];

  List<Widget> _download(BuildContext context) {
    final canDownload = store.canDownload;
    final admin = store.profile.admin;
    final preferences = store.downloadPreferences;
    final settings = editor.settings;
    final editable = settings != null && !editor.saving;
    void savePreferences(DownloadPreferences next) =>
        saveSetting(context, () => store.setDownloadPreferences(next));
    return [
      SettingsCard(
        children: [
          ValueTile<int>(
            title: '默认画质',
            subtitle: canDownload ? '指定画质不可用时，使用源站可用画质' : _noDownload,
            options: {
              for (final quality in DownloadPreferences.qualities)
                quality: quality == 0 ? '自动（优先高清）' : '${quality}P',
            },
            value: preferences.quality,
            onChanged: canDownload
                ? (quality) =>
                      savePreferences(preferences.copyWith(quality: quality))
                : null,
          ),
          SwitchTile(
            title: '默认包含 VIP 集',
            subtitle: canDownload ? 'VIP 集可能仅提供试看内容，下载前仍可调整选择' : _noDownload,
            value: preferences.includeVip,
            onChanged: canDownload
                ? (value) =>
                      savePreferences(preferences.copyWith(includeVip: value))
                : null,
          ),
        ],
      ),
      SettingsCard(
        children: [
          ?_editorError(),
          ValueTile<int>(
            title: '同时下载数量',
            subtitle: admin ? null : adminOnly,
            options: _counts,
            value: settings?.downloadConcurrency,
            onChanged: editable
                ? (value) => _saveResource(
                    context,
                    settings.copyWith(downloadConcurrency: value),
                  )
                : null,
          ),
          SwitchTile(
            title: '按站源分类保存',
            subtitle: admin ? '新任务放入各站源的子目录，已有下载继续使用原位置' : adminOnly,
            value: settings?.downloadBySource ?? false,
            onChanged: editable
                ? (value) => _saveResource(
                    context,
                    settings.copyWith(downloadBySource: value),
                  )
                : null,
          ),
        ],
      ),
      if (Platform.isAndroid)
        SettingsCard(
          children: [
            SwitchTile(
              title: '下载完成后自动导出',
              subtitle: canDownload
                  ? '导出到 Movies/剧名/，相册和文件管理器可见，卸载后保留'
                  : _noDownload,
              value: store.autoExport,
              onChanged: canDownload
                  ? (value) => _setAutoExport(context, value)
                  : null,
            ),
            SwitchTile(
              title: '自动导出后删除 App 内副本',
              subtitle: canDownload ? '删除后 App 内不能再离线播放' : _noDownload,
              value: store.deleteAfterAutoExport,
              onChanged: canDownload
                  ? (value) => saveSetting(
                      context,
                      () => store.setDeleteAfterAutoExport(value),
                    )
                  : null,
            ),
            SwitchTile(
              title: '手动导出后删除 App 内副本',
              subtitle: canDownload ? '在已下载剧页「编辑」里点「导出」后删除' : _noDownload,
              value: store.deleteAfterManualExport,
              onChanged: canDownload
                  ? (value) => saveSetting(
                      context,
                      () => store.setDeleteAfterManualExport(value),
                    )
                  : null,
            ),
          ],
        ),
      if (Platform.isIOS) const _Note('iOS 下载和媒体处理需要保持应用在前台；切到后台会暂停，回到前台后可继续。'),
    ];
  }

  Future<void> _setAutoExport(BuildContext context, bool value) =>
      saveSetting(context, () async {
        if (value && !await AppDevice.requestVideoExport()) {
          throw AppFailure('未获得存储权限，无法自动导出');
        }
        await store.setAutoExport(value);
      });

  List<Widget> _storage() => [
    if (!store.canDownload) const _Note(_noDownload),
    StorageView(store: store),
  ];

  List<Widget> _proxy(BuildContext context) {
    final admin = store.profile.admin;
    final settings = editor.settings;
    final editable = settings != null && !editor.saving;
    final mode = settings?.proxyMode;
    return [
      if (settings != null && settings.warning.isNotEmpty)
        _Note(settings.warning),
      SettingsCard(
        children: [
          ?_editorError(),
          ValueTile<String>(
            title: '连接方式',
            subtitle: !admin
                ? adminOnly
                : switch (mode) {
                    'auto' when settings!.systemProxyStatus.isNotEmpty =>
                      settings.systemProxyStatus,
                    'auto' => '使用系统静态代理；未配置时使用环境变量或直连',
                    _ => null,
                  },
            options: _proxyModes,
            value: mode,
            onChanged: editable
                ? (value) => value == 'manual'
                      ? _editProxy(context, settings)
                      : _saveResource(
                          context,
                          settings.copyWith(proxyMode: value),
                        )
                : null,
          ),
          if (mode == 'manual')
            SettingsTile(
              title: '代理地址',
              subtitle: '支持 HTTP、HTTPS、SOCKS5；仅保存在本机，不进入配置备份',
              value: settings!.proxyUrl.isEmpty ? '未设置' : '已设置',
              enabled: editable,
              onTap: () => _editProxy(context, settings),
            ),
        ],
      ),
      if (settings != null) ..._sourceProxies(context, settings, editable),
    ];
  }

  List<Widget> _sourceProxies(
    BuildContext context,
    ResourceSettings settings,
    bool editable,
  ) {
    final groups = <String, String>{
      for (final site in SourceSite.allValues) site.groupId: site.groupName,
    };
    if (groups.isEmpty) return const [];
    return [
      const _Note('站源单独设置后，该站源的请求、播放与下载优先使用这里的方式'),
      SettingsCard(
        children: [
          for (final MapEntry(key: group, value: name) in groups.entries) ...[
            ValueTile<String>(
              title: name,
              options: _sourceProxyModes,
              value: settings.sourceProxies[group]?.mode ?? 'follow',
              onChanged: editable
                  ? (value) => switch (value) {
                      'manual' => _editSourceProxy(context, settings, group),
                      'follow' => _saveResource(
                        context,
                        settings.withSourceProxy(group, null),
                      ),
                      _ => _saveResource(
                        context,
                        settings.withSourceProxy(group, SourceProxy(value)),
                      ),
                    }
                  : null,
            ),
            if (settings.sourceProxies[group]?.mode == 'manual')
              SettingsTile(
                title: '$name · 代理地址',
                value: '已设置',
                enabled: editable,
                onTap: () => _editSourceProxy(context, settings, group),
              ),
          ],
        ],
      ),
    ];
  }

  Future<void> _editSourceProxy(
    BuildContext context,
    ResourceSettings settings,
    String group,
  ) async {
    final address = await showDialog<String>(
      context: context,
      builder: (_) =>
          _ProxyDialog(initial: settings.sourceProxies[group]?.url ?? ''),
    );
    if (address == null || !context.mounted) return;
    await _saveResource(
      context,
      settings.withSourceProxy(group, SourceProxy('manual', address)),
    );
  }

  Future<void> _editProxy(
    BuildContext context,
    ResourceSettings settings,
  ) async {
    final address = await showDialog<String>(
      context: context,
      builder: (_) => _ProxyDialog(initial: settings.proxyUrl),
    );
    if (address == null || !context.mounted) return;
    await _saveResource(
      context,
      settings.copyWith(proxyMode: 'manual', proxyUrl: address),
    );
  }

  List<Widget> _backup(BuildContext context) => [
    SettingsCard(
      children: [
        SettingsTile(
          title: 'WebDAV 备份与恢复',
          subtitle: '通过 WebDAV 将配置备份到坚果云等网盘',
          onTap: () =>
              open('WebDAV 备份与恢复', (context) => WebDavView(store: store)),
        ),
      ],
    ),
    _BackupCard(store: store),
  ];

  List<Widget> _diagnostics() => [
    SettingsCard(
      children: [
        SettingsTile(
          title: '播放调试日记',
          subtitle: '查看并复制应用运行与播放器的详细事件日志',
          onTap: () => open('播放调试日记', (_) => const DiaryView()),
        ),
        SettingsTile(
          title: '崩溃记录',
          subtitle: '查看应用闪退时自动记录的异常信息',
          onTap: () => open('崩溃记录', (_) => const CrashView()),
        ),
        SettingsTile(
          title: '模块调试',
          subtitle: '分步测试站源模块的分类、搜索、详情与取流',
          onTap: () => open('模块调试', (_) => const ModuleDebugPage()),
        ),
      ],
    ),
  ];
}

class _BackupCard extends StatefulWidget {
  const _BackupCard({required this.store});
  final LocalStore store;

  @override
  State<_BackupCard> createState() => _BackupCardState();
}

class _BackupCardState extends State<_BackupCard> {
  var _busy = false;

  Future<void> _run(Future<String?> Function() task) async {
    setState(() => _busy = true);
    String? message;
    try {
      message = await task();
    } catch (failure) {
      message = '$failure';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (message != null && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final admin = widget.store.profile.admin;
    return SettingsCard(
      children: [
        SettingsTile(
          title: '导出备份',
          subtitle: admin ? '包含本地用户、追剧、观看记录、设置、站源开关和已安装模块，不含视频文件' : adminOnly,
          enabled: admin && !_busy,
          onTap: () => _run(() => exportBackupFile(context, widget.store)),
        ),
        SettingsTile(
          title: '恢复备份',
          subtitle: admin
              ? '替换本机的用户、追剧、观看记录、设置和站源开关，已下载视频保留，完成后可安装备份里的模块'
              : adminOnly,
          enabled: admin && !_busy,
          onTap: () => _run(() => restoreBackupFile(context, widget.store)),
        ),
      ],
    );
  }
}

class _RenderingTile extends StatefulWidget {
  const _RenderingTile();

  @override
  State<_RenderingTile> createState() => _RenderingTileState();
}

class _RenderingTileState extends State<_RenderingTile> {
  bool? _compatible;

  @override
  void initState() {
    super.initState();
    AppDevice.compatibleRendering().then((value) {
      if (mounted) setState(() => _compatible = value);
    });
  }

  Future<void> _switch(bool enabled) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(enabled ? '开启兼容渲染模式？' : '关闭兼容渲染模式？'),
        content: const Text('需要重启应用才能生效，正在进行的下载会中断。'),
        actions: [
          FocusRing(
            radius: 20,
            child: TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('取消'),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('立即重启'),
            ),
          ),
        ],
      ),
    );
    if (accepted != true || !mounted) return;
    if (!await AppDevice.setCompatibleRendering(enabled) && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('兼容渲染模式未能保存，请重试')));
    }
  }

  @override
  Widget build(BuildContext context) => SwitchTile(
    title: '兼容渲染模式',
    subtitle: '改用 Skia 渲染（关闭 Impeller），用于换了解码方式仍没有画面的设备',
    value: _compatible ?? false,
    onChanged: _compatible == null ? null : _switch,
  );
}

class _Note extends StatelessWidget {
  const _Note(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Text(
      text,
      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );
}

class _ProxyDialog extends StatefulWidget {
  const _ProxyDialog({required this.initial});
  final String initial;

  @override
  State<_ProxyDialog> createState() => _ProxyDialogState();
}

class _ProxyDialogState extends State<_ProxyDialog> {
  late final _address = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  void _submit() {
    final address = _address.text.trim();
    if (address.isNotEmpty) Navigator.pop(context, address);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('代理地址'),
    content: SizedBox(
      width: math.min(420.0, MediaQuery.sizeOf(context).width - 48),
      child: FormTextField(
        controller: _address,
        autofocus: true,
        url: true,
        onSubmitted: (_) => _submit(),
        decoration: const InputDecoration(
          hintText: 'http://127.0.0.1:7890',
          helperText: '支持 HTTP、HTTPS、SOCKS5',
        ),
      ),
    ),
    actions: [
      FocusRing(
        radius: 20,
        child: TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
      ),
      FocusRing(
        radius: 20,
        child: FilledButton(onPressed: _submit, child: const Text('保存')),
      ),
    ],
  );
}

/// 双击快进/快退的秒数选择。
class _SeekStepTile extends StatelessWidget {
  const _SeekStepTile({required this.value, required this.onSelected});
  final int value;
  final ValueChanged<int> onSelected;

  Future<void> _pick(BuildContext context) async {
    final selected = await showChoicePanel<int>(
      context: context,
      title: '快进/快退时长',
      options: [
        for (final step in seekStepOptions) ChoiceOption(step, '$step 秒'),
      ],
      selected: value,
      grid: ChoiceGrid.categories,
    );
    if (selected != null && selected != value) onSelected(selected);
  }

  @override
  Widget build(BuildContext context) => SettingsTile(
    title: '快进/快退时长',
    subtitle: '双击左右两侧时跳转的秒数',
    value: '$value 秒',
    onTap: () => _pick(context),
  );
}

/// 横向滑动一整屏对应的快进跨度。
class _SwipeSeekSpanTile extends StatelessWidget {
  const _SwipeSeekSpanTile({required this.value, required this.onSelected});
  final int value;
  final ValueChanged<int> onSelected;

  Future<void> _pick(BuildContext context) async {
    final selected = await showChoicePanel<int>(
      context: context,
      title: '滑动快进跨度',
      options: [
        for (final span in swipeSeekSpans)
          ChoiceOption(span, swipeSeekSpanLabel(span)),
      ],
      selected: value,
      grid: ChoiceGrid.categories,
    );
    if (selected != null && selected != value) onSelected(selected);
  }

  @override
  Widget build(BuildContext context) => SettingsTile(
    title: '滑动快进跨度',
    subtitle: '横向滑过一整屏对应的时间，越大滑得越快',
    value: swipeSeekSpanLabel(value),
    onTap: () => _pick(context),
  );
}
