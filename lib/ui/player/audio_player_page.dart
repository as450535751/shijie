import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';
import '../../desktop_player_bindings.dart';
import '../app_scope.dart';
import '../downloads/download_actions.dart';
import '../downloads/download_picker_page.dart';
import '../shell/app_shell.dart';
import '../theme/app_theme.dart';
import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../widgets/choice_panel.dart';
import '../widgets/contained_slider.dart';
import '../widgets/cover_backdrop.dart';
import '../widgets/cover_image.dart';
import '../widgets/episode_layout_button.dart';
import '../widgets/follow_button.dart';
import 'cast_page.dart';
import 'episode_grid.dart';
import 'episode_download_marks.dart';
import 'isle_mobile_controls.dart';
import 'isle_playback_options.dart';
import 'mini_player.dart';
import 'pictorial_playback.dart';
import 'playback_handle.dart';
import 'playback_sheets.dart';
import 'equalizer_sheet.dart';
import 'player_home_button.dart';
import 'player_surface.dart';
import 'portrait_player_page.dart';
import 'player_input.dart';

const _seekStep = Duration(seconds: 10);

class AudioPlayerPage extends StatefulWidget {
  const AudioPlayerPage({
    super.key,
    required this.store,
    required this.handle,
    this.onMiniWindow,
  });
  final LocalStore store;
  final PlaybackHandle handle;
  final VoidCallback? onMiniWindow;

  @override
  State<AudioPlayerPage> createState() => _AudioPlayerPageState();
}

class _AudioPlayerPageState extends State<AudioPlayerPage>
    with WidgetsBindingObserver {
  late final _inputs = PlayerInputController(
    session: () => _session,
    scope: PlayerInputScope.audio,
    seekStep: _seekStep.inSeconds,
  );
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  bool _refreshQueued = false;
  Player? _bound;
  double? _seekValue;
  SeekDragHaptic? _seekHaptic;
  bool _showPlaylist = true;
  bool _episodesSingleColumn = false;
  late final EpisodeDownloadMarks _downloadMarks;

  PlaybackSession get _session => widget.handle.session;

  bool get _canDownload =>
      AppScope.of(context).repository.supportsDownloads &&
      widget.store.canDownload;

  bool get _touch => AppScope.formFactorOf(context) != FormFactor.window;

  bool _isle(BuildContext context) => OperationSkin.isIsle(Theme.of(context));

  bool _pictorial(BuildContext context) =>
      OperationSkin.isPictorial(Theme.of(context));

  Color _audioForeground(BuildContext context, {double alpha = 1}) {
    final color = _isle(context) || _pictorial(context)
        ? playerTheme(context).colorScheme.onSurface
        : Colors.white;
    return color.withValues(alpha: alpha);
  }

  double _audioInset(BuildContext context) =>
      _isle(context) ? IsleTheme.pageInset : 24;

  @override
  void initState() {
    super.initState();
    _downloadMarks = EpisodeDownloadMarks(_session.repository)
      ..addListener(_marksChanged);
    WidgetsBinding.instance.addObserver(this);
    _session.addListener(_changed);
    _bind();
  }

  @override
  void dispose() {
    _downloadMarks.removeListener(_marksChanged);
    _downloadMarks.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _session.removeListener(_changed);
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      _session.setForeground(playerVisible(state));

  void _bind() {
    final player = _session.player;
    if (identical(player, _bound)) return;
    _bound = player;
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
    final stream = player.stream;
    for (final changes in [
      stream.duration,
      stream.buffering,
      stream.playing,
      stream.volume,
    ]) {
      _subscriptions.add(changes.listen((_) => _refresh()));
    }
  }

  void _changed() {
    _bind();
    _refresh();
  }

  void _marksChanged() {
    if (mounted) setState(() {});
  }

  void _refresh() {
    if (!mounted || _refreshQueued) return;
    _refreshQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refreshQueued = false;
      if (mounted) setState(() {});
    });
  }

  void _saveFailed() {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(tr('播放偏好未能保存，请重试'))));
  }

  Future<void> _change(Future<void> Function() change) async {
    try {
      await change();
    } catch (_) {
      _saveFailed();
    }
  }

  Future<void> _openSettings({BuildContext? anchor}) {
    if (anchor != null) {
      return showAnchoredPanel<void>(
        context: anchor,
        width: 340,
        builder: (context) => ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 460),
          child: PlaybackSettings(
            session: _session,
            onFailure: _saveFailed,
            onMiniWindow: widget.onMiniWindow == null
                ? null
                : () {
                    Navigator.pop(context);
                    widget.onMiniWindow!();
                  },
          ),
        ),
      );
    }
    return showPlayerSheet(
      context,
      (_) => PlaybackSettings(
        session: _session,
        onFailure: _saveFailed,
        onMiniWindow: widget.onMiniWindow,
      ),
    );
  }

  Future<void> _openEqualizer({BuildContext? anchor}) {
    if (anchor != null) {
      return showAnchoredPanel<void>(
        context: anchor,
        width: 420,
        builder: (context) => ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 440),
          child: EqualizerSheet(session: _session, onFailure: _saveFailed),
        ),
      );
    }
    return showPlayerSheet(
      context,
      (_) => EqualizerSheet(session: _session, onFailure: _saveFailed),
    );
  }

  Future<void> _openEpisodes() => showPlayerSheet(
    context,
    (_) => EpisodeSheet(
      session: _session,
      initialSingleColumn: _episodesSingleColumn,
      onLayoutChanged: (value) {
        if (mounted) setState(() => _episodesSingleColumn = value);
      },
      onSeasons: () => unawaited(_openSeasons()),
      canDownload: _canDownload,
      onDownload: (indexes) => unawaited(
        downloadEpisodes(context, widget.store, _session.detail, [
          for (final index in indexes) _session.detail.episodes[index],
        ]),
      ),
    ),
  );

  Future<void> _openSeasons({bool reopenEpisodes = true}) async {
    DramaSeason? picked;
    await showPlayerSheet(
      context,
      fitContent: true,
      (_) =>
          SeasonSheet(session: _session, onSeason: (season) => picked = season),
    );
    if (!mounted) return;
    if (picked case final season?) {
      await _switchSeason(season);
    } else if (reopenEpisodes) {
      await _openEpisodes();
    }
  }

  Future<void> _openSeasonsMenu(BuildContext anchor) async {
    final seasons = _session.detail.seasons;
    final current = _session.detail.drama.id;
    final picked = await showAnchoredPanel<DramaSeason>(
      context: anchor,
      width: 280,
      builder: (context) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SheetHeader(
            children: [
              Expanded(
                child: Text(
                  tr('切换分季'),
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          if (_pictorial(context))
            Flexible(
              child: PictorialPlaybackOptions<DramaSeason>(
                values: seasons,
                selected: seasons
                    .where((season) => season.drama.id == current)
                    .firstOrNull,
                label: (season) => season.label,
                onSelected: (season) => Navigator.pop(context, season),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final season in seasons)
                    ChoiceChip(
                      label: Text(season.label),
                      selected: season.drama.id == current,
                      showCheckmark: false,
                      shape: const StadiumBorder(),
                      onSelected: (_) => Navigator.pop(context, season),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
    if (!mounted || picked == null) return;
    await _switchSeason(picked);
  }

  Future<void> _switchSeason(DramaSeason season) async {
    if (_session.switchingSeason ||
        season.drama.id == _session.detail.drama.id) {
      return;
    }
    if (!await _session.playSeason(season) && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('{0}切换失败，请稍后重试', [season.label]))),
      );
    }
  }

  Future<void> _openSpeed({BuildContext? anchor}) {
    final isle = _isle(context);
    final current = _session.speed;
    final speeds = isle ? playbackSpeedOptions(current) : playbackSpeeds;
    return _choices(
      anchor: anchor,
      title: tr('倍速'),
      choices: [
        for (final speed in speeds)
          (
            label: '$speed${isle ? '×' : 'x'}',
            selected: speed == current,
            apply: () => _change(() => _session.setSpeed(speed)),
          ),
      ],
    );
  }

  Future<void> _openSleep({BuildContext? anchor}) => _choices(
    anchor: anchor,
    title: sleepTimerLabel(_session),
    choices: [
      for (final choice in sleepChoices)
        (
          label: choice.label,
          selected: choice.selected(_session),
          apply: () => choice.apply(_session),
        ),
    ],
  );

  Future<void> _choices({
    BuildContext? anchor,
    required String title,
    required List<({String label, bool selected, VoidCallback apply})> choices,
  }) {
    Widget body(BuildContext context, {bool compact = false}) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetHeader(
          children: [
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: compact
                    ? const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)
                    : sheetTitle,
              ),
            ),
            if (!compact)
              IconButton(
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close_rounded),
                tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
              ),
          ],
        ),
        if (_pictorial(context))
          Flexible(
            child: PictorialPlaybackOptions(
              values: choices,
              selected: choices.where((item) => item.selected).firstOrNull,
              label: (item) => item.label,
              onSelected: (item) {
                Navigator.pop(context);
                item.apply();
              },
            ),
          )
        else if (_isle(context))
          Flexible(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
              child: IslePlaybackOptions(
                values: choices,
                selected: choices.where((item) => item.selected).firstOrNull,
                label: (item) => item.label,
                onSelected: (item) {
                  Navigator.pop(context);
                  item.apply();
                },
              ),
            ),
          )
        else
          Padding(
            padding: EdgeInsets.fromLTRB(16, 4, 16, compact ? 16 : 24),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final choice in choices)
                  ChoiceChip(
                    label: Text(choice.label),
                    selected: choice.selected,
                    showCheckmark: false,
                    shape: const StadiumBorder(),
                    onSelected: (_) {
                      Navigator.pop(context);
                      choice.apply();
                    },
                  ),
              ],
            ),
          ),
      ],
    );
    if (anchor != null) {
      return showAnchoredPanel<void>(
        context: anchor,
        width: 300,
        builder: (context) {
          if (!_isle(context)) return body(context, compact: true);
          final theme = playerTheme(context);
          return Theme(
            data: theme,
            child: Material(
              color: theme.colorScheme.surfaceContainer,
              child: Builder(
                builder: (context) => body(context, compact: true),
              ),
            ),
          );
        },
      );
    }
    return showPlayerSheet(
      context,
      fitContent: true,
      (context) => body(context),
    );
  }

  void _openDownloads() {
    final detail = _session.detail;
    final routeName = _session.activeEpisodeRoute?.name;
    openPage<void>(
      context,
      (_) => DownloadPickerPage(
        store: widget.store,
        detail: detail,
        initialRouteName: routeName,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = playerTheme(context);
    final themed =
        OperationSkin.isIsle(theme) || OperationSkin.isPictorial(theme);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: AppTheme.systemBars(Brightness.dark),
      child: Theme(
        data: theme,
        child: Scaffold(
          backgroundColor: themed ? theme.colorScheme.surface : Colors.black,
          body: DesktopPlayerShortcuts(
            controller: _inputs,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (!themed)
                  CoverBackdrop(
                    drama: _session.detail.drama,
                    sigma: 48,
                    opacity: 1,
                    overlay: const LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0x59000000), Color(0xB3000000)],
                    ),
                  ),
                LayoutBuilder(
                  builder: (context, box) {
                    if (themed) {
                      return SafeArea(
                        child: LayoutBuilder(builder: _themedAudio),
                      );
                    }
                    if (box.maxWidth >= 820) {
                      return SafeArea(child: _desktopWide(box));
                    }
                    if (box.maxWidth > box.maxHeight && box.maxWidth >= 600) {
                      return SafeArea(child: _compactWide(box));
                    }
                    return _narrow();
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _themedAudio(BuildContext context, BoxConstraints box) {
    final session = _session;
    final drama = session.detail.drama;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final pictorial = OperationSkin.isPictorial(theme);
    final wide = box.maxWidth >= 820;
    final side = wide && _showPlaylist;
    final sidebar = (box.maxWidth * .29).clamp(280.0, 380.0);
    final stageWidth = math.min(
      660.0,
      box.maxWidth - (side ? sidebar + 22 : 0),
    );
    final artSize = math.min(
      (stageWidth - 38) * (side ? .72 : .75),
      box.maxHeight * (side ? .34 : .39),
    );
    final busy = session.loading || session.ready && session.stalled;
    final sleeping = session.sleepAtEpisodeEnd || session.sleepAt != null;
    final route = session.activeEpisodeRoute?.name;
    Widget transport(
      IconData icon,
      String label,
      VoidCallback? onTap, {
      bool play = false,
    }) {
      final foreground = play ? colors.onPrimaryFixed : colors.onSurface;
      return IconButton(
        tooltip: label,
        onPressed: onTap,
        style: IconButton.styleFrom(
          fixedSize: const Size.square(56),
          backgroundColor: play
              ? colors.primaryFixed
              : colors.surfaceContainerHigh,
          disabledBackgroundColor: colors.surfaceContainerHigh,
          foregroundColor: foreground,
          shape: pictorial ? null : const CircleBorder(),
        ),
        icon: Icon(icon, size: play ? 33 : 27),
      );
    }

    Widget action(
      String label,
      ValueChanged<BuildContext> select, {
      bool active = false,
    }) => Builder(
      builder: (anchor) => TextButton(
        onPressed: () => select(anchor),
        style: TextButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          minimumSize: pictorial
              ? PictorialTheme.touchTarget
              : IsleTheme.touchTarget,
          backgroundColor: active
              ? colors.primaryContainer
              : colors.surfaceContainerHigh,
          foregroundColor: active
              ? colors.onPrimaryContainer
              : colors.onSurface,
          overlayColor: pictorial ? null : IsleTheme.overlayInk(theme),
          shape: pictorial
              ? null
              : RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
        child: Text(label),
      ),
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              width: stageWidth,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    child: Row(
                      children: [
                        IconButton(
                          tooltip: tr('返回'),
                          onPressed: () =>
                              unawaited(widget.handle.maybePop(context)),
                          icon: const Icon(Icons.chevron_left_rounded),
                        ),
                        if (PlayerHomeButton.available(context))
                          PlayerHomeButton(
                            saveProgress: session.flushProgressOnExit,
                          ),
                        const Spacer(),
                        FollowIcon(
                          store: widget.store,
                          drama: drama,
                          color: colors.onSurface,
                          activeColor: colors.primary,
                          extent: 44,
                        ),
                        if (wide && widget.onMiniWindow != null)
                          IconButton(
                            tooltip: tr('小窗播放'),
                            icon: const Icon(
                              Icons.picture_in_picture_alt_outlined,
                            ),
                            onPressed: widget.onMiniWindow,
                          ),
                        Builder(
                          builder: (anchor) => IconButton(
                            tooltip: tr('播放设置'),
                            icon: const Icon(Icons.settings_outlined),
                            onPressed: () => unawaited(
                              _openSettings(anchor: wide ? anchor : null),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  ?_saveWarning(),
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(19, 12, 19, 20),
                      child: Column(
                        spacing: side ? 10 : 14,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (session.error case final error?)
                            SizedBox(
                              height: math.max(245, artSize),
                              child: PlaybackFailure(
                                session: session,
                                error: error,
                              ),
                            )
                          else
                            Center(
                              child: PlayerPointerRegion(
                                controller: _inputs,
                                child: Container(
                                  width: artSize,
                                  height: artSize,
                                  margin: EdgeInsets.symmetric(
                                    vertical: side ? 12 : 18,
                                  ),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(
                                      pictorial
                                          ? PictorialTheme.posterRadius
                                          : 20,
                                    ),
                                    boxShadow: pictorial
                                        ? null
                                        : const [
                                            BoxShadow(
                                              color: Color(0x99030304),
                                              blurRadius: 40,
                                              offset: Offset(0, 15),
                                            ),
                                          ],
                                  ),
                                  child: DramaCover(
                                    drama: drama,
                                    details: false,
                                    radius: 20,
                                  ),
                                ),
                              ),
                            ),
                          Text(
                            _status.isEmpty
                                ? SourceSite.byId(drama.source).name
                                : _status,
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.bodySmall,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            session.episode.label,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.titleLarge,
                          ),
                          Text(
                            [
                              drama.title,
                              if (route != null && route.isNotEmpty) route,
                            ].join(' · '),
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: colors.onSurfaceVariant,
                              fontSize: 15,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          PlaybackProgressBuilder(
                            player: session.player,
                            builder: (context) => _progress(theme: theme),
                          ),
                          Wrap(
                            alignment: WrapAlignment.center,
                            spacing: 14,
                            runSpacing: 8,
                            children: [
                              transport(
                                Icons.skip_previous_rounded,
                                tr('上一集'),
                                session.hasPrevious
                                    ? () => unawaited(session.previous())
                                    : null,
                              ),
                              if (busy)
                                const SizedBox.square(
                                  dimension: 56,
                                  child: Padding(
                                    padding: EdgeInsets.all(13),
                                    child: CircularProgressIndicator(
                                      strokeWidth: 3,
                                    ),
                                  ),
                                )
                              else
                                transport(
                                  session.paused
                                      ? Icons.play_arrow_rounded
                                      : Icons.pause_rounded,
                                  session.paused ? tr('播放') : tr('暂停'),
                                  session.togglePlayback,
                                  play: true,
                                ),
                              transport(
                                Icons.skip_next_rounded,
                                tr('下一集'),
                                session.hasNext
                                    ? () => unawaited(session.next())
                                    : null,
                              ),
                            ],
                          ),
                          Wrap(
                            alignment: WrapAlignment.spaceEvenly,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            runSpacing: 6,
                            spacing: 4,
                            children: [
                              action(side ? tr('收起选集') : tr('选集'), (_) {
                                if (wide) {
                                  setState(
                                    () => _showPlaylist = !_showPlaylist,
                                  );
                                } else {
                                  unawaited(_openEpisodes());
                                }
                              }, active: side),
                              action(
                                sleeping
                                    ? sleepTimerLabel(session)
                                    : tr('定时停止'),
                                (anchor) => unawaited(
                                  _openSleep(anchor: wide ? anchor : null),
                                ),
                                active: sleeping,
                              ),
                              if (_canDownload)
                                IconButton(
                                  tooltip: tr('下载选集'),
                                  icon: const Icon(Icons.download_outlined),
                                  onPressed: _openDownloads,
                                ),
                              if (castSupported)
                                IconButton(
                                  tooltip: tr('投屏'),
                                  icon: const Icon(Icons.cast_rounded),
                                  onPressed: () =>
                                      unawaited(startCast(context, session)),
                                ),
                              action(
                                tr('均衡器'),
                                (anchor) => unawaited(
                                  _openEqualizer(anchor: wide ? anchor : null),
                                ),
                              ),
                              Builder(
                                builder: (anchor) => TextButton(
                                  onPressed: session.ready
                                      ? () => unawaited(
                                          _openSpeed(
                                            anchor: wide ? anchor : null,
                                          ),
                                        )
                                      : null,
                                  child: Text('${session.speed}×'),
                                ),
                              ),
                            ],
                          ),
                          if (!_touch) _volumeBar(theme: theme),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (side)
          Padding(
            padding: const EdgeInsets.fromLTRB(0, 28, 22, 12),
            child: SizedBox(width: sidebar, child: _playlistCard()),
          ),
      ],
    );
  }

  Widget _narrow() {
    final padding = MediaQuery.paddingOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              _artwork(fade: true),
              Positioned(
                left: padding.left,
                right: padding.right,
                top: padding.top,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [_header(wide: false), ?_saveWarning()],
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(
            _audioInset(context) + padding.left,
            8,
            _audioInset(context) + padding.right,
            12 + padding.bottom,
          ),
          child: _panel(wide: false),
        ),
      ],
    );
  }

  Widget _compactWide(BoxConstraints box) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _header(wide: true),
      ?_saveWarning(),
      Expanded(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            _isle(context) ? IsleTheme.pageInset + 13 : 32,
            8,
            _isle(context) ? IsleTheme.pageInset + 13 : 32,
            24,
          ),
          child: Row(
            spacing: 40,
            children: [
              Expanded(
                child: _artwork(
                  fade: false,
                  maxHeight: math.min(340, box.maxHeight * .62),
                ),
              ),
              Expanded(
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 440),
                    child: SingleChildScrollView(child: _panel(wide: true)),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ],
  );

  Widget _desktopWide(BoxConstraints box) {
    final panelWidth = (box.maxWidth * .33).clamp(320.0, 420.0);
    final stage = Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: LayoutBuilder(
          builder: (context, stageBox) {
            final artHeight = math.min(
              320.0,
              math.max(150.0, stageBox.maxHeight - 290),
            );
            return SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _artwork(fade: false, maxHeight: artHeight),
                  const SizedBox(height: 24),
                  _panel(
                    wide: true,
                    hasSidebar: true,
                    sidebarOpen: _showPlaylist,
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header(wide: true),
        ?_saveWarning(),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 24, 24),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: stage),
                if (_showPlaylist) ...[
                  const SizedBox(width: 16),
                  SizedBox(width: panelWidth, child: _playlistCard()),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _playlistCard() {
    final session = _session;
    final isle = _isle(context);
    final pictorial = _pictorial(context);
    final themed = isle || pictorial;
    final theme = themed ? playerTheme(context) : Theme.of(context);
    final radius = BorderRadius.circular(
      pictorial
          ? PictorialTheme.groupRadius
          : isle
          ? IsleTheme.groupRadius
          : 20,
    );
    final foreground = _audioForeground(context);
    final muted = pictorial
        ? theme.colorScheme.onSurfaceVariant
        : _audioForeground(context, alpha: .62);
    final episodes = session.detail.episodes;
    _downloadMarks.watch(session.detail);
    final seasons = session.detail.seasons;
    final currentSeason = seasons
        .where((season) => season.drama.id == session.detail.drama.id)
        .firstOrNull;
    return ClipRRect(
      borderRadius: radius,
      child: ColoredBox(
        color: themed
            ? theme.colorScheme.surfaceContainer
            : Colors.black.withValues(alpha: .36),
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: radius,
            border: Border.all(
              color: themed
                  ? theme.colorScheme.outlineVariant
                  : Colors.white.withValues(alpha: .1),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 12, 4),
                child: Row(
                  spacing: 8,
                  children: [
                    if (pictorial)
                      Flexible(
                        flex: 2,
                        child: Text(
                          tr('选集'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PictorialTheme.heading(
                            theme.textTheme.titleMedium ??
                                const TextStyle(fontSize: 16),
                          ),
                        ),
                      )
                    else
                      Text(
                        tr('选集'),
                        style: TextStyle(
                          color: foreground,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    Expanded(
                      child: Text(
                        '${session.index + 1} / ${episodes.length}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: muted,
                          fontSize: 13,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    if (seasons.isNotEmpty && pictorial)
                      Builder(
                        builder: (anchor) => IconButton(
                          tooltip: currentSeason?.label ?? tr('分季'),
                          onPressed: () => unawaited(_openSeasonsMenu(anchor)),
                          icon: const Icon(Icons.layers_rounded),
                        ),
                      )
                    else if (seasons.isNotEmpty)
                      Builder(
                        builder: (anchor) => TextButton.icon(
                          onPressed: () => unawaited(_openSeasonsMenu(anchor)),
                          style: TextButton.styleFrom(
                            foregroundColor: _audioForeground(
                              context,
                              alpha: .9,
                            ),
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            minimumSize: isle
                                ? IsleTheme.touchTarget
                                : const Size(0, 34),
                          ),
                          icon: const Icon(Icons.layers_rounded, size: 16),
                          label: Text(currentSeason?.label ?? tr('分季')),
                        ),
                      ),
                    EpisodeLayoutButton(
                      singleColumn: _episodesSingleColumn,
                      onPressed: () => setState(() {
                        _episodesSingleColumn = !_episodesSingleColumn;
                      }),
                    ),
                  ],
                ),
              ),
              if (pictorial) const Divider(),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: EpisodeGrid(
                    episodes: episodes,
                    playback: session,
                    current: session.index,
                    downloaded: _downloadMarks.downloaded,
                    downloading: _downloadMarks.downloading,
                    touch: _touch,
                    singleColumn: _episodesSingleColumn,
                    inset: 12,
                    onPick: (index) {
                      if (index != session.index) {
                        unawaited(session.play(index));
                      }
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header({required bool wide}) {
    final home = PlayerHomeButton.available(context);
    final drama = _session.detail.drama;
    final source = SourceSite.byId(drama.source).name;
    final foreground = _audioForeground(context);
    final muted = _audioForeground(context, alpha: .65);
    if (wide) {
      return SizedBox(
        height: 56,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            spacing: 8,
            children: [
              IconButton(
                onPressed: () => unawaited(widget.handle.maybePop(context)),
                icon: const Icon(Icons.arrow_back_rounded),
                color: foreground,
                tooltip: tr('返回'),
              ),
              if (home)
                PlayerHomeButton(saveProgress: _session.flushProgressOnExit),
              Expanded(
                child: Row(
                  spacing: 8,
                  children: [
                    Flexible(
                      child: Text(
                        drama.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: foreground,
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (source.isNotEmpty)
                      Text(
                        '· $source',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: muted, fontSize: 13),
                      ),
                  ],
                ),
              ),
              if (widget.onMiniWindow case final mini?)
                IconButton(
                  onPressed: mini,
                  icon: const Icon(Icons.picture_in_picture_alt_rounded),
                  color: _audioForeground(context, alpha: .85),
                  tooltip: tr('小窗播放'),
                ),
            ],
          ),
        ),
      );
    }
    return SizedBox(
      height: 56,
      child: Row(
        children: [
          const SizedBox(width: 4),
          IconButton(
            onPressed: () => unawaited(widget.handle.maybePop(context)),
            icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 32),
            color: foreground,
            tooltip: tr('返回'),
          ),
          if (home)
            PlayerHomeButton(saveProgress: _session.flushProgressOnExit),
          Expanded(
            child: Text(
              source,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: _audioForeground(context, alpha: .85),
                fontSize: 16,
              ),
            ),
          ),
          SizedBox(width: home ? 100 : 52),
        ],
      ),
    );
  }

  Widget? _saveWarning() {
    final warning = _session.saveWarning;
    if (warning == null) return null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Material(
        color: const Color(0xE6322424),
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  warning,
                  style: TextStyle(
                    color: _audioForeground(context),
                    fontSize: 13,
                  ),
                ),
              ),
              TextButton(
                onPressed: _session.saveProgress,
                child: Text(tr('重试保存')),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _artwork({required bool fade, double? maxHeight}) {
    return PlayerPointerRegion(
      controller: _inputs,
      child: _artworkBody(fade: fade, maxHeight: maxHeight),
    );
  }

  Widget _artworkBody({required bool fade, double? maxHeight}) {
    if (_session.error case final error?) {
      return PlaybackFailure(session: _session, error: error);
    }
    final drama = _session.detail.drama;
    if (fade) {
      return ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (bounds) => const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.transparent,
            Colors.white,
            Colors.white,
            Colors.transparent,
          ],
          stops: [0, .22, .72, 1],
        ).createShader(bounds),
        child: DramaCover(drama: drama, radius: 0, details: false),
      );
    }
    final cover = AspectRatio(
      aspectRatio: 3 / 4,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          boxShadow: const [
            BoxShadow(
              color: Color(0x73000000),
              blurRadius: 32,
              offset: Offset(0, 12),
            ),
          ],
        ),
        child: DramaCover(drama: drama, radius: 18, details: false),
      ),
    );
    return Center(
      child: maxHeight != null
          ? ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: maxHeight,
                maxWidth: maxHeight * 3 / 4,
              ),
              child: cover,
            )
          : cover,
    );
  }

  Widget _panel({
    required bool wide,
    bool hasSidebar = false,
    bool sidebarOpen = false,
  }) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _info(),
      const SizedBox(height: 18),
      PlaybackProgressBuilder(
        player: _session.player,
        builder: (context) => _progress(),
      ),
      const SizedBox(height: 14),
      _transport(wide: wide, hasSidebar: hasSidebar, sidebarOpen: sidebarOpen),
      if (wide && !_touch) ...[const SizedBox(height: 14), _volumeBar()],
      const SizedBox(height: 16),
      _actions(wide: wide),
    ],
  );

  Widget _info() {
    final drama = _session.detail.drama;
    final foreground = _audioForeground(context);
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 6,
            children: [
              Text(
                _session.episode.label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: foreground,
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  height: 1.3,
                ),
              ),
              Text(
                drama.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: _audioForeground(context, alpha: .7),
                  fontSize: 15,
                ),
              ),
            ],
          ),
        ),
        FollowIcon(
          store: widget.store,
          drama: drama,
          color: foreground,
          activeColor: Theme.of(context).colorScheme.primaryFixedDim,
          size: 28,
        ),
      ],
    );
  }

  String get _status {
    if (_session.loading) return _session.loadingMessage;
    if (_session.sleepAtEpisodeEnd || _session.sleepAt != null) {
      return sleepTimerLabel(_session);
    }
    return '';
  }

  Widget _progress({ThemeData? theme}) {
    final session = _session;
    final state = session.player.state;
    final duration = state.duration;
    final seekable = session.ready && duration > Duration.zero;
    final max = duration.inMilliseconds > 0
        ? duration.inMilliseconds.toDouble()
        : 1.0;
    final position = (_seekValue ?? state.position.inMilliseconds.toDouble())
        .clamp(0.0, max);
    final dragging = _seekValue != null;
    final accent = theme?.colorScheme.primary ?? Colors.white;
    late final caption = TextStyle(
      color: _audioForeground(context, alpha: .6),
      fontSize: 12,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final slider = SizedBox(
      height: theme != null ? 44 : 24,
      child: SliderTheme(
        data: SliderTheme.of(context).copyWith(
          trackHeight: theme != null
              ? (dragging ? 5 : 3)
              : dragging
              ? 4
              : 2,
          padding: EdgeInsets.zero,
          activeTrackColor: accent.withValues(alpha: .9),
          thumbColor: accent,
          inactiveTrackColor:
              theme?.colorScheme.outlineVariant ??
              Colors.white.withValues(alpha: .2),
          secondaryActiveTrackColor: accent.withValues(alpha: .6),
          thumbShape: RoundSliderThumbShape(
            enabledThumbRadius: dragging ? 8 : 5,
          ),
          overlayShape: SliderComponentShape.noOverlay,
          trackShape: const RoundedRectSliderTrackShape(),
        ),
        child: ContainedSlider(
          slider: Slider(
            value: position,
            max: max,
            secondaryTrackValue: bufferedTrackEnd(
              state,
              displayedPosition: position,
            ),
            semanticFormatterCallback: (value) =>
                formatClock(Duration(milliseconds: value.round())),
            onChangeStart: seekable
                ? (value) {
                    _seekHaptic = SeekDragHaptic(
                      enabled: session.store.playbackPreferences.seekDragHaptic,
                    );
                    setState(() => _seekValue = value);
                  }
                : null,
            onChanged: seekable
                ? (value) {
                    setState(() => _seekValue = value);
                    _seekHaptic?.update(value, max);
                  }
                : null,
            onChangeEnd: (value) async {
              _seekHaptic = null;
              if (seekable) {
                await session.seekTo(Duration(milliseconds: value.round()));
              }
              if (mounted) setState(() => _seekValue = null);
            },
          ),
        ),
      ),
    );
    if (theme != null) {
      return IsleTimeTrack(
        current: formatClock(Duration(milliseconds: position.round())),
        total: formatClock(duration),
        dragging: dragging,
        slider: slider,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        slider,
        Row(
          children: [
            Text(
              formatClock(Duration(milliseconds: position.round())),
              style: caption,
            ),
            Expanded(
              child: Text(
                _status,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: caption,
              ),
            ),
            Text(formatClock(duration), style: caption),
          ],
        ),
      ],
    );
  }

  Widget _volumeBar({ThemeData? theme}) {
    final volume = _session.player.state.volume.clamp(0.0, 100.0);
    final pictorial = theme != null && OperationSkin.isPictorial(theme);
    final icon = volume == 0
        ? Icons.volume_off_rounded
        : volume < 50
        ? Icons.volume_down_rounded
        : Icons.volume_up_rounded;
    return Row(
      spacing: 8,
      children: [
        IconButton(
          onPressed: _session.toggleMute,
          icon: Icon(icon, size: 20),
          color: _audioForeground(context, alpha: .78),
          tooltip: volume == 0 ? tr('取消静音') : tr('静音'),
          visualDensity: theme != null
              ? VisualDensity.standard
              : VisualDensity.compact,
        ),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 2,
              padding: EdgeInsets.zero,
              activeTrackColor:
                  theme?.colorScheme.primary ??
                  Colors.white.withValues(alpha: .85),
              thumbColor: theme?.colorScheme.primary ?? Colors.white,
              inactiveTrackColor:
                  theme?.colorScheme.outlineVariant ??
                  Colors.white.withValues(alpha: .2),
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
              overlayShape: SliderComponentShape.noOverlay,
              trackShape: const RoundedRectSliderTrackShape(),
            ),
            child: ContainedSlider(
              slider: Slider(
                value: volume,
                max: 100,
                semanticFormatterCallback: (value) =>
                    tr('音量 {0}%', [value.round()]),
                onChanged: _session.setVolume,
              ),
            ),
          ),
        ),
        SizedBox(
          width: pictorial
              ? MediaQuery.textScalerOf(context).scale(12) * 3.5
              : 34,
          child: Text(
            '${volume.round()}%',
            textAlign: TextAlign.right,
            style: TextStyle(
              color: pictorial
                  ? theme.colorScheme.onSurfaceVariant
                  : _audioForeground(context, alpha: .6),
              fontSize: 12,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }

  Widget _transport({
    required bool wide,
    required bool hasSidebar,
    required bool sidebarOpen,
  }) {
    final session = _session;
    final busy = session.loading || session.ready && session.stalled;
    final theme = Theme.of(context);
    final isle = _isle(context);
    final foreground = _audioForeground(context);
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Builder(
          builder: (anchor) => SizedBox.square(
            dimension: 48,
            child: TextButton(
              onPressed: session.ready
                  ? () => unawaited(_openSpeed(anchor: wide ? anchor : null))
                  : null,
              style: TextButton.styleFrom(
                foregroundColor: foreground,
                disabledForegroundColor: isle
                    ? theme.colorScheme.onSurface.withValues(alpha: .38)
                    : Colors.white38,
                padding: EdgeInsets.zero,
                shape: const CircleBorder(),
                textStyle: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
              child: Text('${session.speed}x'),
            ),
          ),
        ),
        IconButton(
          onPressed: session.hasPrevious
              ? () => unawaited(session.previous())
              : null,
          icon: const Icon(Icons.skip_previous_rounded, size: 40),
          color: foreground,
          disabledColor: isle
              ? theme.colorScheme.onSurface.withValues(alpha: .38)
              : Colors.white38,
          tooltip: tr('上一集'),
        ),
        SizedBox.square(
          dimension: 72,
          child: busy
              ? Padding(
                  padding: const EdgeInsets.all(18),
                  child: CircularProgressIndicator(
                    strokeWidth: 3,
                    color: foreground,
                  ),
                )
              : IconButton(
                  onPressed: session.togglePlayback,
                  icon: Icon(
                    session.paused
                        ? Icons.play_arrow_rounded
                        : Icons.pause_rounded,
                    size: 60,
                  ),
                  color: foreground,
                  tooltip: session.paused ? tr('播放') : tr('暂停'),
                ),
        ),
        IconButton(
          onPressed: session.hasNext ? () => unawaited(session.next()) : null,
          icon: const Icon(Icons.skip_next_rounded, size: 40),
          color: foreground,
          disabledColor: isle
              ? theme.colorScheme.onSurface.withValues(alpha: .38)
              : Colors.white38,
          tooltip: tr('下一集'),
        ),
        IconButton(
          onPressed: hasSidebar
              ? () => setState(() => _showPlaylist = !_showPlaylist)
              : () => unawaited(_openEpisodes()),
          icon: const Icon(Icons.queue_music_rounded, size: 28),
          color: sidebarOpen ? theme.colorScheme.primary : foreground,
          tooltip: hasSidebar
              ? (sidebarOpen ? tr('收起选集') : tr('展开选集'))
              : tr('选集'),
        ),
      ],
    );
  }

  Widget _actions({required bool wide}) {
    final session = _session;
    final sleeping = session.sleepAtEpisodeEnd || session.sleepAt != null;
    final idle = _audioForeground(context, alpha: .75);
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceAround,
      children: [
        Builder(
          builder: (anchor) => IconButton(
            onPressed: () =>
                unawaited(_openSleep(anchor: wide ? anchor : null)),
            icon: Icon(
              sleeping ? Icons.bedtime_rounded : Icons.bedtime_outlined,
            ),
            color: sleeping ? Theme.of(context).colorScheme.primary : idle,
            tooltip: sleepTimerLabel(session),
          ),
        ),
        if (_canDownload)
          IconButton(
            onPressed: _openDownloads,
            icon: const Icon(Icons.download_rounded),
            color: idle,
            tooltip: tr('下载选集'),
          ),
        if (castSupported)
          IconButton(
            onPressed: () => unawaited(startCast(context, session)),
            icon: const Icon(Icons.cast_rounded),
            color: idle,
            tooltip: tr('投屏'),
          ),
        Builder(
          builder: (anchor) => IconButton(
            onPressed: () =>
                unawaited(_openEqualizer(anchor: wide ? anchor : null)),
            icon: const Icon(Icons.equalizer_rounded),
            color: idle,
            tooltip: tr('均衡器'),
          ),
        ),
        Builder(
          builder: (anchor) => IconButton(
            onPressed: () =>
                unawaited(_openSettings(anchor: wide ? anchor : null)),
            icon: const Icon(Icons.more_horiz_rounded),
            color: idle,
            tooltip: tr('播放设置'),
          ),
        ),
      ],
    );
  }
}
