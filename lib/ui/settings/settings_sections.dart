import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../app_device.dart';
import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../download_preferences.dart';
import '../../local_store.dart';
import '../../media_controls.dart';
import '../../mini_edge_snap.dart';
import '../../models.dart';
import '../../native_messages.dart';
import '../../platform_capabilities.dart';
import '../../playback_preferences.dart';
import '../../resource_settings.dart';
import '../../resource_settings_editor.dart';
import '../../window_on_top.dart';
import '../app_scope.dart';
import '../modules/module_debug.dart';
import '../player/danmaku_settings.dart';
import '../player/playback_speed_slider.dart';
import '../terms_page.dart';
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
import 'player_bindings_settings.dart';
import 'proxy_options.dart';
import 'settings_rows.dart';
import 'source_proxy_panel.dart';
import 'storage_view.dart';
import 'webdav_card.dart';

enum SettingsGroup {
  appearance('外观', Icons.palette_outlined),
  playback('播放', Icons.play_arrow_rounded),
  bindings('控制', Icons.keyboard_outlined),
  danmaku('弹幕', Icons.subtitles_outlined),
  slacking('摸鱼', Icons.set_meal_outlined),
  download('下载', Icons.download_rounded),
  storage('存储', Icons.folder_outlined),
  backup('备份', Icons.backup_outlined),
  proxy('代理', Icons.language_rounded),
  users('用户', Icons.manage_accounts_outlined),
  diagnostics('诊断', Icons.receipt_long_outlined),
  disclaimer('免责声明', Icons.policy_outlined);

  const SettingsGroup(this._label, this.icon);
  final String _label;
  String get label => tr(_label);
  final IconData icon;

  bool visibleFor({required bool television}) => switch (this) {
    bindings => desktopPlatform && !television,
    slacking => Platform.isWindows || Platform.isMacOS,
    _ => true,
  };
}

typedef OpenSubpage = void Function(String title, WidgetBuilder body);

String get adminOnly => tr('需要管理员');
String get _noDownload => tr('当前用户没有下载权限');
const _counts = {1: '1', 2: '2', 3: '3', 4: '4', 5: '5', 6: '6'};
Map<int, String> get _downloadSpeedLimits => {
  0: tr('不限'),
  1: '1 MB/s',
  2: '2 MB/s',
  5: '5 MB/s',
  10: '10 MB/s',
};
Map<AndroidPlayerEngine, String> get _androidEngines => {
  AndroidPlayerEngine.exoplayer: tr('ExoPlayer（默认）'),
  AndroidPlayerEngine.mpv: tr('mpv（兼容）'),
};
Map<TelevisionDecoder, String> get _exoDecoders => {
  TelevisionDecoder.optimized: tr('默认（硬解优先）'),
  TelevisionDecoder.software: tr('软解（兼容）'),
};
Map<TelevisionDecoder, String> get _decoders => {
  TelevisionDecoder.optimized: tr('默认'),
  TelevisionDecoder.hardware: tr('硬解（兼容）'),
  TelevisionDecoder.software: tr('软解（兼容）'),
};
Map<TelevisionDecoder, String> get _iosDecoders => {
  ..._decoders,
  TelevisionDecoder.hardwareDirect: tr('硬解（直通）'),
};
Map<TelevisionDecoder, String> get _androidDecoders => _iosDecoders;

class SettingsSection extends StatelessWidget {
  const SettingsSection({
    super.key,
    required this.group,
    required this.store,
    required this.editor,
    required this.open,
    this.targetKeys = const {},
  });
  final SettingsGroup group;
  final LocalStore store;
  final ResourceSettingsEditor editor;
  final OpenSubpage open;
  final Map<String, GlobalKey> targetKeys;

  GlobalKey? _key(String id) => targetKeys[id];

  Future<void> _saveResource(BuildContext context, ResourceSettings settings) =>
      saveSetting(context, () => editor.save(settings));

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([store, editor]),
    builder: (context, _) {
      if (group == SettingsGroup.appearance) {
        return AppearanceSettings(store: store, targetKeys: targetKeys);
      }
      if (group == SettingsGroup.proxy) {
        return SourceProxyPanel(
          editor: editor,
          header: _proxy(context),
          toolbarKey: _key('proxy.sources'),
        );
      }
      return Column(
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
          SettingsGroup.users => [UsersView(store: store, open: open)],
          SettingsGroup.diagnostics => _diagnostics(),
          SettingsGroup.disclaimer => [const DisclaimerView()],
          _ => const [],
        },
      );
    },
  );

  Widget? _editorError() => switch (editor.error) {
    final error? => SettingsTile(
      title: tr('无法读取网络与下载设置'),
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
            title: tr('显示弹幕'),
            subtitle: tr('与播放页的弹幕开关同步'),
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
    final modes = VideoEnhancement.options(
      exo:
          Platform.isAndroid &&
          preferences.androidEngine == AndroidPlayerEngine.exoplayer,
    );
    final liveModes = VideoEnhancement.options(exo: false);
    final television = AppScope.of(context).television;
    final admin = store.profile.admin;
    final settings = editor.settings;
    final editable = settings != null && !editor.saving;
    void savePreferences(PlaybackPreferences next) =>
        saveSetting(context, () => store.setPlaybackPreferences(next));
    return [
      SettingsCard(
        children: [
          if (television)
            ValueTile<double>(
              key: _key('playback.speed'),
              title: tr('默认倍速'),
              centerOptions: true,
              subtitle: tr('与播放器内设置同步'),
              options: {
                for (final speed in playbackSpeedOptions(preferences.speed))
                  speed: '${speed}x',
              },
              value: preferences.speed,
              onChanged: (speed) =>
                  savePreferences(preferences.copyWith(speed: speed)),
            )
          else
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: PlaybackSpeedSlider(
                key: _key('playback.speed'),
                title: tr('默认倍速'),
                speed: preferences.speed,
                onCommit: (speed) => saveSetting(
                  context,
                  () => store.setPlaybackPreferences(
                    store.playbackPreferences.copyWith(speed: speed),
                  ),
                ),
              ),
            ),
          ValueTile<double>(
            title: tr('长按倍速'),
            centerOptions: true,
            subtitle: tr('按住画面或方向键时临时使用的倍速'),
            options: {for (final speed in boostSpeeds) speed: '${speed}x'},
            value: preferences.boostSpeed,
            onChanged: (speed) =>
                savePreferences(preferences.copyWith(boostSpeed: speed)),
          ),
          ValueTile<VideoFit>(
            title: tr('默认画面比例'),
            centerOptions: true,
            subtitle: tr('播放器内仍可随时切换'),
            options: {for (final fit in VideoFit.values) fit: fit.label},
            value: preferences.videoFit,
            onChanged: (fit) =>
                savePreferences(preferences.copyWith(videoFit: fit)),
          ),
          if (VideoEnhancement.supported) ...[
            ValueTile<VideoEnhancement>(
              key: _key('playback.enhancement'),
              title: tr('画质增强'),
              centerOptions: true,
              subtitle: Platform.isAndroid
                  ? tr('点播放大时生效，软解与 mpv 硬解直通不启用')
                  : Platform.isWindows
                  ? tr('点播放大时生效，RTX 超分需在 NVIDIA 设置中开启')
                  : tr('仅在点播放大时生效，持续掉帧时自动降级'),
              options: {for (final mode in modes) mode: mode.label},
              value: preferences.videoEnhancement.forOptions(modes),
              onChanged: (mode) =>
                  savePreferences(preferences.copyWith(videoEnhancement: mode)),
            ),
            ValueTile<VideoEnhancement>(
              key: _key('playback.liveEnhancement'),
              title: tr('直播画质增强'),
              centerOptions: true,
              subtitle: tr('仅影响直播画面，智能模式使用轻量增强，持续掉帧时自动降级'),
              options: {for (final mode in liveModes) mode: mode.label},
              value: preferences.liveVideoEnhancement.forOptions(liveModes),
              onChanged: (mode) => savePreferences(
                preferences.copyWith(liveVideoEnhancement: mode),
              ),
            ),
          ],
          ValueTile<int>(
            key: _key('playback.quality'),
            title: tr('默认清晰度'),
            centerOptions: true,
            subtitle: tr('指定清晰度不可用时，使用源站可用画质'),
            options: {
              for (final quality in {
                ...DownloadPreferences.qualities,
                preferences.quality,
              }.toList()..sort((a, b) => b - a))
                quality: quality == 0 ? tr('自动（优先高清）') : '${quality}P',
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
            title: tr('进度条缩略图'),
            subtitle: tr('拖动进度条时在气泡中显示当前画面预览'),
            value: preferences.thumbnailPreview,
            onChanged: (value) =>
                savePreferences(preferences.copyWith(thumbnailPreview: value)),
          ),
          if (store.canDownload)
            SwitchTile(
              title: tr('边下边播'),
              subtitle: tr('播放时完整缓存本集，退出时可保存或继续后台下载'),
              value: preferences.downloadWhilePlaying,
              onChanged: (value) => savePreferences(
                preferences.copyWith(downloadWhilePlaying: value),
              ),
            ),
          ValueTile<EqualizerPreset>(
            title: tr('均衡器预设'),
            subtitle: tr('纯音频播放页生效'),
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
          if (Platform.isAndroid)
            ValueTile<AndroidPlayerEngine>(
              title: tr('播放内核'),
              subtitle: tr(
                'ExoPlayer 占用更低、支持单实例无感连播；播放失败会自动改用 mpv，也可手动切换，下次打开视频时生效',
              ),
              options: _androidEngines,
              value: preferences.androidEngine,
              onChanged: (value) =>
                  savePreferences(preferences.copyWith(androidEngine: value)),
            ),
          ValueTile<TelevisionDecoder>(
            key: _key('playback.decoder'),
            title: tr('解码方式'),
            subtitle: Platform.isIOS
                ? tr('默认和硬解直通支持画中画，遇到播放问题可切换兼容模式。下次打开视频时生效')
                : Platform.isAndroid &&
                      preferences.androidEngine == AndroidPlayerEngine.exoplayer
                ? tr('硬解失败会自动回退系统软解，画面异常时可手动切换软解。下次打开视频时生效')
                : tr('有声音没画面或卡顿时可换兼容方式，下次打开视频时生效'),
            options: Platform.isAndroid
                ? (preferences.androidEngine == AndroidPlayerEngine.exoplayer
                      ? _exoDecoders
                      : _androidDecoders)
                : Platform.isIOS
                ? _iosDecoders
                : _decoders,
            value:
                Platform.isAndroid &&
                    preferences.androidEngine ==
                        AndroidPlayerEngine.exoplayer &&
                    preferences.televisionDecoder != TelevisionDecoder.software
                ? TelevisionDecoder.optimized
                : preferences.televisionDecoder,
            onChanged: (decoder) => savePreferences(
              preferences.copyWith(televisionDecoder: decoder),
            ),
          ),
          if (Platform.isAndroid) ...[
            _RenderingTile(key: _key('playback.rendering')),
            SwitchTile(
              key: _key('playback.frameRefresh'),
              title: tr('持续刷新界面'),
              subtitle: tr('部分车机点击或滑动后画面不更新时可开启，可能增加功耗'),
              value: store.frameKeepAlive,
              onChanged: (value) =>
                  saveSetting(context, () => store.setFrameKeepAlive(value)),
            ),
          ],
          ValueTile<int>(
            title: tr('预缓存时长'),
            subtitle: tr('在线播放的前向缓存目标，实际时长受码率、网络和内存限制。重新打开播放器后生效'),
            options: {
              60: tr('1 分钟'),
              120: tr('2 分钟'),
              180: tr('3 分钟'),
              300: tr('5 分钟'),
              600: tr('10 分钟'),
              900: tr('15 分钟'),
              1200: tr('20 分钟'),
              1800: tr('30 分钟'),
            },
            value: preferences.cacheSeconds,
            onChanged: (seconds) =>
                savePreferences(preferences.copyWith(cacheSeconds: seconds)),
          ),
          SwitchTile(
            key: _key('playback.preopen'),
            title: tr('预开下一集'),
            subtitle: tr('提前打开下一集的播放器，切集无需等待'),
            value: preferences.preopens(television: television),
            onChanged: (value) =>
                savePreferences(preferences.copyWith(preopen: value)),
          ),
          SwitchTile(
            key: _key('playback.preload'),
            title: tr('预加载下一集'),
            subtitle: preferences.preopens(television: television)
                ? tr('当前集缓存达标后，按预缓存时长提前缓存下一集')
                : tr('开启「预开下一集」后可用'),
            value:
                preferences.preopens(television: television) &&
                preferences.preloadNextEpisode,
            onChanged: preferences.preopens(television: television)
                ? (value) => savePreferences(
                    preferences.copyWith(preloadNextEpisode: value),
                  )
                : null,
          ),
          ?_editorError(),
          SwitchTile(
            title: tr('过滤 HLS 插播广告'),
            subtitle: admin
                ? tr('播放和下载时跳过 m3u8 中的插播广告切片；如个别视频缺段可关闭，下次打开或新建下载时生效')
                : adminOnly,
            value: settings?.filterHlsAds ?? true,
            onChanged: editable
                ? (value) => _saveResource(
                    context,
                    settings.copyWith(filterHlsAds: value),
                  )
                : null,
          ),
          SwitchTile(
            key: _key('playback.autoAdvance'),
            title: tr('播完自动下一集'),
            subtitle: tr('关闭后播完停在当前集'),
            value: preferences.autoAdvance,
            onChanged: (value) =>
                savePreferences(preferences.copyWith(autoAdvance: value)),
          ),
          SwitchTile(
            title: tr('播完后显示推荐内容'),
            subtitle: tr('从发现进入的作品播完最后一集后，随机推荐原分类的其他作品'),
            value: preferences.recommendOnDiscoveryCompletion,
            onChanged: (value) => saveSetting(
              context,
              () => store.setDiscoveryCompletionPreferences(recommend: value),
            ),
          ),
          SwitchTile(
            title: tr('播完后自动返回发现页'),
            subtitle: tr('从发现进入的作品播完最后一集后，自动返回原分类'),
            value: preferences.returnToDiscoveryOnCompletion,
            onChanged: (value) => saveSetting(
              context,
              () => store.setDiscoveryCompletionPreferences(
                returnAutomatically: value,
              ),
            ),
          ),
          SwitchTile(
            key: _key('playback.autoFollow'),
            title: tr('自动追剧'),
            subtitle: tr('达到完播集数或单集观看时长后自动加入追剧'),
            value: preferences.autoFollow,
            onChanged: (value) => savePreferences(
              store.playbackPreferences.copyWith(autoFollow: value),
            ),
          ),
          if (preferences.autoFollow) ...[
            _WatchThresholdTile(
              title: tr('自动追剧完播集数'),
              value: preferences.autoFollowEpisodes,
              label: tr('{0} 集', [preferences.autoFollowEpisodes]),
              minimum: 0,
              maximum: maxAutoFollowEpisodes,
              onSelected: (value) => savePreferences(
                store.playbackPreferences.copyWith(autoFollowEpisodes: value),
              ),
            ),
            _WatchThresholdTile(
              title: tr('自动追剧单集观看时长'),
              value: preferences.autoFollowSeconds,
              label: tr('{0} 秒', [preferences.autoFollowSeconds]),
              minimum: 0,
              maximum: maxWatchThresholdSeconds,
              onSelected: (value) => savePreferences(
                store.playbackPreferences.copyWith(autoFollowSeconds: value),
              ),
            ),
          ],
          SwitchTile(
            title: tr('未达观看时长不保存历史'),
            subtitle: tr('短暂试看时不写入历史，已有的观看记录保持不变'),
            value: preferences.limitWatchHistory,
            onChanged: (value) => savePreferences(
              store.playbackPreferences.copyWith(limitWatchHistory: value),
            ),
          ),
          if (preferences.limitWatchHistory)
            _WatchThresholdTile(
              title: tr('保存历史所需观看时长'),
              value: preferences.minimumWatchHistorySeconds,
              label: tr('{0} 秒', [preferences.minimumWatchHistorySeconds]),
              minimum: 1,
              maximum: maxWatchThresholdSeconds,
              onSelected: (value) => savePreferences(
                store.playbackPreferences.copyWith(
                  minimumWatchHistorySeconds: value,
                ),
              ),
            ),
          SwitchTile(
            title: tr('无痕浏览'),
            subtitle: tr('不保存观看记录和搜索记录，关闭后恢复'),
            value: preferences.incognito,
            onChanged: (value) => savePreferences(
              store.playbackPreferences.copyWith(incognito: value),
            ),
          ),
          SwitchTile(
            title: tr('看完后清除观看记录'),
            subtitle: tr('播完最后一集后从观看记录中移除，追剧不受影响'),
            value: preferences.clearHistoryOnFinished,
            onChanged: (value) => savePreferences(
              store.playbackPreferences.copyWith(clearHistoryOnFinished: value),
            ),
          ),
          SwitchTile(
            key: _key('playback.route'),
            title: tr('播放失败自动换线路'),
            subtitle: tr('这条线路播不出来时，自动换到下一条线路的同集重试'),
            value: preferences.autoSwitchRoute,
            onChanged: (value) =>
                savePreferences(preferences.copyWith(autoSwitchRoute: value)),
          ),
          if (!television)
            SwitchTile(
              key: _key('playback.landscape'),
              title: tr('横屏视频默认横屏播放'),
              subtitle: preferences.portraitStyleForWide
                  ? tr('需先关闭下方的「横屏视频也使用竖屏样式」')
                  : tr('横屏视频一进入播放就自动切到横屏'),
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
            title: tr('横屏视频也使用竖屏样式'),
            subtitle: preferences.autoLandscapeForWide
                ? tr('需先关闭上方的「横屏视频默认横屏播放」')
                : Platform.isAndroid || Platform.isIOS
                ? tr('竖屏观看横屏视频时画面居中，上下滑动切集，点选集右边的按钮进入全屏')
                : tr('窗口竖长时横屏视频画面居中，滚轮切集，点选集右边的按钮进入全屏'),
            value: preferences.portraitStyleForWide,
            onChanged: preferences.autoLandscapeForWide
                ? null
                : (value) => savePreferences(
                    preferences.copyWith(portraitStyleForWide: value),
                  ),
          ),
          if (!television)
            SwitchTile(
              title: tr('点开剧集直接播放'),
              subtitle: tr('跳过详情页直接进入播放，返回时回到列表'),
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
              title: tr('双击快退/快进'),
              subtitle: tr('左侧 1/4 双击快退，右侧 1/4 双击快进，关闭时均为暂停'),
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
              title: tr('滑动快进震动'),
              subtitle: tr('横向拖动快进时按刻度轻震，越滑越快越密'),
              value: preferences.swipeSeekHaptic,
              onChanged: (value) =>
                  savePreferences(preferences.copyWith(swipeSeekHaptic: value)),
            ),
            SwitchTile(
              title: tr('拖动进度条震动'),
              subtitle: tr('拖动进度条调节进度时按刻度轻震'),
              value: preferences.seekDragHaptic,
              onChanged: (value) =>
                  savePreferences(preferences.copyWith(seekDragHaptic: value)),
            ),
            SwitchTile(
              key: _key('playback.gesture'),
              title: tr('滑动调节亮度/音量'),
              subtitle: tr('左侧上下滑动调整亮度，右侧调整音量；竖屏在中间上下滑动切集'),
              value: preferences.swipeLevels,
              onChanged: (value) =>
                  savePreferences(preferences.copyWith(swipeLevels: value)),
            ),
            SwitchTile(
              title: tr('上下滑动切换剧集'),
              subtitle: preferences.swipeLevels
                  ? tr('需先关闭滑动调节亮度/音量')
                  : tr('横屏全屏时上滑播放下一集，下滑播放上一集'),
              value: preferences.swipeEpisodes,
              onChanged: preferences.swipeLevels
                  ? null
                  : (value) => savePreferences(
                      preferences.copyWith(swipeEpisodes: value),
                    ),
            ),
            SwitchTile(
              title: tr('竖屏自动隐藏播控'),
              subtitle: tr('竖屏播放几秒后隐藏标题、进度条和选集，单击暂停时重新显示'),
              value: preferences.autoHideControls,
              onChanged: (value) => savePreferences(
                preferences.copyWith(autoHideControls: value),
              ),
            ),
            SwitchTile(
              title: tr('状态栏跟随播控隐藏'),
              subtitle: preferences.autoHideControls
                  ? tr('播控隐藏时一起收起系统状态栏和导航栏')
                  : tr('需先打开竖屏自动隐藏播控'),
              value: preferences.hideSystemBars,
              onChanged: preferences.autoHideControls
                  ? (value) => savePreferences(
                      preferences.copyWith(hideSystemBars: value),
                    )
                  : null,
            ),
            SwitchTile(
              title: tr('横屏底部进度线'),
              subtitle: tr('横屏全屏播控隐藏后，在画面底边保留一条细进度线'),
              value: preferences.progressLine,
              onChanged: (value) =>
                  savePreferences(preferences.copyWith(progressLine: value)),
            ),
          ],
        ),
      SettingsCard(
        children: [
          SwitchTile(
            title: tr('全屏显示时间'),
            subtitle: tr('全屏播放时在画面顶部显示当前时间'),
            value: preferences.showClock,
            onChanged: (value) =>
                savePreferences(preferences.copyWith(showClock: value)),
          ),
          SwitchTile(
            title: tr('全屏显示网速'),
            subtitle: tr('全屏播放时在画面顶部显示当前下载速度'),
            value: preferences.showNetworkSpeed,
            onChanged: (value) =>
                savePreferences(preferences.copyWith(showNetworkSpeed: value)),
          ),
        ],
      ),
      if (MediaControls.backgroundToggleSupported || !television)
        SettingsCard(
          children: [
            if (MediaControls.backgroundToggleSupported)
              SwitchTile(
                key: _key('playback.background'),
                title: tr('后台播放'),
                subtitle: Platform.isAndroid || Platform.isIOS
                    ? tr('离开应用或锁屏后继续播放，可在通知栏、锁屏和耳机上控制')
                    : tr('最小化后继续播放，可用键盘媒体键和系统媒体控件控制'),
                value: preferences.backgroundPlayback,
                onChanged: (value) => savePreferences(
                  preferences.copyWith(backgroundPlayback: value),
                ),
              ),
            if (!television)
              SwitchTile(
                title: tr('退出播放页后继续播放'),
                subtitle: tr('播放中返回主界面时保持音频播放，在底部显示控制条'),
                value: preferences.keepPlayingOnExit,
                onChanged: (value) => savePreferences(
                  preferences.copyWith(keepPlayingOnExit: value),
                ),
              ),
          ],
        ),
      if ((Platform.isAndroid || Platform.isIOS) && !television)
        SettingsCard(
          children: [
            SwitchTile(
              key: _key('playback.pictureInPicture'),
              title: tr('离开应用时自动小窗'),
              subtitle: tr('播放中回到桌面时自动进入画中画'),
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
                key: _key('playback.alwaysOnTop'),
                title: tr('窗口置顶'),
                subtitle: tr('窗口始终显示在其他窗口上方，重启应用后仍然生效'),
                value: enabled,
                onChanged: (value) =>
                    saveSetting(context, () => setWindowOnTop(value)),
              ),
            ),
            if (Platform.isWindows)
              ValueListenableBuilder(
                valueListenable: miniWindowOnTop,
                builder: (context, enabled, _) => SwitchTile(
                  title: tr('小窗置顶'),
                  subtitle: tr('进入小窗播放时自动置顶窗口，关闭后小窗不再强制置顶'),
                  value: enabled,
                  onChanged: (value) =>
                      saveSetting(context, () => setMiniWindowOnTop(value)),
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
              title: tr('小窗贴边隐藏'),
              subtitle: tr('小窗拖到屏幕边缘时自动收起，鼠标移到边缘展开'),
              value: enabled,
              onChanged: (value) =>
                  saveSetting(context, () => setMiniEdgeSnap(value)),
            ),
          ),
        if (Platform.isWindows)
          ListenableBuilder(
            listenable: Listenable.merge([miniEdgeSnap, miniEdgePause]),
            builder: (context, _) => SwitchTile(
              title: tr('贴边自动暂停'),
              subtitle: tr('小窗贴边收起时暂停播放，展开后继续'),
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
            key: _key('download.quality'),
            title: tr('默认画质'),
            subtitle: canDownload ? tr('指定画质不可用时，使用源站可用画质') : _noDownload,
            options: {
              for (final quality in DownloadPreferences.qualities)
                quality: quality == 0 ? tr('自动（优先高清）') : '${quality}P',
            },
            value: preferences.quality,
            onChanged: canDownload
                ? (quality) =>
                      savePreferences(preferences.copyWith(quality: quality))
                : null,
          ),
          SwitchTile(
            key: _key('download.vip'),
            title: tr('默认包含 VIP 集'),
            subtitle: canDownload
                ? tr('VIP 集可能仅提供试看内容，下载前仍可调整选择')
                : _noDownload,
            value: preferences.includeVip,
            onChanged: canDownload
                ? (value) =>
                      savePreferences(preferences.copyWith(includeVip: value))
                : null,
          ),
          SwitchTile(
            key: _key('download.followUpdates'),
            title: tr('自动下载追更新集'),
            subtitle: tr('发现新集后加入队列。优先级依次为边下边播、手动下载、追剧自动下载'),
            value: preferences.followUpdates,
            onChanged: canDownload
                ? (value) => savePreferences(
                    preferences.copyWith(followUpdates: value),
                  )
                : null,
          ),
          if (supportsAutoDownloadDeviceConditions)
            SwitchTile(
              key: _key('download.wifiOnly'),
              title: tr('自动下载仅限 Wi-Fi'),
              subtitle: tr('适用于追更新集和边播边下，条件不满足时等待'),
              value: preferences.wifiOnly,
              onChanged: canDownload
                  ? (value) =>
                        savePreferences(preferences.copyWith(wifiOnly: value))
                  : null,
            ),
          ValueTile<AutoDownloadWindow>(
            key: _key('download.schedule'),
            title: tr('自动下载时段'),
            options: {
              AutoDownloadWindow.anytime: tr('不限时段'),
              AutoDownloadWindow.night: tr('夜间（23:00–07:00）'),
              if (supportsAutoDownloadDeviceConditions) ...{
                AutoDownloadWindow.charging: tr('充电时'),
                AutoDownloadWindow.nightOrCharging: tr('夜间或充电时'),
              },
            },
            value: preferences.window,
            onChanged: canDownload
                ? (value) =>
                      savePreferences(preferences.copyWith(window: value))
                : null,
          ),
          SwitchTile(
            key: _key('download.danmaku'),
            title: tr('下载时同时缓存弹幕'),
            subtitle: canDownload
                ? tr('支持弹幕的站源在视频下载完成后自动缓存弹幕，离线播放时优先使用')
                : _noDownload,
            value: preferences.downloadDanmaku,
            onChanged: canDownload
                ? (value) => savePreferences(
                    preferences.copyWith(downloadDanmaku: value),
                  )
                : null,
          ),
        ],
      ),
      SettingsCard(
        children: [
          ?_editorError(),
          ValueTile<int>(
            key: _key('download.concurrency'),
            title: tr('同时下载数量'),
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
          ValueTile<int>(
            key: _key('download.speedLimit'),
            title: tr('下载限速'),
            subtitle: admin ? tr('0 为不限速，所有下载任务共用') : adminOnly,
            options: _downloadSpeedLimits,
            value: settings?.downloadSpeedLimit,
            onChanged: editable
                ? (value) => _saveResource(
                    context,
                    settings.copyWith(downloadSpeedLimit: value),
                  )
                : null,
          ),
          SwitchTile(
            key: _key('download.bySource'),
            title: tr('按站源分类保存'),
            subtitle: admin ? tr('新任务放入各站源的子目录，已有下载继续使用原位置') : adminOnly,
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
      if (PlatformCapabilities.directoryExport)
        SettingsCard(
          children: [
            SwitchTile(
              key: _key('download.autoExport'),
              title: tr('下载完成后自动导出'),
              subtitle: canDownload
                  ? tr('另存 MP4 到指定文件夹，保留 App 内离线副本')
                  : _noDownload,
              value: store.windowsAutoExport,
              onChanged: canDownload
                  ? (value) {
                      if (value && store.windowsAutoExportDirectory == null) {
                        _chooseWindowsExportDirectory(context, enable: true);
                      } else {
                        saveSetting(
                          context,
                          () => store.setWindowsAutoExport(value),
                        );
                      }
                    }
                  : null,
            ),
            SettingsTile(
              title: tr('自动导出文件夹'),
              subtitle: canDownload
                  ? store.windowsAutoExportDirectory ?? tr('尚未选择文件夹')
                  : _noDownload,
              enabled: canDownload,
              onTap: canDownload
                  ? () => _chooseWindowsExportDirectory(context)
                  : null,
            ),
          ],
        ),
      if (PlatformCapabilities.mediaLibraryExport)
        SettingsCard(
          children: [
            SwitchTile(
              key: _key('download.autoExport'),
              title: tr('下载完成后自动导出'),
              subtitle: canDownload
                  ? tr('导出到 Movies/剧名/，相册和文件管理器可见，卸载后保留')
                  : _noDownload,
              value: store.autoExport,
              onChanged: canDownload
                  ? (value) => _setAutoExport(context, value)
                  : null,
            ),
            SwitchTile(
              title: tr('自动导出后删除 App 内副本'),
              subtitle: canDownload ? tr('删除后 App 内不能再离线播放') : _noDownload,
              value: store.deleteAfterAutoExport,
              onChanged: canDownload
                  ? (value) => saveSetting(
                      context,
                      () => store.setDeleteAfterAutoExport(value),
                    )
                  : null,
            ),
            SwitchTile(
              title: tr('手动导出后删除 App 内副本'),
              subtitle: canDownload
                  ? tr('在「已下载」或剧集页的编辑模式中导出后删除')
                  : _noDownload,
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
      if (Platform.isIOS) _Note(tr('iOS 下载和媒体处理需要保持应用在前台；切到后台会暂停，回到前台后可继续。')),
    ];
  }

  Future<void> _chooseWindowsExportDirectory(
    BuildContext context, {
    bool enable = false,
  }) => saveSetting(context, () async {
    final profileEpoch = store.profileEpoch;
    final directory = await FilePicker.getDirectoryPath(
      dialogTitle: tr('选择自动导出文件夹'),
      initialDirectory: store.windowsAutoExportDirectory,
    );
    if (directory == null ||
        !context.mounted ||
        profileEpoch != store.profileEpoch) {
      return;
    }
    await store.setWindowsAutoExport(
      enable || store.windowsAutoExport,
      directory: directory,
    );
  });

  Future<void> _setAutoExport(BuildContext context, bool value) =>
      saveSetting(context, () async {
        if (value && !await AppDevice.requestVideoExport()) {
          throw AppFailure(tr('未获得存储权限，无法自动导出'));
        }
        await store.setAutoExport(value);
      });

  List<Widget> _storage() => [
    if (!store.canDownload) _Note(_noDownload),
    StorageView(store: store, targetKeys: targetKeys),
  ];

  List<Widget> _proxy(BuildContext context) {
    final admin = store.profile.admin;
    final settings = editor.settings;
    final editable = settings != null && !editor.saving;
    final mode = settings?.proxyMode;
    return [
      if (settings != null && settings.warning.isNotEmpty)
        _Note(localizeNativeMessage(settings.warning)),
      SettingsCard(
        children: [
          ?_editorError(),
          ValueTile<String>(
            key: _key('proxy.mode'),
            title: tr('连接方式'),
            subtitle: !admin
                ? adminOnly
                : switch (mode) {
                    'auto' when settings!.systemProxyStatus.isNotEmpty =>
                      localizeNativeMessage(settings.systemProxyStatus),
                    'auto' => tr('使用系统静态代理；未配置时使用环境变量或直连'),
                    _ => null,
                  },
            options: proxyModes,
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
              key: _key('proxy.address'),
              title: tr('代理地址'),
              subtitle: tr('支持 HTTP、HTTPS、SOCKS5；仅保存在本机，不进入配置备份'),
              value: settings!.proxyUrl.isEmpty ? tr('未设置') : tr('已设置'),
              enabled: editable,
              onTap: () => _editProxy(context, settings),
            ),
        ],
      ),
      if (settings != null && SourceSite.allValues.isNotEmpty)
        _Note(tr('站源单独设置后，该站源的请求、播放与下载优先使用这里的方式')),
    ];
  }

  Future<void> _editProxy(
    BuildContext context,
    ResourceSettings settings,
  ) async {
    final address = await showProxyAddressDialog(
      context,
      initial: settings.proxyUrl,
    );
    if (address == null || !context.mounted) return;
    await _saveResource(
      context,
      settings.copyWith(proxyMode: 'manual', proxyUrl: address),
    );
  }

  List<Widget> _backup(BuildContext context) => [
    WebDavCard(store: store, open: open, targetKeys: targetKeys),
    _BackupCard(store: store, targetKeys: targetKeys),
  ];

  List<Widget> _diagnostics() => [
    SettingsCard(
      children: [
        SettingsTile(
          key: _key('diagnostics.playbackLog'),
          title: tr('播放调试日记'),
          subtitle: tr('查看应用与播放日志，导出脱敏 ZIP 诊断包'),
          onTap: () => open(tr('播放调试日记'), (_) => const DiaryView()),
        ),
        SettingsTile(
          key: _key('diagnostics.crash'),
          title: tr('崩溃与退出记录'),
          subtitle: tr('查看应用异常、Android 系统退出记录和上次会话线索'),
          onTap: () => open(tr('崩溃与退出记录'), (_) => const CrashView()),
        ),
        SettingsTile(
          key: _key('diagnostics.modules'),
          title: tr('模块调试'),
          subtitle: tr('一键检测或分步排查分类、搜索、详情与取流'),
          onTap: () => open(tr('模块调试'), (_) => const ModuleDebugPage()),
        ),
      ],
    ),
  ];
}

class _BackupCard extends StatefulWidget {
  const _BackupCard({required this.store, required this.targetKeys});
  final LocalStore store;
  final Map<String, GlobalKey> targetKeys;

  @override
  State<_BackupCard> createState() => _BackupCardState();
}

class _BackupCardState extends State<_BackupCard> {
  var _busy = false;

  Future<void> _run(Future<String?> Function() task) async {
    if (_busy) return;
    setState(() => _busy = true);
    String? message;
    try {
      message = await task();
    } catch (failure) {
      message = backupFailureMessage(failure);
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
    final admin = !widget.store.locked && widget.store.profile.admin;
    return SettingsCard(
      children: [
        SettingsTile(
          key: widget.targetKeys['backup.export'],
          title: tr('导出备份'),
          subtitle: admin
              ? tr('导出所有用户、设置、追剧、观看和搜索记录、订阅、模块仓库和站源模块，不含视频文件')
              : adminOnly,
          enabled: admin && !_busy,
          onTap: () => _run(() => exportBackupFile(context, widget.store)),
        ),
        SettingsTile(
          title: tr('恢复备份'),
          subtitle: admin
              ? tr('支持普通 JSON 和从网盘下载的压缩备份。{0}', [backupRestoreSummary])
              : adminOnly,
          enabled: admin && !_busy,
          onTap: () => _run(() => restoreBackupFile(context, widget.store)),
        ),
      ],
    );
  }
}

class _RenderingTile extends StatefulWidget {
  const _RenderingTile({super.key});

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
        title: Text(enabled ? tr('开启兼容渲染模式？') : tr('关闭兼容渲染模式？')),
        content: Text(tr('需要重启应用才能生效，正在进行的下载会中断。')),
        actions: [
          FocusRing(
            radius: 20,
            child: TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(tr('取消')),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(tr('立即重启')),
            ),
          ),
        ],
      ),
    );
    if (accepted != true || !mounted) return;
    if (!await AppDevice.setCompatibleRendering(enabled) && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(tr('兼容渲染模式未能保存，请重试'))));
    }
  }

  @override
  Widget build(BuildContext context) => SwitchTile(
    title: tr('兼容渲染模式'),
    subtitle: tr('改用 Skia 渲染（关闭 Impeller），用于换了解码方式仍没有画面的设备'),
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

class _WatchThresholdTile extends StatelessWidget {
  const _WatchThresholdTile({
    required this.title,
    required this.value,
    required this.label,
    required this.minimum,
    required this.maximum,
    required this.onSelected,
  });

  final String title;
  final int value;
  final String label;
  final int minimum;
  final int maximum;
  final ValueChanged<int> onSelected;

  Future<void> _edit(BuildContext context) async {
    final next = await showDialog<int>(
      context: context,
      builder: (context) => _WatchThresholdDialog(tile: this),
    );
    if (context.mounted && next != null && next != value) onSelected(next);
  }

  @override
  Widget build(BuildContext context) => SettingsTile(
    title: title,
    value: value == 0 ? tr('停用') : label,
    onTap: () => _edit(context),
  );
}

class _WatchThresholdDialog extends StatefulWidget {
  const _WatchThresholdDialog({required this.tile});

  final _WatchThresholdTile tile;

  @override
  State<_WatchThresholdDialog> createState() => _WatchThresholdDialogState();
}

class _WatchThresholdDialogState extends State<_WatchThresholdDialog> {
  late final _input = TextEditingController(text: '${widget.tile.value}');
  bool _invalid = false;

  void _submit() {
    final value = int.tryParse(_input.text.trim());
    if (value == null ||
        value < widget.tile.minimum ||
        value > widget.tile.maximum) {
      setState(() => _invalid = true);
      return;
    }
    Navigator.pop(context, value);
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tile = widget.tile;
    final range = tr('输入 {0} 到 {1} 的整数', [tile.minimum, tile.maximum]);
    return AlertDialog(
      title: Text(tile.title),
      content: FormTextField(
        controller: _input,
        autofocus: true,
        maxLength: '${tile.maximum}'.length,
        onChanged: (_) {
          if (_invalid) setState(() => _invalid = false);
        },
        onSubmitted: (_) => _submit(),
        decoration: InputDecoration(
          helperText: tile.minimum == 0 ? tr('输入 0 可停用此条件') : range,
          errorText: _invalid ? range : null,
        ),
      ),
      actions: [
        FocusRing(
          radius: 20,
          child: TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr('取消')),
          ),
        ),
        FocusRing(
          radius: 20,
          child: FilledButton(onPressed: _submit, child: Text(tr('保存'))),
        ),
      ],
    );
  }
}

/// 双击快进/快退的秒数选择。
class _SeekStepTile extends StatelessWidget {
  const _SeekStepTile({required this.value, required this.onSelected});
  final int value;
  final ValueChanged<int> onSelected;

  Future<void> _pick(BuildContext context) async {
    final selected = await showChoicePanel<int>(
      context: context,
      title: tr('快进/快退时长'),
      options: [
        for (final step in seekStepOptions)
          ChoiceOption(step, tr('{0} 秒', [step])),
      ],
      selected: value,
      grid: ChoiceGrid.categories,
    );
    if (selected != null && selected != value) onSelected(selected);
  }

  @override
  Widget build(BuildContext context) => SettingsTile(
    title: tr('快进/快退时长'),
    subtitle: tr('双击左右两侧时跳转的秒数'),
    value: tr('{0} 秒', [value]),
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
      title: tr('滑动快进跨度'),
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
    title: tr('滑动快进跨度'),
    subtitle: tr('横向滑过一整屏对应的时间，越大滑得越快'),
    value: swipeSeekSpanLabel(value),
    onTap: () => _pick(context),
  );
}
