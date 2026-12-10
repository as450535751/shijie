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

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) {
      final colors = Theme.of(context).colorScheme;
      final label = TextStyle(fontSize: 14, color: colors.onSurfaceVariant);
      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          if (castSupported)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.cast_rounded),
              title: const Text('投屏'),
              onTap: onCast,
            ),
          if (!session.audio) ...[
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.photo_camera_rounded),
              title: const Text('截图'),
              subtitle: Text(
                '保存当前画面为 PNG',
                style: TextStyle(fontSize: 12, color: label.color),
              ),
              onTap: session.ready ? () => _screenshot(context) : null,
            ),
            if (session.tracks.audio.length > 1)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.audiotrack_rounded),
                title: const Text('音轨'),
                subtitle: Text(
                  currentTrackLabel(session, subtitle: false),
                  style: TextStyle(fontSize: 12, color: label.color),
                ),
                onTap: () => _openTrackPicker(context, subtitle: false),
              ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.view_carousel_rounded),
              title: const Text('长截图'),
              subtitle: Text(
                '每 1 秒截 1 帧，共 9 帧分别保存',
                style: TextStyle(fontSize: 12, color: label.color),
              ),
              onTap: session.ready ? () => _longScreenshot(context) : null,
            ),
          ],
          if (session.canCachePlayback)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(tr('边下边播')),
              value: session.downloadWhilePlaying,
              onChanged: (value) =>
                  _change(() => session.setDownloadWhilePlaying(value)),
            ),
          if (!session.audio)
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: Text(tr('片头片尾')),
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(tr('自动跳过片头片尾')),
                  value: session.autoSkipCredits,
                  onChanged: (value) =>
                      _change(() => session.setAutoSkipCredits(value)),
                ),
                _creditTile(intro: true),
                _creditTile(intro: false),
              ],
            ),
          if (session.qualities.isNotEmpty) ...[
            const SizedBox(height: 18),
            Text('清晰度', style: label),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: session.local
                  ? [
                      _Choice(
                        label: session.qualityLabel,
                        selected: true,
                        onSelected: null,
                      ),
                    ]
                  : [
                      for (final quality in [...session.qualities, 0])
                        _Choice(
                          label: quality == 0
                              ? (session.effectiveQuality == 0
                                    ? session.qualityLabel
                                    : '自动')
                              : '${quality}P',
                          selected: quality == session.effectiveQuality,
                          onSelected: session.ready
                              ? () => _change(() => session.setQuality(quality))
                              : null,
                        ),
                    ],
            ),
          ],
          if (session.danmakuSupported) ...[
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('弹幕'),
              value: session.danmakuEnabled,
              onChanged: (_) => _change(session.toggleDanmaku),
            ),
          ],
          const SizedBox(height: 18),
          Text('倍速', style: label),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final speed in playbackSpeeds)
                _Choice(
                  label: '${speed}x',
                  selected: speed == session.speed,
                  onSelected: () => _change(() => session.setSpeed(speed)),
                ),
            ],
          ),
          const SizedBox(height: 18),
          Text('长按倍速', style: label),
          Padding(
            padding: const EdgeInsets.only(top: 2, bottom: 8),
            child: Text(
              '按住画面或方向键时临时使用',
              style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
            ),
          ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final speed in boostSpeeds)
                _Choice(
                  label: '${speed}x',
                  selected: speed == session.preferences.boostSpeed,
                  onSelected: () => _change(() => session.setBoostSpeed(speed)),
                ),
            ],
          ),
          const SizedBox(height: 18),
          Text('快进/快退时长', style: label),
          Padding(
            padding: const EdgeInsets.only(top: 2, bottom: 8),
            child: Text(
              '双击画面左右两侧时跳转的秒数',
              style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
            ),
          ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final step in seekStepOptions)
                _Choice(
                  label: '$step 秒',
                  selected: step == session.preferences.seekStep,
                  onSelected: () => _change(() => session.setSeekStep(step)),
                ),
            ],
          ),
          if (!session.audio) ...[
            const SizedBox(height: 18),
            Text(tr('画面比例'), style: label),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final fit in VideoFit.values)
                  _Choice(
                    label: fit.label,
                    selected: fit == session.videoFit,
                    onSelected: () => _change(() => session.setVideoFit(fit)),
                  ),
              ],
            ),
          ],
          if (!session.audio && session.tracks.subtitle.isNotEmpty)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.subtitles_rounded),
              title: const Text('字幕'),
              subtitle: Text(
                currentTrackLabel(session, subtitle: true),
                style: TextStyle(fontSize: 12, color: label.color),
              ),
              onTap: () => _openTrackPicker(context, subtitle: true),
            ),
          const SizedBox(height: 18),
          Text('A-B 循环', style: label),
          Padding(
            padding: const EdgeInsets.only(top: 2, bottom: 8),
            child: Text(
              '循环播放 A-B 区间',
              style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
            ),
          ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _Choice(
                label: 'A ${_abPointLabel(session.abA)}',
                selected: session.abA != null,
                onSelected: session.ready ? session.setAbA : null,
              ),
              _Choice(
                label: 'B ${_abPointLabel(session.abB)}',
                selected: session.abB != null,
                onSelected: session.ready ? session.setAbB : null,
              ),
              _Choice(
                label: '循环',
                selected: session.abLoop,
                onSelected: () =>
                    _change(() => session.setAbLoop(!session.abLoop)),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Text(sleepTimerLabel(session), style: label),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final choice in sleepChoices)
                _Choice(
                  label: choice.label,
                  selected: choice.selected(session),
                  onSelected: () => choice.apply(session),
                ),
            ],
          ),
          if (session.danmakuSupported) ...[
            const SizedBox(height: 8),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.only(bottom: 8),
              shape: const Border(),
              collapsedShape: const Border(),
              leading: const Icon(Icons.text_fields_rounded),
              title: Text(tr('弹幕样式')),
              subtitle: Text(
                tr('字号、颜色、透明度、合并与显示区域'),
                style: TextStyle(fontSize: 12, color: label.color),
              ),
              children: [
                DanmakuSettings(
                  session: session,
                  onFailure: onFailure,
                  dense: true,
                ),
              ],
            ),
          ],
          if (MediaControls.backgroundToggleSupported ||
              !AppScope.of(context).television) ...[
            if (!session.danmakuSupported) const SizedBox(height: 8),
            if (MediaControls.backgroundToggleSupported)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr('后台播放')),
                subtitle: Text(
                  Platform.isAndroid || Platform.isIOS
                      ? tr('离开应用或锁屏后继续播放')
                      : tr('最小化后继续播放'),
                  style: TextStyle(fontSize: 12, color: label.color),
                ),
                value: session.backgroundPlayback,
                onChanged: (value) =>
                    _change(() => session.setBackgroundPlayback(value)),
              ),
            if (!AppScope.of(context).television)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr('退出播放页后继续播放')),
                subtitle: Text(
                  tr('播放中返回主界面时继续播放'),
                  style: TextStyle(fontSize: 12, color: label.color),
                ),
                value: session.keepPlayingOnExit,
                onChanged: (value) =>
                    _change(() => session.setKeepPlayingOnExit(value)),
              ),
          ],
          if (onMiniWindow case final onMiniWindow?)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.picture_in_picture_alt_rounded),
              title: Text(tr('小窗播放')),
              onTap: onMiniWindow,
            ),
        ],
      );
    },
  );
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
