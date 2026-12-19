import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';

import '../../app_language.dart';
import '../../media_controls.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';
import '../../diary_service.dart';
import '../app_scope.dart';
import '../theme/app_theme.dart';
import '../theme/motion.dart';
import '../theme/operation_skin.dart';
import 'cast_page.dart';
import 'danmaku_settings.dart';
import 'playback_speed_slider.dart';
import 'player_surface.dart';

(Color, bool, ThemeData)? _darkPlayerTheme;

ThemeData playerTheme(BuildContext context) {
  final theme = Theme.of(context);
  if (theme.brightness == Brightness.dark) return theme;
  final seed = theme.colorScheme.primary;
  final frosted = OperationSkin.isFrosted(theme);
  if (_darkPlayerTheme case (
    final cached,
    final glass,
    final dark,
  ) when cached == seed && glass == frosted) {
    return dark;
  }
  final dark = AppTheme.build(
    seed,
    Brightness.dark,
    television: false,
    frostedSkin: frosted,
  );
  _darkPlayerTheme = (seed, frosted, dark);
  return dark;
}

Future<void> showPlayerSheet(
  BuildContext context,
  WidgetBuilder builder, {
  bool dark = true,
  bool fitContent = false,
  Color? barrierColor,
}) {
  final theme = dark ? playerTheme(context) : Theme.of(context);
  final height = MediaQuery.sizeOf(context).height * .6;
  final frosted = OperationSkin.isFrosted(theme);
  const radius = BorderRadius.vertical(top: Radius.circular(22));
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    barrierColor: barrierColor ?? (frosted ? Colors.black38 : Colors.black54),
    shape: const RoundedRectangleBorder(borderRadius: radius),
    clipBehavior: Clip.antiAlias,
    backgroundColor: frosted
        ? Colors.transparent
        : theme.colorScheme.surfaceContainerLow,
    constraints: fitContent
        ? BoxConstraints(maxWidth: 640, maxHeight: height)
        : BoxConstraints(maxWidth: 640, minHeight: height, maxHeight: height),
    builder: (context) {
      final panel = DefaultTextStyle.merge(
        style: TextStyle(color: theme.colorScheme.onSurface),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 32,
                height: 4,
                margin: const EdgeInsets.only(top: 10),
                decoration: BoxDecoration(
                  color: theme.colorScheme.outlineVariant,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Flexible(child: Builder(builder: builder)),
          ],
        ),
      );
      return Theme(
        data: theme,
        child: frosted
            ? FrostedSurface(borderRadius: radius, child: panel)
            : panel,
      );
    },
  );
}

class SheetHeader extends StatelessWidget {
  const SheetHeader({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 48,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 8, 0),
      child: Row(spacing: 8, children: children),
    ),
  );
}

const sheetTitle = TextStyle(fontSize: 20, fontWeight: FontWeight.w700);

String subtitleTrackLabel(SubtitleTrack track, int index) {
  if (track.title?.isNotEmpty == true) return track.title!;
  if (track.language?.isNotEmpty == true) return track.language!;
  return '字幕 ${index + 1}';
}

String audioTrackLabel(AudioTrack track, int index) {
  if (track.title?.isNotEmpty == true) return track.title!;
  if (track.language?.isNotEmpty == true) return track.language!;
  return '音轨 ${index + 1}';
}

String currentTrackLabel(PlaybackSession session, {required bool subtitle}) {
  if (subtitle) {
    final tracks = session.tracks.subtitle;
    final selected = session.track.subtitle;
    final index = tracks.indexWhere((track) => track.id == selected.id);
    if (index < 0) return '自动';
    return subtitleTrackLabel(tracks[index], index);
  }
  final tracks = session.tracks.audio;
  final selected = session.track.audio;
  final index = tracks.indexWhere((track) => track.id == selected.id);
  if (index < 0) return '自动';
  return audioTrackLabel(tracks[index], index);
}

class TrackPickerSheet extends StatelessWidget {
  const TrackPickerSheet({
    super.key,
    required this.session,
    required this.subtitle,
  });

  final PlaybackSession session;
  final bool subtitle;

  @override
  Widget build(BuildContext context) {
    final tracks = subtitle ? session.tracks.subtitle : session.tracks.audio;
    final selected = subtitle ? session.track.subtitle : session.track.audio;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetHeader(
          children: [
            Expanded(child: Text(subtitle ? '字幕' : '音轨', style: sheetTitle)),
            IconButton(
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.close_rounded),
              tooltip: '关闭',
            ),
          ],
        ),
        Flexible(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            children: [
              for (final (index, track) in tracks.indexed)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    subtitle
                        ? subtitleTrackLabel(track as SubtitleTrack, index)
                        : audioTrackLabel(track as AudioTrack, index),
                  ),
                  trailing: track.id == selected.id
                      ? Icon(
                          Icons.check_rounded,
                          color: Theme.of(context).colorScheme.primary,
                        )
                      : null,
                  onTap: () async {
                    final navigator = Navigator.of(context);
                    try {
                      if (subtitle) {
                        await session.selectSubtitleTrack(
                          track as SubtitleTrack,
                        );
                      } else {
                        await session.selectAudioTrack(track as AudioTrack);
                      }
                      if (navigator.mounted) navigator.pop();
                    } catch (error) {
                      DiaryService.add(
                        '[Play] 切换${subtitle ? '字幕' : '音轨'}失败：$error',
                      );
                    }
                  },
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class DanmakuSettingsSheet extends StatelessWidget {
  const DanmakuSettingsSheet({
    super.key,
    required this.session,
    required this.onFailure,
  });

  final PlaybackSession session;
  final VoidCallback onFailure;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SheetHeader(
        children: [
          Expanded(child: Text(tr('弹幕设置'), style: sheetTitle)),
          IconButton(
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.close_rounded),
            tooltip: tr('关闭'),
          ),
        ],
      ),
      Expanded(
        child: DanmakuSettingsList(session: session, onFailure: onFailure),
      ),
    ],
  );
}

Future<void> showDanmakuSettingsDrawer(
  BuildContext context, {
  required PlaybackSession session,
  required VoidCallback onFailure,
}) {
  final theme = playerTheme(context);
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: const Color(0x4D000000),
    transitionDuration: Motion.of(context, Motion.long),
    pageBuilder: (context, _, _) {
      final padding = MediaQuery.viewPaddingOf(context);
      return Align(
        alignment: Alignment.centerRight,
        child: Theme(
          data: theme,
          child: Material(
            color: theme.colorScheme.surfaceContainerLow.withValues(alpha: .94),
            elevation: 8,
            child: SizedBox(
              width: math.min(360.0, MediaQuery.sizeOf(context).width),
              height: double.infinity,
              child: Padding(
                padding: EdgeInsets.only(
                  top: math.max(padding.top, 8),
                  right: padding.right,
                  bottom: padding.bottom,
                ),
                child: DanmakuSettingsSheet(
                  session: session,
                  onFailure: onFailure,
                ),
              ),
            ),
          ),
        ),
      );
    },
    transitionBuilder: (context, animation, _, child) {
      if (Motion.reduced(context)) return child;
      final curved = CurvedAnimation(
        parent: animation,
        curve: Motion.enter,
        reverseCurve: Motion.exit,
      );
      return SlideTransition(
        position: Tween(
          begin: const Offset(1, 0),
          end: Offset.zero,
        ).animate(curved),
        child: child,
      );
    },
  );
}

class PlaybackSettings extends StatelessWidget {
  const PlaybackSettings({
    super.key,
    required this.session,
    required this.onFailure,
    this.onMiniWindow,
  });
  final PlaybackSession session;
  final VoidCallback onFailure;
  final VoidCallback? onMiniWindow;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SheetHeader(
        children: [
          Expanded(child: Text(tr('播放设置'), style: sheetTitle)),
          IconButton(
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.close_rounded),
            tooltip: tr('关闭'),
          ),
        ],
      ),
      Expanded(
        child: PlaybackSettingsList(
          session: session,
          onFailure: onFailure,
          onMiniWindow: onMiniWindow,
          onCast: () {
            final navigator = Navigator.of(context);
            navigator.pop();
            unawaited(startCast(navigator.context, session));
          },
        ),
      ),
    ],
  );
}

class PlaybackSettingsList extends StatelessWidget {
  const PlaybackSettingsList({
    super.key,
    required this.session,
    required this.onFailure,
    this.onMiniWindow,
    required this.onCast,
  });
  final PlaybackSession session;
  final VoidCallback onFailure;
  final VoidCallback? onMiniWindow;
  final VoidCallback onCast;

  Future<void> _change(Future<void> Function() change) async {
    try {
      await change();
    } catch (_) {
      onFailure();
    }
  }

  Future<void> _screenshot(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final path = await session.saveScreenshot();
      if (!context.mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text(path == null ? '截图失败，请稍后重试' : '截图已保存：$path')),
      );
    } catch (_) {
      if (!context.mounted) return;
      messenger.showSnackBar(const SnackBar(content: Text('截图失败，请稍后重试')));
    }
  }

  Future<void> _longScreenshot(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final paths = await session.saveLongScreenshot();
      if (!context.mounted) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            paths.isEmpty ? '长截图失败，请稍后重试' : '长截图已保存 ${paths.length} 张',
          ),
        ),
      );
    } catch (_) {
      if (!context.mounted) return;
      messenger.showSnackBar(const SnackBar(content: Text('长截图失败，请稍后重试')));
    }
  }

  void _openTrackPicker(BuildContext context, {required bool subtitle}) {
    showPlayerSheet(
      context,
      (_) => TrackPickerSheet(session: session, subtitle: subtitle),
      fitContent: true,
    );
  }

  String _abPointLabel(Duration? point) {
    if (point == null) return '未设置';
    return formatClock(point);
  }

  String _abValue() {
    if (session.abA == null && session.abB == null) return '未设置';
    final points =
        'A ${_abPointLabel(session.abA)} · B ${_abPointLabel(session.abB)}';
    return session.abLoop ? '$points · 循环' : points;
  }

  String _sleepValue() {
    for (final choice in sleepChoices) {
      if (choice.selected(session)) return choice.label;
    }
    return '关闭';
  }

  String? _sleepNote() {
    final at = session.sleepAt;
    if (at == null) return null;
    final time =
        '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
    return '$time 暂停';
  }

  String _qualityOptionLabel(int quality) => quality == 0
      ? (session.effectiveQuality == 0 ? session.qualityLabel : '自动')
      : '${quality}P';

  Future<void> _showChoicePicker(
    BuildContext context, {
    required String title,
    String? description,
    required List<Widget> Function(BuildContext sheetContext) choices,
  }) {
    return showPlayerSheet(
      context,
      (sheetContext) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SheetHeader(
            children: [
              Expanded(child: Text(title, style: sheetTitle)),
              IconButton(
                onPressed: () => Navigator.of(sheetContext).pop(),
                icon: const Icon(Icons.close_rounded),
                tooltip: tr('关闭'),
              ),
            ],
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (description != null) ...[
                    Text(
                      description,
                      style: TextStyle(
                        fontSize: 13,
                        color: Theme.of(
                          sheetContext,
                        ).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: choices(sheetContext),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
      fitContent: true,
    );
  }

  void _openQualityPicker(BuildContext context) {
    unawaited(
      _showChoicePicker(
        context,
        title: '清晰度',
        choices: (sheetContext) => [
          for (final quality in [...session.qualities, 0])
            _Choice(
              label: _qualityOptionLabel(quality),
              selected: quality == session.effectiveQuality,
              onSelected: () {
                Navigator.of(sheetContext).pop();
                _change(() => session.setQuality(quality));
              },
            ),
        ],
      ),
    );
  }

  void _openVideoFitPicker(BuildContext context) {
    unawaited(
      _showChoicePicker(
        context,
        title: tr('画面比例'),
        choices: (sheetContext) => [
          for (final fit in VideoFit.values)
            _Choice(
              label: fit.label,
              selected: fit == session.videoFit,
              onSelected: () {
                Navigator.of(sheetContext).pop();
                _change(() => session.setVideoFit(fit));
              },
            ),
        ],
      ),
    );
  }

  void _openBoostSpeedPicker(BuildContext context) {
    unawaited(
      _showChoicePicker(
        context,
        title: '长按倍速',
        description: '按住画面或方向键时临时使用',
        choices: (sheetContext) => [
          for (final speed in boostSpeeds)
            _Choice(
              label: '${speed}x',
              selected: speed == session.preferences.boostSpeed,
              onSelected: () {
                Navigator.of(sheetContext).pop();
                _change(() => session.setBoostSpeed(speed));
              },
            ),
        ],
      ),
    );
  }

  void _openSeekStepPicker(BuildContext context) {
    unawaited(
      _showChoicePicker(
        context,
        title: '快进/快退时长',
        description: '双击画面左右两侧时跳转的秒数',
        choices: (sheetContext) => [
          for (final step in seekStepOptions)
            _Choice(
              label: '$step 秒',
              selected: step == session.preferences.seekStep,
              onSelected: () {
                Navigator.of(sheetContext).pop();
                _change(() => session.setSeekStep(step));
              },
            ),
        ],
      ),
    );
  }

  void _openSleepPicker(BuildContext context) {
    unawaited(
      _showChoicePicker(
        context,
        title: '定时停止',
        description: sleepTimerLabel(session),
        choices: (sheetContext) => [
          for (final choice in sleepChoices)
            _Choice(
              label: choice.label,
              selected: choice.selected(session),
              onSelected: () {
                Navigator.of(sheetContext).pop();
                choice.apply(session);
              },
            ),
        ],
      ),
    );
  }

  void _openAbPicker(BuildContext context) {
    unawaited(
      _showChoicePicker(
        context,
        title: 'A-B 循环',
        description: '循环播放 A-B 区间',
        choices: (sheetContext) => [
          _Choice(
            label: 'A ${_abPointLabel(session.abA)}',
            selected: session.abA != null,
            onSelected: session.ready
                ? () {
                    Navigator.of(sheetContext).pop();
                    session.setAbA();
                  }
                : null,
          ),
          _Choice(
            label: 'B ${_abPointLabel(session.abB)}',
            selected: session.abB != null,
            onSelected: session.ready
                ? () {
                    Navigator.of(sheetContext).pop();
                    session.setAbB();
                  }
                : null,
          ),
          _Choice(
            label: '循环',
            selected: session.abLoop,
            onSelected: () {
              Navigator.of(sheetContext).pop();
              _change(() => session.setAbLoop(!session.abLoop));
            },
          ),
        ],
      ),
    );
  }

  void _openCreditSettings(BuildContext context) {
    unawaited(
      showPlayerSheet(
        context,
        (sheetContext) => ListenableBuilder(
          listenable: session,
          builder: (context, _) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SheetHeader(
                children: [
                  Expanded(child: Text('片头片尾', style: sheetTitle)),
                  IconButton(
                    onPressed: () => Navigator.of(sheetContext).pop(),
                    icon: const Icon(Icons.close_rounded),
                    tooltip: tr('关闭'),
                  ),
                ],
              ),
              Flexible(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                  children: [
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('自动跳过片头片尾'),
                      value: session.autoSkipCredits,
                      onChanged: (value) =>
                          _change(() => session.setAutoSkipCredits(value)),
                    ),
                    _creditTile(intro: true),
                    _creditTile(intro: false),
                  ],
                ),
              ),
            ],
          ),
        ),
        fitContent: true,
      ),
    );
  }

  Widget _creditTile({required bool intro}) {
    final points = session.creditPoints;
    final point = intro ? points.intro : points.outro;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(intro ? Icons.skip_next : Icons.outlined_flag),
      title: Text(intro ? '片头结束' : '片尾开始'),
      subtitle: Text(
        point == null
            ? '定位到分界处，点击记住当前进度'
            : intro
            ? '从开头起 ${formatClock(point)}'
            : '距结尾 ${formatClock(point)}',
      ),
      onTap: session.canMarkCreditPoint
          ? () => _change(() => session.markCreditPoint(intro: intro))
          : null,
      trailing: point == null
          ? null
          : IconButton(
              tooltip: intro ? '清除片头时间' : '清除片尾时间',
              icon: const Icon(Icons.clear),
              onPressed: () => _change(
                () => session.markCreditPoint(intro: intro, clear: true),
              ),
            ),
    );
  }

  Widget _switchTile(
    BuildContext context, {
    required String title,
    String? subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return SwitchListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 14),
      dense: true,
      title: Text(title),
      subtitle: subtitle == null
          ? null
          : Text(
              subtitle,
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
      value: value,
      onChanged: onChanged,
    );
  }

  Widget _commonSection(BuildContext context) {
    return _SettingsCard(
      title: '常用',
      children: [
        if (session.qualities.isNotEmpty)
          _SettingRow(
            title: '清晰度',
            value: session.qualityLabel,
            onTap: session.local || !session.ready
                ? null
                : () => _openQualityPicker(context),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 2, 4, 2),
          child: PlaybackSpeedSlider(
            title: tr('倍速'),
            speed: session.speed,
            onCommit: (speed) => _change(() => session.setSpeed(speed)),
          ),
        ),
        if (!session.audio)
          _SettingRow(
            title: tr('画面比例'),
            value: session.videoFit.label,
            onTap: () => _openVideoFitPicker(context),
          ),
        _SettingRow(
          title: '定时停止',
          value: _sleepValue(),
          subtitle: _sleepNote(),
          onTap: () => _openSleepPicker(context),
        ),
        if (session.danmakuSupported)
          _switchTile(
            context,
            title: '弹幕',
            value: session.danmakuEnabled,
            onChanged: (_) => _change(session.toggleDanmaku),
          ),
        if (session.canCachePlayback)
          _switchTile(
            context,
            title: tr('边下边播'),
            value: session.downloadWhilePlaying,
            onChanged: (value) =>
                _change(() => session.setDownloadWhilePlaying(value)),
          ),
      ],
    );
  }

  Widget _detailsSection(BuildContext context) {
    final preferences = session.preferences;
    return _SettingsExpansion(
      title: '播放细节',
      summary: '长按 ${preferences.boostSpeed}x · 快退 ${preferences.seekStep} 秒',
      storageKey: 'playback-details',
      children: [
        _SettingRow(
          title: '长按倍速',
          value: '${preferences.boostSpeed}x',
          onTap: () => _openBoostSpeedPicker(context),
        ),
        _SettingRow(
          title: '快进/快退时长',
          value: '${preferences.seekStep} 秒',
          onTap: () => _openSeekStepPicker(context),
        ),
        if (!session.audio)
          _SettingRow(
            title: '片头片尾',
            value: session.autoSkipCredits ? '自动跳过' : '手动设置',
            onTap: () => _openCreditSettings(context),
          ),
        _SettingRow(
          title: 'A-B 循环',
          value: _abValue(),
          onTap: () => _openAbPicker(context),
        ),
      ],
    );
  }

  Widget _subtitleSection(BuildContext context) {
    final children = <Widget>[];
    if (!session.audio && session.tracks.audio.length > 1) {
      children.add(
        _SettingRow(
          leading: Icons.audiotrack_rounded,
          title: '音轨',
          value: currentTrackLabel(session, subtitle: false),
          onTap: () => _openTrackPicker(context, subtitle: false),
        ),
      );
    }
    if (!session.audio && session.tracks.subtitle.isNotEmpty) {
      children.add(
        _SettingRow(
          leading: Icons.subtitles_rounded,
          title: '字幕',
          value: currentTrackLabel(session, subtitle: true),
          onTap: () => _openTrackPicker(context, subtitle: true),
        ),
      );
    }
    if (MediaControls.backgroundToggleSupported) {
      children.add(
        _switchTile(
          context,
          title: tr('后台播放'),
          subtitle: Platform.isAndroid || Platform.isIOS
              ? tr('离开应用或锁屏后继续播放')
              : tr('最小化后继续播放'),
          value: session.backgroundPlayback,
          onChanged: (value) =>
              _change(() => session.setBackgroundPlayback(value)),
        ),
      );
    }
    if (!AppScope.of(context).television) {
      children.add(
        _switchTile(
          context,
          title: tr('退出播放页后继续播放'),
          subtitle: tr('播放中返回主界面时继续播放'),
          value: session.keepPlayingOnExit,
          onChanged: (value) =>
              _change(() => session.setKeepPlayingOnExit(value)),
        ),
      );
    }
    if (children.isEmpty) return const SizedBox.shrink();
    return _SettingsCard(title: '字幕与后台', children: children);
  }

  Widget _danmakuStyleSection(BuildContext context) {
    return _SettingsExpansion(
      title: tr('弹幕样式'),
      summary: tr('字号、颜色、透明度、合并与显示区域'),
      storageKey: 'playback-danmaku-style',
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: DanmakuSettings(
            session: session,
            onFailure: onFailure,
            dense: true,
          ),
        ),
      ],
    );
  }

  List<_ToolAction> _toolActions(BuildContext context) {
    final actions = <_ToolAction>[];
    if (castSupported) {
      actions.add(_ToolAction(Icons.cast_rounded, '投屏', onCast));
    }
    if (!session.audio) {
      actions.add(
        _ToolAction(
          Icons.photo_camera_rounded,
          '截图',
          session.ready ? () => _screenshot(context) : null,
        ),
      );
      actions.add(
        _ToolAction(
          Icons.view_carousel_rounded,
          '长截图',
          session.ready ? () => _longScreenshot(context) : null,
        ),
      );
    }
    final miniWindow = onMiniWindow;
    if (miniWindow != null) {
      actions.add(
        _ToolAction(Icons.picture_in_picture_alt_rounded, '小窗播放', miniWindow),
      );
    }
    return actions;
  }

  Widget? _toolsSection(BuildContext context) {
    final actions = _toolActions(context);
    if (actions.isEmpty) return null;
    return _ToolsCard(actions: actions);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) => LayoutBuilder(
      builder: (context, constraints) {
        final tools = _toolsSection(context);
        final secondary = <Widget>[
          _detailsSection(context),
          _subtitleSection(context),
          if (session.danmakuSupported) _danmakuStyleSection(context),
          ?tools,
        ];
        final common = _commonSection(context);
        if (constraints.maxWidth < 600) {
          return ListView(
            key: const PageStorageKey<String>('playback-settings-list'),
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: [
              common,
              for (final section in secondary) ...[
                const SizedBox(height: 12),
                section,
              ],
            ],
          );
        }
        return SingleChildScrollView(
          key: const PageStorageKey<String>('playback-settings-list'),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: common),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < secondary.length; i++) ...[
                      if (i > 0) const SizedBox(height: 12),
                      secondary[i],
                    ],
                  ],
                ),
              ),
            ],
          ),
        );
      },
    ),
  );
}

class _SettingsCard extends StatelessWidget {
  const _SettingsCard({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: colors.surfaceContainerHigh.withValues(alpha: .55),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.outlineVariant.withValues(alpha: .45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 2),
            child: Text(
              title,
              style: theme.textTheme.labelLarge?.copyWith(
                color: colors.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          ...children,
          const SizedBox(height: 4),
        ],
      ),
    );
  }
}

class _SettingsExpansion extends StatelessWidget {
  const _SettingsExpansion({
    required this.title,
    required this.summary,
    required this.storageKey,
    required this.children,
  });

  final String title;
  final String summary;
  final String storageKey;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: colors.surfaceContainerHigh.withValues(alpha: .55),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.outlineVariant.withValues(alpha: .45)),
      ),
      child: Theme(
        data: theme.copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          key: PageStorageKey<String>('playback-settings-$storageKey'),
          tilePadding: const EdgeInsets.symmetric(horizontal: 14),
          childrenPadding: const EdgeInsets.only(bottom: 4),
          expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
          shape: const Border(),
          collapsedShape: const Border(),
          iconColor: colors.primary,
          collapsedIconColor: colors.onSurfaceVariant,
          title: Text(
            title,
            style: theme.textTheme.labelLarge?.copyWith(
              color: colors.primary,
              fontWeight: FontWeight.w700,
            ),
          ),
          subtitle: Text(
            summary,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
          ),
          children: children,
        ),
      ),
    );
  }
}

class _SettingRow extends StatelessWidget {
  const _SettingRow({
    required this.title,
    this.value,
    this.subtitle,
    this.leading,
    this.onTap,
  });

  final String title;
  final String? value;
  final String? subtitle;
  final IconData? leading;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 14),
      dense: true,
      leading: leading == null
          ? null
          : Icon(leading, size: 20, color: colors.onSurfaceVariant),
      title: Text(title),
      subtitle: subtitle == null
          ? null
          : Text(
              subtitle!,
              style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
            ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (value != null)
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 150),
              child: Text(
                value!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ),
          if (onTap != null)
            Icon(
              Icons.chevron_right_rounded,
              size: 20,
              color: colors.onSurfaceVariant,
            ),
        ],
      ),
      onTap: onTap,
    );
  }
}

class _ToolAction {
  const _ToolAction(this.icon, this.label, this.onPressed);

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
}

class _ToolsCard extends StatelessWidget {
  const _ToolsCard({required this.actions});

  final List<_ToolAction> actions;

  @override
  Widget build(BuildContext context) {
    return _SettingsCard(
      title: '工具',
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 14),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final columns = constraints.maxWidth >= 260 ? 2 : 1;
              final width =
                  (constraints.maxWidth - 8 * (columns - 1)) / columns;
              return Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final action in actions)
                    SizedBox(
                      width: width,
                      height: 40,
                      child: OutlinedButton.icon(
                        onPressed: action.onPressed,
                        icon: Icon(action.icon, size: 18),
                        label: Text(
                          action.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        style: OutlinedButton.styleFrom(
                          alignment: Alignment.centerLeft,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          foregroundColor: Theme.of(
                            context,
                          ).colorScheme.onSurface,
                          side: BorderSide(
                            color: Theme.of(context).colorScheme.outlineVariant,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}

typedef SleepChoice = ({
  String label,
  bool Function(PlaybackSession) selected,
  void Function(PlaybackSession) apply,
});

final List<SleepChoice> sleepChoices = [
  (
    label: tr('关闭'),
    selected: (session) =>
        session.sleepMinutes == 0 && !session.sleepAtEpisodeEnd,
    apply: (session) => session.setSleepTimer(),
  ),
  (
    label: tr('播完本集'),
    selected: (session) => session.sleepAtEpisodeEnd,
    apply: (session) => session.setSleepTimer(episodeEnd: true),
  ),
  for (final minutes in const [5, 15, 30, 60, 90])
    (
      label: tr('{0} 分钟', [minutes]),
      selected: (session) => session.sleepMinutes == minutes,
      apply: (session) => session.setSleepTimer(minutes: minutes),
    ),
];

String sleepTimerLabel(PlaybackSession session) {
  if (session.sleepAtEpisodeEnd) return tr('定时停止 · 本集播完后暂停');
  final at = session.sleepAt;
  if (at == null) return tr('定时停止');
  final time =
      '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
  return tr('定时停止 · {0} 暂停', [time]);
}

class _Choice extends StatelessWidget {
  const _Choice({
    required this.label,
    required this.selected,
    required this.onSelected,
  });
  final String label;
  final bool selected;
  final VoidCallback? onSelected;

  @override
  Widget build(BuildContext context) => ChoiceChip(
    label: Text(label),
    selected: selected,
    showCheckmark: false,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    selectedColor: Theme.of(context).colorScheme.secondaryContainer,
    side: BorderSide(
      color: selected
          ? Colors.transparent
          : Theme.of(context).colorScheme.outlineVariant,
    ),
    onSelected: onSelected == null ? null : (_) => onSelected!(),
  );
}
