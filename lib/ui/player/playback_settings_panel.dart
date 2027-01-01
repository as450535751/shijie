import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';

import '../../app_device.dart';
import '../../app_language.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';
import '../theme/isle_theme.dart';
import '../theme/motion.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../widgets/contained_slider.dart';
import '../widgets/isle_controls.dart';
import 'cast_page.dart';
import 'danmaku_settings.dart';
import 'isle_mobile_controls.dart' show IsleTimeTrack;
import 'isle_playback_options.dart';
import 'playback_sheets.dart';
import 'playback_speed_slider.dart';
import 'player_surface.dart' show PlaybackProgressBuilder, formatClock;
import 'video_zoom_slider.dart';

enum _Tool { screenshot, series, cast, mini }

bool useTabbedPlaybackSettings(BuildContext context) =>
    defaultTargetPlatform == TargetPlatform.android ||
    (defaultTargetPlatform == TargetPlatform.windows &&
        OperationSkin.isIsle(Theme.of(context)));

enum PlaybackSettingsTab {
  video('画面'),
  playback('播放'),
  controls('控制'),
  danmaku('弹幕');

  const PlaybackSettingsTab(this.title);
  final String title;
}

Future<void> showPlaybackSettingsPanel(
  BuildContext context, {
  required PlaybackSession session,
  required VoidCallback onFailure,
  required VoidCallback? onMiniWindow,
}) async {
  final touch = defaultTargetPlatform == TargetPlatform.android;
  final local = OperationSkin.isPictorial(Theme.of(context))
      ? playerTheme(context)
      : null;
  final navigator = Navigator.of(context, rootNavigator: !touch);
  final tool = await showGeneralDialog<_Tool>(
    context: context,
    useRootNavigator: !touch,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: touch ? const Color(0x4D000000) : const Color(0x1A000000),
    transitionDuration: Motion.of(
      context,
      touch ? Motion.medium : Motion.short,
    ),
    transitionBuilder: (context, animation, _, child) {
      final progress = animation.drive(CurveTween(curve: Motion.enter));
      final bottom =
          touch && MediaQuery.orientationOf(context) == Orientation.portrait;
      return FadeTransition(
        opacity: progress,
        child: SlideTransition(
          position: Tween(
            begin: bottom ? const Offset(0, .08) : const Offset(.025, 0),
            end: Offset.zero,
          ).animate(progress),
          child: child,
        ),
      );
    },
    pageBuilder: (context, _, _) => SafeArea(
      minimum: EdgeInsets.all(touch ? 8 : 12),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final theme = local ?? playerTheme(context);
          final pictorial = OperationSkin.isPictorial(theme);
          final bottom =
              touch &&
              MediaQuery.orientationOf(context) == Orientation.portrait;
          final width = math.min(
            constraints.maxWidth,
            touch && !bottom
                ? (constraints.maxWidth / 2).clamp(320.0, 416.0)
                : 416.0,
          );
          final height = math.min(
            constraints.maxHeight,
            bottom ? (constraints.maxHeight * .68).clamp(360.0, 604.0) : 604.0,
          );
          final isle = OperationSkin.isIsle(theme);
          return Align(
            alignment: bottom ? Alignment.bottomCenter : Alignment.centerRight,
            child: Theme(
              data: isle
                  ? theme.copyWith(
                      iconButtonTheme: IconButtonThemeData(
                        style: islePlayerIconStyle(
                          theme.colorScheme,
                        ).merge(theme.iconButtonTheme.style),
                      ),
                      sliderTheme: theme.sliderTheme.copyWith(
                        activeTrackColor: theme.colorScheme.primary,
                        inactiveTrackColor: theme.colorScheme.outlineVariant,
                        thumbColor: theme.colorScheme.primaryFixed,
                        trackHeight: 4,
                        thumbShape: const RoundSliderThumbShape(
                          enabledThumbRadius: 8,
                        ),
                      ),
                    )
                  : touch
                  ? theme
                  : theme.copyWith(visualDensity: VisualDensity.compact),
              child: OperationSurface(
                color: isle
                    ? theme.colorScheme.surfaceContainer
                    : theme.colorScheme.surfaceContainerLow,
                elevation: isle || pictorial ? 0 : 16,
                overVideo: true,
                frostedRadius: FrostedTheme.panelRadius,
                borderRadius: BorderRadius.circular(
                  pictorial
                      ? PictorialTheme.groupRadius
                      : isle
                      ? IsleTheme.bannerRadius
                      : 16,
                ),
                side: isle
                    ? BorderSide.none
                    : BorderSide(color: theme.colorScheme.outlineVariant),
                child: SizedBox(
                  width: width,
                  height: height,
                  child: _SettingsPanel(
                    session: session,
                    onFailure: onFailure,
                    canEnterMini: onMiniWindow != null,
                    touch: touch,
                    compact: (touch || isle) && constraints.maxHeight < 460,
                  ),
                ),
              ),
            ),
          );
        },
      ),
    ),
  );
  if (tool == null || !navigator.mounted || !session.usable) return;
  final target = context.mounted ? context : navigator.context;
  if (!target.mounted) return;
  switch (tool) {
    case _Tool.screenshot:
    case _Tool.series:
      await savePlaybackScreenshot(
        target,
        session,
        multiple: tool == _Tool.series,
      );
    case _Tool.cast:
      await startCast(target, session);
    case _Tool.mini:
      onMiniWindow?.call();
  }
}

class _SettingsPanel extends StatelessWidget {
  const _SettingsPanel({
    required this.session,
    required this.onFailure,
    required this.canEnterMini,
    required this.touch,
    required this.compact,
  });

  final PlaybackSession session;
  final VoidCallback onFailure;
  final bool canEnterMini;
  final bool touch;
  final bool compact;

  Future<void> _change(Future<void> Function() apply) async {
    try {
      await apply();
    } catch (_) {
      onFailure();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final closeLabel = MaterialLocalizations.of(context).closeButtonTooltip;
    final close = IconButton(
      tooltip: touch ? closeLabel : '$closeLabel (Esc)',
      icon: const Icon(Icons.close_rounded, size: 20),
      onPressed: () => Navigator.pop(context),
    );
    final tabs = TabBar(
      indicatorColor: isle ? theme.colorScheme.primary : null,
      dividerColor: isle ? Colors.transparent : null,
      indicatorSize: isle ? TabBarIndicatorSize.tab : null,
      indicatorWeight: isle ? 3 : 2,
      labelColor: isle ? theme.colorScheme.primary : null,
      unselectedLabelColor: isle ? theme.colorScheme.onSurfaceVariant : null,
      labelStyle: isle
          ? const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)
          : null,
      unselectedLabelStyle: isle ? const TextStyle(fontSize: 15) : null,
      labelPadding: const EdgeInsets.symmetric(horizontal: 4),
      tabs: [
        for (final tab in PlaybackSettingsTab.values)
          Tab(
            height: isle
                ? 44
                : touch
                ? 48
                : 38,
            child: FittedBox(fit: BoxFit.scaleDown, child: Text(tr(tab.title))),
          ),
      ],
    );
    return DefaultTabController(
      length: PlaybackSettingsTab.values.length,
      child: Column(
        children: [
          if (compact)
            Row(
              children: [
                Expanded(child: tabs),
                close,
              ],
            )
          else ...[
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onVerticalDragEnd: touch
                  ? (details) {
                      if ((details.primaryVelocity ?? 0) > 300) {
                        Navigator.pop(context);
                      }
                    }
                  : null,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 10, 10, 2),
                child: Row(
                  spacing: 10,
                  children: [
                    if (!isle)
                      Icon(
                        Icons.tune_rounded,
                        size: 20,
                        color: theme.colorScheme.primary,
                      ),
                    Expanded(
                      child: Text(
                        tr('播放设置'),
                        style: OperationSkin.isPictorial(theme)
                            ? theme.appBarTheme.titleTextStyle
                            : isle
                            ? theme.textTheme.titleMedium?.copyWith(
                                fontSize: 18,
                                fontWeight: FontWeight.w700,
                              )
                            : theme.textTheme.titleMedium,
                      ),
                    ),
                    close,
                  ],
                ),
              ),
            ),
            tabs,
          ],
          if (isle) const SizedBox(height: 6),
          Expanded(
            child: ListenableBuilder(
              listenable: session,
              builder: (context, _) => TabBarView(
                physics: touch ? null : const NeverScrollableScrollPhysics(),
                children: [
                  _page(context, 'video', _video(context)),
                  _page(context, 'playback', _playback(context)),
                  _page(context, 'controls', _controls(context)),
                  _page(context, 'danmaku', [
                    DanmakuSettings(
                      session: session,
                      onFailure: onFailure,
                      dense: true,
                      showToggle: true,
                      showToggleTopDivider: false,
                    ),
                  ]),
                ],
              ),
            ),
          ),
          const Divider(height: 1),
          ListenableBuilder(
            listenable: session,
            builder: (context, _) => _tools(context),
          ),
        ],
      ),
    );
  }

  Widget _page(
    BuildContext context,
    String key,
    List<Widget> children,
  ) => ListView(
    key: PageStorageKey('playback-settings-$key'),
    primary: false,
    padding: compact
        ? const EdgeInsets.fromLTRB(14, 2, 14, 12)
        : EdgeInsets.fromLTRB(
            OperationSkin.isIsle(Theme.of(context)) ? IsleTheme.pageInset : 18,
            12,
            OperationSkin.isIsle(Theme.of(context)) ? IsleTheme.pageInset : 18,
            18,
          ),
    children: children,
  );

  Widget _heading(BuildContext context, String title, {String? status}) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 8),
      child: Row(
        spacing: 8,
        children: [
          Expanded(
            child: Text(
              tr(title),
              style: OperationSkin.isPictorial(theme)
                  ? PictorialTheme.heading(
                      theme.textTheme.titleSmall ?? const TextStyle(),
                    ).copyWith(color: theme.colorScheme.primary)
                  : isle
                  ? theme.textTheme.titleSmall?.copyWith(
                      color: theme.colorScheme.primary,
                      fontWeight: FontWeight.w700,
                    )
                  : theme.textTheme.titleSmall,
            ),
          ),
          if (status != null)
            Expanded(
              child: Text(
                status,
                textAlign: TextAlign.end,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _choices<T>({
    required List<T> values,
    required T selected,
    required String Function(T) label,
    required Future<void> Function(T) apply,
    required int columns,
  }) => LayoutBuilder(
    builder: (context, constraints) {
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      final isle = OperationSkin.isIsle(theme);
      final labelSize = MediaQuery.textScalerOf(context).scale(14);
      final perRow = ((constraints.maxWidth + 6) / (labelSize * 4 + 22))
          .floor()
          .clamp(1, columns);
      final width = (constraints.maxWidth - (perRow - 1) * 6) / perRow;
      return Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final (index, choice) in values.indexed)
            SizedBox(
              width: index == values.length - 1 && index % perRow == 0
                  ? constraints.maxWidth
                  : width,
              child: isle
                  ? IslePlaybackChoice(
                      label: label(choice),
                      selected: selected == choice,
                      onPressed: () => _change(() => apply(choice)),
                    )
                  : Semantics(
                      selected: selected == choice,
                      child: TextButton(
                        onPressed: () => _change(() => apply(choice)),
                        style: TextButton.styleFrom(
                          backgroundColor: selected == choice
                              ? colors.primaryContainer
                              : colors.surfaceContainerHighest,
                          foregroundColor: selected == choice
                              ? colors.onPrimaryContainer
                              : colors.onSurface,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(7),
                          ),
                          minimumSize: Size(0, touch ? 44 : 38),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 8,
                          ),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: Text(label(choice), textAlign: TextAlign.center),
                      ),
                    ),
            ),
        ],
      );
    },
  );

  Widget _menu<T extends Object>(
    BuildContext context, {
    required String title,
    required String current,
    required Map<T, String> options,
    required ValueChanged<T> select,
    T? selected,
    bool showTopDivider = true,
  }) {
    final colors = Theme.of(context).colorScheme;
    final isle = OperationSkin.isIsle(Theme.of(context));
    return PopupMenuButton<T>(
      color: isle ? colors.surfaceContainerHigh : null,
      shape: isle
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(IsleTheme.groupRadius),
            )
          : null,
      enabled: options.isNotEmpty,
      tooltip: tr(title),
      initialValue: selected,
      onSelected: select,
      itemBuilder: (_) => options.entries.map((entry) {
        final checked = entry.key == selected;
        if (isle) {
          return PopupMenuItem<T>(
            value: entry.key,
            height: 48,
            child: Semantics(
              selected: checked,
              child: IsleChoiceLabel(
                entry.value,
                selected: checked,
                checkColor: colors.primary,
                maxLines: 2,
                style: checked
                    ? TextStyle(
                        color: colors.primary,
                        fontWeight: FontWeight.w600,
                      )
                    : null,
              ),
            ),
          );
        }
        return CheckedPopupMenuItem<T>(
          value: entry.key,
          checked: checked,
          height: touch ? 48 : 38,
          child: Text(
            entry.value,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        );
      }).toList(),
      child: Container(
        constraints: BoxConstraints(minHeight: isle || touch ? 48 : 0),
        padding: EdgeInsets.symmetric(vertical: 10, horizontal: isle ? 4 : 0),
        decoration: isle && showTopDivider
            ? BoxDecoration(
                border: Border(
                  top: BorderSide(color: colors.outlineVariant, width: .7),
                ),
              )
            : null,
        child: Row(
          spacing: 8,
          children: [
            Expanded(
              flex: 2,
              child: Text(
                tr(title),
                style: isle ? const TextStyle(fontSize: 15) : null,
              ),
            ),
            Expanded(
              flex: 3,
              child: Text(
                current,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.end,
                style: TextStyle(color: colors.onSurfaceVariant),
              ),
            ),
            if (options.isNotEmpty)
              Icon(
                Icons.expand_more_rounded,
                size: 18,
                color: colors.onSurfaceVariant,
              ),
          ],
        ),
      ),
    );
  }

  Widget _toggle(
    String title,
    bool value,
    Future<void> Function(bool) apply, {
    String? subtitle,
  }) => Builder(
    builder: (context) {
      if (OperationSkin.isIsle(Theme.of(context))) {
        return IsleTile(
          title: tr(title),
          subtitle: subtitle == null ? null : tr(subtitle),
          toggled: value,
          minHeight: 48,
          player: true,
          onTap: () => _change(() => apply(!value)),
        );
      }
      return SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(tr(title), style: const TextStyle(fontSize: 14)),
        subtitle: subtitle == null ? null : Text(tr(subtitle)),
        value: value,
        onChanged: (value) => _change(() => apply(value)),
      );
    },
  );

  List<Widget> _video(BuildContext context) {
    final modes = session.enhancementOptions;
    final size = session.videoSize;
    final quality = session.qualities.isEmpty && size != null
        ? '${size.width.round()} × ${size.height.round()}'
        : playbackQualityLabel(session);
    return [
      _menu<int>(
        context,
        title: '清晰度',
        showTopDivider: false,
        current: quality,
        selected: session.effectiveQuality,
        options: {
          if (session.ready &&
              !session.local &&
              session.qualities.isNotEmpty) ...{
            0: tr('自动'),
            for (final q in session.qualities) q: '${q}P',
          },
        },
        select: (q) => _change(() => session.setQuality(q)),
      ),
      if (!session.audio) VideoZoomSlider(zoom: session.videoZoom),
      _heading(
        context,
        '画质增强',
        status: tr('当前：{0}', [session.activeEnhancement.label]),
      ),
      _choices(
        values: modes.take(3).toList(),
        selected: session.videoEnhancement,
        label: (mode) => mode.label,
        apply: session.setVideoEnhancement,
        columns: 3,
      ),
      const SizedBox(height: 6),
      _choices(
        values: modes.skip(3).toList(),
        selected: session.videoEnhancement,
        label: (mode) => mode.label,
        apply: session.setVideoEnhancement,
        columns: 2,
      ),
      const SizedBox(height: 8),
      Text(
        tr(
          touch
              ? '点播放大时生效，软解与 mpv 硬解直通不启用'
              : session.videoEnhancement == VideoEnhancement.rtx
              ? '点播放大时生效，RTX 超分需在 NVIDIA 设置中开启'
              : '仅在点播放大时生效，持续掉帧时自动降级',
        ),
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
      const SizedBox(height: 6),
      _heading(context, '画面比例'),
      _choices(
        values: VideoFit.values,
        selected: session.videoFit,
        label: (fit) => fit.label,
        apply: session.setVideoFit,
        columns: 3,
      ),
    ];
  }

  List<Widget> _playback(BuildContext context) {
    final audio = session.tracks.audio;
    final subtitles = session.tracks.subtitle;
    final timer = sleepChoices.firstWhere(
      (choice) => choice.selected(session),
      orElse: () => sleepChoices.first,
    );
    return [
      PlaybackSpeedSlider(
        title: tr('倍速'),
        speed: session.speed,
        onCommit: (speed) => _change(() => session.setSpeed(speed)),
      ),
      _VolumeControl(session: session, system: touch),
      const Divider(),
      _menu<String>(
        context,
        title: '音轨',
        current: audio.isEmpty
            ? tr('无')
            : currentTrackLabel(session, subtitle: false),
        selected: session.track.audio.id,
        options: {
          if (audio.length > 1)
            for (final (index, track) in audio.indexed)
              track.id: audioTrackLabel(track, index),
        },
        select: (id) => _change(
          () => session.selectAudioTrack(
            audio.firstWhere((track) => track.id == id),
          ),
        ),
      ),
      _menu<String>(
        context,
        title: '字幕',
        current: subtitles.isEmpty
            ? tr('无')
            : session.track.subtitle.id == 'no'
            ? tr('关闭')
            : currentTrackLabel(session, subtitle: true),
        selected: session.track.subtitle.id,
        options: {
          if (subtitles.isNotEmpty) ...{
            'no': tr('关闭'),
            for (final (index, track) in subtitles.indexed)
              track.id: subtitleTrackLabel(track, index),
          },
        },
        select: (id) => _change(
          () => session.selectSubtitleTrack(
            id == 'no'
                ? SubtitleTrack.no()
                : subtitles.firstWhere((track) => track.id == id),
          ),
        ),
      ),
      _menu<SleepChoice>(
        context,
        title: '定时停止',
        current: session.sleepAt == null
            ? timer.label
            : sleepTimerLabel(session),
        selected: timer,
        options: {for (final choice in sleepChoices) choice: choice.label},
        select: (choice) => choice.apply(session),
      ),
      const Divider(),
      _toggle(
        touch ? '后台播放' : '最小化后继续播放',
        session.backgroundPlayback,
        session.setBackgroundPlayback,
        subtitle: touch ? '离开应用或锁屏后继续播放' : null,
      ),
      _toggle(
        '退出播放页后继续播放',
        session.keepPlayingOnExit,
        session.setKeepPlayingOnExit,
        subtitle: touch ? '播放中返回主界面时继续播放' : null,
      ),
      if (session.canCachePlayback)
        _toggle(
          '边下边播',
          session.downloadWhilePlaying,
          session.setDownloadWhilePlaying,
        ),
    ];
  }

  List<Widget> _controls(BuildContext context) {
    final prefs = session.preferences;
    final a = session.abA;
    final b = session.abB;
    final isle = OperationSkin.isIsle(Theme.of(context));
    final pointStyle = touch
        ? OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 8),
          )
        : null;
    Widget marker(String label, Duration? point, VoidCallback? onPressed) {
      return Expanded(
        child: isle
            ? IslePlaybackChoice(
                label: label,
                selected: point != null,
                onPressed: onPressed,
              )
            : OutlinedButton(
                style: pointStyle,
                onPressed: onPressed,
                child: Text(label),
              ),
      );
    }

    return [
      _menu<double>(
        context,
        title: '长按倍速',
        showTopDivider: false,
        current: '${prefs.boostSpeed}×',
        selected: prefs.boostSpeed,
        options: {for (final speed in boostSpeeds) speed: '$speed×'},
        select: (speed) => _change(() => session.setBoostSpeed(speed)),
      ),
      _menu<int>(
        context,
        title: '快进/快退时长',
        current: tr('{0} 秒', [prefs.seekStep]),
        selected: prefs.seekStep,
        options: {
          for (final step in seekStepOptions) step: tr('{0} 秒', [step]),
        },
        select: (step) => _change(() => session.setSeekStep(step)),
      ),
      const Divider(),
      _heading(context, 'A-B 循环', status: session.inLoop ? tr('循环播放中') : null),
      PlaybackProgressBuilder(
        player: session.player,
        listenBuffer: false,
        minInterval: const Duration(milliseconds: 250),
        builder: (context) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _PositionSlider(
              key: ValueKey(session.videoGeneration),
              session: session,
            ),
            Row(
              spacing: 6,
              children: [
                marker(
                  a == null ? tr('设置 A 点') : 'A  ${formatClock(a)}',
                  a,
                  session.ready ? session.setAbA : null,
                ),
                marker(
                  b == null ? tr('设置 B 点') : 'B  ${formatClock(b)}',
                  b,
                  session.ready &&
                          a != null &&
                          session.player.state.position > a
                      ? session.setAbB
                      : null,
                ),
                TextButton(
                  onPressed: a == null && b == null && !session.abLoop
                      ? null
                      : () => _change(() => session.setAbLoop(false)),
                  child: Text(tr('清除')),
                ),
              ],
            ),
            const Divider(),
            _toggle(
              '自动跳过片头片尾',
              session.autoSkipCredits,
              session.setAutoSkipCredits,
            ),
            for (final intro in [true, false])
              PlaybackCreditTile(
                session: session,
                intro: intro,
                compact: true,
                onFailure: onFailure,
              ),
          ],
        ),
      ),
    ];
  }

  Widget _tools(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    Widget tool(
      _Tool action,
      IconData icon,
      String label, {
      bool enabled = true,
    }) => Expanded(
      child: TextButton(
        onPressed: enabled ? () => Navigator.pop(context, action) : null,
        style: TextButton.styleFrom(
          foregroundColor: colors.onSurface,
          backgroundColor: isle ? colors.surfaceContainerHigh : null,
          minimumSize: Size(isle ? 44 : 0, isle ? 50 : 0),
          padding: const EdgeInsets.symmetric(vertical: 8),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 4,
          children: [
            Icon(
              icon,
              size: isle ? 21 : 19,
              color: isle && enabled ? colors.primary : null,
            ),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(tr(label), style: const TextStyle(fontSize: 12)),
            ),
          ],
        ),
      ),
    );
    return Padding(
      padding: EdgeInsets.all(compact ? 2 : 8),
      child: Row(
        spacing: isle ? 6 : 0,
        children: [
          tool(
            _Tool.screenshot,
            Icons.photo_camera_outlined,
            '截图',
            enabled: session.ready,
          ),
          tool(
            _Tool.series,
            Icons.view_carousel_outlined,
            '长截图',
            enabled: session.ready,
          ),
          if (castSupported) tool(_Tool.cast, Icons.cast_rounded, '投屏'),
          if (canEnterMini)
            tool(
              _Tool.mini,
              Icons.picture_in_picture_alt_rounded,
              touch ? '画中画' : '小窗播放',
            ),
        ],
      ),
    );
  }
}

class _VolumeControl extends StatefulWidget {
  const _VolumeControl({required this.session, required this.system});

  final PlaybackSession session;
  final bool system;

  @override
  State<_VolumeControl> createState() => _VolumeControlState();
}

class _VolumeControlState extends State<_VolumeControl> {
  double? _preview;

  @override
  void initState() {
    super.initState();
    if (widget.system) unawaited(widget.session.syncMuteState());
  }

  void _change(double value) {
    if (!widget.system) return widget.session.setVolume(value);
    setState(() => _preview = value);
    unawaited(AppDevice.setVolume(value / 100));
  }

  Future<void> _finish(double value) async {
    await widget.session.syncMuteState();
    if (mounted && _preview == value) setState(() => _preview = null);
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    if (widget.system) {
      return _slider(_preview ?? session.systemVolume * 100);
    }
    final player = session.player;
    return StreamBuilder<double>(
      stream: player.stream.volume,
      builder: (context, _) => _slider(player.state.volume.clamp(0.0, 100.0)),
    );
  }

  Widget _slider(double volume) => Row(
    children: [
      IconButton(
        tooltip: tr(volume == 0 ? '取消静音' : '静音'),
        icon: Icon(
          volume == 0 ? Icons.volume_off_rounded : Icons.volume_up_rounded,
        ),
        onPressed: widget.session.toggleMute,
      ),
      Expanded(
        child: ContainedSlider(
          slider: Slider(
            value: volume,
            max: 100,
            semanticFormatterCallback: (value) =>
                tr('音量 {0}%', [value.round()]),
            onChanged: _change,
            onChangeEnd: widget.system ? _finish : null,
          ),
        ),
      ),
      Text('${volume.round()}%'),
    ],
  );
}

class _PositionSlider extends StatefulWidget {
  const _PositionSlider({super.key, required this.session});

  final PlaybackSession session;

  @override
  State<_PositionSlider> createState() => _PositionSliderState();
}

class _PositionSliderState extends State<_PositionSlider> {
  double? _preview;

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final state = session.player.state;
    final length = state.duration.inMilliseconds.toDouble();
    final canSeek = session.ready && length > 0;
    final position = _preview ?? state.position.inMilliseconds.toDouble();
    final current = formatClock(Duration(milliseconds: position.round()));
    final total = formatClock(state.duration);
    final slider = Slider(
      value: canSeek ? position.clamp(0, length) : 0,
      max: canSeek ? length : 1,
      onChanged: canSeek ? (value) => setState(() => _preview = value) : null,
      onChangeEnd: (value) {
        setState(() => _preview = null);
        session.seekTo(Duration(milliseconds: value.round()));
      },
    );
    return Row(
      children: [
        IconButton(
          onPressed: session.ready ? session.togglePlayback : null,
          tooltip: tr(session.paused ? '播放' : '暂停'),
          icon: Icon(
            session.paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
          ),
        ),
        if (OperationSkin.isIsle(Theme.of(context)))
          Expanded(
            child: IsleTimeTrack(
              current: current,
              total: total,
              dragging: _preview != null,
              slider: slider,
            ),
          )
        else ...[
          Text(current),
          Expanded(child: slider),
          Text(total),
        ],
      ],
    );
  }
}
