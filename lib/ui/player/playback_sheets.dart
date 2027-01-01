import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';

import '../../app_language.dart';
import '../../media_controls.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';
import '../../diary_service.dart';
import '../app_scope.dart';
import '../theme/app_theme.dart';
import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../widgets/contained_slider.dart';
import '../widgets/isle_controls.dart';
import 'cast_page.dart';
import 'danmaku_settings.dart';
import 'isle_playback_options.dart';
import 'playback_speed_slider.dart';
import 'player_surface.dart';
import 'video_zoom_slider.dart';

({
  Color seed,
  InterfaceSkin skin,
  bool pureBlack,
  bool television,
  ThemeData dark,
})?
_darkPlayerTheme;

ThemeData playerTheme(BuildContext context) {
  final theme = Theme.of(context);
  if (theme.brightness == Brightness.dark) return theme;
  final operation = OperationSkin.of(theme);
  final seed = operation.seed ?? theme.colorScheme.primary;
  final skin = operation.skin;
  final pureBlack = operation.pureBlack;
  final television = operation.television;
  if (_darkPlayerTheme
      case (
        seed: final cachedSeed,
        skin: final cachedSkin,
        pureBlack: final cachedPureBlack,
        television: final cachedTelevision,
        dark: final dark,
      )
      when cachedSeed == seed &&
          cachedSkin == skin &&
          cachedPureBlack == pureBlack &&
          cachedTelevision == television) {
    return dark;
  }
  final dark = AppTheme.build(
    seed,
    Brightness.dark,
    television: television,
    pureBlack: pureBlack,
    skin: skin,
  );
  _darkPlayerTheme = (
    seed: seed,
    skin: skin,
    pureBlack: pureBlack,
    television: television,
    dark: dark,
  );
  return dark;
}

Future<void> showPlayerSheet(
  BuildContext context,
  WidgetBuilder builder, {
  bool dark = true,
  bool fitContent = false,
  Color? barrierColor,
}) {
  final contentKey = GlobalKey();
  final source = Theme.of(context);
  final frosted = OperationSkin.isFrosted(source);
  final local = OperationSkin.isPictorial(source)
      ? (dark ? playerTheme(context) : source)
      : null;
  return showModalBottomSheet<void>(
    context: Navigator.of(context).overlay!.context,
    isScrollControlled: true,
    barrierColor: barrierColor ?? (frosted ? Colors.black38 : Colors.black54),
    backgroundColor: Colors.transparent,
    elevation: 0,
    clipBehavior: Clip.none,
    constraints: const BoxConstraints(maxWidth: 640),
    builder: (context) {
      final theme = local ?? (dark ? playerTheme(context) : Theme.of(context));
      final height = MediaQuery.sizeOf(context).height * .6;
      final isle = OperationSkin.isIsle(theme);
      final pictorial = OperationSkin.isPictorial(theme);
      final radius = BorderRadius.vertical(
        top: Radius.circular(
          pictorial
              ? PictorialTheme.groupRadius
              : isle
              ? IsleTheme.groupRadius
              : 22,
        ),
      );
      final panel = DefaultTextStyle.merge(
        key: contentKey,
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
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: fitContent ? 0 : height,
            maxHeight: height,
          ),
          child: OperationSurface(
            color: isle
                ? theme.colorScheme.surfaceDim
                : theme.colorScheme.surfaceContainerLow,
            borderRadius: radius,
            side: pictorial
                ? BorderSide(color: theme.colorScheme.outlineVariant)
                : BorderSide.none,
            frostedRadius: FrostedTheme.sheetRadius,
            overVideo: dark,
            child: pictorial ? SafeArea(top: false, child: panel) : panel,
          ),
        ),
      );
    },
  );
}

class SheetHeader extends StatelessWidget {
  const SheetHeader({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final row = Row(spacing: 8, children: children);
    if (OperationSkin.isPictorial(theme)) {
      return Container(
        constraints: const BoxConstraints(minHeight: 52),
        padding: const EdgeInsets.fromLTRB(PictorialTheme.pageInset, 2, 8, 2),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(color: theme.colorScheme.outlineVariant),
          ),
        ),
        child: DefaultTextStyle.merge(
          style: PictorialTheme.heading(sheetTitle),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          child: row,
        ),
      );
    }
    return SizedBox(
      height: isle ? 52 : 48,
      child: Padding(
        padding: EdgeInsets.fromLTRB(isle ? IsleTheme.pageInset : 16, 0, 8, 0),
        child: isle
            ? IconButtonTheme(
                data: IconButtonThemeData(
                  style: islePlayerIconStyle(
                    theme.colorScheme,
                  ).merge(theme.iconButtonTheme.style),
                ),
                child: row,
              )
            : row,
      ),
    );
  }
}

const sheetTitle = TextStyle(fontSize: 20, fontWeight: FontWeight.w700);

final _automaticQuality = RegExp(r'^自动（(\d+)P）$');

String playbackQualityLabel(PlaybackSession session) {
  final label = session.qualityLabel;
  if (!englishActive) return label;
  final match = _automaticQuality.firstMatch(label);
  return match == null ? tr(label) : tr('自动（{0}P）', [match[1]]);
}

String subtitleTrackLabel(SubtitleTrack track, int index) {
  if (track.title?.isNotEmpty == true) return track.title!;
  if (track.language?.isNotEmpty == true) return track.language!;
  return tr('字幕 {0}', [index + 1]);
}

String audioTrackLabel(AudioTrack track, int index) {
  if (track.title?.isNotEmpty == true) return track.title!;
  if (track.language?.isNotEmpty == true) return track.language!;
  return tr('音轨 {0}', [index + 1]);
}

String currentTrackLabel(PlaybackSession session, {required bool subtitle}) {
  if (subtitle) {
    final tracks = session.tracks.subtitle;
    final selected = session.track.subtitle;
    if (selected.id == 'no') return tr('关闭');
    final index = tracks.indexWhere((track) => track.id == selected.id);
    if (index < 0) return tr('自动');
    return subtitleTrackLabel(tracks[index], index);
  }
  final tracks = session.tracks.audio;
  final selected = session.track.audio;
  final index = tracks.indexWhere((track) => track.id == selected.id);
  if (index < 0) return tr('自动');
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
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    final subtitles = session.tracks.subtitle;
    final tracks = subtitle
        ? [
            ...subtitles,
            if (!subtitles.any((track) => track.id == 'no')) SubtitleTrack.no(),
          ]
        : session.tracks.audio;
    final selected = subtitle ? session.track.subtitle : session.track.audio;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetHeader(
          children: [
            Expanded(
              child: Text(subtitle ? tr('字幕') : tr('音轨'), style: sheetTitle),
            ),
            IconButton(
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.close_rounded),
              tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
            ),
          ],
        ),
        Flexible(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            children: [
              for (final (index, track) in tracks.indexed)
                ListTile(
                  contentPadding: isle || pictorial
                      ? const EdgeInsets.symmetric(horizontal: 12)
                      : EdgeInsets.zero,
                  selected: (isle || pictorial) && track.id == selected.id,
                  selectedColor: isle ? colors.onPrimaryContainer : null,
                  selectedTileColor: isle ? colors.primaryContainer : null,
                  shape: isle
                      ? RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(
                            IsleTheme.thumbnailRadius,
                          ),
                        )
                      : null,
                  title: Text(
                    track.id == 'no'
                        ? tr('关闭')
                        : subtitle
                        ? subtitleTrackLabel(track as SubtitleTrack, index)
                        : audioTrackLabel(track as AudioTrack, index),
                  ),
                  trailing: track.id == selected.id
                      ? Icon(Icons.check_rounded, color: colors.primary)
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
                      if (context.mounted &&
                          ModalRoute.isCurrentOf(context) == true) {
                        navigator.pop();
                      }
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
            tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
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

Future<void> savePlaybackScreenshot(
  BuildContext context,
  PlaybackSession session, {
  bool multiple = false,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  var message = tr(multiple ? '长截图失败，请稍后重试' : '截图失败，请稍后重试');
  try {
    if (multiple) {
      final paths = await session.saveLongScreenshot();
      if (paths.isNotEmpty) message = tr('长截图已保存 {0} 张', [paths.length]);
    } else {
      final path = await session.saveScreenshot();
      if (path != null) message = tr('截图已保存：{0}', [path]);
    }
  } catch (_) {}
  if (context.mounted) messenger.showSnackBar(SnackBar(content: Text(message)));
}

class PlaybackCreditTile extends StatelessWidget {
  const PlaybackCreditTile({
    super.key,
    required this.session,
    required this.intro,
    required this.onFailure,
    this.compact = false,
  });

  final PlaybackSession session;
  final bool intro;
  final VoidCallback onFailure;
  final bool compact;

  Future<void> _mark({bool clear = false}) async {
    try {
      await session.markCreditPoint(intro: intro, clear: clear);
    } catch (_) {
      onFailure();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final points = session.creditPoints;
    final point = intro ? points.intro : points.outro;
    final title = tr(intro ? '片头结束' : '片尾开始');
    final subtitle = point == null
        ? tr(compact ? '点击记录当前进度' : '定位到分界处，点击记住当前进度')
        : tr(intro ? '从开头起 {0}' : '距结尾 {0}', [formatClock(point)]);
    final clear = point == null
        ? null
        : IconButton(
            tooltip: tr(intro ? '清除片头时间' : '清除片尾时间'),
            style: isle ? islePlayerIconStyle(theme.colorScheme) : null,
            icon: Icon(Icons.clear_rounded, size: compact ? 18 : 22),
            onPressed: () => _mark(clear: true),
          );
    if (isle) {
      return IsleTile(
        title: title,
        subtitle: subtitle,
        player: true,
        minHeight: 48,
        onTap: session.canMarkCreditPoint ? _mark : null,
        trailing:
            clear ??
            (session.canMarkCreditPoint
                ? Icon(
                    Icons.add_circle_outline_rounded,
                    color: theme.colorScheme.primary,
                    size: 20,
                  )
                : null),
      );
    }
    return ListTile(
      contentPadding: EdgeInsets.zero,
      dense: compact,
      leading: compact
          ? null
          : Icon(intro ? Icons.skip_next : Icons.outlined_flag),
      title: Text(title),
      subtitle: Text(subtitle),
      onTap: session.canMarkCreditPoint ? _mark : null,
      trailing: clear,
    );
  }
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

  void _openTrackPicker(BuildContext context, {required bool subtitle}) {
    showPlayerSheet(
      context,
      (_) => TrackPickerSheet(session: session, subtitle: subtitle),
      fitContent: true,
    );
  }

  String _abPointLabel(Duration? point) {
    if (point == null) return tr('未设置');
    return formatClock(point);
  }

  String _abValue() {
    if (session.abA == null && session.abB == null) return tr('未设置');
    final points =
        'A ${_abPointLabel(session.abA)} · B ${_abPointLabel(session.abB)}';
    return session.abLoop ? tr('{0} · 循环', [points]) : points;
  }

  String _sleepValue() {
    for (final choice in sleepChoices) {
      if (choice.selected(session)) return choice.label;
    }
    return tr('关闭');
  }

  String? _sleepNote() {
    final at = session.sleepAt;
    if (at == null) return null;
    final time =
        '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
    return tr('{0} 暂停', [time]);
  }

  String _qualityOptionLabel(int quality) => quality == 0
      ? (session.effectiveQuality == 0
            ? playbackQualityLabel(session)
            : tr('自动'))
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
                tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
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
        title: tr('清晰度'),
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

  void _openEnhancementPicker(BuildContext context) {
    unawaited(
      _showChoicePicker(
        context,
        title: tr('画质增强'),
        description: tr('仅在点播放大时生效，持续掉帧时自动降级'),
        choices: (sheetContext) => [
          for (final mode in session.enhancementOptions)
            _Choice(
              label: mode.label,
              selected: mode == session.videoEnhancement,
              onSelected: () {
                Navigator.of(sheetContext).pop();
                _change(() => session.setVideoEnhancement(mode));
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
        title: tr('长按倍速'),
        description: tr('按住画面或方向键时临时使用'),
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
        title: tr('快进/快退时长'),
        description: tr('双击画面左右两侧时跳转的秒数'),
        choices: (sheetContext) => [
          for (final step in seekStepOptions)
            _Choice(
              label: tr('{0} 秒', [step]),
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
        title: tr('定时停止'),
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
        title: tr('A-B 循环'),
        description: tr('循环播放 A-B 区间'),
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
            label: tr('循环'),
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
                  Expanded(child: Text(tr('片头片尾'), style: sheetTitle)),
                  IconButton(
                    onPressed: () => Navigator.of(sheetContext).pop(),
                    icon: const Icon(Icons.close_rounded),
                    tooltip: MaterialLocalizations.of(
                      context,
                    ).closeButtonTooltip,
                  ),
                ],
              ),
              Flexible(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                  children: [
                    _switchTile(
                      context,
                      inset: false,
                      title: tr('自动跳过片头片尾'),
                      value: session.autoSkipCredits,
                      onChanged: (value) =>
                          _change(() => session.setAutoSkipCredits(value)),
                    ),
                    for (final intro in [true, false])
                      PlaybackCreditTile(
                        session: session,
                        intro: intro,
                        onFailure: onFailure,
                      ),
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

  Widget _switchTile(
    BuildContext context, {
    required String title,
    String? subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
    bool inset = true,
  }) {
    if (OperationSkin.isIsle(Theme.of(context))) {
      return IsleTile(
        title: title,
        subtitle: subtitle,
        toggled: value,
        player: !inset,
        onTap: () => onChanged(!value),
      );
    }
    return SwitchListTile(
      contentPadding: inset
          ? const EdgeInsets.symmetric(horizontal: 14)
          : EdgeInsets.zero,
      dense: inset,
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

  Widget _volumeSlider() {
    final player = session.player;
    return StreamBuilder<double>(
      stream: player.stream.volume,
      builder: (context, _) {
        final volume = player.state.volume.clamp(0.0, 100.0);
        final textTheme = Theme.of(context).textTheme;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Row(
            children: [
              Text(tr('音量'), style: textTheme.titleSmall),
              Expanded(
                child: ContainedSlider(
                  slider: Slider(
                    value: volume,
                    max: 100,
                    semanticFormatterCallback: (value) =>
                        tr('音量 {0}%', [value.round()]),
                    onChanged: session.setVolume,
                  ),
                ),
              ),
              Text(
                '${volume.round()}%',
                style: textTheme.bodyMedium?.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _commonSection(BuildContext context) {
    return _SettingsCard(
      title: tr('常用'),
      children: [
        if (session.qualities.isNotEmpty)
          _SettingRow(
            title: tr('清晰度'),
            value: playbackQualityLabel(session),
            onTap: session.local || !session.ready
                ? null
                : () => _openQualityPicker(context),
          ),
        if (VideoEnhancement.supported && !session.audio)
          _SettingRow(
            title: tr('画质增强'),
            value: session.videoEnhancement.label,
            subtitle: tr('当前：{0}', [session.activeEnhancement.label]),
            onTap: () => _openEnhancementPicker(context),
          ),
        if (!session.audio)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 2, 4, 2),
            child: VideoZoomSlider(zoom: session.videoZoom),
          ),
        if (desktopPlatform) _volumeSlider(),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 2, 4, 2),
          child: PlaybackSpeedSlider(
            title: tr('倍速'),
            speed: session.speed,
            onCommit: (speed) => _change(() => session.setSpeed(speed)),
          ),
        ),
        if (session.danmakuSupported)
          _switchTile(
            context,
            title: tr('弹幕'),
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
      title: tr('播放功能'),
      summary: tr('长按 {0}x · 快退 {1} 秒', [
        preferences.boostSpeed,
        preferences.seekStep,
      ]),
      storageKey: 'playback-details',
      children: [
        if (!session.audio)
          _SettingRow(
            title: tr('画面比例'),
            value: session.videoFit.label,
            onTap: () => _openVideoFitPicker(context),
          ),
        _SettingRow(
          title: tr('定时停止'),
          value: _sleepValue(),
          subtitle: _sleepNote(),
          onTap: () => _openSleepPicker(context),
        ),
        _SettingRow(
          title: tr('长按倍速'),
          value: '${preferences.boostSpeed}x',
          onTap: () => _openBoostSpeedPicker(context),
        ),
        _SettingRow(
          title: tr('快进/快退时长'),
          value: tr('{0} 秒', [preferences.seekStep]),
          onTap: () => _openSeekStepPicker(context),
        ),
        if (!session.audio)
          _SettingRow(
            title: tr('片头片尾'),
            value: session.autoSkipCredits ? tr('自动跳过') : tr('手动设置'),
            onTap: () => _openCreditSettings(context),
          ),
        _SettingRow(
          title: tr('A-B 循环'),
          value: _abValue(),
          onTap: () => _openAbPicker(context),
        ),
        ..._subtitleAndBackground(context),
      ],
    );
  }

  List<Widget> _subtitleAndBackground(BuildContext context) {
    final children = <Widget>[];
    if (!session.audio && session.tracks.audio.length > 1) {
      children.add(
        _SettingRow(
          leading: Icons.audiotrack_rounded,
          title: tr('音轨'),
          value: currentTrackLabel(session, subtitle: false),
          onTap: () => _openTrackPicker(context, subtitle: false),
        ),
      );
    }
    if (!session.audio && session.tracks.subtitle.isNotEmpty) {
      children.add(
        _SettingRow(
          leading: Icons.subtitles_rounded,
          title: tr('字幕'),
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
    return children;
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
          session.ready ? () => savePlaybackScreenshot(context, session) : null,
        ),
      );
      actions.add(
        _ToolAction(
          Icons.view_carousel_rounded,
          '长截图',
          session.ready
              ? () => savePlaybackScreenshot(context, session, multiple: true)
              : null,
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
    final pictorial = OperationSkin.isPictorial(theme);
    final heading = theme.textTheme.labelLarge?.copyWith(
      color: colors.primary,
      fontWeight: FontWeight.w700,
    );
    return _SettingsSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 14),
            dense: true,
            minTileHeight: OperationSkin.isIsle(theme) || pictorial ? 44 : 40,
            title: Text(
              title,
              style: pictorial && heading != null
                  ? PictorialTheme.heading(heading)
                  : heading,
            ),
          ),
          ...children,
          const SizedBox(height: 4),
        ],
      ),
    );
  }
}

class _SettingsSurface extends StatelessWidget {
  const _SettingsSurface({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    if (OperationSkin.isPictorial(theme)) {
      return Material(
        color: colors.surfaceContainer,
        shape: theme.cardTheme.shape,
        clipBehavior: Clip.antiAlias,
        child: child,
      );
    }
    if (OperationSkin.isIsle(theme)) {
      return Material(
        color: colors.surfaceContainer,
        borderRadius: BorderRadius.circular(IsleTheme.groupRadius),
        clipBehavior: Clip.antiAlias,
        child: child,
      );
    }
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: colors.surfaceContainerHigh.withValues(alpha: .55),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.outlineVariant.withValues(alpha: .45)),
      ),
      child: child,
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
    return _SettingsSurface(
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
    if (OperationSkin.isIsle(theme)) {
      return IsleTile(
        title: title,
        subtitle: subtitle,
        icon: leading,
        value: value,
        onTap: onTap,
        enabled: onTap != null,
      );
    }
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
      title: tr('工具'),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 14),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final theme = Theme.of(context);
              final colors = theme.colorScheme;
              final isle = OperationSkin.isIsle(theme);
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
                      height: isle ? IsleTheme.touchTarget.height : 40,
                      child: OutlinedButton.icon(
                        onPressed: action.onPressed,
                        icon: Icon(
                          action.icon,
                          size: 18,
                          color: isle && action.onPressed != null
                              ? colors.primary
                              : null,
                        ),
                        label: Text(
                          tr(action.label),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        style: OutlinedButton.styleFrom(
                          alignment: Alignment.centerLeft,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          foregroundColor: colors.onSurface,
                          backgroundColor: isle
                              ? colors.surfaceContainerHigh
                              : null,
                          side: isle
                              ? BorderSide.none
                              : BorderSide(color: colors.outlineVariant),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(
                              isle ? IsleTheme.thumbnailRadius : 10,
                            ),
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
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    if (OperationSkin.isIsle(theme)) {
      return IslePlaybackChoice(
        label: label,
        selected: selected,
        onPressed: onSelected,
      );
    }
    if (OperationSkin.isPictorial(theme)) {
      return ChoiceChip(
        label: Text(
          label,
          style: TextStyle(
            color: onSelected == null
                ? null
                : selected
                ? colors.onPrimaryContainer
                : colors.onSurface,
          ),
        ),
        selected: selected,
        showCheckmark: true,
        onSelected: onSelected == null ? null : (_) => onSelected!(),
      );
    }
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      showCheckmark: false,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      selectedColor: colors.secondaryContainer,
      side: BorderSide(
        color: selected ? Colors.transparent : colors.outlineVariant,
      ),
      onSelected: onSelected == null ? null : (_) => onSelected!(),
    );
  }
}
